using System.Collections.ObjectModel;

namespace D1V.Workbench.Conversation;

/// <summary>
/// A place in the list that keeps its identity while its row changes. The view binds an element
/// to a slot and updates it in place on <see cref="Changed"/> (streaming text appends instead of
/// rebuilding), so the list only sees inserts and removes, never a replace per delta.
/// </summary>
public sealed class RowSlot
{
    public RowSlot(ConversationRow row) => Row = row;

    public string Key => Row.Key;
    public ConversationRow Row { get; private set; }

    /// <summary>Raised with the previous row after <see cref="Row"/> changed.</summary>
    public event Action<RowSlot, ConversationRow>? Changed;

    internal bool Update(ConversationRow row)
    {
        if (Equals(Row, row)) return false;
        var old = Row;
        Row = row;
        Changed?.Invoke(this, old);
        return true;
    }
}

/// <summary>Applies a new row list to the slots with the fewest collection changes.</summary>
public static class RowDiff
{
    public readonly record struct Result(int Inserted, int Removed, int Updated);

    public static Result Apply(ObservableCollection<RowSlot> slots, IReadOnlyList<ConversationRow> rows, int start = 0)
    {
        int inserted = 0, removed = 0, updated = 0;
        var wanted = new HashSet<string>(rows.Count, StringComparer.Ordinal);
        foreach (var row in rows) wanted.Add(row.Key);

        // Rows that went (a rewind, a pending message taken, live text that became a row).
        for (var i = slots.Count - 1; i >= start; i--)
        {
            if (wanted.Contains(slots[i].Key)) continue;
            slots.RemoveAt(i);
            removed++;
        }

        for (var r = 0; r < rows.Count; r++)
        {
            var index = start + r;
            var row = rows[r];
            if (index < slots.Count && slots[index].Key == row.Key)
            {
                if (slots[index].Update(row)) updated++;
                continue;
            }
            // Moved (rare): take the slot from where it is.
            var found = -1;
            for (var j = index + 1; j < slots.Count; j++)
                if (slots[j].Key == row.Key) { found = j; break; }
            if (found >= 0)
            {
                var slot = slots[found];
                slots.RemoveAt(found);
                slots.Insert(index, slot);
                if (slot.Update(row)) updated++;
                continue;
            }
            slots.Insert(index, new RowSlot(row));
            inserted++;
        }
        return new Result(inserted, removed, updated);
    }
}
