using D1V.Controls;
using D1V.Core.Localization;
using D1V.Core.Workbench;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Workbench.Conversation;

/// <summary>"3 files went back", with the files, the reasons and Undo folded under it (FilesRestoredRow).</summary>
internal sealed class FilesRestoredRowElement : RowElement
{
    private readonly Expander _expander = new() { HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch };
    private readonly StackPanel _body = new() { Spacing = 8 };

    public FilesRestoredRowElement(ConversationTranscriptView owner) : base(owner)
    {
        _expander.Content = _body;
        SetBody(_expander);
    }

    public override string? CopyText => Row is FilesRestoredRow row ? FileRestoreText.Done(row.Restored.Report) : null;

    protected override string SpokenName(ConversationRow row) => FileRestoreText.Done(((FilesRestoredRow)row).Restored.Report);

    protected override void Apply(ConversationRow row, ConversationRow? old)
    {
        var restore = (FilesRestoredRow)row;
        if (old is null || old.Key != row.Key) _expander.IsExpanded = false;
        _expander.Header = FileRestoreText.Done(restore.Restored.Report);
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
