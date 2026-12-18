using Windows.UI.ViewManagement;

namespace D1V.Platform.Settings;

/// <summary>
/// Which theme the windows use. "System" is resolved here to Light or Dark (rather than left to
/// ElementTheme.Default) because the application's own theme is fixed at start-up: a window set to
/// Default would keep the theme the app started with, not follow a later Settings or system change.
/// </summary>
public static class Appearance
{
    /// <summary>The theme to draw with: the setting, or for <see cref="AppTheme.System"/> the system's app theme.</summary>
    public static AppTheme Resolve(AppTheme setting, bool systemIsDark) => setting switch
    {
        AppTheme.Light => AppTheme.Light,
        AppTheme.Dark => AppTheme.Dark,
        _ => systemIsDark ? AppTheme.Dark : AppTheme.Light,
    };

    /// <summary>
    /// True when the system's app background colour is dark (the test Windows documents for
    /// UISettings.GetColorValue(Background): the weighted brightness below the midpoint).
    /// </summary>
    public static bool IsDarkBackground(byte r, byte g, byte b) => 5 * g + 2 * r + b <= 8 * 128;
}

/// <summary>
/// The system's light/dark app mode, and a notice when it changes (Settings > Personalization >
/// Colors). The UISettings object is kept alive: its event stops when it is collected.
/// </summary>
public sealed class SystemTheme
{
    private readonly UISettings? _settings;

    public SystemTheme()
    {
        try
        {
            _settings = new UISettings();
            // Raised on a background thread; the app moves it to the UI thread.
            _settings.ColorValuesChanged += (_, _) => Changed?.Invoke();
        }
        catch (Exception)
        {
            _settings = null;
        }
    }

    /// <summary>The system app mode changed (or another colour did; callers compare <see cref="IsDark"/>).</summary>
    public event Action? Changed;

    public bool IsDark
    {
        get
        {
            try
            {
                if (_settings is null) return false;
                var c = _settings.GetColorValue(UIColorType.Background);
                return Appearance.IsDarkBackground(c.R, c.G, c.B);
            }
            catch (Exception) { return false; }
        }
    }
}
