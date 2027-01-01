using System.Windows;
using System.Windows.Interop;
using AnyCam.Desktop.ViewModels;

namespace AnyCam.Desktop;

/// <summary>Shows the phone's screen and keeps the window in its shape, so there are no bars to crop in OBS.</summary>
public partial class ScreenWindow : Window
{
    private const int WmExitSizeMove = 0x0232;

    private readonly ScreenViewModel _viewModel;
    private double _aspect = 1080.0 / 2340;

    public ScreenWindow(ScreenViewModel viewModel)
    {
        InitializeComponent();
        _viewModel = viewModel;

        var engine = viewModel.Engine ?? throw new InvalidOperationException("Start the screen first.");
        Preview.SurfaceCreated += engine.AttachPreview;
        Preview.SurfaceResized += engine.ResizePreview;
        Preview.SurfaceDestroyed += engine.DetachPreview;

        viewModel.PictureChanged += OnPictureChanged;
        Closed += (_, _) => viewModel.PictureChanged -= OnPictureChanged;
        SourceInitialized += (_, _) => HwndSource.FromHwnd(new WindowInteropHelper(this).Handle)?.AddHook(OnWindowMessage);
        Loaded += (_, _) =>
        {
            var area = SystemParameters.WorkArea;
            (Left, Top) = (area.Left + (area.Width - ActualWidth) / 2, area.Top + (area.Height - ActualHeight) / 2);
            Fit();
        };
    }

    private void OnPictureChanged() => Dispatcher.BeginInvoke(() =>
    {
        if (_viewModel.PictureSize is not { } size || size.Width <= 0 || size.Height <= 0)
            return;
        var aspect = (double)size.Width / size.Height;
        if (Math.Abs(aspect - _aspect) < 0.001)
            return;
        _aspect = aspect;
        Fit();
    });

    private IntPtr OnWindowMessage(IntPtr window, int message, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (message == WmExitSizeMove && WindowState == WindowState.Normal)
        {
            // The user dragged an edge, or just moved the window, which leaves the size as it was.
            var largest = LargestPicture();
            var scale = Math.Sqrt(Picture.ActualWidth / largest.Width * (Picture.ActualHeight / largest.Height));
            _viewModel.Settings.ScreenWindowScale = Math.Clamp(scale, 0.2, 1);
            Fit();
        }
        return IntPtr.Zero;
    }

    /// <summary>The largest picture of this shape that fits on the monitor together with the window's frame.</summary>
    private Size LargestPicture()
    {
        var area = SystemParameters.WorkArea;
        var width = area.Width - (ActualWidth - Picture.ActualWidth);
        var height = area.Height - (ActualHeight - Picture.ActualHeight);
        height = Math.Min(height, width / _aspect);
        return new Size(height * _aspect, height);
    }

    /// <summary>Gives the window the picture's shape, around the same middle.</summary>
    private void Fit()
    {
        if (!IsLoaded || WindowState != WindowState.Normal)
            return;
        var largest = LargestPicture();
        var scale = Math.Clamp(_viewModel.Settings.ScreenWindowScale, 0.2, 1);
        var width = Math.Max(MinWidth, largest.Width * scale + ActualWidth - Picture.ActualWidth);
        var height = Math.Max(MinHeight, largest.Height * scale + ActualHeight - Picture.ActualHeight);
        var left = Left + (ActualWidth - width) / 2;
        var top = Top + (ActualHeight - height) / 2;
        (Width, Height) = (width, height);
        Left = left;
        Top = Math.Max(top, SystemParameters.VirtualScreenTop); // keep the title bar reachable
    }
}
