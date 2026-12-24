namespace D1V.Workbench.NewSession;

/// <summary>Kinds of note under the New Session composer, most pressing first.</summary>
public enum NoteKind { Error, Progress, Warning, Info }

public sealed record NoteAction(string Label, Action Run);

public sealed record PageNote(NoteKind Kind, string Text, params NoteAction[] Actions);

/// <summary>Only the most relevant notes show: up to two that need attention, else one for information.</summary>
public static class PageNotes
{
    public static IReadOnlyList<PageNote> Pick(IReadOnlyList<PageNote> notes)
    {
        var pressing = notes.Where(n => n.Kind != NoteKind.Info).OrderBy(n => n.Kind).Take(2).ToList();
        return pressing.Count > 0 ? pressing : notes.Take(1).ToList();
    }
}
