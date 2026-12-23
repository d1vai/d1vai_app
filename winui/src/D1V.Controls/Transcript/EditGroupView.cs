using D1V.Controls.Theme;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace D1V.Controls;

/// <summary>
/// Consecutive file edits in one card. Closed, it shows the latest file, how many edits there
/// were and the lines they changed; open, every edit with its diff. The card stays the same one
/// while edits are added, so a run of them does not push the page down.
/// </summary>
public sealed class EditGroupView : D1VControl
{
    public static readonly DependencyProperty GroupProperty = Register<EditGroupView, EditGroupData?>(nameof(Group));
    public static readonly DependencyProperty IsExpandedProperty = Register<EditGroupView, bool>(nameof(IsExpanded), false);

    private readonly HashSet<string> _expandedEdits = new(StringComparer.Ordinal);

    public EditGroupData? Group { get => (EditGroupData?)GetValue(GroupProperty); set => SetValue(GroupProperty, value); }
    public bool IsExpanded { get => (bool)GetValue(IsExpandedProperty); set => SetValue(IsExpandedProperty, value); }

    protected override UIElement Build()
    {
        var p = Palette;
        if (Group is not { Edits.Count: > 0 } group) return new Border();
        var latest = group.Edits[^1];
        var title = UI.Text(latest.Title, D1VTypography.Caption, p.Text, D1VTypography.Medium);
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        var count = group.CountLabel is { } c ? UI.Text(c, D1VTypography.Caption, p.TertiaryText) : null;
        var failed = group.FailedLabel is { } f ? UI.Text(f, D1VTypography.Caption, p.Failure) : null;
        var header = UI.Columns("14,*,auto,auto,auto,auto", 8, Status(latest, p), title, count, failed, Lines(group.Added, group.Removed, p), UI.Chevron(p, IsExpanded));
        var button = RowButton(header, p, new Thickness(10, 6, 10, 6));
        button.Click += (_, _) => IsExpanded = !IsExpanded;
        AutomationProperties.SetName(button, string.Join(", ", new[] { latest.Title, group.CountLabel, group.FailedLabel }.Where(s => s is not null)));
        AutomationProperties.SetItemStatus(button, Strings.Get(IsExpanded ? "Expanded" : "Collapsed"));
        ToolTipService.SetToolTip(button, latest.Path ?? latest.Title);
        var column = new StackPanel();
        column.Children.Add(button);
        if (IsExpanded)
        {
            column.Children.Add(UI.Divider(p.Divider));
            if (group.Edits.Count == 1) column.Children.Add(Detail(latest, new Thickness(10)));
            else
                foreach (var edit in group.Edits)
                    column.Children.Add(Row(edit, p));
        }
        return new Border
        {
            Child = column,
            Background = p.IsHighContrast ? p.Page : ToolCallRow.Translucent(p.Fill, 0.6),
            CornerRadius = new CornerRadius(8),
            BorderBrush = p.IsHighContrast ? p.Divider : null,
            BorderThickness = new Thickness(p.IsHighContrast ? 1 : 0),
        };
    }

    private UIElement Row(EditData edit, D1VPalette p)
    {
        var expanded = _expandedEdits.Contains(edit.Id);
        var name = UI.Text(edit.Name, D1VTypography.Caption, p.Text);
        var folder = edit.Folder is { } dir ? UI.Text(dir, D1VTypography.Caption, p.TertiaryText) : null;
        if (folder is not null) folder.TextTrimming = TextTrimming.CharacterEllipsis;
        var header = UI.Columns("14,auto,*,auto,auto", 8, Status(edit, p), name, folder, Lines(edit.Added, edit.Removed, p), UI.Chevron(p, expanded));
        var button = RowButton(header, p, new Thickness(10, 5, 10, 5));
        button.Click += (_, _) =>
        {
            if (!_expandedEdits.Add(edit.Id)) _expandedEdits.Remove(edit.Id);
            Rebuild();
        };
        AutomationProperties.SetName(button, edit.Title);
        AutomationProperties.SetItemStatus(button, Strings.Get(expanded ? "Expanded" : "Collapsed"));
        if (edit.Path is not null) ToolTipService.SetToolTip(button, edit.Path);
        var column = new StackPanel();
        column.Children.Add(button);
        if (expanded) column.Children.Add(Detail(edit, new Thickness(10, 0, 10, 8)));
        return column;
    }

    // The diff says it all; without one (or when it failed), what any tool call shows.
    private static FrameworkElement Detail(EditData edit, Thickness margin) =>
        !string.IsNullOrEmpty(edit.Call.Diff) && edit.Call.Status == ToolCallStatus.Succeeded
            ? new Diff.DiffView { DiffText = edit.Call.Diff!, IsCompact = true, Margin = margin }
            : new ToolCallDetail { Call = edit.Call, Margin = margin };

    private static FrameworkElement Status(EditData edit, D1VPalette p) => new Border { Width = 14, Child = StatusGlyphs.ForToolStatus(edit.Call.Status, p) };

    private static FrameworkElement Lines(int added, int removed, D1VPalette p) => UI.Row(5,
        added > 0 ? UI.Text("+" + added, D1VTypography.Caption, p.Success) : null,
        removed > 0 ? UI.Text("\u2212" + removed, D1VTypography.Caption, p.Failure) : null);

    private static Button RowButton(UIElement content, D1VPalette p, Thickness padding)
    {
        var button = new Button
        {
            Content = content,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = padding,
            MinHeight = 30,
            CornerRadius = new CornerRadius(6),
            BorderThickness = new Thickness(0),
        };
        UI.StyleButton(button, p.Transparent, p.Hover, p.Pressed, p.Text);
        return button;
    }
}
