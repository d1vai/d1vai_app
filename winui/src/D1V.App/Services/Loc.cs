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
            // Ask Windows to use this language for what it draws in this process; only installed
            // languages work. The window menu is renamed separately (SystemMenu).
            var name = System.Globalization.CultureInfo.GetCultureInfo(language).Name;
            if (name.Equals("zh-Hans", StringComparison.OrdinalIgnoreCase)) name = "zh-CN";
            SetProcessPreferredUILanguages(MuiLanguageName, name + "\0", out _);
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

    /// <summary>The app was given a language instead of following Windows.</summary>
    public static bool IsOverridden => _context is not null;

    private const uint MuiLanguageName = 0x8;

    [System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    private static extern bool SetProcessPreferredUILanguages(uint flags, string languages, out uint count);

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
