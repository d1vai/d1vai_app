using D1V.App.Services;
using D1V.Platform.Daemon;
using D1V.Platform.Diagnostics;
using D1V.Platform.Settings;
using D1V.Platform.Shell;
using D1V.Platform.Update;
using D1V.Workbench.Common;
using D1V.Workbench.Settings;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.ApplicationModel.DataTransfer;

namespace D1V.App.Settings;

/// <summary>Settings → About: version and signature, daemon version, updates, diagnostics, notices.</summary>
public sealed partial class SettingsWindow
{
    private UIElement ReleaseAbout()
    {
        var identity = AppServices.Get<IAppIdentity>();
        var build = BuildInfo.Current;
        var signature = BuildInfo.ExecutableSignature;
        var mode = Loc.Get(identity.IsPackaged ? "About_Packaged" : "About_Unpackaged");
        var signed = signature.IsValid ? "" : $" · {Loc.Get("About_Unsigned")}";
        var versionText = $"D1V {build.DisplayVersion} · {mode} · {build.Architecture}{signed}";
        if (build.Commit is { Length: >= 7 } commit) versionText += $" · {commit[..7]}";

        var daemon = AppServices.Get<IDaemonService>();
        var daemonText = new TextBlock { Text = DaemonLine(daemon.State), TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, MaxWidth = 380 };

        var cards = new List<UIElement>
        {
            Card("About_Version", null, new TextBlock { Text = versionText, IsTextSelectionEnabled = true, TextWrapping = TextWrapping.Wrap, MaxWidth = 420 }, "\uE946"),
            Card("About_Daemon", null, daemonText, "\uE950"),
        };
        cards.AddRange(identity.IsPackaged ? PackagedUpdateCards() : InstallerUpdateCards());

        var logs = new WrapRow();
        logs.Children.Add(LinkButton("About_OpenLogs", () => OpenFolder(AppLog.Directory)));
        logs.Children.Add(LinkButton("About_Daemon", () => OpenFolder(Path.GetDirectoryName(AppServices.Get<DaemonOptions>().LogPath)!)));
        var copy = new Button { Content = Loc.Get("About_CopyDiagnostics") };
        copy.Click += (_, _) => D1V.Controls.AsyncHandler.Run(async () =>
        {
            var state = daemon.State;
            var lines = new List<string> { DaemonLine(state), $"Daemon status: {state.Status}" };
            var text = await Task.Run(() => DiagnosticsReport.Build(DiagnosticsReport.Collect(AppServices.Get<DaemonOptions>().LogPath, lines,
                $"{AppServices.Updates.Status.Phase}, automatic checks {(AppServices.Updates.Preferences.AutomaticChecks ? "on" : "off")}")));
            var package = new DataPackage();
            package.SetText(text);
            Clipboard.SetContent(package);
            copy.Content = Loc.Get("About_Copied");
        });
        logs.Children.Add(copy);
        cards.Add(Section("About_Diagnostics"));
        cards.Add(Card("About_Diagnostics", "About_DiagnosticsDescription", logs, "\uEBE8"));

        var notices = Path.Combine(AppContext.BaseDirectory, "THIRD-PARTY-NOTICES.txt");
        if (File.Exists(notices)) cards.Add(Card("About_Notices", null, LinkButton("Common_Open", () => AppServices.Get<IShellLauncher>().Open(notices)), "\uE8A5"));
        cards.Add(Card("About_DataFolder", null, LinkButton("Common_Open", () => OpenFolder(AppPaths.AppDataRoot())), "\uE8B7"));
        cards.Add(Card("About_Website", null, LinkButton("Common_Open", () => AppServices.Get<IShellLauncher>().Open("https://d1v.ai/")), "\uE774"));
        return Group(cards.ToArray());
    }

    private static void OpenFolder(string folder)
    {
        Directory.CreateDirectory(folder);
        AppServices.Get<IShellLauncher>().RevealInExplorer(folder, select: false);
    }

    /// <summary>The daemon's state, and its version from <c>hello</c> once connected.</summary>
    private static string DaemonLine(DaemonState state)
    {
        string? version = null;
        try { version = AppServices.Get<WorkbenchServices>().Store.Connection.DaemonVersion; } catch (Exception) { }
        var text = state.Status switch
        {
            DaemonStatus.Running => Loc.Format("Daemon_RunningAt", state.Endpoint?.ToString() ?? ""),
            DaemonStatus.Starting => Loc.Get("Daemon_Connecting"),
            DaemonStatus.NotInstalled => Loc.Get("Daemon_NotInstalled"),
            DaemonStatus.Failed => Loc.Format("Daemon_Failed", state.Error ?? ""),
            _ => Loc.Get("Daemon_Disconnected"),
        };
        return version is { Length: > 0 } ? $"d1vd {version} · {text}" : text;
    }

    private IEnumerable<UIElement> PackagedUpdateCards()
    {
        var updateButton = LinkButton("Update_Check", async () =>
        {
            var info = await AppServices.Get<D1V.Platform.SystemServices.IUpdateService>().CheckAsync();
            await D1V.Controls.UI.ShowDialogAsync(new ContentDialog
            {
                XamlRoot = _root.XamlRoot, RequestedTheme = _root.ActualTheme, CloseButtonText = Loc.Get("Common_OK"),
                Title = info is null ? Loc.Get("Update_None") : Loc.Format("Update_Available", info.Version),
            });
        });
        yield return Card("About_Updates", "Update_DescriptionPackaged", updateButton, "\uE895");
    }

    /// <summary>"Update available → Install and restart", plus the opt-out. Off when the build has no feed.</summary>
    private IEnumerable<UIElement> InstallerUpdateCards()
    {
        var updates = AppServices.Updates;
        if (!updates.IsConfigured)
        {
            yield return Card("About_Updates", "Update_NotConfigured", null, "\uE895");
            yield break;
        }

        var status = new TextBlock { TextWrapping = TextWrapping.Wrap, MaxWidth = 260, Padding = new Thickness(0, 6, 0, 0) };
        var action = new Button();
        var skip = new HyperlinkButton { Content = Loc.Get("Update_Skip") };
        var notes = new HyperlinkButton { Content = Loc.Get("Update_ReleaseNotes") };
        var row = new WrapRow();
        row.Children.Add(status);
        row.Children.Add(notes);
        row.Children.Add(skip);
        row.Children.Add(action);

        void Refresh()
        {
            var s = updates.Status;
            notes.Visibility = s.Offer?.NotesUrl is not null ? Visibility.Visible : Visibility.Collapsed;
            skip.Visibility = s.Phase == UpdatePhase.Available && s.Offer is { IsMandatory: false } ? Visibility.Visible : Visibility.Collapsed;
            action.IsEnabled = s.Phase is not (UpdatePhase.Checking or UpdatePhase.Downloading or UpdatePhase.Installing);
            (status.Text, action.Content) = s.Phase switch
            {
                UpdatePhase.Checking => (Loc.Get("Update_Checking"), Loc.Get("Update_Check")),
                UpdatePhase.Available or UpdatePhase.ReadyToInstall => (Loc.Format("Update_Available", s.Offer!.Version), Loc.Get("Update_InstallRestart")),
                UpdatePhase.Downloading => (Loc.Format("Update_Downloading", (int)(s.Progress * 100)), Loc.Get("Update_InstallRestart")),
                UpdatePhase.Installing => (Loc.Get("Update_InstallRestart"), Loc.Get("Update_InstallRestart")),
                UpdatePhase.UpToDate => (Loc.Get("Update_None"), Loc.Get("Update_Check")),
                UpdatePhase.Failed => (Loc.Format("Update_Failed", s.Error ?? ""), Loc.Get("Update_Check")),
                _ => ("", Loc.Get("Update_Check")),
            };
            if (s.Phase is UpdatePhase.Available or UpdatePhase.ReadyToInstall)
                status.Text += string.Concat(s.Offer!.Notes.For(Loc.Get("Update_TourLanguage") == "zh").Select(line => "\n• " + line));
        }

        void OnStatus(UpdateStatus _) => DispatcherQueue.TryEnqueue(Refresh);
        updates.StatusChanged += OnStatus;
        row.Unloaded += (_, _) => updates.StatusChanged -= OnStatus;
        notes.Click += (_, _) => { if (updates.Status.Offer?.NotesUrl is { } url) AppServices.Get<IShellLauncher>().Open(url.ToString()); };
        skip.Click += (_, _) => { if (updates.Status.Offer is { } offer) updates.Skip(offer); };
        action.Click += (_, _) => D1V.Controls.AsyncHandler.Run(async () =>
        {
            var s = updates.Status;
            if (s.Phase is not (UpdatePhase.Available or UpdatePhase.ReadyToInstall) || s.Offer is not { } offer)
            {
                await updates.CheckForUpdateAsync(userInitiated: true);
                return;
            }
            try
            {
                if (s.Phase == UpdatePhase.Available) await updates.DownloadAsync(offer);
            }
            catch (Exception) { return; } // shown through the status
            await updates.InstallAndRestartAsync(AppServices.CurrentWork, ConfirmStopWorkAsync, () => App.Current?.Exit());
        });
        Refresh();

        yield return Card("About_Updates", "Update_DescriptionInstaller", row, "\uE895");
        var auto = new ToggleSwitch { IsOn = updates.Preferences.AutomaticChecks, OnContent = Loc.Get("Common_On"), OffContent = Loc.Get("Common_Off"), MinWidth = 0 };
        auto.Toggled += (_, _) => updates.SetAutomaticChecks(auto.IsOn);
        yield return Card("Update_Automatic", null, auto, "\uE895");
    }

    /// <summary>Asked before an update stops running sessions or background tasks (as the Mac asks before replacing a busy app).</summary>
    private async Task<bool> ConfirmStopWorkAsync(BusyState work)
    {
        var dialog = new ContentDialog
        {
            XamlRoot = _root.XamlRoot, RequestedTheme = _root.ActualTheme,
            Title = Loc.Get("Update_BusyTitle"),
            Content = new TextBlock { Text = work.Unknown ? Loc.Get("Update_Unknown") : Loc.Format("Update_BusyMessage", work.RunningSessions, work.BackgroundTasks), TextWrapping = TextWrapping.Wrap },
            PrimaryButtonText = Loc.Get("Update_InstallAnyway"),
            CloseButtonText = Loc.Get("Update_Later"),
            DefaultButton = ContentDialogButton.Close,
        };
        return await D1V.Controls.UI.ShowDialogAsync(dialog) == ContentDialogResult.Primary;
    }
}
