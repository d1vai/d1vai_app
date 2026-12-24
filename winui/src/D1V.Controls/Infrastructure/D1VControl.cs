using D1V.Controls.Theme;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace D1V.Controls;

/// <summary>
/// Base of the code-built controls. <see cref="Build"/> creates the content from the current data
/// and <see cref="Palette"/>; it runs again when data changes (coalesced to once per dispatcher
/// turn), when the element's theme changes and when high contrast toggles. Controls that update
/// incrementally (the streaming Markdown view) override the hooks instead of rebuilding.
/// </summary>
public abstract class D1VControl : UserControl
{
    private ElementTheme _builtTheme = (ElementTheme)(-1);
    private bool _builtContrast;
    private bool _pending;

    protected D1VControl()
    {
        IsTabStop = false;
        ActualThemeChanged += (_, _) => RebuildIfThemeChanged();
        Loaded += (_, _) =>
        {
            if (Content is null) Rebuild();
            else RebuildIfThemeChanged();
        };
    }

    /// <summary>The palette for this element's theme.</summary>
    protected D1VPalette Palette => D1VPalette.For(ActualTheme);

    /// <summary>Creates the control's content.</summary>
    protected abstract UIElement Build();

    /// <summary>Builds now (data set from code that wants the result measured right away).</summary>
    public void Rebuild()
    {
        _pending = false;
        _builtTheme = ActualTheme;
        _builtContrast = SystemTheme.IsHighContrast;
        // Rebuilds run from dispatcher callbacks and list realization: an exception thrown there is
        // not routed to Application.UnhandledException, XAML fails fast (0xc000027b) and the app dies.
        // A control that cannot draw itself is reported (logged, the window's "something went wrong"
        // bar) and shows a plain line instead; the cause is still a bug to fix, not a state to keep.
        var focus = FocusedInside();
        try
        {
            Content = Build();
            if (focus is { } held) RestoreFocus(held.Name, held.State);
        }
        catch (Exception error) when (error is not OutOfMemoryException)
        {
            RenderFailures++;
            AsyncHandler.Report(error, "Build " + GetType().Name);
            try { Content = Fallback(); }
            catch (Exception) { Content = null; }
        }
    }

    // The name and focus state of the focused element inside this control, before it is replaced.
    private (string Name, FocusState State)? FocusedInside()
    {
        if (Content is null || XamlRoot is null) return null;
        if (FocusManager.GetFocusedElement(XamlRoot) is not Control { FocusState: not FocusState.Unfocused } focused) return null;
        var name = AutomationProperties.GetName(focused);
        if (string.IsNullOrEmpty(name)) return null;
        for (DependencyObject? current = focused; current is not null; current = VisualTreeHelper.GetParent(current))
            if (ReferenceEquals(current, this)) return (name, focused.FocusState);
        return null;
    }

    // Opening a row with the keyboard rebuilds it: focus goes back to the same button, not elsewhere.
    private void RestoreFocus(string name, FocusState state) => DispatcherQueue?.TryEnqueue(() =>
    {
        foreach (var control in UI.Descendants<Control>(this))
            if (AutomationProperties.GetName(control) == name)
            {
                control.Focus(state);
                return;
            }
    });

    /// <summary>How many times a control's <see cref="Build"/> failed and the fallback was shown (diagnostics, tests).</summary>
    public static int RenderFailures { get; private set; }

    /// <summary>What a control shows when its <see cref="Build"/> failed: one quiet line, never the half-built tree.</summary>
    private TextBlock Fallback() => new()
    {
        Text = Strings.Get("RenderFailed"),
        FontSize = D1VTypography.Caption,
        FontFamily = D1VTypography.Text,
        Foreground = Palette.TertiaryText,
        TextWrapping = TextWrapping.Wrap,
    };

    /// <summary>Rebuilds once on the next dispatcher turn, however many properties change before it.</summary>
    protected void Invalidate()
    {
        if (Content is null)
        {
            // Not built yet: build right away so the first measure sees content (virtualizing lists).
            Rebuild();
            return;
        }
        if (_pending) return;
        _pending = true;
        if (DispatcherQueue is { } queue) queue.TryEnqueue(() => { if (_pending) Rebuild(); });
        else Rebuild();
    }

    private void RebuildIfThemeChanged()
    {
        if (Content is not null && (_builtTheme != ActualTheme || _builtContrast != SystemTheme.IsHighContrast)) Rebuild();
    }

    /// <summary>Registers a dependency property whose change invalidates the owning control.</summary>
    protected static DependencyProperty Register<TOwner, TValue>(string name, TValue defaultValue = default!)
        where TOwner : D1VControl =>
        DependencyProperty.Register(name, PropertyType(typeof(TValue)), typeof(TOwner),
            new PropertyMetadata(defaultValue, (d, _) => ((D1VControl)d).Invalidate()));

    /// <summary>WinRT-friendly property type: primitives and strings as themselves, .NET types as object.</summary>
    internal static Type PropertyType(Type type)
    {
        var underlying = Nullable.GetUnderlyingType(type);
        if (underlying is not null) return typeof(object);
        return type.IsPrimitive || type == typeof(string) ? type : typeof(object);
    }
}
