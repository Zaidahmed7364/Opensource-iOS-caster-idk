using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using AnyCam.Core.Media;
using AnyCam.Desktop.Controls;
using AnyCam.Desktop.ViewModels;

namespace AnyCam.Desktop;

/// <summary>Shows the phone's screen and keeps the window in its shape, so there are no bars to crop in OBS.</summary>
public partial class ScreenWindow : Window
{
    private const int WmGetMinMaxInfo = 0x0024;
    private const int WmExitSizeMove = 0x0232;

    private readonly ScreenViewModel _viewModel;
    private readonly MediaEngine _engine;
    private PreviewHost? _preview;
    private bool _isPreviewFullSize;
    private Size _picture = new(1080, 2340);

    public ScreenWindow(ScreenViewModel viewModel)
    {
        InitializeComponent();
        _viewModel = viewModel;

        _engine = viewModel.Engine ?? throw new InvalidOperationException("Start the screen first.");
        ShowPreview();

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

    /// <summary>
    /// A window larger than the monitor has to be drawn another way than one that every capture method can see.
    /// Changing that takes a new surface.
    /// </summary>
    private void ShowPreview()
    {
        if (_preview is not null)
        {
            Picture.Children.Clear();
            _preview.Dispose();
        }
        var fullSize = _isPreviewFullSize = _viewModel.FullSize;
        _preview = new PreviewHost { UseArrowCursor = true };
        _preview.SurfaceCreated += (window, width, height) => _engine.AttachPreview(window, width, height, capturable: !fullSize);
        _preview.SurfaceResized += _engine.ResizePreview;
        _preview.SurfaceDestroyed += _engine.DetachPreview;
        Picture.Children.Add(_preview);
    }

    private void OnPictureChanged() => Dispatcher.BeginInvoke(() =>
    {
        if (_viewModel.PictureSize is { Width: > 0, Height: > 0 } size)
            _picture = new Size(size.Width, size.Height);
        if (_isPreviewFullSize != _viewModel.FullSize)
            ShowPreview();
        Fit();
    });

    private IntPtr OnWindowMessage(IntPtr window, int message, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (message == WmGetMinMaxInfo && _viewModel.FullSize)
        {
            // Windows keeps windows about as small as the monitor unless told otherwise.
            var info = Marshal.PtrToStructure<MinMaxInfo>(lParam);
            info.MaxTrackWidth = info.MaxTrackHeight = 16384;
            Marshal.StructureToPtr(info, lParam, false);
        }
        else if (message == WmExitSizeMove && WindowState == WindowState.Normal)
        {
            // The user dragged an edge, or just moved the window, which leaves the size as it was.
            if (!_viewModel.FullSize)
            {
                var largest = LargestPicture();
                var scale = Math.Sqrt(Picture.ActualWidth / largest.Width * (Picture.ActualHeight / largest.Height));
                _viewModel.Settings.ScreenWindowScale = Math.Clamp(scale, 0.2, 1);
            }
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
        var aspect = _picture.Width / _picture.Height;
        height = Math.Min(height, width / aspect);
        return new Size(height * aspect, height);
    }

    /// <summary>Gives the window the picture's shape, around the same middle.</summary>
    private void Fit()
    {
        if (!IsLoaded || WindowState != WindowState.Normal)
            return;
        Size picture;
        if (_viewModel.FullSize)
        {
            var dpi = VisualTreeHelper.GetDpi(this);
            picture = new Size(_picture.Width / dpi.DpiScaleX, _picture.Height / dpi.DpiScaleY);
        }
        else
        {
            var largest = LargestPicture();
            var scale = Math.Clamp(_viewModel.Settings.ScreenWindowScale, 0.2, 1);
            picture = new Size(largest.Width * scale, largest.Height * scale);
        }
        var width = Math.Max(MinWidth, picture.Width + ActualWidth - Picture.ActualWidth);
        var height = Math.Max(MinHeight, picture.Height + ActualHeight - Picture.ActualHeight);
        if (Math.Abs(width - ActualWidth) < 1 && Math.Abs(height - ActualHeight) < 1)
            return;
        var left = Left + (ActualWidth - width) / 2;
        var top = Top + (ActualHeight - height) / 2;
        (Width, Height) = (width, height);
        // Keep the title bar reachable.
        Left = Math.Max(left, SystemParameters.VirtualScreenLeft);
        Top = Math.Max(top, SystemParameters.VirtualScreenTop);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MinMaxInfo
    {
        public int ReservedX, ReservedY;
        public int MaxWidth, MaxHeight;
        public int MaxLeft, MaxTop;
        public int MinTrackWidth, MinTrackHeight;
        public int MaxTrackWidth, MaxTrackHeight;
    }
}
