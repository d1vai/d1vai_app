using D1V.Core.Composer;
using D1V.Core.Protocol;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace D1V.Platform.Storage;

/// <summary>
/// Scales and encodes composer images with WIC (Windows.Graphics.Imaging), as ComposerImageEncoder
/// does with ImageIO on the Mac: at most <see cref="ComposerImageRules.MaxLongSide"/> pixels on the
/// long side (never scaled up), PNG kept for transparency or a small PNG source (screenshots), JPEG
/// otherwise. An image file in a type the model reads that is small enough is sent as it is; any
/// other type (BMP from the clipboard, TIFF, HEIC with its codec) is re-encoded.
/// </summary>
public sealed class WicImagePreparer : IComposerImagePreparer
{
    private readonly string? _folder;

    /// <param name="folder">Where encoded files go; null for the composer outbox.</param>
    public WicImagePreparer(string? folder = null) => _folder = folder;

    public async Task<ComposerPreparedFile> PrepareFileAsync(string path, string? mime, long bytes, CancellationToken cancellationToken = default)
    {
        var data = await File.ReadAllBytesAsync(path, cancellationToken).ConfigureAwait(false);
        var decoder = await DecodeAsync(data).ConfigureAwait(false);
        var longSide = (int)Math.Max(decoder.OrientedPixelWidth, decoder.OrientedPixelHeight);
        // Trust the bytes, not the extension: a .png that is really a BMP is encoded.
        var actual = PassThroughImagePreparer.Sniff(data)?.Mime;
        if (actual is not null && actual == (mime ?? actual) && ComposerFileKind.ImageIsSendableAsIs(actual, bytes, longSide))
            return new ComposerPreparedFile(path, actual, bytes);
        return await EncodeAsync(decoder, cancellationToken).ConfigureAwait(false);
    }

    public async Task<ComposerPreparedFile> PrepareDataAsync(byte[] data, CancellationToken cancellationToken = default)
    {
        var decoder = await DecodeAsync(data).ConfigureAwait(false);
        return await EncodeAsync(decoder, cancellationToken).ConfigureAwait(false);
    }

    /// <summary>Pixel size of an encoded image (oriented), or null when it is not one WIC reads.</summary>
    public static async Task<(int Width, int Height)?> ProbeAsync(string path)
    {
        try
        {
            var decoder = await DecodeAsync(await File.ReadAllBytesAsync(path).ConfigureAwait(false)).ConfigureAwait(false);
            return ((int)decoder.OrientedPixelWidth, (int)decoder.OrientedPixelHeight);
        }
        catch (ComposerImageException)
        {
            return null;
        }
    }

    private static async Task<BitmapDecoder> DecodeAsync(byte[] data)
    {
        try
        {
            var stream = new InMemoryRandomAccessStream();
            using (var writer = new DataWriter(stream.GetOutputStreamAt(0)))
            {
                writer.WriteBytes(data);
                await writer.StoreAsync();
                await writer.FlushAsync();
                writer.DetachStream();
            }
            stream.Seek(0);
            var decoder = await BitmapDecoder.CreateAsync(stream);
            if (decoder.FrameCount == 0 || decoder.PixelWidth == 0 || decoder.PixelHeight == 0) throw new ComposerImageException("empty image");
            return decoder;
        }
        catch (ComposerImageException)
        {
            throw;
        }
        catch (Exception e)
        {
            throw new ComposerImageException($"not a readable image ({e.Message})");
        }
    }

    private async Task<ComposerPreparedFile> EncodeAsync(BitmapDecoder decoder, CancellationToken cancellationToken)
    {
        int width = (int)decoder.OrientedPixelWidth, height = (int)decoder.OrientedPixelHeight;
        var scale = Math.Min(1.0, (double)ComposerImageRules.MaxLongSide / Math.Max(width, height));
        var outWidth = Math.Max(1, (int)Math.Round(width * scale));
        var outHeight = Math.Max(1, (int)Math.Round(height * scale));
        // Scaled sizes are given before orientation; swap them for rotated sources.
        var rotated = (int)decoder.PixelWidth != width;
        var transform = new BitmapTransform
        {
            ScaledWidth = (uint)(rotated ? outHeight : outWidth),
            ScaledHeight = (uint)(rotated ? outWidth : outHeight),
            InterpolationMode = BitmapInterpolationMode.Fant,
        };
        byte[] pixels;
        try
        {
            var provider = await decoder.GetPixelDataAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Straight, transform,
                ExifOrientationMode.RespectExifOrientation, ColorManagementMode.ColorManageToSRgb);
            pixels = provider.DetachPixelData();
        }
        catch (Exception e)
        {
            throw new ComposerImageException($"not a readable image ({e.Message})");
        }
        cancellationToken.ThrowIfCancellationRequested();

        var hasAlpha = HasTransparency(pixels);
        // PNG and BMP sources are screenshots and clipboard bitmaps: they stay lossless when small.
        var codec = decoder.DecoderInformation?.CodecId;
        if (hasAlpha || codec == BitmapDecoder.PngDecoderId || codec == BitmapDecoder.BmpDecoderId)
        {
            var png = await EncodeAsync(BitmapEncoder.PngEncoderId, pixels, outWidth, outHeight, BitmapAlphaMode.Straight, null).ConfigureAwait(false);
            // Transparency keeps PNG unless it is over the limit; a large opaque PNG becomes JPEG.
            if (png.Length <= ComposerImageRules.MaxPngBytes || (hasAlpha && png.Length <= LocalAttachment.MaxInlineBytes))
                return Write(png, "png", "image/png");
        }
        if (hasAlpha) Flatten(pixels);
        var jpeg = await EncodeAsync(BitmapEncoder.JpegEncoderId, pixels, outWidth, outHeight, BitmapAlphaMode.Ignore, ComposerImageRules.JpegQuality).ConfigureAwait(false);
        return Write(jpeg, "jpg", "image/jpeg");
    }

    private static bool HasTransparency(byte[] bgra)
    {
        for (var i = 3; i < bgra.Length; i += 4)
            if (bgra[i] != 255) return true;
        return false;
    }

    /// <summary>The image on white, for JPEG, which has no transparency.</summary>
    private static void Flatten(byte[] bgra)
    {
        for (var i = 0; i < bgra.Length; i += 4)
        {
            var a = bgra[i + 3];
            for (var c = 0; c < 3; c++) bgra[i + c] = (byte)((bgra[i + c] * a + 255 * (255 - a) + 127) / 255);
            bgra[i + 3] = 255;
        }
    }

    private static async Task<byte[]> EncodeAsync(Guid encoderId, byte[] pixels, int width, int height, BitmapAlphaMode alpha, double? quality)
    {
        try
        {
            using var stream = new InMemoryRandomAccessStream();
            BitmapEncoder encoder;
            if (quality is { } q)
            {
                var options = new BitmapPropertySet { ["ImageQuality"] = new BitmapTypedValue((float)q, Windows.Foundation.PropertyType.Single) };
                encoder = await BitmapEncoder.CreateAsync(encoderId, stream, options);
            }
            else encoder = await BitmapEncoder.CreateAsync(encoderId, stream);
            encoder.SetPixelData(BitmapPixelFormat.Bgra8, alpha, (uint)width, (uint)height, 96, 96, pixels);
            await encoder.FlushAsync();
            var result = new byte[stream.Size];
            stream.Seek(0);
            using var reader = new DataReader(stream.GetInputStreamAt(0));
            await reader.LoadAsync((uint)stream.Size);
            reader.ReadBytes(result);
            return result;
        }
        catch (Exception e)
        {
            throw new ComposerImageException($"could not encode the image ({e.Message})");
        }
    }

    private ComposerPreparedFile Write(byte[] data, string extension, string mime)
    {
        string path;
        if (_folder is { } folder)
        {
            Directory.CreateDirectory(folder);
            path = Path.Combine(folder, Guid.NewGuid().ToString("D") + "." + extension);
        }
        else path = ComposerOutbox.NewFile(extension);
        File.WriteAllBytes(path, data);
        return new ComposerPreparedFile(path, mime, data.LongLength);
    }
}
