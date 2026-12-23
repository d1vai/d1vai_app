using D1V.Core.Json;

namespace D1V.Core.Protocol;

// Wire enums of d1v-proto. Every enum has an Unknown member: a value this client does not know
// decodes to it instead of failing (LocalWireEnum in the Swift app).

public enum LocalErrorCode { ParseError, InvalidRequest, MethodNotFound, InvalidParams, Internal, VersionMismatch, NotFound, Conflict, Unavailable, PermissionDenied, Unknown }
public enum LocalTitleSource { Placeholder, Auto, User, Unknown }
public enum LocalSessionState { Idle, Running, Waiting, Interrupted, Archived, Unknown }
public enum LocalPermissionPreset { ReadOnly, Ask, AcceptEdits, FullAccess, Unknown }
public enum LocalEffort { Low, Medium, High, Unknown }
public enum LocalEngine { Native, Codex, ClaudeCode, Unknown }
public enum LocalDelivery { Steer, Queue, Unknown }
public enum LocalSessionContext { Fork, Fresh, Unknown }
public enum LocalIsolation { Worktree, Shared, Unknown }
public enum LocalTaskKind { Shell, DevServer, Subagent, Session, Monitor, Schedule, Build, Simulator, Mcp, Cloud, Unknown }
public enum LocalTaskState { Queued, Running, Waiting, Succeeded, Failed, Stopped, Lost, Unknown }
public enum LocalLifetime { Turn, Session, Pinned, Unknown }
public enum LocalToolStatus { Ok, Error, Denied, Interrupted, Unknown }
public enum LocalDecision { AllowOnce, AllowAlways, Reject, Cancelled, Unavailable, Unknown }
public enum LocalTodoStatus { Pending, InProgress, Completed, Unknown }
public enum LocalTurnOutcome { Completed, Interrupted, Failed, StepLimit, Unknown }
public enum LocalStreamChannel { Text, Reasoning, Unknown }
public enum LocalAttachmentKind { Image, Pdf, File, Unknown }
public enum LocalFileHitKind { File, Dir, Unknown }
public enum LocalCommandSource { Project, User, Unknown }
public enum LocalProviderKind { Pai, Profile, Agent, Unknown }
public enum LocalWireProtocol { Chat, Responses, Anthropic, Unknown }
public enum LocalProviderProtocolChoice { Auto, Chat, Responses, Anthropic, Unknown }
public enum LocalEnvMergeMode { Fill, Replace, Unknown }

public static class WireEnums
{
    internal static readonly Dictionary<Type, object> Maps = new()
    {
        [typeof(LocalImportSource)] = new EnumMap<LocalImportSource>(LocalImportSource.Unknown,
            (LocalImportSource.ClaudeCode, "claude_code"), (LocalImportSource.Codex, "codex"), (LocalImportSource.OpenCode, "open_code"),
            (LocalImportSource.GeminiCli, "gemini_cli"), (LocalImportSource.CopilotCli, "copilot_cli"), (LocalImportSource.Pi, "pi"),
            (LocalImportSource.OhMyPi, "oh_my_pi"), (LocalImportSource.ZCode, "z_code")),
        [typeof(LocalImportStatus)] = new EnumMap<LocalImportStatus>(LocalImportStatus.Unknown,
            (LocalImportStatus.Created, "created"), (LocalImportStatus.Updated, "updated"), (LocalImportStatus.Unchanged, "unchanged"),
            (LocalImportStatus.Failed, "failed")),
        [typeof(LocalRewindScope)] = new EnumMap<LocalRewindScope>(LocalRewindScope.Unknown,
            (LocalRewindScope.Conversation, "conversation"), (LocalRewindScope.Files, "files"), (LocalRewindScope.Both, "both")),
        [typeof(LocalFileRestoreAction)] = new EnumMap<LocalFileRestoreAction>(LocalFileRestoreAction.Unknown,
            (LocalFileRestoreAction.Restore, "restore"), (LocalFileRestoreAction.Delete, "delete"), (LocalFileRestoreAction.Recreate, "recreate")),
        [typeof(LocalFileSkipReason)] = new EnumMap<LocalFileSkipReason>(LocalFileSkipReason.Unknown,
            (LocalFileSkipReason.ChangedSince, "changed_since"), (LocalFileSkipReason.ChangedBetween, "changed_between"),
            (LocalFileSkipReason.SplitTurn, "split_turn"), (LocalFileSkipReason.ContentMissing, "content_missing"),
            (LocalFileSkipReason.OutsideRoot, "outside_root"), (LocalFileSkipReason.Symlink, "symlink"), (LocalFileSkipReason.NotAFile, "not_a_file"),
            (LocalFileSkipReason.InUse, "in_use"), (LocalFileSkipReason.Failed, "failed")),
        [typeof(LocalScheduleRunStatus)] = new EnumMap<LocalScheduleRunStatus>(LocalScheduleRunStatus.Unknown,
            (LocalScheduleRunStatus.Running, "running"), (LocalScheduleRunStatus.Succeeded, "succeeded"), (LocalScheduleRunStatus.Failed, "failed"),
            (LocalScheduleRunStatus.Skipped, "skipped")),
        [typeof(LocalErrorCode)] = new EnumMap<LocalErrorCode>(LocalErrorCode.Unknown,
            (LocalErrorCode.ParseError, "parse_error"), (LocalErrorCode.InvalidRequest, "invalid_request"),
            (LocalErrorCode.MethodNotFound, "method_not_found"), (LocalErrorCode.InvalidParams, "invalid_params"),
            (LocalErrorCode.Internal, "internal"), (LocalErrorCode.VersionMismatch, "version_mismatch"),
            (LocalErrorCode.NotFound, "not_found"), (LocalErrorCode.Conflict, "conflict"),
            (LocalErrorCode.Unavailable, "unavailable"), (LocalErrorCode.PermissionDenied, "permission_denied")),
        [typeof(LocalTitleSource)] = new EnumMap<LocalTitleSource>(LocalTitleSource.Unknown,
            (LocalTitleSource.Placeholder, "placeholder"), (LocalTitleSource.Auto, "auto"), (LocalTitleSource.User, "user")),
        [typeof(LocalSessionState)] = new EnumMap<LocalSessionState>(LocalSessionState.Unknown,
            (LocalSessionState.Idle, "idle"), (LocalSessionState.Running, "running"), (LocalSessionState.Waiting, "waiting"),
            (LocalSessionState.Interrupted, "interrupted"), (LocalSessionState.Archived, "archived")),
        [typeof(LocalPermissionPreset)] = new EnumMap<LocalPermissionPreset>(LocalPermissionPreset.Unknown,
            (LocalPermissionPreset.ReadOnly, "read_only"), (LocalPermissionPreset.Ask, "ask"),
            (LocalPermissionPreset.AcceptEdits, "accept_edits"), (LocalPermissionPreset.FullAccess, "full_access")),
        [typeof(LocalEffort)] = new EnumMap<LocalEffort>(LocalEffort.Unknown,
            (LocalEffort.Low, "low"), (LocalEffort.Medium, "medium"), (LocalEffort.High, "high")),
        [typeof(LocalEngine)] = new EnumMap<LocalEngine>(LocalEngine.Unknown,
            (LocalEngine.Native, "native"), (LocalEngine.Codex, "codex"), (LocalEngine.ClaudeCode, "claude_code")),
        [typeof(LocalDelivery)] = new EnumMap<LocalDelivery>(LocalDelivery.Unknown,
            (LocalDelivery.Steer, "steer"), (LocalDelivery.Queue, "queue")),
        [typeof(LocalSessionContext)] = new EnumMap<LocalSessionContext>(LocalSessionContext.Unknown,
            (LocalSessionContext.Fork, "fork"), (LocalSessionContext.Fresh, "fresh")),
        [typeof(LocalIsolation)] = new EnumMap<LocalIsolation>(LocalIsolation.Unknown,
            (LocalIsolation.Worktree, "worktree"), (LocalIsolation.Shared, "shared")),
        [typeof(LocalTaskKind)] = new EnumMap<LocalTaskKind>(LocalTaskKind.Unknown,
            (LocalTaskKind.Shell, "shell"), (LocalTaskKind.DevServer, "dev_server"), (LocalTaskKind.Subagent, "subagent"),
            (LocalTaskKind.Session, "session"), (LocalTaskKind.Monitor, "monitor"), (LocalTaskKind.Schedule, "schedule"),
            (LocalTaskKind.Build, "build"), (LocalTaskKind.Simulator, "simulator"), (LocalTaskKind.Mcp, "mcp"), (LocalTaskKind.Cloud, "cloud")),
        [typeof(LocalTaskState)] = new EnumMap<LocalTaskState>(LocalTaskState.Unknown,
            (LocalTaskState.Queued, "queued"), (LocalTaskState.Running, "running"), (LocalTaskState.Waiting, "waiting"),
            (LocalTaskState.Succeeded, "succeeded"), (LocalTaskState.Failed, "failed"), (LocalTaskState.Stopped, "stopped"), (LocalTaskState.Lost, "lost")),
        [typeof(LocalLifetime)] = new EnumMap<LocalLifetime>(LocalLifetime.Unknown,
            (LocalLifetime.Turn, "turn"), (LocalLifetime.Session, "session"), (LocalLifetime.Pinned, "pinned")),
        [typeof(LocalToolStatus)] = new EnumMap<LocalToolStatus>(LocalToolStatus.Unknown,
            (LocalToolStatus.Ok, "ok"), (LocalToolStatus.Error, "error"), (LocalToolStatus.Denied, "denied"), (LocalToolStatus.Interrupted, "interrupted")),
        [typeof(LocalDecision)] = new EnumMap<LocalDecision>(LocalDecision.Unknown,
            (LocalDecision.AllowOnce, "allow_once"), (LocalDecision.AllowAlways, "allow_always"), (LocalDecision.Reject, "reject"),
            (LocalDecision.Cancelled, "cancelled"), (LocalDecision.Unavailable, "unavailable")),
        [typeof(LocalApprovalReply)] = new EnumMap<LocalApprovalReply>(LocalApprovalReply.Unknown,
            (LocalApprovalReply.Answered, "answered"), (LocalApprovalReply.AlreadyAnswered, "already_answered"), (LocalApprovalReply.Expired, "expired")),
        [typeof(LocalTodoStatus)] = new EnumMap<LocalTodoStatus>(LocalTodoStatus.Unknown,
            (LocalTodoStatus.Pending, "pending"), (LocalTodoStatus.InProgress, "in_progress"), (LocalTodoStatus.Completed, "completed")),
        [typeof(LocalTurnOutcome)] = new EnumMap<LocalTurnOutcome>(LocalTurnOutcome.Unknown,
            (LocalTurnOutcome.Completed, "completed"), (LocalTurnOutcome.Interrupted, "interrupted"),
            (LocalTurnOutcome.Failed, "failed"), (LocalTurnOutcome.StepLimit, "step_limit")),
        [typeof(LocalStreamChannel)] = new EnumMap<LocalStreamChannel>(LocalStreamChannel.Unknown,
            (LocalStreamChannel.Text, "text"), (LocalStreamChannel.Reasoning, "reasoning")),
        [typeof(LocalAttachmentKind)] = new EnumMap<LocalAttachmentKind>(LocalAttachmentKind.Unknown,
            (LocalAttachmentKind.Image, "image"), (LocalAttachmentKind.Pdf, "pdf"), (LocalAttachmentKind.File, "file")),
        [typeof(LocalFileHitKind)] = new EnumMap<LocalFileHitKind>(LocalFileHitKind.Unknown,
            (LocalFileHitKind.File, "file"), (LocalFileHitKind.Dir, "dir")),
        [typeof(LocalCommandSource)] = new EnumMap<LocalCommandSource>(LocalCommandSource.Unknown,
            (LocalCommandSource.Project, "project"), (LocalCommandSource.User, "user")),
        [typeof(LocalProviderKind)] = new EnumMap<LocalProviderKind>(LocalProviderKind.Unknown,
            (LocalProviderKind.Pai, "pai"), (LocalProviderKind.Profile, "profile"), (LocalProviderKind.Agent, "agent")),
        [typeof(LocalWireProtocol)] = new EnumMap<LocalWireProtocol>(LocalWireProtocol.Unknown,
            (LocalWireProtocol.Chat, "chat"), (LocalWireProtocol.Responses, "responses"), (LocalWireProtocol.Anthropic, "anthropic")),
        [typeof(LocalProviderProtocolChoice)] = new EnumMap<LocalProviderProtocolChoice>(LocalProviderProtocolChoice.Unknown,
            (LocalProviderProtocolChoice.Auto, "auto"), (LocalProviderProtocolChoice.Chat, "chat"),
            (LocalProviderProtocolChoice.Responses, "responses"), (LocalProviderProtocolChoice.Anthropic, "anthropic")),
        [typeof(LocalEnvMergeMode)] = new EnumMap<LocalEnvMergeMode>(LocalEnvMergeMode.Unknown,
            (LocalEnvMergeMode.Fill, "fill"), (LocalEnvMergeMode.Replace, "replace")),
    };

    public static T Parse<T>(string name) where T : struct, Enum => EnumMap<T>.Instance.Parse(name);
}

public static class LocalEnumExtensions
{
    public static bool IsTerminal(this LocalTaskState state) =>
        state is LocalTaskState.Succeeded or LocalTaskState.Failed or LocalTaskState.Stopped or LocalTaskState.Lost;

    public static bool IsActive(this LocalTaskState state) =>
        state is LocalTaskState.Queued or LocalTaskState.Running or LocalTaskState.Waiting;

    public static bool Allows(this LocalDecision decision) => decision is LocalDecision.AllowOnce or LocalDecision.AllowAlways;
}
