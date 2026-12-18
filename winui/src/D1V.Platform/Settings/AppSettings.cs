using System.Text.Json;
using System.Text.Json.Serialization;

namespace D1V.Platform.Settings;

public enum AppTheme { System, Light, Dark }

public enum BackdropKind { Mica, MicaAlt, Acrylic, None }

/// <summary>Where a window was and how big, in physical pixels on the monitor it was on.</summary>
public sealed record WindowPlacement(int X, int Y, int Width, int Height, bool Maximized, uint Dpi = 96);

/// <summary>
/// The app's preferences. Plain data: <see cref="SettingsStore"/> persists it as JSON, unknown
/// fields are ignored and missing ones keep their defaults, so older and newer builds can share a file.
/// </summary>
public sealed class AppSettings
{
    public int Version { get; set; } = 1;

    // General
    /// <summary>Empty: follow the system language. Otherwise a BCP-47 tag (en-US, zh-Hans).</summary>
    public string Language { get; set; } = "";
    public bool KeepAwakeWhileRunning { get; set; }
    public string? TerminalShell { get; set; }
    public string TerminalFontFamily { get; set; } = "Cascadia Mono, Consolas";
    public double TerminalFontSize { get; set; } = 13;

    // Appearance
    public AppTheme Theme { get; set; } = AppTheme.System;
    public BackdropKind Backdrop { get; set; } = BackdropKind.Mica;

    // Notifications
    public bool NotifyTurnFinished { get; set; } = true;
    public bool NotifyNeedsApproval { get; set; } = true;
    /// <summary>Only notify when the session is not on screen in a focused window.</summary>
    public bool NotifyOnlyWhenInactive { get; set; } = true;
    public bool TaskbarBadge { get; set; } = true;
    public bool FlashOnAttention { get; set; } = true;
    public bool TaskbarProgress { get; set; } = true;

    // Integrations (all opt-in)
    public bool ExplorerContextMenu { get; set; }
    public bool StartAtLogin { get; set; }
    public bool TrayIcon { get; set; }
    public bool KeepRunningInBackground { get; set; }
    public bool GlobalHotkeyEnabled { get; set; }
    public string GlobalHotkey { get; set; } = "Ctrl+Alt+D";

    // Layout
    public WindowPlacement? MainWindow { get; set; }
    public Dictionary<string, WindowPlacement> SessionWindows { get; set; } = new();
    public double SidebarWidth { get; set; } = 280;
    public double SidePanelWidth { get; set; } = 340;
    public bool SidebarVisible { get; set; } = true;
    public bool SidePanelVisible { get; set; } = true;
    public string? LastSessionId { get; set; }

    public AppSettings Clone() => JsonSerializer.Deserialize<AppSettings>(JsonSerializer.Serialize(this, SettingsJson.Options), SettingsJson.Options)!;
}

internal static class SettingsJson
{
    public static readonly JsonSerializerOptions Options = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.CamelCase) },
        ReadCommentHandling = JsonCommentHandling.Skip,
        AllowTrailingCommas = true,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Skip,
    };
}
