using D1V.Platform.Settings;
using Microsoft.UI;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;
using Windows.UI;

namespace D1V.App.Shell;

/// <summary>Backdrop, theme, caption buttons and placement: the parts every D1V window shares.</summary>
public static class WindowChrome
{
    public static void ApplyBackdrop(Window window, BackdropKind kind)
    {
        window.SystemBackdrop = kind switch
        {
            BackdropKind.None => null,
            BackdropKind.Acrylic => new DesktopAcrylicBackdrop(),
            // Mica needs Windows 11; Windows 10 gets acrylic instead.
            BackdropKind.MicaAlt when MicaController.IsSupported() => new MicaBackdrop { Kind = MicaKind.BaseAlt },
            _ when MicaController.IsSupported() => new MicaBackdrop { Kind = MicaKind.Base },
            _ => new DesktopAcrylicBackdrop(),
        };
    }

    public static ElementTheme ToElementTheme(AppTheme theme) => theme switch
    {
        AppTheme.Light => ElementTheme.Light,
        AppTheme.Dark => ElementTheme.Dark,
        _ => ElementTheme.Default,
    };

    /// <summary>Caption buttons drawn by the system over our title bar: transparent, coloured for the current theme.</summary>
    public static void StyleCaptionButtons(AppWindow appWindow, ElementTheme actualTheme)
    {
        if (!AppWindowTitleBar.IsCustomizationSupported()) return;
        var bar = appWindow.TitleBar;
        var dark = actualTheme == ElementTheme.Dark;
        var foreground = dark ? Colors.White : Color.FromArgb(0xFF, 0x1A, 0x1A, 0x1A);
        bar.ButtonBackgroundColor = Colors.Transparent;
        bar.ButtonInactiveBackgroundColor = Colors.Transparent;
        bar.ButtonForegroundColor = foreground;
        bar.ButtonInactiveForegroundColor = dark ? Color.FromArgb(0xFF, 0x9B, 0x9B, 0x9B) : Color.FromArgb(0xFF, 0x8A, 0x8A, 0x8A);
        bar.ButtonHoverBackgroundColor = dark ? Color.FromArgb(0x15, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x0F, 0x00, 0x00, 0x00);
        bar.ButtonHoverForegroundColor = foreground;
        bar.ButtonPressedBackgroundColor = dark ? Color.FromArgb(0x0B, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x0A, 0x00, 0x00, 0x00);
        bar.ButtonPressedForegroundColor = foreground;
    }

    /// <summary>Puts the window where it was, on a monitor that still exists, at the same physical size scaled for DPI changes.</summary>
    public static void Restore(AppWindow appWindow, WindowPlacement? placement, SizeInt32 defaultSize, uint currentDpi)
    {
        if (placement is null || placement.Width < 200 || placement.Height < 200)
        {
            var area = DisplayArea.GetFromWindowId(appWindow.Id, DisplayAreaFallback.Primary).WorkArea;
            var scale = currentDpi / 96.0;
            var width = Math.Min((int)(defaultSize.Width * scale), area.Width);
            var height = Math.Min((int)(defaultSize.Height * scale), area.Height);
            appWindow.MoveAndResize(new RectInt32(area.X + (area.Width - width) / 2, area.Y + (area.Height - height) / 2, width, height));
            return;
        }
        var rect = new RectInt32(placement.X, placement.Y, placement.Width, placement.Height);
        var display = DisplayArea.GetFromRect(rect, DisplayAreaFallback.Nearest).WorkArea;
        // Keep it on screen if the monitor layout changed.
        rect.Width = Math.Min(rect.Width, display.Width);
        rect.Height = Math.Min(rect.Height, display.Height);
        rect.X = Math.Clamp(rect.X, display.X, display.X + display.Width - rect.Width);
        rect.Y = Math.Clamp(rect.Y, display.Y, display.Y + display.Height - rect.Height);
        appWindow.MoveAndResize(rect);
        if (placement.Maximized && appWindow.Presenter is OverlappedPresenter presenter) presenter.Maximize();
    }

    /// <summary>The placement to save. <paramref name="normalBounds"/> is the last restored (not maximised) frame.</summary>
    public static WindowPlacement Capture(AppWindow appWindow, uint dpi, RectInt32? normalBounds)
    {
        var maximized = appWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Maximized };
        var bounds = normalBounds ?? new RectInt32(appWindow.Position.X, appWindow.Position.Y, appWindow.Size.Width, appWindow.Size.Height);
        return new WindowPlacement(bounds.X, bounds.Y, bounds.Width, bounds.Height, maximized, dpi);
    }
}
