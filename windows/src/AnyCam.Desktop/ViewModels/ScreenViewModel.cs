using System.Collections.ObjectModel;
using System.IO;
using AnyCam.Core.Media;
using AnyCam.Core.Protocol;
using AnyCam.Core.Session;
using AnyCam.Core.Transport;
using AnyCam.Desktop.Services;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace AnyCam.Desktop.ViewModels;

/// <summary>The phone's screen, received over USB and shown in <see cref="ScreenWindow"/>.</summary>
public sealed partial class ScreenViewModel : ObservableObject
{
    private readonly DeviceDiscovery _discovery;
    private readonly AppSettings _settings;
    private ScreenSession? _session;
    private bool _loading;

    public ScreenViewModel(DeviceDiscovery discovery, AppSettings settings)
    {
        _discovery = discovery;
        _settings = settings;
        _loading = true;
        AppEnabled = settings.ScreenAudio.Enabled;
        AppVolume = settings.ScreenAudio.Volume * 100;
        DelayMs = settings.ScreenAudio.DelayMs;
        MicrophoneEnabled = settings.ScreenMicrophone.Enabled;
        MicrophoneVolume = settings.ScreenMicrophone.Volume * 100;
        RefreshDevices();
        _loading = false;
    }

    public AppSettings Settings => _settings;
    public MediaEngine? Engine { get; private set; }
    public (int Width, int Height)? PictureSize => _session?.PictureSize;
    public ObservableCollection<AudioDevice> Devices { get; } = [];

    /// <summary>A message for the user. Raised on a background thread.</summary>
    public event Action<string>? Notification;

    /// <summary>The picture may have another shape or size. Raised on a background thread.</summary>
    public event Action? PictureChanged;

    [ObservableProperty] private string _statusText = "";
    [ObservableProperty] private string _buttonText = "";
    [ObservableProperty] private string _microphoneText = "";
    [ObservableProperty] private bool _appEnabled;
    [ObservableProperty] private double _appVolume;
    [ObservableProperty] private AudioDevice? _appDevice;
    [ObservableProperty] private double _delayMs;
    [ObservableProperty] private bool _microphoneEnabled;
    [ObservableProperty] private double _microphoneVolume;
    [ObservableProperty] private AudioDevice? _microphoneDevice;

    /// <summary>One pixel of the phone is one pixel of the window, even if that is larger than the monitor.</summary>
    public bool FullSize
    {
        get => _settings.ScreenFullSize;
        set
        {
            _settings.ScreenFullSize = value;
            OnPropertyChanged();
            PictureChanged?.Invoke();
        }
    }

    public string AppVolumeText => $"{AppVolume:0}%";
    public string MicrophoneVolumeText => $"{MicrophoneVolume:0}%";
    public string DelayText => $"{DelayMs:0} ms";

    public void Start()
    {
        Engine = new MediaEngine(virtualCamera: false);
        Engine.Error += message =>
        {
            WriteLog(message);
            Notification?.Invoke(message);
        };
        var (pixels, width, height) = SlateRenderer.Render(1080, 2340, "Phone screen",
            "Plug in the iPhone, open AnyCam on it and tap the button next to “Share the screen over USB”.", cameraIcon: false);
        Engine.SetSlate(pixels, width, height);

        // Only phones on a cable: the shared screen isn't encrypted and never goes over the network.
        _session = new ScreenSession(Engine, () => _discovery.Endpoints.OfType<UsbEndpoint>()
            .Select(phone => phone with { Port = ProtocolConstants.ScreenPort }).ToList());
        _session.Log += WriteLog;
        _session.Notification += message => Notification?.Invoke(message);
        _session.Changed += () => PictureChanged?.Invoke();
        ApplyAudio();
        Refresh();
    }

    private static readonly object LogLock = new();

    /// <summary>Keeps %APPDATA%\AnyCam\screen.log, which starts over when it gets long.</summary>
    private static void WriteLog(string message)
    {
        try
        {
            lock (LogLock)
            {
                Directory.CreateDirectory(AppSettings.Folder);
                var file = new FileInfo(Path.Combine(AppSettings.Folder, "screen.log"));
                var line = $"{DateTime.Now:yyyy-MM-dd HH:mm:ss} {message}{Environment.NewLine}";
                if (file.Exists && file.Length > 200_000)
                    File.WriteAllText(file.FullName, line);
                else
                    File.AppendAllText(file.FullName, line);
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            // Sharing works without it.
        }
    }

    public async Task StopAsync()
    {
        var (session, engine) = (_session, Engine);
        (_session, Engine) = (null, null);
        Refresh();
        if (session is not null)
            await session.DisposeAsync();
        if (engine is not null)
            await Task.Run(engine.Dispose);
    }

    /// <summary>Called a few times per second.</summary>
    public void Refresh()
    {
        ButtonText = _session is null ? "Open screen window" : "Close screen window";
        StatusText = _session?.Status switch
        {
            null => "Not open",
            ScreenStatus.Connected => _session.PictureSize is { } size ? $"Connected · {size.Width}×{size.Height}" : "Connected, waiting for the picture…",
            ScreenStatus.NotSharing => "iPhone found. Open AnyCam on it and tap the button next to “Share the screen over USB”.",
            _ when !_discovery.UsbAvailable => "USB needs Apple's driver. Install iTunes from apple.com or the Apple Devices app.",
            _ => "No iPhone on USB. Plug it in and unlock it.",
        };
        MicrophoneText = _session?.Status != ScreenStatus.Connected ? "The phone asks about its microphone when you start sharing. Turn it on there too."
            : _session.IsMicrophoneOn ? ""
            : "The phone isn't sending its microphone. Stop sharing on the phone, then start again with Microphone On.";
    }

    [RelayCommand]
    private void RefreshDevices()
    {
        var wasLoading = _loading;
        _loading = true;
        Devices.Clear();
        Devices.Add(new AudioDevice("", "Default output device"));
        foreach (var device in AudioPlayback.OutputDevices())
            Devices.Add(device);
        AppDevice = Find(_settings.ScreenAudio.DeviceId);
        MicrophoneDevice = Find(_settings.ScreenMicrophone.DeviceId);
        _loading = wasLoading;

        AudioDevice Find(string? id) => Devices.FirstOrDefault(d => d.Id == (id ?? "")) ?? Devices[0];
    }

    partial void OnAppEnabledChanged(bool value) => SaveAudio();
    partial void OnAppDeviceChanged(AudioDevice? value) => SaveAudio();
    partial void OnMicrophoneEnabledChanged(bool value) => SaveAudio();
    partial void OnMicrophoneDeviceChanged(AudioDevice? value) => SaveAudio();

    partial void OnAppVolumeChanged(double value)
    {
        OnPropertyChanged(nameof(AppVolumeText));
        SaveAudio();
    }

    partial void OnMicrophoneVolumeChanged(double value)
    {
        OnPropertyChanged(nameof(MicrophoneVolumeText));
        SaveAudio();
    }

    partial void OnDelayMsChanged(double value)
    {
        OnPropertyChanged(nameof(DelayText));
        SaveAudio();
    }

    private void SaveAudio()
    {
        if (_loading)
            return;
        _settings.ScreenAudio = Output(AppEnabled, AppDevice, AppVolume);
        _settings.ScreenMicrophone = Output(MicrophoneEnabled, MicrophoneDevice, MicrophoneVolume);
        ApplyAudio();

        AudioOutputSettings Output(bool enabled, AudioDevice? device, double volume) => new()
        {
            Enabled = enabled,
            DeviceId = string.IsNullOrEmpty(device?.Id) ? null : device.Id,
            DelayMs = (int)DelayMs, // one delay, so voice and game stay together
            Volume = (float)(volume / 100),
        };
    }

    private void ApplyAudio()
    {
        if (_session is null)
            return;
        if (_session.AppAudio.Settings != _settings.ScreenAudio)
            _session.AppAudio.Settings = _settings.ScreenAudio;
        if (_session.Microphone.Settings != _settings.ScreenMicrophone)
            _session.Microphone.Settings = _settings.ScreenMicrophone;
    }
}
