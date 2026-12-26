#if os(macOS)
import AppKit
import UniformTypeIdentifiers

/// The built-in slash commands, run from a session's composer.
extension ComposerSessionState {
    func run(_ builtin: ComposerBuiltin, arguments: String) {
        if isDraft {
            // The New Session page offers only the options of the session it starts.
            switch builtin {
            case .model: showOptionList(.model)
            case .effort: showOptionList(.effort)
            case .mode: showOptionList(.mode)
            case .plan: togglePlanning()
            default: break
            }
            return
        }
        guard let session else { return }
        error = nil
        switch builtin {
        case .btw:
            guard !arguments.isEmpty else { return needsArguments(builtin) }
            askSide(arguments, in: session)
        case .plan:
            togglePlanning()
        case .fork:
            Task {
                do {
                    try await store.forkSession(session.id)
                } catch {
                    fail(error, method: LocalMethod.sessionsFork, command: builtin)
                }
            }
        case .subtask:
            guard !arguments.isEmpty else { return needsArguments(builtin) }
            Task {
                do {
                    let subtask = try await store.startSubtask(of: session, prompt: arguments)
                    show(ComposerNotice(text: String(localized: "Started a subtask. It reports back here when it is done."),
                                        sessionId: subtask.id, systemImage: "arrow.turn.down.right"))
                } catch {
                    fail(error, method: LocalMethod.sessionsCreate, command: builtin)
                }
            }
        case .new:
            NewSessionCenter.shared.present(folder: URL(fileURLWithPath: session.folder, isDirectory: true))
        case .compact:
            show(ComposerNotice(text: String(localized: "Compacting the conversation…"), systemImage: "rectangle.compress.vertical"))
            Task {
                do {
                    try await store.compactSession(session.id)
                    show(ComposerNotice(text: String(localized: "The conversation was compacted.")))
                } catch {
                    notice = nil
                    fail(error, method: LocalMethod.sessionsCompact, command: builtin)
                }
            }
        case .model:
            showOptionList(.model)
        case .effort:
            showOptionList(.effort)
        case .mode:
            showOptionList(.mode)
        case .tasks:
            center.showPane(.tasks, for: session.id)
        case .changes:
            center.showPane(.changes, for: session.id)
        case .terminal:
            center.showPane(.terminal, for: session.id)
        case .rename:
            guard !arguments.isEmpty else { return needsArguments(builtin) }
            store.rename(session.id, to: arguments)
        case .copy:
            guard let reply = store.lastAssistantText(of: session.id) else {
                error = String(localized: "There is no reply to copy yet.")
                return
            }
            center.pasteboard.clearContents()
            center.pasteboard.setString(reply, forType: .string)
            show(ComposerNotice(text: String(localized: "Copied the last reply."), systemImage: "doc.on.doc"))
        case .export:
            ComposerTranscriptExport.save(session: session, items: store.transcriptItems(for: session.id), window: textView?.window,
                                          handler: center.exportHandler)
        case .interrupt:
            store.interrupt(session.id)
        case .archive:
            store.archiveSession(session.id)
        }
    }

    func togglePlanning() {
        if let draftHost { return draftHost.composerPlan.toggle() }
        guard let session, !isTurnRunning else { return failRunning() }
        Task {
            do {
                try await store.setPlanning(!session.plan, for: session.id)
            } catch {
                self.error = LocalAgentStore.message(for: error)
            }
        }
    }

    /// `/plan` with a task: the message is sent as usual, without the command, once the session plans.
    func submitPlanning() {
        if !isDraft, isTurnRunning { return failRunning() }
        removeCommand("/plan")
        if let draftHost {
            draftHost.composerPlan = true
            return submit()
        }
        isSending = true
        Task {
            do {
                try await store.setPlanning(true, for: sessionId)
                isSending = false
                submit()
            } catch {
                isSending = false
                self.error = LocalAgentStore.message(for: error)
            }
        }
    }

    private func failRunning() {
        error = String(localized: "Planning can change once the running turn has ended.")
    }

    /// `/btw`: opens the side panel on the Side Chat pane and asks the question there.
    func askSide(_ question: String, in session: LocalSessionInfo) {
        center.setOpeningSide(true, for: session.id)
        center.showPane(.sideChat, for: session.id)
        Task {
            defer { center.setOpeningSide(false, for: session.id) }
            do {
                let side = try await store.askSide(question, in: session.id)
                center.sideSelection[session.id] = side.id
                center.showPane(.sideChat, for: session.id)
            } catch {
                fail(error, method: LocalMethod.sessionsSide, command: .btw)
            }
        }
    }

    private func needsArguments(_ builtin: ComposerBuiltin) {
        // Put the command back so the user can type what it needs.
        setPlainText("/\(builtin.name) ")
        error = String(localized: "/\(builtin.name) needs \(builtin.argumentHint ?? "")")
        requestFocus()
    }

    private func fail(_ error: Error, method: String, command: ComposerBuiltin) {
        if center.noteFailure(error, method: method) {
            self.error = String(localized: "The local agent on this Mac is too old for /\(command.name). Update D1V to use it.")
        } else {
            self.error = LocalAgentStore.message(for: error)
        }
    }
}

/// `/export`: the conversation as Markdown.
enum ComposerTranscriptExport {
    static func markdown(title: String, items: [LocalTranscriptItem]) -> String {
        var lines = ["# \(title)", ""]
        for item in items where !item.isFromSubagent {
            switch item.kind {
            case let .message(source, text):
                let who: String
                switch source {
                case .user, .remoteUser: who = String(localized: "You")
                case let .session(sessionId, title): who = title ?? sessionId
                case .system, .unknown: who = String(localized: "System")
                }
                lines.append("## \(who)")
                lines.append("")
                lines.append(text)
                for attachment in item.extras?.attachments ?? [] {
                    lines.append("- 📎 [\(attachment.name)](\(URL(fileURLWithPath: attachment.path).absoluteString))")
                }
                lines.append("")
            case let .assistant(_, text):
                lines.append("## \(String(localized: "Agent"))")
                lines.append("")
                lines.append(LocalProposedPlan.plain(text))
                lines.append("")
            case .tool(let call):
                let subject = call.subject.map { " `\($0.replacingOccurrences(of: "`", with: "'"))`" } ?? ""
                lines.append("- \(call.name ?? "tool")\(subject)")
                lines.append("")
            case let .compacted(_, summary):
                lines.append("> \(summary.replacingOccurrences(of: "\n", with: "\n> "))")
                lines.append("")
            case let .turnFinished(_, _, wrapUp, _):
                if let recap = wrapUp?.recap, !recap.isEmpty {
                    lines.append("> \(recap.replacingOccurrences(of: "\n", with: "\n> "))")
                    lines.append("")
                }
            case .error(let message):
                lines.append("> ⚠️ \(message)")
                lines.append("")
            case .plan(let list):
                for item in list.items {
                    lines.append("- [\(item.status == .completed ? "x" : " ")] \(item.content)")
                }
                lines.append("")
            case .filesRestored(let restored):
                lines.append("> \(FileRestoreText.done(restored.report))")
                lines.append("")
            case .reasoning, .approval, .taskNote:
                continue
            }
        }
        return lines.joined(separator: "\n")
    }

    @MainActor
    static func save(session: LocalSessionInfo, items: [LocalTranscriptItem], window: NSWindow?,
                     handler: ((String, String, NSWindow?) -> Void)? = nil) {
        let text = markdown(title: session.title, items: items)
        let safe = session.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let fileName = (safe.isEmpty ? "Session" : safe) + ".md"
        if let handler { return handler(text, fileName, window) }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = fileName
        let write: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: write)
        } else {
            panel.begin(completionHandler: write)
        }
    }
}
#endif
