using D1V.Controls;
using D1V.Controls.Theme;
using D1V.Core.Localization;
using D1V.Core.Workbench;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Workbench.Conversation;

/// <summary>"3 files went back", with the files, the reasons and Undo folded under it (FilesRestoredRow).</summary>
internal sealed class FilesRestoredRowElement : RowElement
{
    private readonly TextBlock _title;
    private readonly FontIcon _chevron;
    private readonly Button _toggle;
    private readonly StackPanel _body = new() { Spacing = 8, Margin = new Thickness(12, 0, 12, 12), Visibility = Visibility.Collapsed };
    private bool _open;

    public FilesRestoredRowElement(ConversationTranscriptView owner) : base(owner)
    {
        // The same card as a background task's result, not the system's Expander.
        var p = Palette;
        _title = UI.Text("", D1VTypography.Caption, p.SecondaryText, D1VTypography.Medium);
        _chevron = UI.Chevron(p, false);
        _toggle = Disclosure.Mark(UI.Ghost(UI.Columns("auto,*,auto", 8, UI.Icon(Glyph.Undo, 12, p.SecondaryText), _title, _chevron), p,
            (_, _) => Open(!_open), minHeight: 32));
        _toggle.HorizontalAlignment = HorizontalAlignment.Stretch;
        _toggle.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        _toggle.Padding = new Thickness(12, 6, 12, 6);
        SetBody(new Border
        {
            Child = UI.Column(0, _toggle, _body),
            Background = p.Surface,
            BorderBrush = p.Divider,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
        });
    }

    private void Open(bool open)
    {
        _open = open;
        _body.Visibility = open ? Visibility.Visible : Visibility.Collapsed;
        _chevron.Glyph = open ? Glyph.ChevronDown : Glyph.ChevronRight;
        AutomationProperties.SetItemStatus(_toggle, D1V.Controls.Strings.Get(open ? "Expanded" : "Collapsed"));
    }

    public override string? CopyText => Row is FilesRestoredRow row ? FileRestoreText.Done(row.Restored.Report) : null;

    protected override string SpokenName(ConversationRow row) => FileRestoreText.Done(((FilesRestoredRow)row).Restored.Report);

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        var restore = (FilesRestoredRow)row;
        if (old is null || old.Key != row.Key) Open(false);
        var title = FileRestoreText.Done(restore.Restored.Report);
        _title.Text = title;
        ToolTipService.SetToolTip(_toggle, title);
        AutomationProperties.SetName(_toggle, title);
        _body.Children.Clear();
        _body.Children.Add(FileRestoreList.Create(restore.Restored.Report, restore.Folder));
        if (!restore.CanUndo) return;
        var undo = new Button { Content = L.T("Undo File Restore") };
        ToolTipService.SetToolTip(undo, L.T("Puts the files back as they were just before. Files changed since then are left alone. The conversation stays as it is."));
        var seq = restore.Item.Seq;
        undo.Click += (_, _) => D1V.Controls.AsyncHandler.Run(async () =>
        {
            undo.IsEnabled = false;
            try { await Model.UndoFileRestoreAsync(seq); }
            finally { undo.IsEnabled = true; }
        });
        _body.Children.Add(undo);
    }
}
