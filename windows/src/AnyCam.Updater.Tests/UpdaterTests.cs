using System.IO;
using System.IO.Compression;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;

namespace AnyCam.Updater.Tests;

/// <summary>Runs updates on a real folder, against a local stand-in for GitHub's releases.</summary>
public sealed class UpdaterTests : IDisposable
{
    private readonly string _root = Path.Combine(Path.GetTempPath(), "anycam-updater-" + Guid.NewGuid().ToString("N"));
    private readonly FakeReleases _web = new();

    public UpdaterTests()
    {
        Write(("AnyCam.exe", "app 1"), ("AnyCam Updater.exe", "updater 1"), ("gone.dll", "only in 1"), ("lib/a.dll", "a 1"),
            ("build.json", Info(1, "AnyCam.exe", "AnyCam Updater.exe", "gone.dll", "lib/a.dll", "build.json")), ("my notes.txt", "mine"));
    }

    public void Dispose()
    {
        _web.Dispose();
        Directory.Delete(_root, true);
    }

    [Fact]
    public async Task Update_ReplacesAddsAndRemovesFiles_AndKeepsTheUsersOwn()
    {
        _web.Publish(Package(2));
        var folder = new InstallFolder(_root);

        await UpdateAsync(folder);

        AssertIsBuild2();
        Assert.Equal(2, folder.InstalledBuild);
    }

    [Fact]
    public async Task Update_FromABuildWithoutBuildJson()
    {
        File.Delete(Path.Combine(_root, "build.json"));
        _web.Publish(Package(2));
        var folder = new InstallFolder(_root);
        Assert.Equal(0, folder.InstalledBuild);

        await UpdateAsync(folder);

        Assert.Equal("app 2", Read("AnyCam.exe"));
        Assert.Equal(2, folder.InstalledBuild);
    }

    [Fact]
    public async Task TwoUpdatesInARow()
    {
        _web.Publish(Package(2));
        await UpdateAsync(new InstallFolder(_root));
        _web.Publish(Package(3), build: 3);
        await UpdateAsync(new InstallFolder(_root));
        Assert.Equal("app 3", Read("AnyCam.exe"));
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task ChangedDownload_IsRefused(bool sameSize)
    {
        var package = Package(2);
        var tampered = sameSize ? (byte[])package.Clone() : [.. package, 0];
        tampered[package.Length / 2] ^= 1;
        _web.Publish(package, served: tampered);

        await Assert.ThrowsAsync<UpdateException>(() => UpdateAsync(new InstallFolder(_root)));
        AssertIsBuild1();
    }

    [Fact]
    public async Task CutOffDownload_IsRefused()
    {
        var package = Package(2);
        _web.Publish(package, served: package.Take(package.Length / 2).ToArray());
        await Assert.ThrowsAsync<UpdateException>(() => UpdateAsync(new InstallFolder(_root)));
        AssertIsBuild1();
    }

    [Fact]
    public async Task SilentServer_IsGivenUp()
    {
        _web.Publish(Package(2));
        _web.Stall = true;
        var source = new ReleaseSource(_web.Root) { StallTimeout = TimeSpan.FromSeconds(1) };
        var release = await source.GetLatestAsync(default);
        var folder = new InstallFolder(_root);
        folder.Prepare();
        var error = await Assert.ThrowsAsync<UpdateException>(() => source.DownloadAsync(release, folder.PackagePath, null, default));
        Assert.Contains("stopped responding", error.Message);
    }

    [Fact]
    public async Task NoReleases_And_NoServer_AreExplained()
    {
        var missing = await Assert.ThrowsAsync<UpdateException>(() => new ReleaseSource(_web.Root).GetLatestAsync(default));
        Assert.Contains("No published version", missing.Message);
        _web.Dispose();
        var offline = await Assert.ThrowsAsync<UpdateException>(() => new ReleaseSource(_web.Root).GetLatestAsync(default));
        Assert.Contains("can't be reached", offline.Message);
    }

    [Theory]
    [InlineData("{}")]
    [InlineData("not json")]
    [InlineData("""{"build":2,"windows":{"size":5,"sha256":"12"}}""")]
    [InlineData("""{"build":-2,"windows":{"size":5,"sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}""")]
    public void BadReleaseInfo_IsRefused(string json) =>
        Assert.Throws<UpdateException>(() => ReleaseInfo.Parse(Encoding.UTF8.GetBytes(json)));

    [Theory]
    [InlineData("../evil.txt")]
    [InlineData("lib/../../evil.txt")]
    [InlineData("/evil.txt")]
    [InlineData("C:/evil.txt")]
    [InlineData(".update/journal.txt")]
    [InlineData("..\\evil.txt")]
    public async Task PackageWithPathOutsideTheFolder_IsRefused(string path)
    {
        _web.Publish(Zip(("AnyCam.exe", "app 2"), ("build.json", Info(2, "AnyCam.exe")), (path, "evil")));
        await Assert.ThrowsAsync<UpdateException>(() => UpdateAsync(new InstallFolder(_root)));
        AssertIsBuild1();
        Assert.False(File.Exists(Path.Combine(_root, "..", "evil.txt")));
    }

    [Fact]
    public async Task IncompletePackage_IsRefused()
    {
        _web.Publish(Zip(("AnyCam.exe", "app 2"), ("build.json", Info(2, "AnyCam.exe", "missing.dll"))));
        await Assert.ThrowsAsync<UpdateException>(() => UpdateAsync(new InstallFolder(_root)));
        AssertIsBuild1();
    }

    [Fact]
    public async Task FailureHalfway_PutsTheOldVersionBack()
    {
        _web.Publish(Package(2));
        // A folder where a new file must go makes the swap fail after other files were replaced.
        Directory.CreateDirectory(Path.Combine(_root, "new.dll", "x"));
        await Assert.ThrowsAsync<UpdateException>(() => UpdateAsync(new InstallFolder(_root)));
        AssertIsBuild1();
        Assert.False(new InstallFolder(_root).Recover());
    }

    [Fact]
    public async Task PowerLossAtAnyPoint_IsUndoneByTheNextRun()
    {
        _web.Publish(Package(2));
        var folder = new InstallFolder(_root);
        await DownloadAsync(folder);
        folder.Swap();
        // Put the journal back as if the swap had not ended, and the files as they are at each step.
        var work = Path.Combine(_root, ".update");
        File.Move(Path.Combine(work, "journal-done.txt"), Path.Combine(work, "journal.txt"));
        var lines = File.ReadAllLines(Path.Combine(work, "journal.txt"));
        Assert.Contains("replaced AnyCam.exe", lines);
        Assert.Contains("added new.dll", lines);

        var complete = Snapshot();
        foreach (var missing in lines.Select(line => line.Substring(line.IndexOf(' ') + 1)))
        {
            Restore(complete);
            File.Delete(Path.Combine(_root, missing)); // old one moved away, new one not there yet
            Assert.True(new InstallFolder(_root).Recover());
            AssertIsBuild1();
            Assert.False(new InstallFolder(_root).Recover());
        }
    }

    [Fact]
    public async Task BuildThatDoesNotStart_IsRevertedAndRemembered()
    {
        _web.Publish(Package(2));
        var folder = new InstallFolder(_root);
        await UpdateAsync(folder);

        folder.Revert(2);

        AssertIsBuild1();
        Assert.Equal(2, folder.FailedBuild);
        // A later build still installs.
        _web.Publish(Package(3), build: 3);
        await UpdateAsync(folder);
        Assert.Equal("app 3", Read("AnyCam.exe"));
    }

    /// <summary>The GitHub build sets ANYCAM_PACKAGE, so that a package the updater would refuse is never published.</summary>
    [Fact]
    public void PublishedPackage_IsAccepted()
    {
        if (Environment.GetEnvironmentVariable("ANYCAM_PACKAGE") is not { Length: > 0 } package)
            return;
        var build = int.Parse(Environment.GetEnvironmentVariable("BUILD")!);
        var folder = new InstallFolder(_root);
        folder.Prepare();
        File.Copy(package, folder.PackagePath);
        folder.Unpack(build);
        folder.Swap();
        Assert.Equal(build, folder.InstalledBuild);
        foreach (var file in new[] { "AnyCam Updater.exe", "VirtualCamera/AnyCamVCam.dll", "VirtualCamera/driver-version.txt" })
            Assert.True(File.Exists(Path.Combine(_root, file)), file);
    }

    private async Task UpdateAsync(InstallFolder folder)
    {
        await DownloadAsync(folder);
        folder.Swap();
    }

    private async Task DownloadAsync(InstallFolder folder)
    {
        var source = new ReleaseSource(_web.Root);
        var release = await source.GetLatestAsync(default);
        folder.Prepare();
        await source.DownloadAsync(release, folder.PackagePath, null, default);
        folder.Unpack(release.Build);
    }

    private static byte[] Package(int build) => Zip(
        ("AnyCam.exe", $"app {build}"), ("AnyCam Updater.exe", $"updater {build}"), ("lib/a.dll", $"a {build}"), ("new.dll", "new"),
        ("build.json", Info(build, "AnyCam.exe", "AnyCam Updater.exe", "lib/a.dll", "new.dll", "build.json")));

    private void AssertIsBuild1()
    {
        Assert.Equal("app 1", Read("AnyCam.exe"));
        Assert.Equal("updater 1", Read("AnyCam Updater.exe"));
        Assert.Equal("only in 1", Read("gone.dll"));
        Assert.Equal("a 1", Read("lib/a.dll"));
        Assert.False(File.Exists(Path.Combine(_root, "new.dll")));
        Assert.Equal("mine", Read("my notes.txt"));
        Assert.Equal(1, new InstallFolder(_root).InstalledBuild);
    }

    private void AssertIsBuild2()
    {
        Assert.Equal("app 2", Read("AnyCam.exe"));
        Assert.Equal("updater 2", Read("AnyCam Updater.exe"));
        Assert.Equal("a 2", Read("lib/a.dll"));
        Assert.Equal("new", Read("new.dll"));
        Assert.False(File.Exists(Path.Combine(_root, "gone.dll")));
        Assert.Equal("mine", Read("my notes.txt"));
    }

    private static string Info(int build, params string[] files) =>
        $$"""{"build":{{build}},"files":[{{string.Join(",", files.Select(file => $"\"{file}\""))}}]}""";

    private static byte[] Zip(params (string Path, string Text)[] files)
    {
        using var stream = new MemoryStream();
        using (var zip = new ZipArchive(stream, ZipArchiveMode.Create, true))
        {
            foreach (var (path, text) in files)
            {
                using var entry = zip.CreateEntry(path).Open();
                var bytes = Encoding.UTF8.GetBytes(text);
                entry.Write(bytes, 0, bytes.Length);
            }
        }
        return stream.ToArray();
    }

    private string Read(string path) => File.ReadAllText(Path.Combine(_root, path));

    private void Write(params (string Path, string Text)[] files)
    {
        foreach (var (path, text) in files)
        {
            var target = Path.Combine(_root, path);
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            File.WriteAllText(target, text);
        }
    }

    private Dictionary<string, byte[]> Snapshot() =>
        Directory.GetFiles(_root, "*", SearchOption.AllDirectories).ToDictionary(file => file, File.ReadAllBytes);

    private void Restore(Dictionary<string, byte[]> files)
    {
        foreach (var file in Directory.GetFiles(_root, "*", SearchOption.AllDirectories))
            File.Delete(file);
        foreach (var file in files)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(file.Key)!);
            File.WriteAllBytes(file.Key, file.Value);
        }
    }

    private sealed class FakeReleases : IDisposable
    {
        private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
        private readonly Dictionary<string, byte[]> _files = [];

        public FakeReleases()
        {
            _listener.Start();
            Root = new Uri($"http://127.0.0.1:{((IPEndPoint)_listener.LocalEndpoint).Port}/releases/");
            _ = ServeAsync();
        }

        public Uri Root { get; }
        public bool Stall { get; set; }

        public void Publish(byte[] package, int build = 2, byte[]? served = null)
        {
            using var sha256 = SHA256.Create();
            var hash = BitConverter.ToString(sha256.ComputeHash(package)).Replace("-", "");
            _files["/releases/latest/download/update.json"] = Encoding.UTF8.GetBytes(
                $$"""{"build":{{build}},"windows":{"size":{{package.Length}},"sha256":"{{hash}}"},"changes":["x"]}""");
            _files[$"/releases/download/build-{build}/{ReleaseSource.WindowsPackage}"] = served ?? package;
        }

        public void Dispose() => _listener.Stop();

        private async Task ServeAsync()
        {
            try
            {
                while (true)
                    _ = AnswerAsync(await _listener.AcceptTcpClientAsync());
            }
            catch (Exception ex) when (ex is SocketException or ObjectDisposedException or InvalidOperationException)
            {
            }
        }

        private async Task AnswerAsync(TcpClient client)
        {
            using (client)
            {
                var stream = client.GetStream();
                var reader = new StreamReader(stream);
                var path = (await reader.ReadLineAsync())!.Split(' ')[1];
                while (await reader.ReadLineAsync() is { Length: > 0 })
                {
                }
                var found = _files.TryGetValue(path, out var body);
                body ??= [];
                var head = Encoding.ASCII.GetBytes(
                    $"HTTP/1.1 {(found ? "200 OK" : "404 Not Found")}\r\nContent-Length: {body.Length}\r\nConnection: close\r\n\r\n");
                await stream.WriteAsync(head, 0, head.Length);
                if (Stall && path.EndsWith(".zip"))
                    await Task.Delay(5000);
                await stream.WriteAsync(body, 0, body.Length);
            }
        }
    }
}
