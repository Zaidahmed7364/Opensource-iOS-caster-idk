using System.IO;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Text.RegularExpressions;

namespace AnyCam.Updater;

/// <summary>A problem the user can read about. The installed app is unchanged.</summary>
public class UpdateException(string message, Exception? inner = null) : Exception(message, inner);

/// <summary>update.json of a release: the newest build and how to recognise its download.</summary>
[DataContract]
public sealed class ReleaseInfo
{
    [DataMember(Name = "build")] public int Build { get; set; }
    [DataMember(Name = "changes")] public string[]? Changes { get; set; }
    [DataMember(Name = "windows")] public DownloadInfo? Windows { get; set; }

    public static ReleaseInfo Parse(byte[] json)
    {
        var release = Json.Read<ReleaseInfo>(json);
        if (release is not { Build: > 0, Windows: { Size: > 0, Sha256: { } hash } } || !Regex.IsMatch(hash, @"\A[0-9a-fA-F]{64}\z"))
            throw new UpdateException("The information about the newest version can't be read.");
        return release;
    }
}

[DataContract]
public sealed class DownloadInfo
{
    [DataMember(Name = "size")] public long Size { get; set; }
    [DataMember(Name = "sha256")] public string? Sha256 { get; set; }
}

/// <summary>build.json next to AnyCam.exe: which build this is and which files belong to it.</summary>
[DataContract]
public sealed class BuildInfo
{
    public const string FileName = "build.json";

    [DataMember(Name = "build")] public int Build { get; set; }
    [DataMember(Name = "files")] public string[]? Files { get; set; }

    /// <summary>Null when the file is missing or damaged, as in builds from before the updater.</summary>
    public static BuildInfo? Load(string folder)
    {
        try
        {
            return Json.Read<BuildInfo>(File.ReadAllBytes(Path.Combine(folder, FileName)));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or UpdateException)
        {
            return null;
        }
    }
}

internal static class Json
{
    public static T Read<T>(byte[] json) where T : class
    {
        try
        {
            using var stream = new MemoryStream(json);
            return (T?)new DataContractJsonSerializer(typeof(T)).ReadObject(stream) ?? throw new UpdateException("The file is empty.");
        }
        catch (SerializationException ex)
        {
            throw new UpdateException("The file is damaged.", ex);
        }
    }
}
