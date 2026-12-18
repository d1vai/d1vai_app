using D1V.Controls.Theme;
using D1V.Core.Composer;
using D1V.Core.Store;
using D1V.Workbench.Composer;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Windows.ApplicationModel.Resources;

namespace D1V.Workbench.Conversation;

/// <summary>
/// Entry points of the conversation page for the shell. <c>IWorkbenchHost.CreateTranscript</c> and
/// <c>CreateComposer</c> (D1V.App) call <see cref="CreateTranscript"/> and <see cref="CreateComposer"/>;
/// a window that shows a whole session can use <see cref="CreatePage"/>.
/// </summary>
public static class ConversationViews
{
    private static bool _initialized;

    /// <summary>
    /// Hooks the page's strings to <c>Strings/&lt;language&gt;/Conversation.resw</c>. Call once on the UI
    /// thread after the language is set (<c>L.Language</c>, <c>D1V.Controls.Strings.Language</c>).
    /// </summary>
    public static void Initialize(string? language = null)
    {
        if (_initialized && language is null) return;
        _initialized = true;
        ResourceManager? manager = null;
        ResourceMap? map = null;
        ResourceContext? context = null;
        try
        {
            manager = new ResourceManager();
            map = manager.MainResourceMap.TryGetSubtree("D1V.Workbench/Conversation") ?? manager.MainResourceMap.TryGetSubtree("Conversation");
            context = manager.CreateResourceContext();
            var lang = language ?? D1V.Controls.Strings.Language ?? (D1V.Core.Localization.L.IsChinese ? "zh-Hans" : null);
            if (lang is not null) context.QualifierValues["Language"] = lang;
        }
        catch (Exception)
        {
            map = null;
        }
        var cache = new Dictionary<string, string?>();
        ConversationStrings.Lookup = map is null || context is null ? null : key =>
        {
            lock (cache)
            {
                if (cache.TryGetValue(key, out var hit)) return hit;
                string? value;
                try { value = map.TryGetValue(key, context)?.ValueAsString; }
                catch (Exception) { value = null; }
                cache[key] = value;
                return value;
            }
        };
    }

    /// <summary>The transcript of <paramref name="sessionId"/>. Dispose its <see cref="ConversationTranscriptView.Model"/> when the session closes for good.</summary>
    public static ConversationTranscriptView CreateTranscript(LocalAgentStore store, string sessionId, ConversationHost? host = null, ComposerCenter? center = null)
    {
        Initialize();
        var model = new ConversationViewModel(store, sessionId, center ?? ComposerCenter.Shared, SystemSpeechOutput.Shared);
        return new ConversationTranscriptView(model, host);
    }

    /// <summary>The composer of <paramref name="sessionId"/>; its draft is kept per session by <see cref="ComposerCenter"/>.</summary>
    public static ConversationComposerView CreateComposer(LocalAgentStore store, string sessionId, ComposerServices? services = null, ComposerCenter? center = null)
    {
        Initialize();
        return new ConversationComposerView(store, sessionId, center ?? ComposerCenter.Shared, services);
    }

    /// <summary>Transcript above composer, as one element.</summary>
    public static ConversationPage CreatePage(LocalAgentStore store, string sessionId, ConversationHost? host = null, ComposerServices? services = null,
        ComposerCenter? center = null) =>
        new(CreateTranscript(store, sessionId, host, center), CreateComposer(store, sessionId, services, center));
}

/// <summary>A session's conversation: the transcript and, under it, the composer.</summary>
public sealed class ConversationPage : UserControl, IDisposable
{
    public ConversationPage(ConversationTranscriptView transcript, ConversationComposerView composer)
    {
        Transcript = transcript;
        Composer = composer;
        var grid = new Grid();
        grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        Grid.SetRow(composer, 1);
        composer.HorizontalAlignment = HorizontalAlignment.Stretch;
        grid.Children.Add(transcript);
        grid.Children.Add(composer);
        Content = grid;
        transcript.ComposerFocusRequested += composer.FocusField;
        ActualThemeChanged += (_, _) => grid.Background = D1VPalette.For(ActualTheme).Page;
        Loaded += (_, _) => grid.Background = D1VPalette.For(ActualTheme).Page;
    }

    public ConversationTranscriptView Transcript { get; }
    public ConversationComposerView Composer { get; }

    public void Dispose() => Transcript.Model.Dispose();
}
