using System.Runtime.InteropServices;
using System.Windows.Interop;
using System.Windows.Threading;
using AnyCam.Core.Media;
using AnyCam.Core.Session;
using AnyCam.Desktop.Services;
using AnyCam.Desktop.ViewModels;
using Xunit.Abstractions;

namespace AnyCam.Desktop.Tests;

/// <summary>Opens the screen window without a phone: it then shows a dark gray "plug in the iPhone" picture.</summary>
public class ScreenWindowTests(ITestOutputHelper output)
{
    [Fact]
    public void OlderCaptureMethodsSeeThePicture() => OnWindowsThread(async () =>
    {
        var colors = await ShowAsync(fullSize: false, (_, pixels) => pixels);
        AssertIsPicture(colors);
    });

    [Fact]
    public void FullResolutionIsLargerThanTheMonitorAndStillCaptured() => OnWindowsThread(async () =>
    {
        var (size, colors) = await ShowAsync(fullSize: true, (size, pixels) => (size, pixels));
        Assert.Equal((1080, 2340), size);
        AssertIsPicture(colors);
    });

    private static void AssertIsPicture(List<(int R, int G, int B)> colors) =>
        Assert.All(colors, c => Assert.True(c.R is > 0x0C and < 0x34 && c.B > c.R && c.B < 0x40, $"Captured {c}"));

    private async Task<T> ShowAsync<T>(bool fullSize, Func<(int, int), List<(int, int, int)>, T> result)
    {
        using var discovery = new DeviceDiscovery(); // not started: finds nothing
        var viewModel = new ScreenViewModel(discovery, new AppSettings());
        viewModel.Notification += output.WriteLine;
        viewModel.Start();
        var window = new ScreenWindow(viewModel);
        window.Show();
        await Task.Delay(3000);
        if (fullSize)
        {
            viewModel.FullSize = true; // as ticked while the window is open
            await Task.Delay(3000);
        }
        try
        {
            var handle = new WindowInteropHelper(window).Handle;
            GetClientRect(handle, out var client);
            output.WriteLine($"GPU {viewModel.Engine!.Stats.Gpu}, client {client.Right}x{client.Bottom}");
            return result((client.Right, client.Bottom), Copy(handle, client.Right, client.Bottom, wholeWindow: fullSize));
        }
        finally
        {
            window.Close();
            await viewModel.StopAsync();
        }
    }

    /// <summary>
    /// Copies the window and looks at the left edge, which has no text. Either the way OBS does with "BitBlt", which
    /// only sees what is on the monitor, or all that Windows has of it, like OBS's "Windows 10 (1903 and up)".
    /// </summary>
    private List<(int R, int G, int B)> Copy(IntPtr window, int width, int height, bool wholeWindow)
    {
        var source = GetDC(window);
        var copy = CreateCompatibleDC(source);
        var bitmap = CreateCompatibleBitmap(source, width, height);
        SelectObject(copy, bitmap);
        Assert.True(wholeWindow
            ? PrintWindow(window, copy, 3) // the client area, as composed by Windows
            : BitBlt(copy, 0, 0, width, height, source, 0, 0, 0x00CC0020));
        var colors = new List<(int, int, int)>();
        for (var i = 1; i < 10; i++)
        {
            var color = GetPixel(copy, 10, height * i / 10);
            colors.Add(((int)(color & 0xFF), (int)((color >> 8) & 0xFF), (int)((color >> 16) & 0xFF)));
        }
        output.WriteLine("Captured " + string.Join(" ", colors));
        DeleteDC(copy);
        DeleteObject(bitmap);
        ReleaseDC(window, source);
        return colors;
    }

    private static void OnWindowsThread(Func<Task> test)
    {
        Exception? failure = null;
        var thread = new Thread(() =>
        {
            SynchronizationContext.SetSynchronizationContext(new DispatcherSynchronizationContext());
            var run = test();
            run.ContinueWith(_ => Dispatcher.FromThread(Thread.CurrentThread)?.InvokeShutdown(), TaskScheduler.FromCurrentSynchronizationContext());
            Dispatcher.Run();
            failure = run.Exception?.InnerException;
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        Assert.True(thread.Join(TimeSpan.FromSeconds(40)), "Timed out");
        if (failure is not null)
            throw new InvalidOperationException(failure.Message, failure);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect
    {
        public int Left, Top, Right, Bottom;
    }

    [DllImport("user32.dll")] private static extern bool GetClientRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] private static extern IntPtr GetDC(IntPtr window);
    [DllImport("user32.dll")] private static extern int ReleaseDC(IntPtr window, IntPtr dc);
    [DllImport("user32.dll")] private static extern bool PrintWindow(IntPtr window, IntPtr dc, uint flags);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateCompatibleBitmap(IntPtr dc, int width, int height);
    [DllImport("gdi32.dll")] private static extern IntPtr SelectObject(IntPtr dc, IntPtr item);
    [DllImport("gdi32.dll")] private static extern bool BitBlt(IntPtr target, int x, int y, int width, int height, IntPtr source, int sourceX, int sourceY, uint operation);
    [DllImport("gdi32.dll")] private static extern uint GetPixel(IntPtr dc, int x, int y);
    [DllImport("gdi32.dll")] private static extern bool DeleteDC(IntPtr dc);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr item);
}
