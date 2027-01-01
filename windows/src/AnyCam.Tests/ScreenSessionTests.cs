using System.Net;
using System.Net.Sockets;
using System.Text.Json;
using System.Text.Json.Nodes;
using AnyCam.Core.Media;
using AnyCam.Core.Protocol;
using AnyCam.Core.Session;
using AnyCam.Core.Transport;

namespace AnyCam.Tests;

/// <summary>Plays the phone: a screen being shared, as described in docs/PROTOCOL.md.</summary>
public sealed class ScreenSessionTests : IDisposable
{
    private static readonly TimeSpan Limit = TimeSpan.FromSeconds(15);

    private readonly TcpListener _phone = new(IPAddress.Loopback, 0);
    private readonly MediaEngine _engine = new(virtualCamera: false);

    public void Dispose()
    {
        _phone.Stop();
        _engine.Dispose();
    }

    private IReadOnlyList<CameraEndpoint> Phones() =>
        [new NetworkEndpoint("phone", "127.0.0.1", ((IPEndPoint)_phone.LocalEndpoint).Port)];

    [Fact]
    public async Task ReportsAMissingPhone()
    {
        await using var session = new ScreenSession(_engine, () => []);
        await Task.Delay(100);
        Assert.Equal(ScreenStatus.NoPhone, session.Status);
    }

    [Fact]
    public async Task ReceivesTheScreenTurnsItAndConnectsAgain()
    {
        _phone.Start();
        await using var session = new ScreenSession(_engine, Phones);

        using (var phone = await AcceptAsync())
        {
            var stream = phone.GetStream();
            await SendAsync(stream, new() { ["t"] = "video", ["width"] = 886, ["height"] = 1920, ["rotation"] = 0 });
            await UntilAsync(() => session.PictureSize == (886, 1920));
            Assert.Equal(ScreenStatus.Connected, session.Status);

            await SendAsync(stream, new() { ["t"] = "rotation", ["rotation"] = 270 });
            await UntilAsync(() => session.PictureSize == (1920, 886));
            Assert.Equal(270, _engine.Settings.Rotation);

            await SendAsync(stream, new() { ["t"] = "audio", ["source"] = "app", ["sampleRate"] = 48000, ["channels"] = 2 });
            await SendPacketAsync(stream, PacketType.Audio, 0, new byte[400]);
            await UntilAsync(() => session.AppAudio.Format is { Channels: 2 });
            Assert.Null(session.Microphone.Format);
            Assert.False(session.IsMicrophoneOn);

            await SendAsync(stream, new() { ["t"] = "audio", ["source"] = "mic", ["sampleRate"] = 48000, ["channels"] = 1 });
            await SendPacketAsync(stream, PacketType.Audio, (byte)AudioFlags.Microphone, new byte[200]);
            await UntilAsync(() => session.IsMicrophoneOn);
            Assert.Equal(1, session.Microphone.Format?.Channels);
            Assert.Equal(2, session.AppAudio.Format?.Channels);
        }

        // The user stopped sharing, and starts again.
        using var again = await AcceptAsync();
        Assert.Null(session.PictureSize);
        Assert.Null(session.Microphone.Format);
    }

    /// <summary>Waits for the PC and for its "start", then says hello.</summary>
    private async Task<TcpClient> AcceptAsync()
    {
        var phone = await _phone.AcceptTcpClientAsync().WaitAsync(Limit);
        var stream = phone.GetStream();
        var header = new byte[ProtocolConstants.HeaderSize];
        string? type;
        do
        {
            await stream.ReadExactlyAsync(header).AsTask().WaitAsync(Limit);
            var body = new byte[PacketHeader.Read(header).Length];
            await stream.ReadExactlyAsync(body).AsTask().WaitAsync(Limit);
            type = (JsonNode.Parse(body) as JsonObject)?.MessageType();
        }
        while (type != "start");
        await SendAsync(stream, new() { ["t"] = "hello", ["role"] = "screen", ["proto"] = 1 });
        return phone;
    }

    private static async Task UntilAsync(Func<bool> condition)
    {
        var deadline = DateTime.UtcNow + Limit;
        while (!condition())
        {
            Assert.True(DateTime.UtcNow < deadline, "Timed out");
            await Task.Delay(20);
        }
    }

    private static Task SendAsync(Stream stream, JsonObject message) =>
        SendPacketAsync(stream, PacketType.Control, 0, JsonSerializer.SerializeToUtf8Bytes(message));

    private static async Task SendPacketAsync(Stream stream, PacketType type, byte flags, byte[] payload)
    {
        var packet = new byte[ProtocolConstants.HeaderSize + payload.Length];
        new PacketHeader(type, flags, payload.Length, 0).Write(packet);
        payload.CopyTo(packet, ProtocolConstants.HeaderSize);
        await stream.WriteAsync(packet);
    }
}
