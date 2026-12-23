using D1V.Controls;
using D1V.Core.Agents;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Workbench.Common;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Workbench.Composer;

/// <summary>Above the composer, when the session's agent cannot answer until the user signs in.</summary>
internal sealed partial class AgentSignInPrompt : UserControl
{
    public AgentSignInPrompt(LocalAgentStore store, Func<LocalSessionInfo?> session)
    {
        var center = AgentUsageCenter.For(store);
        var button = new HyperlinkButton { FontSize = 12, Padding = new Thickness(6, 2, 6, 2) };
        LocalAgentUsage.Provider? agent = null;
        var running = false;
        Content = button;
        Visibility = Visibility.Collapsed;
        button.Click += (_, _) =>
        {
            if (agent is { } a && AgentLogins.Parse(a.Id) is { } login) center.SignInFromElsewhere(login, installing: !a.IsInstalled);
        };

        void Update()
        {
            var current = session();
            agent = center.Providers.FirstOrDefault(a => "agent:" + a.Id == current?.Provider && a.RequiresSignIn);
            Visibility = agent is null ? Visibility.Collapsed : Visibility.Visible;
            if (agent is not null) button.Content = ViewStrings.TF("Agent_SignInTo", agent.Name);
        }

        Action changed = Update;
        System.ComponentModel.PropertyChangedEventHandler stored = (_, e) =>
        {
            if (e.PropertyName is not (nameof(LocalAgentStore.Sessions) or nameof(LocalAgentStore.Connection))) return;
            var current = session();
            var now = current?.State == LocalSessionState.Running;
            // A turn may have ended because the sign-in expired.
            if (running && !now && current?.Provider?.StartsWith("agent:", StringComparison.Ordinal) == true)
                AsyncHandler.Run(() => center.RefreshAsync());
            running = now;
            Update();
        };
        Loaded += (_, _) =>
        {
            center.Changed += changed;
            store.PropertyChanged += stored;
            running = session()?.State == LocalSessionState.Running;
            Update();
            if (session()?.Provider?.StartsWith("agent:", StringComparison.Ordinal) == true)
                AsyncHandler.Run(() => center.RefreshIfOlderAsync(TimeSpan.FromSeconds(45)));
        };
        Unloaded += (_, _) =>
        {
            center.Changed -= changed;
            store.PropertyChanged -= stored;
        };
    }
}
