using D1V.Controls;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Workbench;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Workbench.Conversation;

/// <summary>
/// The confirmation before going back to a message: what goes back, what happens to each file, and what
/// cannot be taken back (RewindSheet).
/// </summary>
internal sealed class RewindDialog : ContentDialog
{
    private readonly StackPanel _content = new() { Spacing = 14, MinWidth = 420 };
    private readonly string? _folder;
    private RewindOptions _options;

    public LocalRewindScope Scope { get; private set; } = LocalRewindScope.Conversation;

    public RewindDialog(RewindPurpose purpose, string? folder, bool restoresFiles, Task<RewindFiles> files)
    {
        _folder = folder;
        _options = new RewindOptions(purpose, files.IsCompletedSuccessfully ? files.Result
            : restoresFiles ? new RewindFiles.Checking() : new RewindFiles.Unsupported());
        Title = L.T("Rewind to before this message?");
        PrimaryButtonText = L.T("Rewind");
        CloseButtonText = ConversationStrings.Get("Cancel");
        DefaultButton = ContentDialogButton.Primary;
        Content = new ScrollViewer { Content = _content, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        Build();
        if (!files.IsCompletedSuccessfully) _ = FillAsync(files);
    }

    private async Task FillAsync(Task<RewindFiles> files)
    {
        try { _options = _options with { Files = await files }; }
        catch (Exception error) { _options = _options with { Files = new RewindFiles.Failed(error.Message) }; }
        Build();
    }

    private void Build()
    {
        _content.Children.Clear();
        if (_options.Scopes.Count > 1)
        {
            var choices = new StackPanel { Spacing = 4 };
            foreach (var scope in _options.Scopes)
            {
                var button = new RadioButton
                {
                    GroupName = "rewindScope",
                    IsChecked = scope == Scope,
                    IsEnabled = _options.IsAvailable(scope),
                    Content = new StackPanel
                    {
                        Children =
                        {
                            new TextBlock { Text = RewindOptions.Title(scope) },
                            new TextBlock { Text = _options.Detail(scope), TextWrapping = TextWrapping.Wrap, Opacity = 0.65, FontSize = 12 },
                        },
                    },
                };
                AutomationProperties.SetName(button, RewindOptions.Title(scope) + ". " + _options.Detail(scope));
                button.Checked += (_, _) => { Scope = scope; IsPrimaryButtonEnabled = _options.IsAvailable(Scope); };
                choices.Children.Add(button);
            }
            _content.Children.Add(choices);
        }
        else
        {
            _content.Children.Add(Note(_options.Detail(LocalRewindScope.Conversation)));
            _content.Children.Add(Note(L.T("This version of the local agent cannot restore files.")));
        }
        if (_options.FilesUnavailable is { } unavailable) _content.Children.Add(Note(unavailable));
        if (_options.Report is { } report)
        {
            var summary = FileRestoreText.Planned(report);
            if (summary.Length > 0) _content.Children.Add(new TextBlock { Text = summary, TextWrapping = TextWrapping.Wrap });
            _content.Children.Add(FileRestoreList.Create(report, _folder));
        }
        IsPrimaryButtonEnabled = _options.IsAvailable(Scope);
    }

    private static TextBlock Note(string text) => new() { Text = text, TextWrapping = TextWrapping.Wrap, Opacity = 0.75 };
}
