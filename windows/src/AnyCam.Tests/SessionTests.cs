using System.Buffers.Binary;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using AnyCam.Core.Media;
using AnyCam.Core.Protocol;
using AnyCam.Core.Session;
using AnyCam.Core.Transport;

namespace AnyCam.Tests;

/// <summary>
/// Runs a real <see cref="CameraSession"/> against a stand-in for the phone that behaves badly on purpose.
/// Each class runs at the same time as the others, because some tests have to wait for seconds.
/// </summary>
public abstract class SessionTestBase : IAsyncLifetime
{
    protected const string Hello = """{"t":"hello","proto":1,"role":"camera","name":"iPhone","id":"A"}""";
    protected const string Caps = """{"t":"caps","cameras":[{"id":"back","lens":"wide","formats":[{"width":1920,"height":1080,"maxFps":60}]}],"codecs":["h264"]}""";
    private const string Busy = """{"t":"event","level":"error","code":"busy","message":"The phone is in use by another PC."}""";

    private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
    private readonly MediaEngine _engine = new();
    private int _connections;

    protected CameraSession Session { get; }
    protected string Folder { get; } = Path.Combine(Path.GetTempPath(), "anycam-" + Guid.NewGuid().ToString("N"));
    protected int Connections => Volatile.Read(ref _connections);

    protected SessionTestBase()
    {
        Session = new CameraSession(_engine) { PhotoFolder = Folder };
        _listener.Start();
    }

    public Task InitializeAsync() => Task.CompletedTask;

    public async Task DisposeAsync()
    {
        await Session.DisposeAsync();
        _listener.Stop();
        _engine.Dispose();
        if (Directory.Exists(Folder))
            Directory.Delete(Folder, true);
    }

    /// <summary>Starts the phone. <paramref name="behave"/> runs for each connection, which closes when it ends.</summary>
    protected void Connect(Func<NetworkStream, int, Task> behave)
    {
        _ = Task.Run(async () =>
        {
            try
            {
                while (true)
                {
                    var client = await _listener.AcceptTcpClientAsync();
                    var number = Interlocked.Increment(ref _connections);
                    _ = Task.Run(async () =>
                    {
                        using (client)
                        {
                            try
                            {
                                await behave(client.GetStream(), number);
                                client.Client.Shutdown(SocketShutdown.Send);
                                await Task.Delay(200); // like the phone: let the PC read the last message
                            }
                            catch (Exception ex) when (ex is IOException or SocketException or ObjectDisposedException)
                            {
                            }
                        }
                    });
                }
            }
            catch (Exception ex) when (ex is SocketException or ObjectDisposedException)
            {
            }
        });
        Session.Connect(new NetworkEndpoint("phone", "127.0.0.1", ((IPEndPoint)_listener.LocalEndpoint).Port));
    }

    protected static byte[] Packet(PacketType type, byte[] payload)
    {
        var packet = new byte[ProtocolConstants.HeaderSize + payload.Length];
        new PacketHeader(type, 0, payload.Length, 0).Write(packet);
        payload.CopyTo(packet, ProtocolConstants.HeaderSize);
        return packet;
    }

    protected static async Task SendAsync(Stream stream, string json) =>
        await stream.WriteAsync(Packet(PacketType.Control, Encoding.UTF8.GetBytes(json)));

    /// <summary>Answers pings, and calls <paramref name="on"/> for every message type.</summary>
    protected static async Task ServeAsync(Stream stream, Func<string, Task>? on = null)
    {
        var header = new byte[ProtocolConstants.HeaderSize];
        while (true)
        {
            await stream.ReadExactlyAsync(header);
            var body = new byte[PacketHeader.Read(header).Length];
            await stream.ReadExactlyAsync(body);
            var type = JsonDocument.Parse(body).RootElement.GetProperty("t").GetString()!;
            if (type == "ping")
                await SendAsync(stream, """{"t":"pong"}""");
            if (on is not null)
                await on(type);
        }
    }

    protected static byte[] Photo(byte content = 1)
    {
        var json = """{"id":1,"format":"jpeg","width":1,"height":1}"""u8;
        var payload = new byte[4 + json.Length + 100];
        BinaryPrimitives.WriteInt32LittleEndian(payload, json.Length);
        json.CopyTo(payload.AsSpan(4));
        payload.AsSpan(4 + json.Length).Fill(content);
        return Packet(PacketType.Photo, payload);
    }

    protected int SavedPhotos => Directory.Exists(Folder) ? Directory.GetFiles(Folder).Length : 0;

    protected static async Task WaitFor(Func<bool> condition, int seconds = 5)
    {
        var deadline = DateTime.UtcNow.AddSeconds(seconds);
        while (!condition())
        {
            Assert.True(DateTime.UtcNow < deadline, "timeout");
            await Task.Delay(20);
        }
    }

    protected static Task SendBusyAsync(Stream stream) => SendAsync(stream, Busy);
}

public sealed class RefusedTests : SessionTestBase
{
    [Fact]
    public async Task StopsWhenThePhoneSaysNo()
    {
        Connect(async (phone, _) =>
        {
            await SendAsync(phone, Hello);
            await SendAsync(phone, """{"t":"event","level":"error","code":"refused","message":"No."}""");
        });
        await WaitFor(() => Connections == 1);
        await Task.Delay(5000);
        Assert.Equal(1, Connections); // asking again and again would bother the phone
        Assert.Equal(SessionStatus.Idle, Session.Status);
        Assert.Equal("No.", Session.StatusMessage);
    }
}

public sealed class BusyTests : SessionTestBase
{
    [Fact]
    public async Task TriesLessOftenWhileAnotherPCUsesThePhone()
    {
        Connect((phone, _) => SendBusyAsync(phone));
        await Task.Delay(9000);
        Assert.Equal(1, Connections);
        Assert.Equal(SessionStatus.Reconnecting, Session.Status);
        await WaitFor(() => Connections == 2);
    }
}

public sealed class BackoffTests : SessionTestBase
{
    [Fact]
    public async Task WaitsLongerEachTimeThePhoneHangsUp()
    {
        Connect((_, _) => Task.CompletedTask);
        await Task.Delay(11000);
        Assert.InRange(Connections, 3, 4); // after 0, 2, 5 and 9 s
    }
}

public sealed class WaitingForAllowTests : SessionTestBase
{
    [Fact]
    public async Task WaitsPatientlyForTheAnswerOnThePhone()
    {
        var allow = new TaskCompletionSource();
        Connect(async (phone, number) =>
        {
            await SendAsync(phone, Hello);
            _ = allow.Task.ContinueWith(_ => SendAsync(phone, Caps));
            await ServeAsync(phone);
        });
        await Task.Delay(7000);
        Assert.Equal(1, Connections);
        Assert.Equal(SessionStatus.Connected, Session.Status);
        Assert.True(Session.IsWaitingForPhone);
        allow.SetResult();
        await WaitFor(() => Session.Caps is not null);
        Assert.False(Session.IsWaitingForPhone);
    }
}

public sealed class SlowPhotoTests : SessionTestBase
{
    [Fact]
    public async Task KeepsTheConnectionDuringALargePhotoOnSlowWiFi()
    {
        Connect(async (phone, _) =>
        {
            await SendAsync(phone, Caps);
            await ServeAsync(phone, async type =>
            {
                if (type != "photo")
                    return;
                foreach (var part in Photo().Chunk(20))
                {
                    await phone.WriteAsync(part);
                    await Task.Delay(1000);
                }
            });
        });
        await WaitFor(() => Session.Caps is not null);
        Session.CapturePhoto();
        await WaitFor(() => SavedPhotos == 1, 15);
        Assert.Equal(1, Connections);
    }
}

public sealed class BadPhoneTests : SessionTestBase
{
    [Fact]
    public async Task SavesOnlyPhotosThatWereAskedFor()
    {
        Connect(async (phone, _) =>
        {
            await SendAsync(phone, Caps);
            for (var i = 0; i < 50; i++)
                await phone.WriteAsync(Photo());
            await ServeAsync(phone, async type =>
            {
                if (type == "photo")
                    await phone.WriteAsync(Photo());
            });
        });
        await WaitFor(() => Session.RoundTripMs >= 0 && Session.Caps is not null);
        await Task.Delay(1500);
        Assert.Equal(0, SavedPhotos); // or any phone could fill the disk

        Session.CapturePhoto();
        Session.CapturePhoto(); // in the same second
        await WaitFor(() => SavedPhotos == 2);
    }

    [Fact]
    public async Task MissingListsDoNotReachTheWindow()
    {
        Connect(async (phone, _) =>
        {
            await SendAsync(phone, """{"t":"caps","cameras":[null,{"id":null,"lens":null,"formats":[null,{"width":1280,"height":720,"maxFps":0}],"stabilization":null,"zoomSwitchOver":null}],"codecs":null}""");
            await ServeAsync(phone);
        });
        await WaitFor(() => Session.Caps is not null);
        var caps = Session.Caps!;
        Assert.Empty(caps.Codecs);
        var camera = Assert.Single(caps.Cameras);
        Assert.Equal("", camera.Id);
        Assert.Equal("", camera.Lens);
        Assert.Empty(camera.Stabilization);
        Assert.Empty(camera.Formats);
    }

    [Fact]
    public async Task RandomMessagesDoNotStopTheApp()
    {
        string[] types = ["hello", "caps", "state", "video", "audio", "pong", "event", "what"];
        string[] keys = ["proto", "name", "id", "cameras", "codecs", "width", "height", "fps", "bitrate", "zoom", "battery", "ts",
                         "sampleRate", "channels", "message", "level", "codec", "streaming", "format"];
        string[] values = ["0", "-1", "1e300", "99999999999999999999", "null", "[]", "{}", "\"x\"", "\"nan\"", "true", "[null]", "[[1]]", "\"1\""];
        var random = new Random(1);
        Connect(async (phone, number) =>
        {
            if (number == 1)
            {
                for (var i = 0; i < 3000; i++)
                {
                    var fields = Enumerable.Range(0, random.Next(6)).Select(_ => $"\"{keys[random.Next(keys.Length)]}\":{values[random.Next(values.Length)]}");
                    await SendAsync(phone, $"{{\"t\":\"{types[random.Next(types.Length - 1)]}\"{string.Concat(fields.Select(f => "," + f))}}}");
                    var garbage = new byte[random.Next(200)];
                    random.NextBytes(garbage);
                    PacketType[] kinds = [PacketType.Control, PacketType.Audio, PacketType.Video, PacketType.Photo, (PacketType)99];
                    await phone.WriteAsync(Packet(kinds[i % kinds.Length], garbage));
                }
                var header = new byte[16];
                header.AsSpan().Fill(0xFF); // a length of 4 GB
                await phone.WriteAsync(header);
                await ServeAsync(phone);
            }
            await SendAsync(phone, Hello);
            await SendAsync(phone, Caps);
            await ServeAsync(phone);
        });
        await WaitFor(() => Connections >= 2, 15);
        await WaitFor(() => Session.Hello?.Name == "iPhone" && Session.Caps?.Cameras.Count == 1, 10);
        Assert.Equal(SessionStatus.Connected, Session.Status);
        Assert.Equal(0, SavedPhotos);
    }
}
