using System.ComponentModel;
using System.Diagnostics;
using System.IO;

namespace AnyCam.Updater;

/// <summary>Starts and closes the AnyCam that lives in one folder.</summary>
public sealed class AppProcess(InstallFolder folder)
{
    /// <summary>A build that stops with an error within this time counts as broken.</summary>
    private static readonly TimeSpan StartupTime = TimeSpan.FromSeconds(6);

    public bool IsRunning => WithRunning(processes => processes.Count > 0);

    /// <summary>Asks AnyCam to close, as its X button does. It is never killed: it may be recording.</summary>
    public bool Close(TimeSpan timeout) => WithRunning(processes =>
    {
        var clock = Stopwatch.StartNew();
        foreach (var process in processes)
            process.CloseMainWindow();
        return processes.All(process =>
            process.WaitForExit((int)Math.Max(0, (timeout - clock.Elapsed).TotalMilliseconds)));
    });

    public void Start() => StartCore()?.Dispose();

    /// <summary>Starts AnyCam and watches the first seconds. Returns null if it works, otherwise what went wrong.</summary>
    public string? StartAndCheck()
    {
        try
        {
            using var process = StartCore();
            if (process is null || !process.WaitForExit((int)StartupTime.TotalMilliseconds) || process.ExitCode == 0)
                return null;
            return $"it stopped with error 0x{process.ExitCode:X8}";
        }
        catch (Win32Exception ex)
        {
            return ex.Message;
        }
    }

    private Process? StartCore() => Process.Start(new ProcessStartInfo(folder.AppPath)
    {
        UseShellExecute = false,
        WorkingDirectory = folder.Root,
    });

    private T WithRunning<T>(Func<List<Process>, T> use)
    {
        var all = Process.GetProcessesByName(Path.GetFileNameWithoutExtension(InstallFolder.AppName));
        try
        {
            return use(all.Where(IsOurs).ToList());
        }
        finally
        {
            foreach (var process in all)
                process.Dispose();
        }
    }

    private bool IsOurs(Process process)
    {
        try
        {
            return string.Equals(process.MainModule?.FileName, folder.AppPath, StringComparison.OrdinalIgnoreCase);
        }
        catch (Exception ex) when (ex is Win32Exception or InvalidOperationException)
        {
            return false; // ended meanwhile, or belongs to another user
        }
    }
}
