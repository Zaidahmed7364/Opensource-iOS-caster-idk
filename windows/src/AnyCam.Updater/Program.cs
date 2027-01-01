using System.Reflection;
using System.Windows.Forms;

namespace AnyCam.Updater;

internal static class Program
{
    [STAThread]
    private static void Main()
    {
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);

        using var single = new Mutex(true, @"Local\AnyCam.Updater", out var first);
        if (!first)
            return;

        var source = Assembly.GetExecutingAssembly().GetCustomAttributes<AssemblyMetadataAttribute>()
            .First(attribute => attribute.Key == "UpdateSource").Value!;
        var folder = new InstallFolder(AppDomain.CurrentDomain.BaseDirectory);
        Application.Run(new UpdateWindow(folder, new ReleaseSource(new Uri(source))));
    }
}
