using System.Text;
using D1V.Core.Json;
using D1V.Core.Localization;
using D1V.Core.Protocol;

namespace D1V.Core.Composer;

// Attachments and sending of ComposerState.swift.
public sealed partial class ComposerSessionState
{
    // MARK: Attachments

    public bool CanAddAttachments => Attachments.Count < LocalAttachment.MaxCount;

    /// <summary>Adds files (Open dialog, paste, drop). Images are scaled and encoded in the background.</summary>
    /// <param name="screenshot">The file is a screen capture the app took: it is named "Screenshot.png".</param>
    public void AddFiles(IReadOnlyList<string> paths, bool screenshot = false)
    {
        if (paths.Count == 0) return;
        var accepted = ComposerAttachmentLimits.Accepted(Attachments.Count, paths.Count);
        Error = accepted < paths.Count ? ComposerAttachmentLimits.TooManyError : null;
        foreach (var path in paths.Take(accepted))
        {
            var isDirectory = Directory.Exists(path);
            var kind = ComposerFileKind.Classify(path, isDirectory);
            var name = screenshot ? L.T("Screenshot.png") : FileName(path);
            if (kind.Kind == LocalAttachmentKind.File)
            {
                Attachments = Append(new ComposerAttachment(name, kind.Kind, kind.Mime, path, FileSize(path)));
                continue;
            }
            var attachment = new ComposerAttachment(name, kind.Kind, kind.Mime, path, Status: ComposerAttachmentStatus.Preparing);
            Attachments = Append(attachment);
            var preparer = Center.ImagePreparer;
            Prepare(attachment.Id, kind.Kind, cancellation =>
            {
                var bytes = FileSize(path) ?? 0;
                if (kind.Kind == LocalAttachmentKind.Pdf) return Task.FromResult(new ComposerPreparedFile(path, "application/pdf", bytes));
                return preparer.PrepareFileAsync(path, kind.Mime, bytes, cancellation);
            });
        }
    }

    /// <summary>Adds pasted or dropped image data.</summary>
    public void AddImageData(byte[] data)
    {
        if (!CanAddAttachments)
        {
            Error = ComposerAttachmentLimits.TooManyError;
            return;
        }
        Error = null;
        var attachment = new ComposerAttachment(L.T("Pasted Image"), LocalAttachmentKind.Image, "image/png", "", Status: ComposerAttachmentStatus.Preparing);
        Attachments = Append(attachment);
        var preparer = Center.ImagePreparer;
        Prepare(attachment.Id, LocalAttachmentKind.Image, cancellation => preparer.PrepareDataAsync(data, cancellation));
    }

    /// <summary>Adds a long paste as a text file attachment.</summary>
    public void AddLongText(string text)
    {
        if (!CanAddAttachments)
        {
            Error = ComposerAttachmentLimits.TooManyError;
            return;
        }
        try
        {
            var path = ComposerOutbox.NewFile("txt");
            File.WriteAllText(path, text, new UTF8Encoding(false));
            Attachments = Append(new ComposerAttachment(L.T("Pasted Text.txt"), LocalAttachmentKind.File, "text/plain", path,
                Encoding.UTF8.GetByteCount(text), PastedText: text));
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            Error = error.Message;
        }
    }

    /// <summary>Replaces the text of a pasted-text card (edited in its sheet); the file sent changes with it.</summary>
    public void UpdatePastedText(Guid id, string text)
    {
        var index = IndexOf(id);
        if (index < 0 || Attachments[index].PastedText is null) return;
        try
        {
            File.WriteAllText(Attachments[index].Path, text, new UTF8Encoding(false));
            Attachments = Replacing(index, Attachments[index] with { PastedText = text, Bytes = Encoding.UTF8.GetByteCount(text) });
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            Error = error.Message;
        }
    }

    /// <summary>Runs <paramref name="work"/> and records its file, or the error.</summary>
    private void Prepare(Guid id, LocalAttachmentKind kind, Func<CancellationToken, Task<ComposerPreparedFile>> work)
    {
        var cancel = new CancellationTokenSource();
        var task = PrepareAsync(id, kind, work, cancel.Token);
        if (!task.IsCompleted) _encodes[id] = (task, cancel);
    }

    private async Task PrepareAsync(Guid id, LocalAttachmentKind kind, Func<CancellationToken, Task<ComposerPreparedFile>> work, CancellationToken cancellation)
    {
        ComposerPreparedFile? result = null;
        try
        {
            result = await work(cancellation);
        }
        catch
        {
            // Reported below as an unreadable image.
        }
        try
        {
            if (cancellation.IsCancellationRequested) return;
            var index = IndexOf(id);
            if (index < 0) return;
            var attachment = Attachments[index];
            if (result is null)
            {
                var message = L.T("{0} could not be read as an image.", attachment.Name);
                Attachments = Replacing(index, attachment.Failing(message));
                Error = message;
            }
            else if (ComposerAttachmentLimits.SizeError(attachment.Name, kind, result.Bytes) is { } sizeError)
            {
                Attachments = Replacing(index, attachment.Failing(sizeError));
                Error = sizeError;
            }
            else
            {
                Attachments = Replacing(index, attachment with
                {
                    Path = result.Path, Mime = result.Mime, Bytes = result.Bytes, Status = ComposerAttachmentStatus.Ready,
                });
            }
        }
        finally
        {
            _encodes.Remove(id);
        }
    }

    public void RemoveAttachment(Guid id)
    {
        if (_encodes.Remove(id, out var encode)) encode.Cancel.Cancel();
        Attachments = Attachments.Where(a => a.Id != id).ToValueList();
        if (!Attachments.Any(a => a.IsFailed)) Error = null;
    }

    private ValueList<ComposerAttachment> Append(ComposerAttachment attachment) => Attachments.Append(attachment).ToValueList();

    private ValueList<ComposerAttachment> Replacing(int index, ComposerAttachment attachment)
    {
        var items = Attachments.ToArray();
        items[index] = attachment;
        return items;
    }

    private int IndexOf(Guid id)
    {
        for (var i = 0; i < Attachments.Count; i++)
            if (Attachments[i].Id == id) return i;
        return -1;
    }

    private static string FileName(string path)
    {
        var trimmed = path.TrimEnd('/', '\\');
        var index = trimmed.LastIndexOfAny(['/', '\\']);
        return index < 0 ? trimmed : trimmed[(index + 1)..];
    }

    private static long? FileSize(string path)
    {
        try
        {
            var info = new FileInfo(path);
            return info.Exists ? info.Length : null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            return null;
        }
    }

    // MARK: Sending

    /// <summary>Ctrl+Return: while a turn runs, the message waits until it ends.</summary>
    public void SubmitQueued()
    {
        var usual = Delivery;
        Delivery = LocalDelivery.Queue;
        try { Submit(); }
        finally { Delivery = usual; }
    }

    public void Submit()
    {
        CloseMenu();
        if (!Host.Connection.IsConnected || IsSending) return;
        var draft = Exported;
        var text = draft.Text.Trim();
        if (ComposerCommandLine.Parse(text) is { } line)
        {
            // On the New Session page, built-ins other than the options are sent as text.
            if (ComposerBuiltins.FromName(line.Name) is { } builtin && (!IsDraft || AvailableBuiltins.Contains(builtin)))
            {
                if (!AvailableBuiltins.Contains(builtin))
                {
                    Error = L.T("The local agent on this PC is too old for /{0}. Update D1V to use it.", builtin.Name());
                    return;
                }
                if (builtin == ComposerBuiltin.Plan && (line.Arguments.Length > 0 || !Attachments.IsEmpty))
                {
                    SubmitPlanning();
                    return;
                }
                RememberSent(text);
                SetPlainText("");
                Run(builtin, line.Arguments);
                return;
            }
            if (Session is { } session && !IsDraft && Center.CustomCommands(session.Cwd).FirstOrDefault(c => c.Name == line.Name) is { } command)
            {
                var attachments = Attachments;
                RememberSent(text);
                ClearDraft();
                RunCustom(command, line.Arguments, attachments, draft.Mentions, text);
                return;
            }
        }
        if (text.Length == 0 && Attachments.IsEmpty) return;
        if (Attachments.FirstOrDefault(a => a.IsFailed) is { } failed)
        {
            Error = failed.FailureMessage;
            return;
        }
        // The New Session page starts the session (and its environment) first.
        if (DraftHost is { } draftHost)
        {
            draftHost.ComposerSubmit();
            return;
        }
        Send(text, draft.Mentions, Text);
    }

    /// <summary>
    /// The draft made ready to start a session with (the New Session page): waits for images to be
    /// encoded, and expands a custom command (<c>/review src/</c>) of <paramref name="cwd"/>.
    /// Throws <see cref="ComposerDraftException"/> with a message to show.
    /// </summary>
    public async Task<ComposerOutgoingMessage> OutgoingMessageAsync(string cwd)
    {
        IsSending = true;
        try
        {
            await WhenEncodedAsync();
            if (Attachments.FirstOrDefault(a => !a.IsReady) is { IsFailed: true } failed)
                throw new ComposerDraftException(failed.FailureMessage ?? "");
            var draft = Exported;
            var text = draft.Text.Trim();
            var message = new ComposerOutgoingMessage(text, null, Attachments.Where(a => a.IsReady).Select(a => a.Wire).ToValueList(), draft.Mentions);
            if (ComposerCommandLine.Parse(text) is { } line && ComposerBuiltins.FromName(line.Name) is null)
            {
                if (Center.CustomCommands(cwd).IsEmpty) await Center.RefreshCommandsAsync(cwd, Host);
                if (Center.CustomCommands(cwd).FirstOrDefault(c => c.Name == line.Name) is { } command)
                {
                    try
                    {
                        var expanded = await Host.ExpandCommandAsync(cwd, command.Name, line.Arguments);
                        message = message with { Text = expanded, Typed = text };
                    }
                    catch (Exception error)
                    {
                        if (Center.NoteFailure(error, LocalMethod.CommandsExpand))
                            throw new ComposerDraftException(L.T("The local agent on this PC cannot run custom commands. Update D1V to use them."));
                        throw new ComposerDraftException(ComposerErrors.Message(error));
                    }
                }
            }
            return message;
        }
        finally
        {
            IsSending = false;
        }
    }

    /// <summary>The session started with the draft: the transcript shows the typed command, Up recalls the message, and the field is cleared.</summary>
    public void DraftStarted(ComposerOutgoingMessage message, string sessionId)
    {
        if (message.Typed is { } typed) Center.RememberTyped(typed, message.Text, sessionId);
        RememberSent(message.Typed ?? message.Text);
        ClearDraft();
    }

    /// <summary>Takes over another composer's draft (the first message of a session that could not be sent).</summary>
    public void AdoptDraft(ComposerSessionState other)
    {
        SetText(other.Text);
        Attachments = other.Attachments;
        other.ClearDraft();
    }

    /// <summary>Empties the field and the attachments.</summary>
    public void Clear() => ClearDraft();

    /// <summary>
    /// Puts a cancelled pending message back into the field to edit ("Cancel and edit", and a
    /// rewound message). A draft the user has started stays: the message goes before it, a blank
    /// line between, as it was written first. Its files are added after the draft's own (as far as
    /// the limit allows), and a custom command comes back as typed.
    /// </summary>
    public void RestoreCancelled(LocalInboxEntry item)
    {
        var text = Center.TypedCommand(item.Text, SessionId) ?? item.Text;
        if (text.Length > 0)
        {
            if (IsEmpty)
            {
                SetPlainText(text);
            }
            else
            {
                Replace(ComposerTextRange.Caret(0), ComposerText.Plain(text + "\n\n"));
                Selection = ComposerTextRange.Caret(text.Length);
            }
        }
        var files = item.Attachments.Select(a => a.Path).Where(File.Exists).ToList();
        AddFiles(files);
        RequestFocus();
    }

    private void RememberSent(string text)
    {
        Center.AppendSent(SessionId, text);
        _history.Reset();
    }

    private void ClearDraft()
    {
        SetPlainText("");
        Attachments = ValueList<ComposerAttachment>.Empty;
        foreach (var encode in _encodes.Values) encode.Cancel.Cancel();
        _encodes.Clear();
        Error = null;
    }

    private async Task WhenEncodedAsync()
    {
        var pending = _encodes.Values.Select(e => e.Task).ToArray();
        if (pending.Length == 0) return;
        try { await Task.WhenAll(pending); }
        catch { /* An encode reports its own failure on the attachment. */ }
    }

    /// <summary>Sends the draft once every image is encoded; gives it back if the daemon refuses it.</summary>
    private void Send(string text, ValueList<LocalMention> mentions, ComposerText restoring)
    {
        IsSending = true;
        Track(SendAsync(text, mentions, restoring, Delivery));
    }

    private async Task SendAsync(string text, ValueList<LocalMention> mentions, ComposerText draft, LocalDelivery delivery)
    {
        try
        {
            await WhenEncodedAsync();
            var sending = Attachments;
            if (sending.FirstOrDefault(a => !a.IsReady) is { IsFailed: true } failed)
            {
                Error = failed.FailureMessage;
                return;
            }
            RememberSent(text);
            SetPlainText("");
            Attachments = ValueList<ComposerAttachment>.Empty;
            Error = null;
            var isRunning = IsTurnRunning;
            try
            {
                await Host.SendMessageAsync(new LocalSessionsSendParams(SessionId, text, isRunning ? delivery : LocalDelivery.Queue,
                    sending.Select(a => a.Wire).ToValueList(), mentions));
            }
            catch (Exception error)
            {
                // Give the draft back unless the user has started a new one.
                if (IsEmpty && Attachments.IsEmpty)
                {
                    SetText(draft);
                    Attachments = sending;
                }
                Error = ComposerErrors.Message(error);
            }
        }
        finally
        {
            IsSending = false;
        }
    }

    public bool IsTurnRunning
    {
        get
        {
            if (Session is not { } session) return false;
            return session.State is LocalSessionState.Running or LocalSessionState.Waiting || Host.RunningTurn(SessionId);
        }
    }

    /// <summary>Expands a custom command and sends the result.</summary>
    public void RunCustom(LocalCustomCommand command, string arguments, IReadOnlyList<ComposerAttachment> attachments, ValueList<LocalMention> mentions,
        string? typed = null)
    {
        if (Session is not { } session) return;
        var delivery = IsTurnRunning ? Delivery : LocalDelivery.Queue;
        var shown = typed ?? "/" + command.Name + (arguments.Length == 0 ? "" : " " + arguments);
        Track(RunCustomAsync(session.Cwd, command, arguments, attachments, mentions, shown, delivery));
    }

    private async Task RunCustomAsync(string cwd, LocalCustomCommand command, string arguments, IReadOnlyList<ComposerAttachment> attachments,
        ValueList<LocalMention> mentions, string typed, LocalDelivery delivery)
    {
        try
        {
            var text = await Host.ExpandCommandAsync(cwd, command.Name, arguments);
            Center.RememberTyped(typed, text, SessionId);
            await Host.SendMessageAsync(new LocalSessionsSendParams(SessionId, text, delivery,
                attachments.Where(a => a.IsReady).Select(a => a.Wire).ToValueList(), mentions));
        }
        catch (Exception error)
        {
            Error = Center.NoteFailure(error, LocalMethod.CommandsExpand)
                ? L.T("The local agent on this PC cannot run custom commands. Update D1V to use them.")
                : ComposerErrors.Message(error);
        }
    }
}
