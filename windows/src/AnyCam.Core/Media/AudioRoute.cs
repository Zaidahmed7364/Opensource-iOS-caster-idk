using AnyCam.Core.Protocol;

namespace AnyCam.Core.Media;

/// <summary>Where one sound of the phone goes.</summary>
public sealed record AudioOutputSettings
{
    public bool Enabled { get; init; }
    public string? DeviceId { get; init; }
    public int DelayMs { get; init; }
    public float Volume { get; init; } = 1;
}

/// <summary>Plays one of the phone's sounds as the user set it, for as long as the phone announces a format.</summary>
public sealed class AudioRoute : IDisposable
{
    private readonly AudioPlayback _playback = new();
    private readonly object _lock = new(); // settings come from the UI, the format from the connection
    private AudioOutputSettings _settings = new();
    private AudioStreamInfo? _format;

    /// <summary>The output device couldn't be used. The text is for the user.</summary>
    public event Action<string>? Failed;

    public AudioOutputSettings Settings
    {
        get => _settings;
        set
        {
            lock (_lock)
            {
                var previous = _settings;
                _settings = value;
                if (_playback.IsPlaying && previous with { Volume = value.Volume } == value)
                    _playback.Volume = value.Volume; // volume only: no restart (no glitch)
                else
                    Restart();
            }
        }
    }

    /// <summary>What the phone sends; null stops the sound.</summary>
    public AudioStreamInfo? Format
    {
        get => _format;
        set
        {
            lock (_lock)
            {
                _format = value;
                Restart();
            }
        }
    }

    public void Write(ReadOnlySpan<byte> pcm) => _playback.Write(pcm);

    private void Restart()
    {
        _playback.Stop();
        if (!_settings.Enabled || _format is null)
            return;
        try
        {
            _playback.Volume = _settings.Volume;
            _playback.Start(_settings.DeviceId, _format.SampleRate, _format.Channels, _settings.DelayMs);
        }
        catch (Exception ex)
        {
            Failed?.Invoke($"Couldn't start audio output: {ex.Message}");
        }
    }

    public void Dispose() => _playback.Dispose();
}
