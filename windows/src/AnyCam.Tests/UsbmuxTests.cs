using System.Buffers.Binary;
using System.Net;
using System.Net.Sockets;
using System.Text;
using AnyCam.Core.Transport;

namespace AnyCam.Tests;

/// <summary>Runs the USB code against a stand-in for Apple's service.</summary>
public sealed class UsbmuxTests : IDisposable
{
    private const string Serial = "00008110-0000000000000001";

    private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
    private readonly int _realPort = Usbmux.ServicePort;
    private volatile List<object> _devices = [];

    public UsbmuxTests()
    {
        _listener.Start();
        Usbmux.ServicePort = ((IPEndPoint)_listener.LocalEndpoint).Port;
        _ = ServeAsync();
    }

    public void Dispose()
    {
        _listener.Stop();
        Usbmux.ServicePort = _realPort;
    }

    [Fact]
    public async Task ReconnectsAfterAReplugGaveThePhoneANewId()
    {
        var phone = new UsbEndpoint("iPhone (USB)", Serial, 47200);

        _devices = [Device(7, "USB")];
        await AssertTunnelWorks(phone);

        _devices = [Device(12, "USB")];
        await AssertTunnelWorks(phone);
        var stale = await Assert.ThrowsAsync<UsbmuxException>(() => Usbmux.ConnectAsync(7, 47200));
        Assert.Equal(Usbmux.ResultBadDevice, stale.ResultCode);
    }

    [Fact]
    public async Task IgnoresTheWiFiSyncEntryOfTheSamePhone()
    {
        var phone = new UsbEndpoint("iPhone (USB)", Serial, 47200);

        _devices = [Device(3, "Network")];
        await Assert.ThrowsAsync<UsbmuxException>(() => phone.OpenAsync(default));

        _devices = [Device(3, "Network"), Device(4, "USB")];
        Assert.Equal(4, await AssertTunnelWorks(phone));
    }

    /// <summary>The stand-in sends the id it connected to through the tunnel.</summary>
    private static async Task<int> AssertTunnelWorks(UsbEndpoint phone)
    {
        await using var tunnel = await phone.OpenAsync(default);
        var id = new byte[1];
        await tunnel.ReadExactlyAsync(id);
        return id[0];
    }

    private static Dictionary<string, object> Device(int id, string connection) => new()
    {
        ["DeviceID"] = id,
        ["Properties"] = new Dictionary<string, object>
        {
            ["DeviceID"] = id,
            ["SerialNumber"] = Serial,
            ["ConnectionType"] = connection,
            ["ProductID"] = 4776,
        },
    };

    private async Task ServeAsync()
    {
        try
        {
            while (true)
            {
                using var client = await _listener.AcceptTcpClientAsync();
                var stream = client.GetStream();
                var header = new byte[16];
                await stream.ReadExactlyAsync(header);
                var body = new byte[BinaryPrimitives.ReadInt32LittleEndian(header) - 16];
                await stream.ReadExactlyAsync(body);
                var request = Plist.ParseDictionary(Encoding.UTF8.GetString(body));

                if ((string)request["MessageType"] == "ListDevices")
                {
                    await ReplyAsync(stream, new() { ["DeviceList"] = _devices });
                    continue;
                }
                var id = (int)(long)request["DeviceID"];
                var known = _devices.Cast<Dictionary<string, object>>().Any(d => (int)d["DeviceID"] == id);
                await ReplyAsync(stream, new()
                {
                    ["MessageType"] = "Result",
                    ["Number"] = known ? Usbmux.ResultOk : Usbmux.ResultBadDevice,
                });
                if (known)
                    await stream.WriteAsync(new[] { (byte)id });
            }
        }
        catch (Exception ex) when (ex is SocketException or ObjectDisposedException or InvalidOperationException)
        {
            // The test is over.
        }
    }

    private static async Task ReplyAsync(NetworkStream stream, Dictionary<string, object> message)
    {
        var body = Encoding.UTF8.GetBytes(Plist.Serialize(message));
        var packet = new byte[16 + body.Length];
        BinaryPrimitives.WriteInt32LittleEndian(packet, packet.Length);
        body.CopyTo(packet, 16);
        await stream.WriteAsync(packet);
    }
}
