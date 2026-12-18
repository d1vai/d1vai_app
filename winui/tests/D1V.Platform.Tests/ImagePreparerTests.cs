using D1V.Core.Composer;
using D1V.Platform.Storage;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace D1V.Platform.Tests;

/// <summary>Port of ComposerTests.testImagesAreScaledAndEncoded (the Mac's ImageIO encoder) for the WIC preparer.</summary>
public class ImagePreparerTests
{
    [Fact]
    public async Task ImagesAreScaledAndEncoded()
    {
        if (!OperatingSystem.IsWindows()) return;
        using var temp = new TempDir();
        var preparer = new WicImagePreparer(temp.Path);

        // A large flat screenshot stays PNG, scaled to 2048 on its long side.
        var screenshot = await preparer.PrepareDataAsync(await MakeImage(4000, 1000, alpha: false, noisy: false, BitmapEncoder.PngEncoderId));
        Assert.Equal("image/png", screenshot.Mime);
        Assert.EndsWith(".png", screenshot.Path);
        Assert.True(File.Exists(screenshot.Path));
        Assert.Equal((2048, 512), await WicImagePreparer.ProbeAsync(screenshot.Path));

        // A photo becomes JPEG.
        var photo = await preparer.PrepareDataAsync(await MakeImage(1200, 3000, alpha: false, noisy: true, BitmapEncoder.JpegEncoderId));
        Assert.Equal("image/jpeg", photo.Mime);
        var (width, height) = (await WicImagePreparer.ProbeAsync(photo.Path))!.Value;
        Assert.Equal(2048, height);
        Assert.InRange(width, 818, 820);

        // Transparency keeps PNG; small images are never scaled up.
        var icon = await preparer.PrepareDataAsync(await MakeImage(64, 32, alpha: true, noisy: false, BitmapEncoder.PngEncoderId));
        Assert.Equal("image/png", icon.Mime);
        Assert.Equal((64, 32), await WicImagePreparer.ProbeAsync(icon.Path));

        await Assert.ThrowsAsync<ComposerImageException>(() => preparer.PrepareDataAsync("not an image"u8.ToArray()));
    }

    [Fact]
    public async Task ClipboardBitmapsBecomePngAndSmallFilesGoAsTheyAre()
    {
        if (!OperatingSystem.IsWindows()) return;
        using var temp = new TempDir();
        var preparer = new WicImagePreparer(System.IO.Path.Combine(temp.Path, "out"));

        // A BMP (what the clipboard hands over) is not a type the model reads: it is encoded.
        var bmpPath = System.IO.Path.Combine(temp.Path, "pasted.bmp");
        await File.WriteAllBytesAsync(bmpPath, await MakeImage(300, 200, alpha: false, noisy: false, BitmapEncoder.BmpEncoderId));
        var bmp = await preparer.PrepareFileAsync(bmpPath, "image/bmp", new FileInfo(bmpPath).Length);
        Assert.Equal("image/png", bmp.Mime);
        Assert.NotEqual(bmpPath, bmp.Path);
        Assert.Equal((300, 200), await WicImagePreparer.ProbeAsync(bmp.Path));

        // A small PNG file is sent as it is.
        var pngPath = System.IO.Path.Combine(temp.Path, "small.png");
        await File.WriteAllBytesAsync(pngPath, await MakeImage(300, 200, alpha: false, noisy: false, BitmapEncoder.PngEncoderId));
        var png = await preparer.PrepareFileAsync(pngPath, "image/png", new FileInfo(pngPath).Length);
        Assert.Equal(pngPath, png.Path);
    }

    private static async Task<byte[]> MakeImage(int width, int height, bool alpha, bool noisy, Guid encoderId)
    {
        var pixels = new byte[width * height * 4];
        var random = new Random(7);
        for (var i = 0; i < pixels.Length; i += 4)
        {
            if (noisy) random.NextBytes(pixels.AsSpan(i, 3));
            else { pixels[i] = 200; pixels[i + 1] = 120; pixels[i + 2] = 40; }
            pixels[i + 3] = (byte)(alpha && (i / 4) % 2 == 0 ? 0 : 255);
        }
        using var stream = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(encoderId, stream);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, alpha ? BitmapAlphaMode.Straight : BitmapAlphaMode.Ignore, (uint)width, (uint)height, 96, 96, pixels);
        await encoder.FlushAsync();
        var bytes = new byte[stream.Size];
        using var reader = new DataReader(stream.GetInputStreamAt(0));
        await reader.LoadAsync((uint)stream.Size);
        reader.ReadBytes(bytes);
        return bytes;
    }
}
