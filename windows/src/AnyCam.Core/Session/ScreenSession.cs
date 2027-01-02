using System.Diagnostics;
using System.Reflection;
using System.Text.Json;
using System.Text.Json.Nodes;
using AnyCam.Core.Media;
using AnyCam.Core.Protocol;
using AnyCam.Core.Transport;

namespace AnyCam.Core.Session;

public enum ScreenStatus
{
    NoPhone,
    /// <summary>A phone is there, but the user hasn't started sharing on it.</summary>
    NotSharing,
    Connected,
}

/// <summary>
/// Receives a phone's screen, the sound of its apps and its microphone. Keeps looking for a phone that
/// shares its screen until disposed. Events fire on background threads.
/// </summary>
public sealed class ScreenSession : IAsyncDisposable
{
    private static readonly TimeSpan RetryDelay = TimeSpan.FromSeconds(1);
    private static readonly string AppVersion =
        Assembly.GetExecutingAssembly().GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion.Split('+')[0] ?? "0.1.0";

    private readonly MediaEngine _engine;
    private readonly Func<IReadOnlyList<CameraEndpoint>> _phones;
    private readonly CancellationTokenSource _cts = new();
    private readonly Task _runTask;
    private CameraConnection? _connection;
    private VideoStreamInfo? _video;
    private long _lastMicrophoneTicks = long.MinValue / 2;

    /// <param name="engine">Shows the picture. The session sets its rotation.</param>
    /// <param name="phones">Where a shared screen could be right now.</param>
    public ScreenSession(MediaEngine engine, Func<IReadOnlyList<CameraEndpoint>> phones)
    {
        _engine = engine;
        _phones = phones;
        _engine.KeyframeNeeded += RequestKeyframe;
        AppAudio.Failed += Notify;
        Microphone.Failed += Notify;
        _runTask = Task.Run(RunAsync);
    }

    public ScreenStatus Status { get; private set; }
    public AudioRoute AppAudio { get; } = new();
    public AudioRoute Microphone { get; } = new();

    /// <summary>The phone is sending its microphone, whether or not it is played.</summary>
    public bool IsMicrophoneOn => Environment.TickCount64 - Interlocked.Read(ref _lastMicrophoneTicks) < 1000;

    /// <summary>Size of the picture the right way up, or null before there is one.</summary>
    public (int Width, int Height)? PictureSize => _video switch
    {
        null => null,
        { Rotation: 90 or 270 } video => (video.Height, video.Width),
        var video => (video.Width, video.Height),
    };

    /// <summary>The status or the picture's shape changed.</summary>
    public event Action? Changed;

    /// <summary>What happened, for finding out why a connection ended.</summary>
    public event Action<string>? Log;

    /// <summary>A message for the user.</summary>
    public event Action<string>? Notification;

    private void Notify(string message)
    {
        Log?.Invoke(message);
        Notification?.Invoke(message);
    }

    private void RequestKeyframe() => _connection?.Send(HostMessages.Keyframe());

    private async Task RunAsync()
    {
        var token = _cts.Token;
        while (!token.IsCancellationRequested)
        {
            try
            {
                var phones = _phones();
                foreach (var phone in phones)
                    await ReceiveAsync(phone, token).ConfigureAwait(false);
                SetStatus(phones.Count == 0 ? ScreenStatus.NoPhone : ScreenStatus.NotSharing);
                await Task.Delay(RetryDelay, token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested)
            {
                return;
            }
        }
    }

    /// <summary>Receives until the connection ends. Returns at once if the phone isn't sharing.</summary>
    private async Task ReceiveAsync(CameraEndpoint phone, CancellationToken token)
    {
        Stream stream;
        try
        {
            stream = await phone.OpenAsync(token).ConfigureAwait(false);
        }
        catch (Exception) when (!token.IsCancellationRequested)
        {
            return; // nothing listens until sharing starts
        }

        await using var connection = new CameraConnection(stream, phone.Kind, phone.DisplayName);
        var closed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        connection.ControlReceived += OnControl;
        connection.MediaReceived += OnMedia;
        var reason = "The phone went silent";
        connection.Closed += error =>
        {
            reason = error is null ? "Closed here" : $"Connection ended: {error.Message}";
            closed.TrySetResult();
        };
        _connection = connection;
        connection.Start();
        try
        {
            connection.Send(HostMessages.Hello(Environment.MachineName, AppVersion));
            connection.Send(HostMessages.Start());
            for (var ping = 1; DateTime.UtcNow - connection.LastReceiveUtc < TimeSpan.FromSeconds(5); ping++)
            {
                connection.Send(HostMessages.Ping(ping, Stopwatch.GetTimestamp() * 1_000_000 / Stopwatch.Frequency));
                if (await Task.WhenAny(closed.Task, Task.Delay(1000, token)).ConfigureAwait(false) == closed.Task)
                    break;
                token.ThrowIfCancellationRequested();
            }
        }
        finally
        {
            Log?.Invoke($"{reason}. Received {connection.BytesReceived / 1_000_000.0:0.0} MB");
            _connection = null;
            await connection.DisposeAsync().ConfigureAwait(false); // no more packets after this
            _video = null;
            _engine.ClearVideo();
            AppAudio.Format = null;
            Microphone.Format = null;
        }
    }

    private void SetStatus(ScreenStatus status)
    {
        if (Status == status)
            return;
        Status = status;
        Changed?.Invoke();
    }

    private void OnControl(JsonObject message)
    {
        try
        {
            switch (message.MessageType())
            {
                case "hello":
                    Log?.Invoke($"Connected to {message["app"]} {message["version"]} on iOS {message["os"]}");
                    SetStatus(ScreenStatus.Connected);
                    break;
                case "video" when message.As<VideoStreamInfo>() is { } video:
                    _video = video;
                    Log?.Invoke($"Picture {video.Width}x{video.Height}, turned {video.Rotation}");
                    _engine.SetVideoStream(video);
                    ApplyRotation();
                    break;
                case "rotation" when _video is { } current && message.As<VideoStreamInfo>() is { } turned:
                    current.Rotation = turned.Rotation;
                    ApplyRotation();
                    break;
                case "audio" when message.As<AudioStreamInfo>() is { } audio:
                    (audio.Source == "mic" ? Microphone : AppAudio).Format = audio;
                    break;
                case "event" when message.As<CameraEvent>() is { Level: not "info", Message: { Length: > 0 } text }:
                    Notify(text);
                    break;
            }
        }
        catch (JsonException)
        {
            // Ignore malformed messages.
        }
    }

    private void ApplyRotation()
    {
        _engine.Settings = _engine.Settings with { Rotation = _video?.Rotation ?? 0 };
        Changed?.Invoke();
    }

    private void OnMedia(MediaPacket packet)
    {
        if (packet.Type == PacketType.Video)
        {
            _engine.SubmitVideo(packet); // the engine releases the packet
            return;
        }
        if (packet.Type == PacketType.Audio)
        {
            var isMicrophone = (packet.Header.Flags & (byte)AudioFlags.Microphone) != 0;
            if (isMicrophone)
                Interlocked.Exchange(ref _lastMicrophoneTicks, Environment.TickCount64);
            (isMicrophone ? Microphone : AppAudio).Write(packet.Span);
        }
        packet.Release();
    }

    public async ValueTask DisposeAsync()
    {
        _engine.KeyframeNeeded -= RequestKeyframe;
        _cts.Cancel();
        await _runTask.ConfigureAwait(ConfigureAwaitOptions.SuppressThrowing);
        AppAudio.Dispose();
        Microphone.Dispose();
        _cts.Dispose();
    }
}
