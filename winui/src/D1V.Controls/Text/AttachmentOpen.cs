namespace D1V.Controls.Text;

/// <summary>
/// What a click on a sent attachment does. Windows runs many file types when they are "opened", so
/// only pictures and documents that are only read are opened; anything else is shown in Explorer.
/// </summary>
public static class AttachmentOpen
{
    private static readonly HashSet<string> Readable = new(StringComparer.OrdinalIgnoreCase)
    {
        ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".webp", ".heic", ".tif", ".tiff",
        ".pdf", ".txt", ".md", ".log", ".csv",
    };

    public static bool OpensDirectly(string path) => Readable.Contains(Path.GetExtension(path.TrimEnd('.', ' ')));
}
