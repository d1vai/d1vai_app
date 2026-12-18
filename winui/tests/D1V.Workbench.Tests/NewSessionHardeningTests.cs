using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Core.Workbench;
using D1V.Workbench.Common;
using D1V.Workbench.NewSession;

namespace D1V.Workbench.Tests;

/// <summary>M2, L5-14: a New Session page opened from outside starts in Ask and reads nothing about the folder until it is confirmed.</summary>
public sealed class NewSessionFromOutsideTests
{
    [Fact]
    public Task StartsInAskWhateverTheSavedDefault() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        f.Store.PresetMemory.ConfirmBypass(); // a remembered Bypass default
        Assert.Equal(LocalPermissionPreset.FullAccess, new NewSessionModel(f.Store, f.Settings, DemoFiles.Create(), true, true).Preset);
        var linked = new NewSessionModel(f.Store, f.Settings, DemoFiles.Create(), true, true, fromOutside: true);
        Assert.Equal(LocalPermissionPreset.Ask, linked.Preset);
        // Bypass from such a page always goes through the confirmation (Windows Hello), even though it was accepted.
        Assert.False(linked.PickPreset(LocalPermissionPreset.FullAccess));
        Assert.Equal(LocalPermissionPreset.Ask, linked.Preset);
        Assert.True(linked.PickPreset(LocalPermissionPreset.AcceptEdits));
    });

    [Fact]
    public Task TheFolderIsNotReadUntilConfirmed() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var model = new NewSessionModel(f.Store, f.Settings, DemoFiles.Create(), true, true, fromOutside: true);
        model.Request(DemoFiles.Shop);
        await model.PrepareAsync();
        Assert.Equal(DemoFiles.Shop, model.Folder);
        Assert.True(model.AwaitsFolderConfirmation);
        // No .env status, no model catalogue, no git check: nothing asked about the folder yet.
        Assert.Null(model.Env);
        Assert.Null(model.Catalog);
        Assert.False(f.Store.ModelCatalogs.ContainsKey(DemoFiles.Shop));
        Assert.False(model.IsGitRepository);
        await model.ReloadAsync();
        Assert.Null(model.Env);
        model.Text = "hello";
        Assert.False(model.CanStart);
        Assert.Null(await model.StartAsync());

        await model.ConfirmFolderAsync();
        Assert.False(model.AwaitsFolderConfirmation);
        Assert.NotNull(model.Env);
        Assert.NotNull(model.Catalog);
        Assert.Equal(LocalPermissionPreset.Ask, model.Preset);
    });

    [Fact]
    public Task AFolderTheUserPicksNeedsNoConfirmation() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var model = new NewSessionModel(f.Store, f.Settings, DemoFiles.Create(), true, true, fromOutside: true);
        model.Request(DemoFiles.Shop);
        await model.PrepareAsync();
        await model.SelectFolderAsync(DemoFiles.Docs);
        Assert.True(model.FolderConfirmed);
        Assert.NotNull(model.Env);
    });

    [Fact]
    public Task TheAppsOwnPageIsUnchanged() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var model = new NewSessionModel(f.Store, f.Settings, DemoFiles.Create(), true, true);
        model.Request(DemoFiles.Shop);
        await model.PrepareAsync();
        Assert.True(model.FolderConfirmed);
        Assert.NotNull(model.Env);
    });
}

/// <summary>M6: permission settings and the terminal shell are only believed when the app wrote them.</summary>
public sealed class SettingsIntegrityTests
{
    private static readonly byte[] Key = Enumerable.Range(1, 32).Select(i => (byte)i).ToArray();
    private static SettingsSeal Seal() => new(() => Key);

    [Fact]
    public void SealedSettingsRoundTrip()
    {
        var file = new InMemorySettingsStore();
        var settings = new SealedPresetSettings(file, Seal());
        var presets = new PermissionPresetMemory(settings);
        presets.ConfirmBypass();
        Assert.True(presets.BypassAccepted);
        Assert.Equal(LocalPermissionPreset.FullAccess, presets.DefaultPreset);
        // On disk the values are sealed, not plain.
        Assert.StartsWith("v1.", file.Get(PermissionPresetMemory.BypassAcceptedKey));
        // Other keys pass through untouched.
        settings.Set("localWorkbench.recentFolders", "[]");
        Assert.Equal("[]", file.Get("localWorkbench.recentFolders"));
    }

    [Fact]
    public void APlainFileEditIsDetectedAndResetsToAsk()
    {
        var file = new InMemorySettingsStore();
        var logged = new List<string>();
        var presets = new PermissionPresetMemory(new SealedPresetSettings(file, Seal(), logged.Add));
        // What an agent's shell command could write into workbench-settings.json.
        file.Set(PermissionPresetMemory.BypassAcceptedKey, "true");
        file.Set(PermissionPresetMemory.DefaultPresetKey, LocalPermissionPreset.FullAccess.WireName());
        Assert.False(presets.BypassAccepted);
        Assert.Equal(LocalPermissionPreset.Ask, presets.DefaultPreset);
        Assert.Null(file.Get(PermissionPresetMemory.BypassAcceptedKey));
        Assert.NotEmpty(logged);
    }

    [Fact]
    public void ASealIsBoundToItsKeyAndSetting()
    {
        var file = new InMemorySettingsStore();
        var settings = new SealedPresetSettings(file, Seal());
        settings.Set(PermissionPresetMemory.DefaultPresetKey, "accept_edits");
        var sealedPreset = file.Get(PermissionPresetMemory.DefaultPresetKey)!;
        // Moved to another setting, edited, or sealed with another key: refused.
        file.Set(PermissionPresetMemory.BypassAcceptedKey, sealedPreset);
        Assert.Null(settings.Get(PermissionPresetMemory.BypassAcceptedKey));
        file.Set(PermissionPresetMemory.DefaultPresetKey, sealedPreset.Replace("accept_edits", "full_access"));
        Assert.Null(settings.Get(PermissionPresetMemory.DefaultPresetKey));
        var other = new SettingsSeal(() => new byte[32]);
        Assert.Null(other.Open("x", Seal().Seal("x", "1")));
    }

    [Fact]
    public void TheSealKeyIsCreatedOnceInTheSecretStore()
    {
        string? stored = null;
        var writes = 0;
        var seal = SettingsSeal.FromSecretStore(() => stored, v => { stored = v; writes++; });
        var value = seal.Seal("k", "v");
        Assert.Equal(1, writes);
        Assert.Equal(32, Convert.FromBase64String(stored!).Length);
        // A later run reads the same key.
        Assert.Equal("v", SettingsSeal.FromSecretStore(() => stored, _ => writes++).Open("k", value));
        Assert.Equal(1, writes);
    }

    [Fact]
    public void TerminalShellNeedsToBeDetectedOrApproved()
    {
        var seal = Seal();
        var detected = TerminalShellPolicy.DetectedShells(
            n => n switch { "SystemRoot" => @"C:\Windows", "ProgramFiles" => @"C:\Program Files", _ => null },
            p => p is @"C:\Program Files\PowerShell\7\pwsh.exe" or @"C:\Windows\System32\cmd.exe");
        Assert.Equal([@"C:\Program Files\PowerShell\7\pwsh.exe", @"C:\Windows\System32\cmd.exe"], detected);

        Assert.Equal(@"C:\Windows\System32\cmd.exe", TerminalShellPolicy.Accept(@"C:\Windows\System32\cmd.exe", detected, null, seal));
        Assert.Null(TerminalShellPolicy.Accept(null, detected, null, seal));
        // Written into settings.json by something else: not used.
        Assert.Null(TerminalShellPolicy.Accept(@"C:\Users\a\AppData\Local\Temp\evil.exe", detected, null, seal));
        // Set in Settings (approved, sealed): used.
        var approval = TerminalShellPolicy.Approve(@"D:\tools\nu.exe", seal);
        Assert.Equal(@"D:\tools\nu.exe", TerminalShellPolicy.Accept(@"D:\tools\nu.exe", detected, approval, seal));
        // The approval is for that shell only.
        Assert.Null(TerminalShellPolicy.Accept(@"D:\tools\evil.exe", detected, approval, seal));
    }
}
