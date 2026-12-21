using D1V.App.Services;
using D1V.Platform.Settings;
using D1V.Platform.Terminal;
using D1V.Workbench.Common;
using D1V.Workbench.Settings;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace D1V.App.Terminal;

internal static class ProviderUsageTerminal
{
    public static async Task ShowAsync(XamlRoot root, UsageTerminalCommand action)
    {
        var command = action switch
        {
            UsageTerminalCommand.CodexLogin => "codex login",
            UsageTerminalCommand.ClaudeLogin => "claude auth login",
            UsageTerminalCommand.CopilotLogin => "copilot login",
            UsageTerminalCommand.OpenCodeLogin => "opencode auth login",
            UsageTerminalCommand.AntigravityLogin => "agy login",
            UsageTerminalCommand.CursorLogin => "cursor-agent login",
            _ => throw new ArgumentOutOfRangeException(nameof(action))
        };
        using var terminal = new TerminalSession("provider-usage", Environment.SystemDirectory,
            AppServices.Get<IPtyFactory>(), new CommandShell(command));
        using var view = new TerminalView(AppServices.Get<IAppSettingsStore>())
        {
            Height = Math.Max(150, Math.Min(330, root.Size.Height - 260))
        };
        var run = new Button { Content = ViewStrings.T("Usage_RunCommand") };
        var prompt = new TextBox { Text = command, IsReadOnly = true };
        var output = new StackPanel { Spacing = 8 };
        output.Children.Add(prompt);
        output.Children.Add(run);
        if (action == UsageTerminalCommand.AntigravityLogin)
            output.Children.Add(new TextBlock { Text = ViewStrings.T("Usage_AgyCode"), TextWrapping = TextWrapping.Wrap });
        output.Children.Add(view);
        run.Click += (_, _) =>
        {
            try
            {
                terminal.Start();
                view.Attach(terminal);
                run.IsEnabled = false;
                view.FocusTerminal();
            }
            catch (Exception)
            {
                output.Children.Add(new TextBlock { Text = ViewStrings.T("AgentUnavailable"), TextWrapping = TextWrapping.Wrap });
            }
        };

        var dialog = new ContentDialog
        {
            XamlRoot = root,
            Title = ViewStrings.T("Usage_Terminal"),
            Content = output,
            CloseButtonText = ViewStrings.T("Usage_Close")
        };
        await dialog.ShowAsync();
    }

    // The command is selected above from a closed list. Disabling AutoRun avoids cmd startup hooks.
    private sealed class CommandShell(string command) : IShellLocator
    {
        public (string Executable, IReadOnlyList<string> Arguments) Locate(string? preferred) =>
            (Path.Combine(Environment.SystemDirectory, "cmd.exe"), ["/d", "/k", .. command.Split(' ')]);
    }
}
