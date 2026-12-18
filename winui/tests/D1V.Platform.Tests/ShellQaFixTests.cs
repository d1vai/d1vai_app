using D1V.Platform.Notifications;
using D1V.Platform.Settings;
using D1V.Platform.Shell;

namespace D1V.Platform.Tests;

/// <summary>
/// The title bar arithmetic that used to throw when the window was minimised (GridLength of a
/// negative, NaN or infinite inset ended the process), and the adaptive layout's threshold.
/// </summary>
public class WindowGeometryTests
{
    [Theory]
    [InlineData(double.NaN)]
    [InlineData(double.PositiveInfinity)]
    [InlineData(double.NegativeInfinity)]
    [InlineData(-1)]
    [InlineData(-32000)]
    public void SafeLengthIsAlwaysAValidGridLength(double value)
    {
        var length = WindowGeometry.SafeLength(value);
        Assert.True(double.IsFinite(length));
        Assert.True(length >= 0);
    }

    [Fact]
    public void SafeLengthKeepsOrdinaryValuesAndCapsGarbage()
    {
        Assert.Equal(138, WindowGeometry.SafeLength(138));
        Assert.Equal(0, WindowGeometry.SafeLength(0));
        Assert.Equal(WindowGeometry.MaxLength, WindowGeometry.SafeLength(1e12));
        Assert.Equal(40, WindowGeometry.SafeLength(double.NaN, fallback: 40));
    }

    [Theory]
    [InlineData(0)]
    [InlineData(-1)]
    [InlineData(double.NaN)]
    [InlineData(double.PositiveInfinity)]
    public void ABadScaleCountsAsOne(double scale) => Assert.Equal(1, WindowGeometry.SafeScale(scale));

    [Fact]
    public void CaptionInsetsDivideByTheScale()
    {
        Assert.Equal((0d, 69d), WindowGeometry.CaptionInsets(0, 138, 2));
        Assert.Equal((10d, 138d), WindowGeometry.CaptionInsets(10, 138, 1));
    }

    [Theory]
    [InlineData(0, 138, 0)]                 // scale 0 (minimised window): would divide by zero
    [InlineData(-5, -138, 1.5)]             // negative insets
    [InlineData(double.NaN, 138, 1)]
    [InlineData(0, double.PositiveInfinity, 1)]
    [InlineData(0, 138, double.NaN)]
    public void CaptionInsetsNeverThrowOrGoNegative(double left, double right, double scale)
    {
        var (l, r) = WindowGeometry.CaptionInsets(left, right, scale);
        Assert.True(double.IsFinite(l) && l >= 0);
        Assert.True(double.IsFinite(r) && r >= 0);
    }

    [Fact]
    public void MinimisedOrSizelessWindowsAreNotMeasured()
    {
        Assert.False(WindowGeometry.CanMeasure(minimized: true, 1360, 860));
        Assert.False(WindowGeometry.CanMeasure(minimized: false, 0, 0));
        Assert.False(WindowGeometry.CanMeasure(minimized: false, 1360, 0));
        Assert.False(WindowGeometry.CanMeasure(minimized: false, -1, 860));
        Assert.True(WindowGeometry.CanMeasure(minimized: false, 1360, 860));
    }

    [Fact]
    public void PassthroughRectsScaleAndRefuseGarbage()
    {
        Assert.Equal(new PixelRect(16, 8, 72, 64), WindowGeometry.ToPixels(8, 4, 36, 32, 2));
        Assert.Null(WindowGeometry.ToPixels(double.NaN, 0, 36, 32, 1));
        Assert.Null(WindowGeometry.ToPixels(0, 0, double.PositiveInfinity, 32, 1));
        Assert.Null(WindowGeometry.ToPixels(0, 0, 0, 32, 1));
        Assert.Null(WindowGeometry.ToPixels(0, 0, -36, 32, 1));
        Assert.Null(WindowGeometry.ToPixels(-1e9, 0, 36, 32, 1));
        // A scale of 0 is read as 1, not as an empty rect.
        Assert.Equal(new PixelRect(8, 4, 36, 32), WindowGeometry.ToPixels(8, 4, 36, 32, 0));
    }

    [Fact]
    public void NarrowWindowsAreCompact()
    {
        Assert.True(WindowGeometry.IsCompact(380));
        Assert.True(WindowGeometry.IsCompact(WindowGeometry.CompactWidth - 1));
        Assert.False(WindowGeometry.IsCompact(WindowGeometry.CompactWidth));
        Assert.False(WindowGeometry.IsCompact(1360));
        // Not measured yet: not compact (the layout waits for a real size).
        Assert.False(WindowGeometry.IsCompact(0));
        Assert.False(WindowGeometry.IsCompact(double.NaN));
    }

    [Fact]
    public void ColumnsClampAndRefuseNaN()
    {
        Assert.Equal(280, WindowGeometry.ClampColumn(double.NaN, 200, 480, 280));
        Assert.Equal(200, WindowGeometry.ClampColumn(50, 200, 480, 280));
        Assert.Equal(480, WindowGeometry.ClampColumn(double.PositiveInfinity, 200, 480, 900));
        Assert.Equal(300, WindowGeometry.ClampColumn(300, 200, 480, 280));
    }
}

public class AppearanceTests
{
    [Fact]
    public void SystemFollowsTheSystemAndExplicitChoicesWin()
    {
        Assert.Equal(AppTheme.Dark, Appearance.Resolve(AppTheme.System, systemIsDark: true));
        Assert.Equal(AppTheme.Light, Appearance.Resolve(AppTheme.System, systemIsDark: false));
        Assert.Equal(AppTheme.Dark, Appearance.Resolve(AppTheme.Dark, systemIsDark: false));
        Assert.Equal(AppTheme.Light, Appearance.Resolve(AppTheme.Light, systemIsDark: true));
    }

    [Fact]
    public void BackgroundBrightnessDecidesDark()
    {
        Assert.True(Appearance.IsDarkBackground(0, 0, 0));
        Assert.True(Appearance.IsDarkBackground(0x20, 0x20, 0x20));
        Assert.False(Appearance.IsDarkBackground(0xFF, 0xFF, 0xFF));
        Assert.False(Appearance.IsDarkBackground(0xF3, 0xF3, 0xF3));
    }

    [Fact]
    public void SystemThemeCanBeReadWithoutThrowing()
    {
        var theme = new SystemTheme();
        _ = theme.IsDark;
    }
}

public class NotificationPermissionTests
{
    [Theory]
    [InlineData("Enabled", NotificationPermission.Allowed)]
    [InlineData("DisabledForApplication", NotificationPermission.DisabledForApp)]
    [InlineData("DisabledForUser", NotificationPermission.DisabledForUser)]
    [InlineData("DisabledByGroupPolicy", NotificationPermission.DisabledByPolicy)]
    [InlineData("DisabledByManifest", NotificationPermission.DisabledForApp)]
    [InlineData("Unsupported", NotificationPermission.Unavailable)]
    [InlineData("Unknown: boom", NotificationPermission.Unavailable)]
    public void SettingsMapToPermissions(string setting, NotificationPermission expected) =>
        Assert.Equal(expected, NotificationPermissions.From(setting));

    [Fact]
    public void TheSettingNamesMatchTheSdkEnum()
    {
        // The mapping reads the enum's names: guard against a renamed member.
        foreach (var name in Enum.GetNames<Microsoft.Windows.AppNotifications.AppNotificationSetting>())
            Assert.Contains(name, new[] { "Enabled", "DisabledForApplication", "DisabledForUser", "DisabledByGroupPolicy", "DisabledByManifest", "Unsupported" });
    }

    [Fact]
    public void OnlyUserFixableStatesOfferSettings()
    {
        Assert.True(NotificationPermissions.UserCanEnable(NotificationPermission.DisabledForApp));
        Assert.True(NotificationPermissions.UserCanEnable(NotificationPermission.DisabledForUser));
        Assert.False(NotificationPermissions.UserCanEnable(NotificationPermission.DisabledByPolicy));
        Assert.False(NotificationPermissions.UserCanEnable(NotificationPermission.Allowed));
    }
}
