using System.IO;
using System.Net;
using System.Net.Http;
using System.Security.Cryptography;

namespace AnyCam.Updater;

/// <summary>Finds and downloads releases. <paramref name="root"/> ends in ".../releases/".</summary>
public sealed class ReleaseSource(Uri root)
{
    public const string WindowsPackage = "AnyCam-Windows-x64.zip";
    private const int MaxInfoSize = 1024 * 1024;

    private static readonly HttpClient Http = CreateClient();

    /// <summary>A connection that sends nothing for this long is given up.</summary>
    public TimeSpan StallTimeout { get; set; } = TimeSpan.FromSeconds(30);

    public async Task<ReleaseInfo> GetLatestAsync(CancellationToken cancel)
    {
        using var buffer = new MemoryStream();
        await FetchAsync(new Uri(root, "latest/download/update.json"), buffer, MaxInfoSize, null, cancel).ConfigureAwait(false);
        return ReleaseInfo.Parse(buffer.ToArray());
    }

    /// <summary>Downloads the Windows package to <paramref name="path"/> and checks it is the published file.</summary>
    public async Task DownloadAsync(ReleaseInfo release, string path, IProgress<double>? progress, CancellationToken cancel)
    {
        var expected = release.Windows!;
        // The address is made here, not taken from update.json.
        var uri = new Uri(root, $"download/build-{release.Build}/{WindowsPackage}");
        using var file = new FileStream(path, FileMode.Create, FileAccess.ReadWrite, FileShare.None);
        await FetchAsync(uri, file, expected.Size, progress, cancel).ConfigureAwait(false);

        file.Position = 0;
        using var sha256 = SHA256.Create();
        var hash = BitConverter.ToString(sha256.ComputeHash(file)).Replace("-", "");
        if (file.Length != expected.Size || !hash.Equals(expected.Sha256, StringComparison.OrdinalIgnoreCase))
            throw new UpdateException("The download is damaged or is not the published file, so it was not installed.");
    }

    private async Task FetchAsync(Uri uri, Stream target, long maxSize, IProgress<double>? progress, CancellationToken cancel)
    {
        using var stall = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        try
        {
            stall.CancelAfter(StallTimeout);
            using var response = await Http.GetAsync(uri, HttpCompletionOption.ResponseHeadersRead, stall.Token).ConfigureAwait(false);
            if (response.StatusCode == HttpStatusCode.NotFound)
                throw new UpdateException("No published version was found on GitHub.");
            if (!response.IsSuccessStatusCode)
                throw new UpdateException($"GitHub answered with error {(int)response.StatusCode}.");
            // GitHub redirects to its storage. Never follow that to an unencrypted address.
            if (root.Scheme == Uri.UriSchemeHttps && response.RequestMessage?.RequestUri?.Scheme != Uri.UriSchemeHttps)
                throw new UpdateException("The download address is not secure.");

            using var body = await response.Content.ReadAsStreamAsync().ConfigureAwait(false);
            // .NET Framework doesn't stop a read that already waits for data. Closing the response does.
            using var abort = stall.Token.Register(response.Dispose);
            var buffer = new byte[81920];
            long total = 0;
            while (true)
            {
                stall.CancelAfter(StallTimeout);
                var count = await body.ReadAsync(buffer, 0, buffer.Length, stall.Token).ConfigureAwait(false);
                if (count == 0)
                    break;
                total += count;
                if (total > maxSize)
                    throw new UpdateException("The download is larger than the published file, so it was stopped.");
                target.Write(buffer, 0, count);
                progress?.Report((double)total / maxSize);
            }
            // A closed response can look like the end of the data.
            stall.Token.ThrowIfCancellationRequested();
        }
        catch (Exception) when (cancel.IsCancellationRequested)
        {
            throw new OperationCanceledException(cancel);
        }
        catch (Exception ex) when (stall.IsCancellationRequested && ex is not UpdateException)
        {
            throw new UpdateException("The connection to GitHub stopped responding.", ex);
        }
        catch (Exception ex) when (ex is HttpRequestException or WebException)
        {
            throw new UpdateException("GitHub can't be reached. Check the internet connection.", ex);
        }
        catch (IOException ex) when (target is not FileStream || ex.InnerException is not null)
        {
            throw new UpdateException("The connection to GitHub was lost.", ex);
        }
    }

    private static HttpClient CreateClient()
    {
        var client = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("AnyCam-Updater");
        return client;
    }
}
