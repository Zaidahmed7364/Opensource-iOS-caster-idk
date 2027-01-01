using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using Microsoft.Win32;

namespace AnyCam.Updater;

/// <summary>
/// The webcam driver is a copy in Program Files, so replacing AnyCam's folder doesn't update it.
/// driver-version.txt changes only when the driver's source code does.
/// </summary>
public sealed class WebcamDriver(InstallFolder folder)
{
    private const string Clsid = "{E39221D4-60F2-41F3-B09B-3156B16205BB}";
    private const string VersionFile = "driver-version.txt";

    private string Bundled => Path.Combine(folder.Root, "VirtualCamera");
    private string Script => Path.Combine(folder.Root, "install-virtual-camera.ps1");

    /// <summary>True if the webcam is installed on this PC and comes from other source code than the new one.</summary>
    public bool NeedsUpdate()
    {
        using var key = Registry.LocalMachine.OpenSubKey($@"SOFTWARE\Classes\CLSID\{Clsid}\InprocServer32");
        if (key?.GetValue(null) is not string { Length: > 0 } installed || !File.Exists(installed) || !File.Exists(Script))
            return false;
        var bundled = ReadVersion(Bundled);
        return bundled is not null && bundled != ReadVersion(Path.GetDirectoryName(installed)!);
    }

    /// <summary>Shows Windows' administrator prompt and installs. Returns false if it was refused or failed.</summary>
    public bool Update()
    {
        try
        {
            using var process = Process.Start(new ProcessStartInfo
            {
                FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                Arguments = $"-NoProfile -ExecutionPolicy Bypass -File \"{Script}\" -Source \"{Bundled}\"",
                UseShellExecute = true,
                Verb = "runas",
                WindowStyle = ProcessWindowStyle.Hidden,
            });
            process!.WaitForExit();
            return process.ExitCode == 0;
        }
        catch (Win32Exception)
        {
            return false;
        }
    }

    private static string? ReadVersion(string directory)
    {
        var path = Path.Combine(directory, VersionFile);
        return File.Exists(path) ? File.ReadAllText(path).Trim() : null;
    }
}
