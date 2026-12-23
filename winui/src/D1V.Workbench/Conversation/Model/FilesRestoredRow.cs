using D1V.Core.Protocol;
using D1V.Core.Transcript;

namespace D1V.Workbench.Conversation;

/// <summary>Files were taken back: one quiet line; the files, the reasons and Undo fold out.</summary>
/// <param name="Folder">The session's folder, which file paths are shown relative to.</param>
public sealed record FilesRestoredRow(string Key, LocalTranscriptItem Item, LocalFilesRestored Restored, string? Folder, bool CanUndo)
    : ConversationRow(Key)
{
    public override long? Seq => Item.Seq;
}
