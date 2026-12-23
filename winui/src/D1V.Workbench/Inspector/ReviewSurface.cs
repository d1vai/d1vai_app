using D1V.Controls;
using D1V.Controls.Diff;
using D1V.Controls.Text;
using D1V.Controls.Theme;
using D1V.Core.Protocol;
using D1V.Workbench.Common;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;

namespace D1V.Workbench.Inspector;

/// <summary>One native selection across wrapped source lines. Reuse the virtual diff for large edits.</summary>
internal static class ReviewSurface
{
    internal static FrameworkElement Create(WorkbenchServices services, string session, string path, string source, bool diff)
    {
        var p = Ui.Palette;
        var add = new Button { Content = ViewStrings.T("Review_Add"), Visibility = Visibility.Collapsed,
            HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(6) };
        string location = "", quote = "";
        void Select(string where, string text)
        {
            if (string.IsNullOrEmpty(text)) return;
            location = where;
            quote = text;
            add.Visibility = Visibility.Visible;
        }
        add.Click += (_, _) => AsyncHandler.Run(async () =>
        {
            var selected = quote;
            var lines = location;
            var input = new TextBox { PlaceholderText = ViewStrings.T("Review_Prompt"), TextWrapping = TextWrapping.Wrap,
                AcceptsReturn = true, MinHeight = 72, MaxHeight = 180 };
            var dialog = new ContentDialog { Title = Path.GetFileName(path) + "  # " + lines, Content = input,
                XamlRoot = add.XamlRoot, RequestedTheme = add.ActualTheme, PrimaryButtonText = ViewStrings.T("Common_Send"),
                CloseButtonText = ViewStrings.T("Common_Cancel"), IsPrimaryButtonEnabled = false };
            input.TextChanged += (_, _) => dialog.IsPrimaryButtonEnabled = !string.IsNullOrWhiteSpace(input.Text);
            dialog.PrimaryButtonClick += (_, args) => AsyncHandler.Run(async () =>
            {
                var wait = args.GetDeferral();
                try
                {
                    var message = $"{path} #{lines}\n{input.Text}\n\n> " + selected.Replace("\n", "\n> ");
                    await services.Store.SendMessageAsync(new LocalSessionsSendParams(session, message));
                    add.Visibility = Visibility.Collapsed;
                }
                catch (Exception e) { args.Cancel = true; dialog.Title = e.Message; }
                finally { wait.Complete(); }
            });
            await UI.ShowDialogAsync(dialog);
        });
        if (diff && source.Length > SyntaxTokenizer.MaxLength)
        {
            var large = new DiffView { IsCompact = true, MaxViewHeight = 420, DiffText = source, OnSelection = Select };
            return Ui.Rows("Auto,Auto", large, add);
        }
        var rows = diff ? UnifiedDiff.Parse(source).Lines.Where(l => l.Kind != DiffLineKind.Header).ToList() : null;
        var text = rows is null ? source.Replace("\r\n", "\n") : string.Join("\n", rows.Select(r =>
            $"{r.OldNumber,4} {r.NewNumber,4}  {r.RawText}"));
        var block = Ui.Text(text, 12, p.Text, wrap: true, mono: true, selectable: true);
        block.VerticalAlignment = VerticalAlignment.Top;
        block.LineHeight = 20;
        if (rows != null)
        {
            var start = 0;
            var highlights = new Dictionary<DiffLineKind, TextHighlighter>();
            // A highlighter without a foreground paints its text black (unreadable in dark mode).
            var addedWords = new TextHighlighter { Foreground = p.Text, Background = p.DiffAddedHighlight };
            var removedWords = new TextHighlighter { Foreground = p.Text, Background = p.DiffRemovedHighlight };
            foreach (var line in rows)
            {
                var brush = line.Kind switch { DiffLineKind.Added => p.DiffAddedBackground,
                    DiffLineKind.Removed => p.DiffRemovedBackground, DiffLineKind.Hunk => p.DiffHunkBackground, _ => null };
                var end = text.IndexOf('\n', start);
                if (end < 0) end = text.Length;
                if (brush != null)
                {
                    if (!highlights.TryGetValue(line.Kind, out var h))
                    {
                        h = new TextHighlighter { Foreground = p.Text, Background = brush };
                        highlights[line.Kind] = h;
                        block.TextHighlighters.Add(h);
                    }
                    h.Ranges.Add(new TextRange(start, end - start));
                    var words = line.Kind == DiffLineKind.Added ? addedWords : removedWords;
                    foreach (var span in line.Highlights)
                        words.Ranges.Add(new TextRange(end - line.Text.Length + span.Start, span.Length));
                }
                start = end + 1;
            }
            if (addedWords.Ranges.Count != 0) block.TextHighlighters.Add(addedWords);
            if (removedWords.Ranges.Count != 0) block.TextHighlighters.Add(removedWords);
        }
        else
        {
            var ext = Path.GetExtension(path);
            foreach (var group in SyntaxTokenizer.Tokenize(text, ext.Length == 0 ? Path.GetFileName(path) : ext).GroupBy(t => t.Kind))
            {
                var h = new TextHighlighter { Foreground = p.Syntax(group.Key) };
                foreach (var token in group) h.Ranges.Add(new TextRange(token.Start, token.Length));
                block.TextHighlighters.Add(h);
            }
        }
        block.SelectionChanged += (_, _) =>
        {
            string value = block.SelectedText;
            if (value.Length == 0)
            {
                if (block.FocusState != FocusState.Unfocused) add.Visibility = Visibility.Collapsed;
                return;
            }
            int offset = Math.Clamp(block.SelectionStart.Offset - block.ContentStart.Offset, 0, text.Length);
            int first = text.AsSpan(0, offset).Count('\n');
            int last = first + value.TrimEnd('\r','\n').AsSpan().Count('\n');
            string Line(int i) => rows == null || i >= rows.Count ? (i + 1).ToString() :
                rows[i].NewNumber is int n ? "+" + n : rows[i].OldNumber is int o ? "-" + o : "@@";
            Select(first == last ? Line(first) : Line(first) + "–" + Line(last), value);
        };
        var scroll = new ScrollViewer { Content = block, Padding = new Thickness(8),
            HorizontalScrollMode = ScrollMode.Disabled, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        if (diff) scroll.MaxHeight = 420;
        var grid = Ui.Rows(diff ? "Auto,Auto" : "*,Auto", scroll, add);
        grid.Background = p.CodeBackground;
        grid.CornerRadius = new CornerRadius(8);
        return grid;
    }
}
