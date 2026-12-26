using D1V.Core.Workbench;
using System.Text;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Transcript;

namespace D1V.Core.Composer;

// Port of ComposerCommands.swift: the built-in slash commands, run from a session's composer.
public sealed partial class ComposerSessionState
{
    public void Run(ComposerBuiltin builtin, string arguments)
    {
        if (IsDraft)
        {
            // The New Session page offers only the options of the session it starts.
            switch (builtin)
            {
                case ComposerBuiltin.Plan: TogglePlanning(); break;
                case ComposerBuiltin.Model: ShowOptionList(ComposerMenuMode.Model); break;
                case ComposerBuiltin.Effort: ShowOptionList(ComposerMenuMode.Effort); break;
                case ComposerBuiltin.Mode: ShowOptionList(ComposerMenuMode.Mode); break;
            }
            return;
        }
        if (Session is not { } session) return;
        Error = null;
        switch (builtin)
        {
            case ComposerBuiltin.Btw:
                if (arguments.Length == 0) { NeedsArguments(builtin); return; }
                AskSide(arguments, session);
                break;
            case ComposerBuiltin.Plan:
                TogglePlanning();
                break;
            case ComposerBuiltin.Fork:
                Track(RunCommandAsync(builtin, LocalMethod.SessionsFork, () => Host.ForkSessionAsync(session.Id)));
                break;
            case ComposerBuiltin.Subtask:
                if (arguments.Length == 0) { NeedsArguments(builtin); return; }
                Track(RunCommandAsync(builtin, LocalMethod.SessionsCreate, async () =>
                {
                    var subtask = await Host.StartSubtaskAsync(session, arguments);
                    Show(new ComposerNotice(L.T("Started a subtask. It reports back here when it is done."), subtask.Id, "arrow.turn.down.right"));
                }));
                break;
            case ComposerBuiltin.New:
                if (Center.NewSessionHandler is not { } openNewSession) { Error = Unavailable(builtin); return; }
                try { openNewSession(session.Id, session.Folder); }
                catch (Exception error) { Error = ComposerErrors.Message(error); }
                break;
            case ComposerBuiltin.Compact:
                Show(new ComposerNotice(L.T("Compacting the conversation…"), SystemImage: "rectangle.compress.vertical"));
                Track(RunCommandAsync(builtin, LocalMethod.SessionsCompact, async () =>
                {
                    await Host.CompactSessionAsync(session.Id);
                    Show(new ComposerNotice(L.T("The conversation was compacted.")));
                }, onFailure: () => Notice = null));
                break;
            case ComposerBuiltin.Model:
                ShowOptionList(ComposerMenuMode.Model);
                break;
            case ComposerBuiltin.Effort:
                ShowOptionList(ComposerMenuMode.Effort);
                break;
            case ComposerBuiltin.Mode:
                ShowOptionList(ComposerMenuMode.Mode);
                break;
            case ComposerBuiltin.Tasks:
                Center.ShowPane(InspectorPane.Tasks, session.Id);
                break;
            case ComposerBuiltin.Changes:
                Center.ShowPane(InspectorPane.Changes, session.Id);
                break;
            case ComposerBuiltin.Terminal:
                Center.ShowPane(InspectorPane.Terminal, session.Id);
                break;
            case ComposerBuiltin.Rename:
                if (arguments.Length == 0) { NeedsArguments(builtin); return; }
                Host.Rename(session.Id, arguments);
                break;
            case ComposerBuiltin.Copy:
                if (Host.LastAssistantText(session.Id) is not { } reply)
                {
                    Error = L.T("There is no reply to copy yet.");
                    return;
                }
                if (Center.CopyHandler is not { } copy) { Error = Unavailable(builtin); return; }
                try { copy(session.Id, reply); }
                catch (Exception error) { Error = L.T("Could not copy the reply: {0}", ComposerErrors.Message(error)); return; }
                Show(new ComposerNotice(L.T("Copied the last reply."), SystemImage: "doc.on.doc"));
                break;
            case ComposerBuiltin.Export:
                if (Center.ExportHandler is not { } export) { Error = Unavailable(builtin); return; }
                Track(ExportAsync(export, session.Id, ComposerTranscriptExport.Markdown(session.Title, Host.TranscriptItems(session.Id)),
                    ComposerTranscriptExport.FileName(session.Title)));
                break;
            case ComposerBuiltin.Interrupt:
                Host.Interrupt(session.Id);
                break;
            case ComposerBuiltin.Archive:
                Host.Archive(session.Id);
                break;
        }
    }

    /// <summary>Starts or ends planning (<c>/plan</c>, the permission menu, the Planning chip).</summary>
    public void TogglePlanning()
    {
        if (DraftHost is { } draftHost)
        {
            draftHost.ComposerPlan = !draftHost.ComposerPlan;
            return;
        }
        if (Session is not { } session) return;
        if (IsTurnRunning) { FailRunning(); return; }
        Track(TogglePlanningAsync(!session.Plan));
    }

    private async Task TogglePlanningAsync(bool plan)
    {
        try { await Host.SetPlanningAsync(SessionId, plan); }
        catch (Exception error) { Error = ComposerErrors.Message(error); }
    }

    /// <summary><c>/plan</c> with a task: the message is sent as usual, without the command, once the session plans.</summary>
    private void SubmitPlanning()
    {
        if (DraftHost is { } draftHost)
        {
            RemoveCommand("/plan");
            draftHost.ComposerPlan = true;
            Submit();
            return;
        }
        if (IsTurnRunning) { FailRunning(); return; }
        IsSending = true;
        Track(SubmitPlanningAsync());
    }

    private async Task SubmitPlanningAsync()
    {
        try
        {
            await Host.SetPlanningAsync(SessionId, true);
        }
        catch (Exception error)
        {
            // The draft stays as typed.
            Error = ComposerErrors.Message(error);
            return;
        }
        finally
        {
            IsSending = false;
        }
        RemoveCommand("/plan");
        Submit();
    }

    /// <summary>Takes a typed command off the front of the message, whose mentions stay.</summary>
    private void RemoveCommand(string command)
    {
        var at = Text.String.IndexOf(command, StringComparison.Ordinal);
        if (at >= 0) Replace(new ComposerTextRange(at, command.Length), ComposerText.Empty);
    }

    private void FailRunning() => Error = L.T("Planning can change once the running turn has ended.");

    /// <summary><c>/btw</c>: opens the side panel on the Side Chat pane and asks the question there.</summary>
    public void AskSide(string question, LocalSessionInfo session)
    {
        Center.SetOpeningSide(true, session.Id);
        Center.ShowPane(InspectorPane.SideChat, session.Id);
        Track(AskSideAsync(question, session.Id));
    }

    private async Task AskSideAsync(string question, string sessionId)
    {
        try
        {
            var side = await Host.AskSideAsync(sessionId, question);
            Center.SetSideSelection(sessionId, side.Id);
            Center.ShowPane(InspectorPane.SideChat, sessionId);
        }
        catch (Exception error)
        {
            Fail(error, LocalMethod.SessionsSide, ComposerBuiltin.Btw);
        }
        finally
        {
            Center.SetOpeningSide(false, sessionId);
        }
    }

    private async Task RunCommandAsync(ComposerBuiltin builtin, string method, Func<Task> work, Action? onFailure = null)
    {
        try
        {
            await work();
        }
        catch (Exception error)
        {
            onFailure?.Invoke();
            Fail(error, method, builtin);
        }
    }

    /// <summary><c>/export</c>: the Save dialog runs in the platform; the notice shows only once the file was written.</summary>
    private async Task ExportAsync(Func<string, string, string, Task<bool>> export, string sessionId, string markdown, string fileName)
    {
        try
        {
            if (await export(sessionId, markdown, fileName))
                Show(new ComposerNotice(L.T("Saved the conversation."), SystemImage: "square.and.arrow.down"));
        }
        catch (Exception error)
        {
            Error = L.T("Could not save the conversation: {0}", ComposerErrors.Message(error));
        }
    }

    private static string Unavailable(ComposerBuiltin builtin) => L.T("/{0} is not available here.", builtin.Name());

    private void NeedsArguments(ComposerBuiltin builtin)
    {
        // Put the command back so the user can type what it needs.
        SetPlainText("/" + builtin.Name() + " ");
        Error = L.T("/{0} needs {1}", builtin.Name(), builtin.ArgumentHint() ?? "");
        RequestFocus();
    }

    private void Fail(Exception error, string method, ComposerBuiltin command)
    {
        Error = Center.NoteFailure(error, method)
            ? L.T("The local agent on this PC is too old for /{0}. Update D1V to use it.", command.Name())
            : ComposerErrors.Message(error);
    }
}

/// <summary><c>/export</c>: the conversation as Markdown.</summary>
public static class ComposerTranscriptExport
{
    public static string Markdown(string title, IEnumerable<LocalTranscriptItem> items)
    {
        var lines = new List<string> { "# " + title, "" };
        foreach (var item in items)
        {
            if (item.IsFromSubagent) continue;
            switch (item.Kind)
            {
                case LocalTranscriptKind.Message message:
                {
                    var who = message.Source.Kind switch
                    {
                        LocalMessageSourceKind.User or LocalMessageSourceKind.RemoteUser => L.T("You"),
                        LocalMessageSourceKind.Session => message.Source.Title ?? message.Source.SessionId ?? "",
                        _ => L.T("System"),
                    };
                    lines.Add("## " + who);
                    lines.Add("");
                    lines.Add(message.Text);
                    foreach (var attachment in item.Extras?.Attachments ?? [])
                        lines.Add($"- 📎 [{attachment.Name}]({FileUrl(attachment.Path)})");
                    lines.Add("");
                    break;
                }
                case LocalTranscriptKind.Assistant assistant:
                    lines.Add("## " + L.T("Agent"));
                    lines.Add("");
                    lines.Add(LocalProposedPlan.Plain(assistant.Text));
                    lines.Add("");
                    break;
                case LocalTranscriptKind.PartialAnswer partial:
                    lines.Add("## " + L.T("Agent") + " (" + L.T("Interrupted") + ")");
                    lines.Add("");
                    lines.Add(LocalProposedPlan.Plain(partial.Text));
                    lines.Add("");
                    break;
                case LocalTranscriptKind.Tool tool:
                {
                    var subject = tool.Call.Subject is { } s ? " `" + s.Replace('`', '\'') + "`" : "";
                    lines.Add("- " + (tool.Call.Name ?? "tool") + subject);
                    lines.Add("");
                    break;
                }
                case LocalTranscriptKind.FilesRestored files:
                    lines.Add($"> {Workbench.FileRestoreText.Done(files.Restored.Report)}");
                    lines.Add("");
                    break;
                case LocalTranscriptKind.Compacted compacted:
                    lines.Add("> " + compacted.Summary.Replace("\n", "\n> "));
                    lines.Add("");
                    break;
                case LocalTranscriptKind.TurnFinished finished:
                    if (finished.WrapUp?.Recap is { Length: > 0 } recap)
                    {
                        lines.Add("> " + recap.Replace("\n", "\n> "));
                        lines.Add("");
                    }
                    break;
                case LocalTranscriptKind.Error error:
                    lines.Add("> ⚠️ " + error.MessageText);
                    lines.Add("");
                    break;
                case LocalTranscriptKind.Plan plan:
                    foreach (var entry in plan.List.Items)
                        lines.Add($"- [{(entry.Status == LocalTodoStatus.Completed ? "x" : " ")}] {entry.Content}");
                    lines.Add("");
                    break;
                default:
                    // Reasoning, approvals and task notes stay out.
                    continue;
            }
        }
        return string.Join("\n", lines);
    }

    /// <summary>The file name the Save dialog suggests: the title without path separators, then <c>.md</c>.</summary>
    public static string FileName(string title)
    {
        var safe = title.Replace("/", "-").Replace(":", "-").Replace("\\", "-");
        return (safe.Length == 0 ? "Session" : safe) + ".md";
    }

    /// <summary>A <c>file://</c> URL for a local path, percent-encoded as Foundation writes one.</summary>
    public static string FileUrl(string path)
    {
        var normalized = path.Replace('\\', '/');
        if (normalized.Length >= 2 && char.IsAsciiLetter(normalized[0]) && normalized[1] == ':') normalized = "/" + normalized;
        var builder = new StringBuilder("file://");
        foreach (var b in Encoding.UTF8.GetBytes(normalized))
        {
            var c = (char)b;
            if (b < 0x80 && (char.IsAsciiLetterOrDigit(c) || "-._~/!$&'()*+,;=:@".Contains(c))) builder.Append(c);
            else builder.Append('%').Append(b.ToString("X2"));
        }
        return builder.ToString();
    }
}
