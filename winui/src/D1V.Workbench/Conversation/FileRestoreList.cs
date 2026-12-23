using D1V.Controls;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Workbench;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Workbench.Conversation;

/// <summary>
/// The files of a restore with what happens to each, those left alone with the reason, and the notice
/// about commands whose changes are not recorded.
/// </summary>
internal static class FileRestoreList
{
    public static StackPanel Create(LocalFileRestoreReport report, string? folder)
    {
        var rows = new StackPanel { Spacing = 6 };
        foreach (var file in report.Files) rows.Children.Add(Row(file.Path, folder, FileRestoreText.Action(file.Action)));
        foreach (var skip in report.Skipped) rows.Children.Add(Row(skip.Path, folder, FileRestoreText.Reason(skip)));
        var panel = new StackPanel { Spacing = 8 };
        if (rows.Children.Count > 0) panel.Children.Add(new ScrollViewer { Content = rows, MaxHeight = 180 });
        if (FileRestoreText.Unrecorded(report) is { } notice) panel.Children.Add(new TextBlock { Text = notice, TextWrapping = TextWrapping.Wrap, Opacity = 0.75, FontSize = 12 });
        return panel;
    }

    private static FrameworkElement Row(string path, string? folder, string note)
    {
        var name = new TextBlock { Text = FileRestoreText.Shown(path, folder), TextTrimming = TextTrimming.CharacterEllipsis };
        ToolTipService.SetToolTip(name, path);
        var row = new StackPanel { Children = { name, new TextBlock { Text = note, Opacity = 0.65, FontSize = 12, TextWrapping = TextWrapping.Wrap } } };
        AutomationProperties.SetName(row, path + ", " + note);
        return row;
    }
}
