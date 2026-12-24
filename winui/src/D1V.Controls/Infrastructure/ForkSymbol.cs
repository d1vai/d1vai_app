using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace D1V.Controls;

/// <summary>
/// The symbol of "Fork", drawn because Segoe Fluent Icons has none (U+E8AB is "Switch"): one Y for
/// every place that offers or names a fork.
/// </summary>
public static class ForkSymbol
{
    /// <summary>A stroked fork in a colour of the caller's, for buttons and rows.</summary>
    public static FrameworkElement Create(Brush brush, double size = 14) => StatusGlyphs.Fork(brush, size);

    /// <summary>For menus, which take an <see cref="IconElement"/>: a filled outline that follows the item's colour.</summary>
    public static IconElement MenuIcon() => new PathIcon
    {
        Data = (Geometry)Microsoft.UI.Xaml.Markup.XamlBindingHelper.ConvertValue(typeof(Geometry),
            "M 2.4,1.5 L 3.6,1.5 L 3.6,5 C 3.6,6.3 4.6,6.9 5.9,7.6 C 6.8,8.1 7.6,8.6 8,9.3 C 8.4,8.6 9.2,8.1 10.1,7.6 " +
            "C 11.4,6.9 12.4,6.3 12.4,5 L 12.4,1.5 L 13.6,1.5 L 13.6,5 C 13.6,7 12.1,7.8 10.7,8.6 C 9.4,9.3 8.6,9.9 8.6,11 " +
            "L 8.6,14.5 L 7.4,14.5 L 7.4,11 C 7.4,9.9 6.6,9.3 5.3,8.6 C 3.9,7.8 2.4,7 2.4,5 Z"),
    };
}
