namespace D1V.Workbench.Composer;

public static class ComposerPaste
{
    /// <summary>
    /// A clipboard with a picture or files and no text: the field would paste nothing, so it
    /// becomes attachments. Text copied with a picture of itself stays text.
    /// </summary>
    public static bool OnlyAttachments(bool hasText, bool hasBitmap, bool hasFiles) => !hasText && (hasBitmap || hasFiles);
}
