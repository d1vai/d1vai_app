using D1V.Core.Protocol;
using D1V.Core.Transport;

namespace D1V.Core.Composer;

// Port of the platform-neutral parts of ComposerMedia.swift: the attachment waiting in the
// composer, the outbox encoded files wait in, and the hook the platform's image encoder plugs
// into. Scaling and encoding (ImageIO on the Mac) belong to the platform layer.

public enum ComposerAttachmentStatus
{
    /// <summary>An image is being scaled and encoded.</summary>
    Preparing,
    Ready,
    Failed,
}

/// <summary>One file waiting in the composer.</summary>
/// <param name="Path">The file sent: the original, or the encoded copy in the outbox.</param>
/// <param name="FailureMessage">Why it cannot be sent, when <see cref="Status"/> is Failed.</param>
/// <param name="PastedText">The text of a long paste (sent as the <c>.txt</c> file at <c>Path</c>), shown on its card and editable.</param>
public sealed record ComposerAttachment(string Name, LocalAttachmentKind Kind, string? Mime, string Path, long? Bytes = null,
    ComposerAttachmentStatus Status = ComposerAttachmentStatus.Ready, string? FailureMessage = null, string? PastedText = null)
{
    public Guid Id { get; init; } = Guid.NewGuid();

    public bool IsReady => Status == ComposerAttachmentStatus.Ready;
    public bool IsFailed => Status == ComposerAttachmentStatus.Failed;

    public LocalAttachment Wire => new(Path, Name, Mime, Kind);

    internal ComposerAttachment Failing(string message) => this with { Status = ComposerAttachmentStatus.Failed, FailureMessage = message };
}

/// <summary>Where encoded images and long pastes wait until the daemon copies them: <c>&lt;daemon home&gt;\attachments\outbox</c>.</summary>
public static class ComposerOutbox
{
    /// <summary>Another folder for the outbox (tests, so they never write into the daemon's home).</summary>
    public static string? OverrideDirectory { get; set; }

    public static string Directory()
    {
        if (OverrideDirectory is { } overridden) return overridden;
        var root = DefaultDaemonEndpointResolver.DefaultRoot(Environment.GetEnvironmentVariable)
            ?? System.IO.Path.Combine(System.IO.Path.GetTempPath(), "ai.d1v", "local");
        return System.IO.Path.Combine(root, "attachments", "outbox");
    }

    /// <summary>A new file name in the outbox (the folder is created).</summary>
    public static string NewFile(string extension)
    {
        var folder = Directory();
        System.IO.Directory.CreateDirectory(folder);
        return System.IO.Path.Combine(folder, Guid.NewGuid().ToString("D").ToLowerInvariant() + "." + extension);
    }

    private static int _pruned;

    /// <summary>Removes outbox files older than a week (the daemon has its own copies). Runs once per process.</summary>
    public static void PruneOnce(TimeProvider? time = null)
    {
        if (Interlocked.Exchange(ref _pruned, 1) == 1) return;
        var cutoff = (time ?? TimeProvider.System).GetUtcNow().UtcDateTime - TimeSpan.FromDays(7);
        _ = Task.Run(() =>
        {
            try
            {
                var folder = Directory();
                if (!System.IO.Directory.Exists(folder)) return;
                foreach (var file in System.IO.Directory.EnumerateFiles(folder))
                {
                    try
                    {
                        if (File.GetLastWriteTimeUtc(file) < cutoff) File.Delete(file);
                    }
                    catch (IOException) { }
                    catch (UnauthorizedAccessException) { }
                }
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        });
    }
}

/// <summary>A file made ready to send.</summary>
public sealed record ComposerPreparedFile(string Path, string Mime, long Bytes);

/// <summary>The image could not be read or encoded.</summary>
public sealed class ComposerImageException(string message) : Exception(message);

/// <summary>
/// Scales and encodes images for sending (ComposerImageEncoder on the Mac): at most
/// <see cref="ComposerImageRules.MaxLongSide"/> pixels on the long side, PNG kept for transparency or
/// small screenshots, JPEG otherwise, written into <see cref="ComposerOutbox"/>. The platform layer
/// supplies one; it should do its work off the calling thread.
/// </summary>
public interface IComposerImagePreparer
{
    /// <summary>
    /// An image file: the original when <see cref="ComposerFileKind.ImageIsSendableAsIs"/> holds, else an
    /// encoded copy. Throws when the file is not a readable image.
    /// </summary>
    Task<ComposerPreparedFile> PrepareFileAsync(string path, string? mime, long bytes, CancellationToken cancellationToken = default);

    /// <summary>Pasted or dropped image data, encoded into the outbox. Throws when it is not a readable image.</summary>
    Task<ComposerPreparedFile> PrepareDataAsync(byte[] data, CancellationToken cancellationToken = default);
}

/// <summary>
/// The preparer used until the platform installs its encoder: image files go as they are, image
/// data in a format the model reads (PNG, JPEG, GIF, WebP, by signature) is written to the outbox
/// unchanged. Completes synchronously.
/// </summary>
public sealed class PassThroughImagePreparer : IComposerImagePreparer
{
    public Task<ComposerPreparedFile> PrepareFileAsync(string path, string? mime, long bytes, CancellationToken cancellationToken = default) =>
        Task.FromResult(new ComposerPreparedFile(path, mime ?? "image/png", bytes));

    public Task<ComposerPreparedFile> PrepareDataAsync(byte[] data, CancellationToken cancellationToken = default)
    {
        try
        {
            if (Sniff(data) is not { } type) throw new ComposerImageException("not an image");
            var path = ComposerOutbox.NewFile(type.Extension);
            File.WriteAllBytes(path, data);
            return Task.FromResult(new ComposerPreparedFile(path, type.Mime, data.LongLength));
        }
        catch (Exception e)
        {
            return Task.FromException<ComposerPreparedFile>(e);
        }
    }

    /// <summary>The image type of <paramref name="data"/> from its first bytes, for the types the model reads.</summary>
    public static (string Mime, string Extension)? Sniff(ReadOnlySpan<byte> data)
    {
        if (data.StartsWith((ReadOnlySpan<byte>)[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) return ("image/png", "png");
        if (data.StartsWith((ReadOnlySpan<byte>)[0xFF, 0xD8, 0xFF])) return ("image/jpeg", "jpg");
        if (data.StartsWith("GIF87a"u8) || data.StartsWith("GIF89a"u8)) return ("image/gif", "gif");
        if (data.Length >= 12 && data[..4].SequenceEqual("RIFF"u8) && data[8..12].SequenceEqual("WEBP"u8)) return ("image/webp", "webp");
        return null;
    }
}
