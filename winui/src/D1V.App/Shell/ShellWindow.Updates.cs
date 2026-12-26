using D1V.App.Hosting;
using D1V.App.Services;
using D1V.Platform.Diagnostics;
using D1V.Platform.Settings;
using D1V.Platform.Update;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using System.Text.Json;
using Windows.Media.Core;
using Windows.Media.Playback;

namespace D1V.App.Shell;

public sealed partial class ShellWindow
{
    private bool _waitingForUpdate, _installing;
    private bool _prompting;
    private async Task RequireUpdateAsync()
    {
        if (_prompting || _installing || _waitingForUpdate || Root.XamlRoot is null) return;
        _prompting = true;
        try
        {
            while (AppServices.Updates.Status is { Phase: UpdatePhase.ReadyToInstall, Offer.IsMandatory: true }
                   && !_waitingForUpdate && Root.IsLoaded)
            {
                var dialog = new ContentDialog { XamlRoot = Root.XamlRoot, Title = Loc.Get("Update_Required"),
                    Content = WithNotes(Loc.Get("Update_RequiredBody"), AppServices.Updates.Status.Offer?.Notes ?? UpdateNotes.None), PrimaryButtonText = Loc.Get("Update_Relaunch"),
                    DefaultButton = ContentDialogButton.Primary };
                try
                {
                    if (await dialog.ShowAsync() == ContentDialogResult.Primary) await InstallUpdateAsync();
                }
                catch (System.Runtime.InteropServices.COMException) { await Task.Delay(1000); }
            }
        }
        finally { _prompting = false; }
    }

    private void BindUpdates()
    {
        void Changed(UpdateStatus status) => DispatcherQueue.TryEnqueue(RefreshUpdate);
        void Connected(ConnectionStatus state) => DispatcherQueue.TryEnqueue(ResumeUpdateWhenIdle);
        AppServices.Updates.StatusChanged += Changed;
        _host.Catalog.ConnectionChanged += Connected;
        Root.Loaded += FirstLoad;
        Closed += (_, _) =>
        {
            _waitingForUpdate = false;
            AppServices.Updates.StatusChanged -= Changed;
            _host.Catalog.ConnectionChanged -= Connected;
        };
        void FirstLoad(object sender, RoutedEventArgs args)
        {
            Root.Loaded -= FirstLoad;
            RefreshUpdate();
            // Test builds only take the tour's picture when asked (see Screenshot).
            DispatcherQueue.TryEnqueue(() => _ = ShowReleaseTourAsync(replay: Screenshot.TourPage is not null));
        }
    }

    private void RefreshUpdate()
    {
        var status = AppServices.Updates.Status;
        bool ready = status.Phase == UpdatePhase.ReadyToInstall;
        if (!ready) _waitingForUpdate = false;
        UpdateButton.Visibility = ready ? Visibility.Visible : Visibility.Collapsed;
        UpdateCaption.Text = Loc.Get(_waitingForUpdate ? "Update_Waiting" : "Update_Relaunch");
        UpdateArrow.Glyph = _waitingForUpdate ? "\uE711" : "\uE72A";
        if (ready && status.Offer?.IsMandatory == true) _ = RequireUpdateAsync();
        if (ready) ToolTipService.SetToolTip(UpdateButton, Loc.Format("Update_Available", status.Offer!.Version));
    }

    private void ResumeUpdateWhenIdle()
    {
        if (!_waitingForUpdate || _installing) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_waitingForUpdate && !_installing && _host.Catalog.Connection == ConnectionStatus.Connected
                && !AppServices.CurrentWork().IsBusy) _ = InstallUpdateAsync();
        });
    }

    private void OnUpdateClick(object sender, RoutedEventArgs args)
    {
        if (_waitingForUpdate) { _waitingForUpdate = false; RefreshUpdate(); }
        else _ = OfferUpdateAsync();
    }

    /// <summary>What the update brings, then the user's go-ahead.</summary>
    private async Task OfferUpdateAsync()
    {
        var offer = AppServices.Updates.Status.Offer;
        if (offer is null || offer.Notes.English.Count == 0 || Root.XamlRoot is null) { await InstallUpdateAsync(); return; }
        try
        {
            var dialog = new ContentDialog { XamlRoot = Root.XamlRoot, Title = Loc.Format("Update_Available", offer.Version),
                Content = WithNotes(null, offer.Notes), PrimaryButtonText = Loc.Get("Update_InstallRestart"),
                CloseButtonText = Loc.Get("Update_Later"), DefaultButton = ContentDialogButton.Primary };
            if (await dialog.ShowAsync() == ContentDialogResult.Primary) await InstallUpdateAsync();
        }
        catch (System.Runtime.InteropServices.COMException e) { AppLog.Write($"update dialog: {e.Message}"); }
    }

    private static UIElement WithNotes(string? body, UpdateNotes notes)
    {
        var panel = new StackPanel { Spacing = 8 };
        if (body is not null) panel.Children.Add(new TextBlock { Text = body, TextWrapping = TextWrapping.Wrap });
        foreach (var line in notes.For(Loc.Get("Update_TourLanguage") == "zh"))
            panel.Children.Add(new TextBlock { Text = "•   " + line, TextWrapping = TextWrapping.Wrap });
        return new ScrollViewer { Content = panel, MaxHeight = 320 };
    }

    private async Task InstallUpdateAsync()
    {
        if (_installing) return;
        _installing = true;
        _waitingForUpdate = false;
        try
        {
            var outcome = await AppServices.Updates.InstallAndRestartAsync(AppServices.CurrentWork,
                ConfirmUpdateAsync, () => App.Current?.Exit());
            if (outcome == InstallOutcome.Failed)
                await new ContentDialog { XamlRoot = Root.XamlRoot, Title = Loc.Get("Update_Relaunch"),
                    Content = Loc.Format("Update_Failed", AppServices.Updates.Status.Error ?? ""),
                    CloseButtonText = Loc.Get("Update_Later") }.ShowAsync();
        }
        catch (Exception e) { AppLog.Write($"update dialog: {e.Message}"); }
        finally { _installing = false; RefreshUpdate(); ResumeUpdateWhenIdle(); }
    }

    private async Task<bool> ConfirmUpdateAsync(BusyState work)
    {
        var panel = new StackPanel { Spacing = 6 };
        panel.Children.Add(new TextBlock { Text = work.Unknown ? Loc.Get("Update_Unknown") : Loc.Format("Update_BusyMessage", work.RunningSessions, work.BackgroundTasks), TextWrapping = TextWrapping.Wrap });
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, Title = Loc.Get("Update_BusyTitle"),
            Content = new ScrollViewer { Content = panel, MaxHeight = 280 },
            PrimaryButtonText = Loc.Get("Update_InstallAnyway"), SecondaryButtonText = Loc.Get("Update_Wait"),
            CloseButtonText = AppServices.Updates.Status.Offer?.IsMandatory == true ? "" : Loc.Get("Update_Cancel"), DefaultButton = ContentDialogButton.Secondary
        };
        foreach (var session in _host.Catalog.Sessions.Where(x => x.IsActive || x.BackgroundTasks > 0))
        {
            var link = new HyperlinkButton { Content = session.Title };
            link.Click += (_, _) => { dialog.Hide(); ShowSession(session.Id); };
            panel.Children.Add(link);
        }
        var choice = await dialog.ShowAsync();
        _waitingForUpdate = choice == ContentDialogResult.Secondary;
        return choice == ContentDialogResult.Primary;
    }

    private async Task ShowReleaseTourAsync(bool replay = false)
    {
        var folder = Path.Combine(AppContext.BaseDirectory, "ReleaseTour");
        var seen = Path.Combine(AppPaths.AppDataRoot(), "release-seen.txt");
        var version = BuildInfo.Current.Version;
        MediaPlayer? player = null;
        try
        {
            Directory.CreateDirectory(AppPaths.AppDataRoot());
            if (!replay && !File.Exists(seen)) { await File.WriteAllTextAsync(seen, version); return; }
            if (!replay && (await File.ReadAllTextAsync(seen)) == version) return;
            using var json = JsonDocument.Parse(await File.ReadAllTextAsync(Path.Combine(folder, "pages.json")));
            var pages = json.RootElement.EnumerateArray().ToArray();
            if (pages.Length == 0) return;
            var zh = Loc.Get("Update_TourLanguage") == "zh";
            string Title(JsonElement page) => page.GetProperty(zh ? "zhTitle" : "title").GetString()!;
            var dialog = new ContentDialog { XamlRoot = Root.XamlRoot, DefaultButton = ContentDialogButton.Primary };
            dialog.Resources["ContentDialogMaxWidth"] = 560d;
            var animate = new Windows.UI.ViewManagement.UISettings().AnimationsEnabled;
            int index = Math.Clamp(Screenshot.TourPage ?? 0, 0, pages.Length);
            void Render()
            {
                player?.Dispose();
                player = null;
                dialog.Title = Loc.Get("Update_New") + "  ·  D1V " + version;
                var panel = new StackPanel { Width = 456, Spacing = 14 };
                var hero = new Grid
                {
                    Height = 232, CornerRadius = new CornerRadius(16),
                    Background = new LinearGradientBrush
                    {
                        StartPoint = new(0, 0), EndPoint = new(1, 1),
                        GradientStops = {
                            new GradientStop { Color = Windows.UI.Color.FromArgb(255, 31, 28, 76) },
                            new GradientStop { Offset = 0.53, Color = Windows.UI.Color.FromArgb(255, 83, 72, 189) },
                            new GradientStop { Offset = 1, Color = Windows.UI.Color.FromArgb(255, 20, 158, 158) }
                        }
                    }
                };
                panel.Children.Add(hero);
                var page = index == 0 ? default : pages[index - 1];
                var glyph = index == 0 ? "E735" : page.GetProperty("glyph").GetString();
                hero.Children.Add(new FontIcon { Glyph = char.ConvertFromUtf32(Convert.ToInt32(glyph, 16)), FontSize = 54,
                    Foreground = new SolidColorBrush(Microsoft.UI.Colors.White) });
                if (index > 0 && page.TryGetProperty("media", out var media) && media.GetString() is { Length: > 0 } name
                    && name == Path.GetFileName(name) && File.Exists(Path.Combine(folder, name)))
                {
                    var uri = new Uri(Path.Combine(folder, name));
                    if (Path.GetExtension(name).ToLowerInvariant() is ".mp4" or ".mov" or ".m4v")
                    {
                        player = new MediaPlayer { IsMuted = true, Source = MediaSource.CreateFromUri(uri) };
                        var video = new MediaPlayerElement { AreTransportControlsEnabled = true };
                        video.SetMediaPlayer(player);
                        hero.Children.Add(video);
                        if (animate) player.Play();
                    }
                    else hero.Children.Add(new Image { Source = new BitmapImage { AutoPlay = animate, UriSource = uri }, Stretch = Stretch.Uniform });
                }
                panel.Children.Add(new TextBlock { Text = index == 0 ? Loc.Get("Update_Welcome") : Title(page),
                    FontSize = 21, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap });
                panel.Children.Add(new TextBlock { Text = index == 0 ? string.Join("\n", pages.Select(p => "•   " + Title(p)))
                    : page.GetProperty(zh ? "zhBody" : "body").GetString(), MinHeight = 78, TextWrapping = TextWrapping.Wrap });
                panel.Children.Add(new ProgressBar { Maximum = pages.Length + 1, Value = index + 1 });
                dialog.Content = panel;
                dialog.PrimaryButtonText = Loc.Get(index == pages.Length ? "Update_Start" : "Update_Next");
                dialog.SecondaryButtonText = index > 0 ? Loc.Get("Update_Back") : "";
            }
            dialog.PrimaryButtonClick += (_, e) => { if (index < pages.Length) { e.Cancel = true; index++; Render(); } };
            dialog.SecondaryButtonClick += (_, e) => { e.Cancel = true; index--; Render(); };
            Render();
            if (await dialog.ShowAsync() == ContentDialogResult.Primary && index == pages.Length)
                await File.WriteAllTextAsync(seen, version);
        }
        catch (Exception e) { AppLog.Write($"release notes: {e.Message}"); }
        finally { player?.Dispose(); }
    }
}
