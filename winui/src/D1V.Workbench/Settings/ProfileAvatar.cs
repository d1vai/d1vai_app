using System.Runtime.CompilerServices;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;

namespace D1V.Workbench.Settings;

/// <summary>Uses the account's profile image with native vector or raster decoding.</summary>
public static class ProfileAvatar
{
    private sealed class SourceState { public Uri? Uri; }
    private static readonly ConditionalWeakTable<PersonPicture, SourceState> Sources = new();

    public static void SetSource(PersonPicture picture, string? url)
    {
        var uri = Uri.TryCreate(url, UriKind.Absolute, out var parsed) && parsed.Scheme == Uri.UriSchemeHttps
            ? parsed : null;
        var state = Sources.GetOrCreateValue(picture);
        if (state.Uri == uri) return;
        state.Uri = uri;

        if (uri is null) { picture.ProfilePicture = null; return; }

        SvgImageSource Vector() => new(uri)
        {
            RasterizePixelWidth = Math.Max(96, picture.Width * 2),
            RasterizePixelHeight = Math.Max(96, picture.Height * 2)
        };

        if (uri.AbsolutePath.EndsWith(".svg", StringComparison.OrdinalIgnoreCase))
        {
            picture.ProfilePicture = Vector();
            return;
        }

        var bitmap = new BitmapImage { DecodePixelWidth = Math.Max(96, (int)picture.Width * 2) };
        // Some avatar endpoints serve SVG without a suffix. Avoid reloading or overwriting a newer account.
        bitmap.ImageFailed += (_, _) =>
        {
            if (state.Uri == uri && ReferenceEquals(picture.ProfilePicture, bitmap))
                picture.ProfilePicture = Vector();
        };
        picture.ProfilePicture = bitmap;
        bitmap.UriSource = uri;
    }
}
