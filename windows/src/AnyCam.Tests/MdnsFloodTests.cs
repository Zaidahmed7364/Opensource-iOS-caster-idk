using System.Net;
using System.Text;
using AnyCam.Core.Transport;

namespace AnyCam.Tests;

public class MdnsFloodTests
{
    private static byte[] Announcement(string name)
    {
        var packet = new List<byte> { 0, 0, 0x84, 0, 0, 0, 0, 1, 0, 0, 0, 0 };
        foreach (var label in new[] { name, "_anycam", "_tcp", "local" })
        {
            packet.Add((byte)label.Length);
            packet.AddRange(Encoding.ASCII.GetBytes(label));
        }
        packet.AddRange(new byte[] { 0, 0, 33, 0, 1, 0, 0, 0, 120, 0, 9, 0, 0, 0, 0, 0xB8, 0x60, 1, (byte)'x', 0 });
        return [.. packet];
    }

    [Fact]
    public void AFloodOfMadeUpPhonesIsLimited()
    {
        using var browser = new MdnsBrowser();
        for (var i = 0; i < 1000; i++)
            browser.Handle(Announcement($"phone{i}"), IPAddress.Parse("192.168.1.9"));
        Assert.Equal(MdnsBrowser.MaxCameras, browser.Cameras.Count);
    }

    [Fact]
    public void BrokenAnnouncementsAreIgnored()
    {
        using var browser = new MdnsBrowser();
        var random = new Random(1);
        for (var i = 0; i < 50_000; i++)
        {
            var packet = Announcement("phone");
            for (var n = random.Next(1, 6); n > 0; n--)
                packet[random.Next(packet.Length)] = (byte)random.Next(256);
            browser.Handle(packet[..random.Next(packet.Length + 1)], IPAddress.Loopback);
        }
        browser.Handle(Announcement("good"), IPAddress.Parse("192.168.1.9"));
        Assert.True(browser.Cameras.Count <= MdnsBrowser.MaxCameras);
    }
}
