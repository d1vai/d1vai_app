using D1V.Controls.Text;
using D1V.Controls.Theme;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;

namespace D1V.Controls;

/// <summary>
/// One line of text that is cut in the middle when it does not fit (XAML trims only at the end),
/// so a long path keeps its file name. The whole text is the tooltip, the spoken name and, with
/// <c>copyMenu</c>, what Copy in its menu copies.
/// </summary>
public sealed class MiddleText : Panel
{
    private readonly string _text;
    private readonly TextBlock _block;
    private readonly bool _ownTip;

    public MiddleText(string text, double size, Brush foreground, bool mono = false, bool copyMenu = false)
    {
        _text = text;
        _block = UI.Text(text, size, foreground, mono: mono);
        _block.TextTrimming = TextTrimming.None;
        Children.Add(_block);
        AutomationProperties.SetName(_block, text);
        VerticalAlignment = VerticalAlignment.Center;
        _ownTip = copyMenu;
        if (!copyMenu) return;
        var menu = new MenuFlyout();
        var copy = new MenuFlyoutItem { Text = Strings.Get("Copy"), Icon = new SymbolIcon(Symbol.Copy) };
        copy.Click += (_, _) => UI.CopyText(_text);
        menu.Items.Add(copy);
        ContextFlyout = menu;
        Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
    }

    protected override Size MeasureOverride(Size availableSize)
    {
        var unbounded = new Size(double.PositiveInfinity, availableSize.Height);
        var shown = MiddleEllipsis.Fit(_text, candidate =>
        {
            _block.Text = candidate;
            _block.Measure(unbounded);
            return _block.DesiredSize.Width <= availableSize.Width + 0.5;
        });
        _block.Text = shown;
        _block.Measure(unbounded);
        if (_ownTip) ToolTipService.SetToolTip(this, shown == _text ? null : _text);
        return new Size(Math.Min(_block.DesiredSize.Width, availableSize.Width), _block.DesiredSize.Height);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        _block.Arrange(new Rect(0, 0, finalSize.Width, finalSize.Height));
        return finalSize;
    }
}
