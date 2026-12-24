namespace D1V.Workbench.Onboarding;

/// <summary>A piece of the terms line; <see cref="Url"/> is set for the two links.</summary>
public sealed record TermsPart(string Text, Uri? Url = null);

/// <summary>"By continuing you agree to the D1V {0} and {1}." with the two documents as links.</summary>
public static class TermsText
{
    public static readonly Uri Terms = new("https://www.d1v.ai/docs/terms-of-use");
    public static readonly Uri Privacy = new("https://www.d1v.ai/docs/privacy-policy");

    public static IReadOnlyList<TermsPart> Parts(string format, string terms, string privacy)
    {
        var parts = new List<TermsPart>();
        var start = 0;
        while (start < format.Length)
        {
            var at = format.IndexOf('{', start);
            if (at < 0 || at + 2 >= format.Length || format[at + 2] != '}' || format[at + 1] is not ('0' or '1'))
            {
                parts.Add(new TermsPart(format[start..]));
                break;
            }
            if (at > start) parts.Add(new TermsPart(format[start..at]));
            parts.Add(format[at + 1] == '0' ? new TermsPart(terms, Terms) : new TermsPart(privacy, Privacy));
            start = at + 3;
        }
        return parts;
    }
}
