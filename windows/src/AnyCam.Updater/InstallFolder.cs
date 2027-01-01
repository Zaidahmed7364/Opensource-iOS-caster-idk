using System.IO;
using System.IO.Compression;
using System.Text;

namespace AnyCam.Updater;

/// <summary>
/// The folder with AnyCam.exe. New files are unpacked beside the old ones first and then swapped in
/// by renaming. A journal on disk lets the next run undo a swap that was cut off.
/// </summary>
public sealed class InstallFolder
{
    public const string AppName = "AnyCam.exe";
    private const string UpdaterName = "AnyCam Updater.exe";
    private const string WorkName = ".update";

    private static readonly StringComparer PathComparer = StringComparer.OrdinalIgnoreCase;

    private readonly string _root;
    private readonly string _work;
    private readonly string _new;
    private readonly string _old;
    private readonly string _journal;      // a swap is under way
    private readonly string _doneJournal;  // the swap finished, and can still be undone
    private readonly string _failed;

    public InstallFolder(string root)
    {
        _root = Path.GetFullPath(root).TrimEnd(Path.DirectorySeparatorChar);
        _work = Path.Combine(_root, WorkName);
        _new = Path.Combine(_work, "new");
        _old = Path.Combine(_work, "old");
        _journal = Path.Combine(_work, "journal.txt");
        _doneJournal = Path.Combine(_work, "journal-done.txt");
        _failed = Path.Combine(_work, "failed-build.txt");
    }

    public string Root => _root;
    public string AppPath => Path.Combine(_root, AppName);
    public string PackagePath => Path.Combine(_work, "package.zip");
    public bool HasApp => File.Exists(AppPath);

    /// <summary>0 for builds from before the updater, and for builds that were not released.</summary>
    public int InstalledBuild => BuildInfo.Load(_root)?.Build ?? 0;

    /// <summary>A build that was undone because it didn't start. 0 if there is none.</summary>
    public int FailedBuild => File.Exists(_failed) && int.TryParse(File.ReadAllText(_failed), out var build) ? build : 0;

    /// <summary>Undoes a swap that was cut off. Returns true if there was one.</summary>
    public bool Recover()
    {
        if (!File.Exists(_journal))
            return false;
        Undo();
        return true;
    }

    /// <summary>Removes what earlier updates left behind, and makes sure the folder can be changed.</summary>
    public void Prepare()
    {
        try
        {
            Directory.CreateDirectory(_work);
            File.SetAttributes(_work, FileAttributes.Directory | FileAttributes.Hidden);
            File.Delete(_doneJournal);
            File.Delete(PackagePath);
            // Also shows whether files may be created next to the app.
            var probe = Path.Combine(_root, ".update-test");
            File.WriteAllText(probe, "");
            File.Delete(probe);
        }
        catch (Exception ex) when (ex is UnauthorizedAccessException or IOException)
        {
            throw new UpdateException($"The updater can't change files in {_root}. Move the AnyCam folder somewhere you own, such as Documents.", ex);
        }
        DeleteFolder(_new);
        DeleteFolder(_old);
    }

    /// <summary>Unpacks the downloaded package and checks that it is complete. The app is not touched.</summary>
    public void Unpack(int build)
    {
        Directory.CreateDirectory(_new);
        try
        {
            using var zip = ZipFile.OpenRead(PackagePath);
            foreach (var entry in zip.Entries)
            {
                var name = entry.FullName.Replace('\\', '/');
                if (name.EndsWith("/", StringComparison.Ordinal))
                    continue;
                var target = Resolve(_new, name);
                Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                entry.ExtractToFile(target);
            }
        }
        catch (InvalidDataException ex)
        {
            throw new UpdateException("The new version's package is damaged.", ex);
        }

        var info = BuildInfo.Load(_new);
        if (info?.Build != build || !File.Exists(Path.Combine(_new, AppName)) ||
            info.Files is null || info.Files.Any(file => !File.Exists(Resolve(_new, file))))
            throw new UpdateException("The new version's package is not complete.");
        File.Delete(PackagePath);
    }

    /// <summary>Puts the unpacked files in place. If that fails, the old files are put back.</summary>
    public void Swap()
    {
        var incoming = Directory.GetFiles(_new, "*", SearchOption.AllDirectories)
            .Select(file => file.Substring(_new.Length + 1).Replace('\\', '/')).ToList();
        // Files of the old version that the new one no longer has must go too. Anything else in the
        // folder belongs to the user and stays.
        var replaced = (BuildInfo.Load(_root)?.Files ?? [])
            .Concat(incoming)
            .Distinct(PathComparer)
            .Where(file => File.Exists(Resolve(_root, file)))
            .ToList();
        var added = incoming.Except(replaced, PathComparer).ToList();

        // Backups must be empty, or undoing could bring back files of an older update.
        if (Directory.Exists(_old) && Directory.GetFiles(_old, "*", SearchOption.AllDirectories).Length > 0)
            throw new UpdateException("Files of an earlier update are still in use. Restart the PC and try again.");

        WriteJournal(replaced.Select(file => "replaced " + file).Concat(added.Select(file => "added " + file)));
        try
        {
            // The updater goes last: if the PC loses power halfway, it is still there to undo this.
            foreach (var isUpdater in new[] { false, true })
            {
                foreach (var file in replaced.Where(file => PathComparer.Equals(file, UpdaterName) == isUpdater))
                    Move(Resolve(_root, file), Resolve(_old, file));
                foreach (var file in incoming.Where(file => PathComparer.Equals(file, UpdaterName) == isUpdater))
                    Move(Resolve(_new, file), Resolve(_root, file));
            }
            File.Move(_journal, _doneJournal);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            Undo();
            throw new UpdateException($"The files could not be replaced ({ex.Message.TrimEnd('.')}). The version you had was put back.", ex);
        }
    }

    /// <summary>Goes back to the version before <see cref="Swap"/>, and remembers that this build doesn't work.</summary>
    public void Revert(int failedBuild)
    {
        if (!File.Exists(_doneJournal))
            throw new UpdateException("The version before this one is no longer there.");
        File.WriteAllText(_failed, failedBuild.ToString());
        File.Move(_doneJournal, _journal);
        Undo();
    }

    /// <summary>Safe to repeat: the journal stays until everything is back.</summary>
    private void Undo()
    {
        try
        {
            foreach (var line in File.ReadAllLines(_journal, Encoding.UTF8))
            {
                var split = line.IndexOf(' ');
                if (split < 0)
                    continue;
                var file = line.Substring(split + 1);
                var target = Resolve(_root, file);
                var backup = Resolve(_old, file);
                if (line.StartsWith("replaced ", StringComparison.Ordinal))
                {
                    if (!File.Exists(backup))
                        continue; // not moved yet, or already back
                    Discard(target);
                    Move(backup, target);
                }
                else
                {
                    Discard(target);
                }
            }
            File.Delete(_journal);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            throw new UpdateException($"The old version could not be put back completely ({ex.Message.TrimEnd('.')}). Close AnyCam, then start the updater again to finish.", ex);
        }
    }

    /// <summary>Takes a file out of the way. One that is running can't be deleted, but can be moved.</summary>
    private void Discard(string path)
    {
        if (!File.Exists(path))
            return;
        var trash = Path.Combine(_new, "discarded-" + Guid.NewGuid().ToString("N"));
        Move(path, trash);
    }

    private void WriteJournal(IEnumerable<string> lines)
    {
        var temporary = _journal + ".tmp";
        using (var stream = new FileStream(temporary, FileMode.Create, FileAccess.Write))
        {
            var bytes = Encoding.UTF8.GetBytes(string.Join("\n", lines) + "\n");
            stream.Write(bytes, 0, bytes.Length);
            stream.Flush(true);
        }
        File.Move(temporary, _journal);
    }

    /// <summary>Virus scanners often hold a new file for a moment, so this tries for about two seconds.</summary>
    private static void Move(string from, string to)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(to)!);
        for (var attempt = 1; ; attempt++)
        {
            try
            {
                File.Move(from, to);
                return;
            }
            catch (Exception ex) when (attempt < 8 && File.Exists(from) && ex is (IOException or UnauthorizedAccessException))
            {
                Thread.Sleep(50 * attempt);
            }
        }
    }

    /// <summary>Turns a path from a package into one inside <paramref name="folder"/>, and refuses any that leads out of it.</summary>
    internal static string Resolve(string folder, string relative)
    {
        var parts = relative.Split('/');
        if (parts.Any(part => part.Trim(' ', '.').Length == 0 || part.IndexOfAny([':', '\\', '\n', '\r']) >= 0) ||
            PathComparer.Equals(parts[0], WorkName))
            throw new UpdateException("The list of files contains a path that is not allowed.");
        return Path.Combine(folder, Path.Combine(parts));
    }

    private static void DeleteFolder(string path)
    {
        if (!Directory.Exists(path))
            return;
        // File by file, so that one file still in use doesn't keep the rest.
        foreach (var file in Directory.GetFiles(path, "*", SearchOption.AllDirectories))
        {
            try
            {
                File.SetAttributes(file, FileAttributes.Normal);
                File.Delete(file);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                // Tried again on the next run.
            }
        }
        try
        {
            Directory.Delete(path, recursive: true);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
        }
    }
}
