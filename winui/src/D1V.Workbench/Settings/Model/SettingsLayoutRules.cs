namespace D1V.Workbench.Settings;

/// <summary>Where a settings card puts its control: at the right, or under the text when the card is too narrow for both.</summary>
public static class SettingsLayoutRules
{
    /// <summary>The least the title and description keep beside a control.</summary>
    public const double MinTextWidth = 240;

    /// <summary>Switches and short buttons stay at the right at any width.</summary>
    public const double SmallControl = 120;

    /// <param name="cardWidth">The card's width, in DIPs.</param>
    /// <param name="leadingWidth">The icon or avatar before the text; 0 when there is none.</param>
    /// <param name="controlWidth">What the control takes unconstrained (it grows with the text size).</param>
    public static bool StacksControl(double cardWidth, double leadingWidth, double controlWidth)
    {
        if (cardWidth <= 0 || controlWidth <= SmallControl) return false;
        var leading = leadingWidth > 0 ? leadingWidth + 12 : 0;
        // 16 of padding on each side, 12 before the control.
        return cardWidth - 32 - leading - 12 - controlWidth < MinTextWidth;
    }
}
