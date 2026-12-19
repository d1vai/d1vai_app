using System.Text.RegularExpressions;
using D1V.Core.Demo;
using D1V.Tests.Shared;
using D1V.Workbench.Conversation;
using static D1V.Workbench.Tests.ConversationFixture;

namespace D1V.Workbench.Tests;

/// <summary>
/// Desktop QA, second pass: in a 30-minute soak the app's private bytes grew by ~18 MB a turn and
/// its USER objects by ~5. Every session page shown and left stayed in memory: an ItemsRepeater
/// holds its C# element factory through a COM wrapper the collector cannot see through, and the
/// factory reached the page again (its owner, pooled rows, the panes' Create/Bind delegates), a
/// cycle never collected. A composer replaced before it was ever loaded kept its subscriptions.
/// </summary>
public sealed class PageMemoryTests
{
    private static string Read(params string[] parts) => File.ReadAllText(Path.Combine([SourceTree.Require(), .. parts])).ReplaceLineEndings("\n");

    [Fact]
    public Task ClosingAPageForGoodTellsItsViewOnce() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        var model = await f.OpenAsync(DemoLocalDaemon.DocsSession);
        var raised = 0;
        model.Disposed += () => raised++;
        model.Dispose();
        model.Dispose();
        Assert.Equal(1, raised);
        Assert.False(model.IsAttached);
    });

    [SourceFact]
    public void TheTranscriptsFactoryLetsGoOfThePageWhenItCloses()
    {
        var view = Read("src", "D1V.Workbench", "Conversation", "ConversationTranscriptView.cs");
        Assert.Contains("Model.Disposed += _factory.Release;", view);
        var factory = view[view.IndexOf("internal sealed class RowElementFactory", StringComparison.Ordinal)..];
        Assert.Contains("public void Release()", factory);
        // After Release the factory keeps neither the view nor any row.
        var release = factory[factory.IndexOf("public void Release()", StringComparison.Ordinal)..];
        release = release[..release.IndexOf("\n    }\n", StringComparison.Ordinal)];
        Assert.Contains("Realized.Clear();", release);
        Assert.Contains("_pools.Clear();", release);
        Assert.Contains("_owner = null;", release);
        Assert.Contains("Unbind()", release);
    }

    [SourceFact]
    public void TheComposerSubscribesOnlyWhileLoaded()
    {
        var composer = Read("src", "D1V.Workbench", "Composer", "ConversationComposerView.cs");
        var ctor = composer[composer.IndexOf("public ConversationComposerView(", StringComparison.Ordinal)..];
        ctor = ctor[..ctor.IndexOf("\n    }\n", StringComparison.Ordinal)];
        foreach (var subscription in new[] { "_state.PropertyChanged += OnStateChanged;", "_store.PropertyChanged += OnStoreChanged;", "NewSessionDrafts.Waiting += waiting;" })
        {
            // Exactly once, and inside a Loaded handler.
            Assert.Single(Regex.Matches(ctor, Regex.Escape(subscription)));
            var at = ctor.IndexOf(subscription, StringComparison.Ordinal);
            var loaded = ctor.LastIndexOf("Loaded += ", at, StringComparison.Ordinal);
            var unloaded = ctor.LastIndexOf("Unloaded += ", at, StringComparison.Ordinal);
            Assert.True(loaded >= 0 && loaded > unloaded, subscription);
        }
    }

    [SourceFact]
    public void ListFactoriesReachTheirPanesOnlyWeakly()
    {
        var panes = Read("src", "D1V.Workbench", "Inspector", "InspectorPanes.cs");
        // No method groups of the pane (which capture it strongly) handed to a VirtualList.
        Assert.DoesNotMatch(@"new VirtualList\([^;]*,\s*Create,\s*Bind,", panes);
        Assert.DoesNotMatch(@"private readonly (ChangesPane|FilesPane) _owner;", panes);
        var diff = Read("src", "D1V.Controls", "Diff", "DiffView.cs");
        var factory = diff[diff.IndexOf("internal sealed class DiffRowFactory", StringComparison.Ordinal)..];
        factory = factory[..factory.IndexOf("\n}\n", StringComparison.Ordinal)];
        Assert.Contains("WeakReference<DiffView>", factory);
        Assert.DoesNotContain("new DiffRow(metrics, palette, owner)", factory);
    }
}
