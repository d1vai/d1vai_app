using D1V.Controls;
using D1V.Controls.Diff;
using D1V.Controls.Markdown;
using D1V.Controls.Theme;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace D1V.Workbench.Common;

/// <summary>
/// A control that needs the D1V server (RequiresOnline.swift). While offline, or with no account,
/// it is dimmed and disabled; hovering shows a no-network (or account) badge at its trailing edge
/// and a tooltip that says why. It enables itself again when the connection comes back.
/// </summary>
public sealed partial class RequiresOnline : Grid
{
    private readonly Control _control;
    private readonly FontIcon _badge;
    private readonly Func<OnlineGate> _gate;
    private OnlineGate _current = OnlineGate.Enabled;
    private bool _hovering;
    private object? _originalTip;

    public RequiresOnline(Control control, Func<OnlineGate> gate)
    {
        _control = control;
        _gate = gate;
        _originalTip = ToolTipService.GetToolTip(control);
        _badge = new FontIcon
        {
            FontFamily = D1VTypography.Icons,
            FontSize = 11,
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 6, 0),
            Opacity = 0,
            IsHitTestVisible = false,
        };
        Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        Children.Add(control);
        Children.Add(_badge);
        PointerEntered += (_, _) => { _hovering = true; Apply(); };
        PointerExited += (_, _) => { _hovering = false; Apply(); };
        ActualThemeChanged += (_, _) => Apply();
        Update();
    }

    public Control Control => _control;

    public OnlineGate Gate => _current;

    /// <summary>Reads the gate again (call when connectivity or sign-in changes).</summary>
    public void Update()
    {
        _current = _gate();
        Apply();
    }

    private void Apply()
    {
        var blocked = _current.IsBlocked();
        _control.IsEnabled = !blocked;
        _control.Opacity = blocked ? OnlineGates.DimmedOpacity : 1;
        var message = _current.Message();
        ToolTipService.SetToolTip(this, blocked ? message : null);
        ToolTipService.SetToolTip(_control, blocked ? null : _originalTip);
        AutomationProperties.SetHelpText(_control, message ?? "");
        _badge.Glyph = _current == OnlineGate.NeedsAccount ? "" : ""; // Contact / NetworkOffline
        _badge.Foreground = Ui.PaletteOf(this).SecondaryText;
        _badge.Opacity = blocked && _hovering ? 1 : 0;
    }
}
