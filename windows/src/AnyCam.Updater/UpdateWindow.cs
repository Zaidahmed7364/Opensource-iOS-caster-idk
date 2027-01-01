using System.Drawing;
using System.Windows.Forms;

namespace AnyCam.Updater;

/// <summary>Checks, updates, opens AnyCam and closes. Stays open only when there is something to read.</summary>
internal sealed class UpdateWindow : Form
{
    private readonly InstallFolder _folder;
    private readonly ReleaseSource _source;
    private readonly AppProcess _app;
    private readonly WebcamDriver _driver;

    private readonly Label _title = new() { AutoSize = true, Font = new Font("Segoe UI", 13f), Margin = new Padding(0, 0, 0, 6) };
    private readonly Label _detail = new() { AutoSize = true, MaximumSize = new Size(420, 0), Margin = new Padding(0, 0, 0, 10) };
    private readonly TextBox _changes = new()
    {
        Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical, Size = new Size(420, 110),
        Visible = false, TabStop = false, Margin = new Padding(0, 0, 0, 10),
    };
    private readonly ProgressBar _progress = new() { Size = new Size(420, 16), Maximum = 1000, Margin = new Padding(0, 0, 0, 12) };
    private readonly Button _retry = new() { Text = "Try again", AutoSize = true, Visible = false };
    private readonly Button _open = new() { Text = "Open AnyCam", AutoSize = true, Visible = false };
    private readonly Button _close = new() { Text = "Cancel", AutoSize = true };

    private CancellationTokenSource? _cancel;
    private bool _replacing;

    public UpdateWindow(InstallFolder folder, ReleaseSource source)
    {
        _folder = folder;
        _source = source;
        _app = new AppProcess(folder);
        _driver = new WebcamDriver(folder);

        Text = "AnyCam Updater";
        Font = new Font("Segoe UI", 9f);
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        AutoScaleMode = AutoScaleMode.Dpi;
        AutoScaleDimensions = new SizeF(96, 96);
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        AutoSize = true;
        AutoSizeMode = AutoSizeMode.GrowAndShrink;

        var buttons = new FlowLayoutPanel { AutoSize = true, FlowDirection = FlowDirection.RightToLeft, WrapContents = false, Anchor = AnchorStyles.Right, Margin = Padding.Empty };
        buttons.Controls.AddRange([_close, _open, _retry]);
        var layout = new TableLayoutPanel { AutoSize = true, ColumnCount = 1, Padding = new Padding(18) };
        layout.Controls.AddRange([_title, _detail, _changes, _progress, buttons]);
        Controls.Add(layout);

        _close.Click += (_, _) => Close();
        _open.Click += (_, _) => OpenAndClose();
        _retry.Click += async (_, _) => await RunAsync();
        Shown += async (_, _) => await RunAsync();
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        // Replacing files takes a moment and must finish. If Windows itself is shutting down, the
        // next run puts things right.
        if (_replacing && e.CloseReason == CloseReason.UserClosing)
            e.Cancel = true;
        else
            _cancel?.Cancel();
        base.OnFormClosing(e);
    }

    private async Task RunAsync()
    {
        using var cancel = _cancel = new CancellationTokenSource();
        try
        {
            await UpdateAsync(cancel.Token);
        }
        catch (OperationCanceledException)
        {
            // The window is closing.
        }
        catch (Exception ex)
        {
            _replacing = false;
            ShowProblem("The update didn't work", ex is UpdateException ? ex.Message : $"Unexpected problem: {ex.Message}");
        }
        finally
        {
            _cancel = null;
        }
    }

    private async Task UpdateAsync(CancellationToken cancel)
    {
        ShowWork("Checking for a new version…", "");
        await Task.Run(_folder.Recover);
        if (!_folder.HasApp)
        {
            ShowProblem("AnyCam isn't in this folder", "Put AnyCam Updater.exe in the folder that has AnyCam.exe, then start it again.");
            return;
        }

        var installed = _folder.InstalledBuild;
        var release = await _source.GetLatestAsync(cancel);
        if (release.Build <= installed)
        {
            ShowWork("AnyCam is up to date", $"You have build {installed}.");
            await Task.Delay(1200, cancel);
            OpenAndClose();
            return;
        }
        if (release.Build == _folder.FailedBuild)
        {
            ShowProblem("No working update yet", $"Build {release.Build} didn't start on this PC, so you still have the version before it. The updater will try again when there is a newer one.");
            return;
        }

        ShowWork($"Updating to build {release.Build}", "Downloading…");
        ShowChanges(release.Changes);
        await Task.Run(_folder.Prepare, cancel);
        // Created here, so that it reports on the window's thread.
        var progress = new Progress<double>(done => ShowProgress(done));
        await Task.Run(() => _source.DownloadAsync(release, _folder.PackagePath, progress, cancel), cancel);

        _detail.Text = "Checking the files…";
        _progress.Style = ProgressBarStyle.Marquee;
        await Task.Run(() => _folder.Unpack(release.Build), cancel);

        if (!await CloseAppAsync())
        {
            ShowProblem("Update not installed", "AnyCam is still open. Close it, then try again.");
            return;
        }

        cancel.ThrowIfCancellationRequested();
        _replacing = true;
        _close.Enabled = false;
        _detail.Text = "Installing…";
        await Task.Run(_folder.Swap);

        _detail.Text = "Starting the new version…";
        var problem = await Task.Run(_app.StartAndCheck);
        if (problem is not null)
        {
            _detail.Text = "The new version doesn't start. Putting the old one back…";
            await Task.Run(() => _folder.Revert(release.Build));
            _replacing = false;
            ShowProblem("The old version was put back", $"Build {release.Build} didn't start on this PC ({problem}).", canRetry: false);
            return;
        }
        _replacing = false;

        if (await Task.Run(_driver.NeedsUpdate))
            await UpdateDriverAsync();
        Close();
    }

    private async Task<bool> CloseAppAsync()
    {
        if (!await Task.Run(() => _app.IsRunning))
            return true;
        var answer = MessageBox.Show(this, "The update is ready, but AnyCam is open. Close it now to install the update?\n\nThis stops your camera and any recording.",
            Text, MessageBoxButtons.OKCancel, MessageBoxIcon.Question);
        return answer == DialogResult.OK && await Task.Run(() => _app.Close(TimeSpan.FromSeconds(15)));
    }

    private async Task UpdateDriverAsync()
    {
        var answer = MessageBox.Show(this, "AnyCam is updated. Its webcam for Zoom, Discord and OBS has an update too.\n\nInstall it now? Windows will ask for permission.",
            Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question);
        if (answer != DialogResult.Yes)
            return;
        _detail.Text = "Updating the webcam…";
        var message = await Task.Run(_driver.Update)
            ? "The webcam is updated. Close and reopen AnyCam and the apps that use the webcam."
            : "The webcam was not updated. You can do it later in AnyCam: Output tab, Install virtual camera.";
        MessageBox.Show(this, message, Text, MessageBoxButtons.OK, MessageBoxIcon.Information);
    }

    private void OpenAndClose()
    {
        try
        {
            _app.Start();
            Close();
        }
        catch (Exception ex)
        {
            ShowProblem("AnyCam doesn't open", ex.Message);
        }
    }

    private void ShowWork(string title, string detail)
    {
        _title.Text = title;
        _detail.Text = detail;
        _changes.Visible = _retry.Visible = _open.Visible = false;
        _progress.Visible = true;
        _progress.Style = ProgressBarStyle.Marquee;
        _close.Text = "Cancel";
    }

    private void ShowProgress(double done)
    {
        // Reports can arrive after the download has ended.
        if (_replacing || _detail.Text.StartsWith("Checking", StringComparison.Ordinal))
            return;
        _progress.Style = ProgressBarStyle.Blocks;
        _progress.Value = (int)(Math.Min(1, done) * _progress.Maximum);
        _detail.Text = $"Downloading… {done:P0}";
    }

    private void ShowChanges(string[]? changes)
    {
        if (changes is not { Length: > 0 })
            return;
        _changes.Text = "What's new:\r\n" + string.Join("\r\n", changes.Select(change => "• " + change));
        _changes.Visible = true;
    }

    private void ShowProblem(string title, string detail, bool canRetry = true)
    {
        _title.Text = title;
        _detail.Text = detail;
        _changes.Visible = _progress.Visible = false;
        _retry.Visible = canRetry;
        _open.Visible = _folder.HasApp;
        _close.Text = "Close";
        _close.Enabled = true;
        (_open.Visible ? _open : _close).Focus();
    }
}
