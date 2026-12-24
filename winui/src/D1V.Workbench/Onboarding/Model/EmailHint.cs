namespace D1V.Workbench.Onboarding;

/// <summary>When the sign-in email hint shows: a non-empty address that is not valid, after the box was left or Enter was pressed.</summary>
public static class EmailHint
{
    private static readonly System.Text.RegularExpressions.Regex Valid = new(@"^[^@\s]+@[^@\s]+\.[^@\s]+$");

    public static bool Visible(string text, bool touched)
    {
        var trimmed = text.Trim();
        return touched && trimmed.Length > 0 && !Valid.IsMatch(trimmed);
    }
}
