using System.Globalization;
using System.Xml.Linq;
using D1V.Core.Account;
using D1V.Core.Localization;

namespace D1V.Workbench.Onboarding;

/// <summary>
/// Strings of sign-in, the account row, Settings → Account and the cloud hand-off, in
/// <c>Strings/&lt;language&gt;/Account.resw</c> (embedded, read without MRT, like
/// <see cref="Common.ViewStrings"/>). The wording is the macOS app's (Localizable.xcstrings).
/// </summary>
public static class AccountStrings
{
    private static readonly object Gate = new();
    private static readonly Dictionary<string, IReadOnlyDictionary<string, string>> Tables = new(StringComparer.Ordinal);

    public static string T(string key)
    {
        var language = L.Language == L.SimplifiedChinese ? "zh-Hans" : "en-US";
        if (Table(language).TryGetValue(key, out var value) && value.Length > 0) return value;
        if (language != "en-US" && Table("en-US").TryGetValue(key, out var english)) return english;
        return key;
    }

    public static string TF(string key, params object?[] args) => string.Format(CultureInfo.CurrentCulture, T(key), args);

    public static IReadOnlyDictionary<string, string> Table(string language)
    {
        lock (Gate)
        {
            if (Tables.TryGetValue(language, out var table)) return table;
            var result = new Dictionary<string, string>(StringComparer.Ordinal);
            try
            {
                using var stream = typeof(AccountStrings).Assembly.GetManifestResourceStream($"D1V.Workbench.Strings.{language}.Account.resw");
                if (stream is not null)
                    foreach (var data in XDocument.Load(stream).Root?.Elements("data") ?? [])
                        if (data.Attribute("name")?.Value is { } name) result[name] = data.Element("value")?.Value ?? "";
            }
            catch (Exception e) when (e is IOException or System.Xml.XmlException) { }
            Tables[language] = result;
            return result;
        }
    }

    /// <summary>What to tell the user about a failed account request (APIError.errorDescription).</summary>
    public static string Message(Exception error)
    {
        var e = AccountApiException.From(error);
        return e.Kind switch
        {
            AccountErrorKind.Unauthorized => e.ServerMessage ?? T("Acct_Expired"),
            AccountErrorKind.ProjectLimitReached or AccountErrorKind.WorkspaceHoursExhausted or AccountErrorKind.Business => e.ServerMessage ?? T("Acct_ErrGeneric"),
            AccountErrorKind.Http => e.ServerMessage ?? TF("Acct_ErrHttp", e.Status ?? 0),
            AccountErrorKind.Transport => T("Acct_ErrTransport"),
            AccountErrorKind.Decoding => T("Acct_ErrDecoding"),
            AccountErrorKind.Cancelled => T("Acct_ErrCancelled"),
            AccountErrorKind.OAuth => e.ServerMessage ?? T("Acct_ErrNoCode"),
            _ => T("Acct_ErrGeneric"),
        };
    }
}
