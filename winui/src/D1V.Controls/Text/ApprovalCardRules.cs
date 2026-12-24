namespace D1V.Controls.Text;

/// <summary>What an approval card offers and says (the rules behind <c>ApprovalCard</c>, kept apart so they are tested).</summary>
public static class ApprovalCardRules
{
    /// <summary>
    /// "Always Allow" needs a pattern to grant, and is never offered for a call that runs without a
    /// sandbox (shell commands on Windows): those are approved each time, so no standing grant exists.
    /// </summary>
    public static bool ShowsAlwaysAllow(string? grantPattern, bool unsandboxed) =>
        !string.IsNullOrEmpty(grantPattern) && !unsandboxed;

    /// <summary>
    /// Allowing a project's MCP server holds until its definition changes, so the button says "Allow"
    /// rather than "Allow Once" (the Mac app's <c>LocalApproval.isLasting</c>). Returns the string key.
    /// </summary>
    public static string AllowButtonKey(string tool) => tool == "mcp" ? "Allow" : "AllowOnce";

    /// <summary>"Runs without a sandbox — approved each time", while the card waits for an answer.</summary>
    public static bool ShowsUnsandboxedNote(bool unsandboxed, bool pending, string tool = "") => unsandboxed && pending && tool != "mcp";

    /// <summary>
    /// Height cap of the card's diff in a transcript <paramref name="viewport"/> tall (0 when unknown):
    /// at most 260 as on the Mac, less in a short window so the card's buttons stay in view.
    /// </summary>
    public static double DiffHeight(double viewport) => viewport <= 0 ? 260 : Math.Clamp(viewport - 260, 96, 260);

    /// <summary>The note sent with a rejection, as the decided card shows it; null when there was none.</summary>
    public static string? RejectionNote(bool rejected, string? feedback) =>
        rejected && !string.IsNullOrWhiteSpace(feedback) ? feedback.Trim() : null;
}

/// <summary>
/// How much of one Markdown block is shown. A block far longer than anyone reads in a chat (an
/// agent that printed a whole file into a paragraph) is cut with a "N more characters" line; Copy
/// still copies the whole text, which the view never cuts.
/// </summary>
public static class MarkdownBlockCap
{
    public const int MaxShownLength = 20_000;

    /// <summary>The part of <paramref name="markdown"/> to show and how many characters are left out (never splitting a surrogate pair).</summary>
    public static (string Shown, int Omitted) Cut(string markdown, int max = MaxShownLength)
    {
        if (markdown.Length <= max) return (markdown, 0);
        var cut = max;
        if (char.IsHighSurrogate(markdown[cut - 1])) cut--;
        return (markdown[..cut], markdown.Length - cut);
    }
}
