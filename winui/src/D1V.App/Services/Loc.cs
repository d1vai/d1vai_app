using Microsoft.Windows.ApplicationModel.Resources;

namespace D1V.App.Services;

/// <summary>Strings from Strings\&lt;lang&gt;\Resources.resw (MRT Core: works packaged and unpackaged; follows the system language).</summary>
public static class Loc
{
    private static ResourceLoader? _loader;
    private static ResourceManager? _manager;
    private static ResourceContext? _context;

    /// <summary>Forces a language (from <c>--lang</c> or Settings) instead of the system's; call before any UI is built.</summary>
    public static void OverrideLanguage(string? language)
    {
        if (string.IsNullOrWhiteSpace(language)) return;
        try
        {
            // XAML x:Uid lookups follow the process override; code lookups use our own context.
            Microsoft.Windows.Globalization.ApplicationLanguages.PrimaryLanguageOverride = language;
        }
        catch (Exception) { }
        try
        {
            _manager = new ResourceManager();
            _context = _manager.CreateResourceContext();
            _context.QualifierValues["Language"] = language;
        }
        catch (Exception) { _manager = null; _context = null; }
    }

    public static string Get(string key)
    {
        try
        {
            if (_manager is not null && _context is not null)
            {
                var candidate = _manager.MainResourceMap.TryGetValue("Resources/" + key, _context);
                if (candidate is not null) return candidate.ValueAsString;
            }
            _loader ??= new ResourceLoader();
            var value = _loader.GetString(key);
            return string.IsNullOrEmpty(value) ? key : value;
        }
        catch (Exception)
        {
            return key;
        }
    }

    public static string Format(string key, params object[] args) => string.Format(Get(key), args);

    /// <summary>Right-to-left UI languages flip the layout (none shipped yet; kept correct for later ones).</summary>
    public static bool IsRightToLeft => System.Globalization.CultureInfo.CurrentUICulture.TextInfo.IsRightToLeft;
}
