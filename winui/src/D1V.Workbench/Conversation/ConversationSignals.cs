using System.ComponentModel;
using D1V.Core.Transcript;
using D1V.Platform.Notifications;

namespace D1V.Workbench.Conversation;

/// <summary>
/// Turn start, finish and "needs approval" of the shown session, as taskbar progress and toasts
/// through the platform services. The shell's ShellCoordinator does the same for every session
/// from <c>ISessionCatalog.SessionEvent</c>; use this only where no coordinator runs (the
/// conversation host), so a session is not signalled twice.
/// </summary>
public sealed class ConversationSignals : IDisposable
{
    private readonly ConversationViewModel _model;
    private readonly ITaskbarService _taskbar;
    private readonly INotificationService? _notifications;
    private readonly Func<IntPtr> _window;
    private readonly Func<bool> _isForeground;
    private bool _working;

    public ConversationSignals(ConversationViewModel model, ITaskbarService taskbar, Func<IntPtr> window, INotificationService? notifications = null,
        Func<bool>? isForeground = null)
    {
        _model = model;
        _taskbar = taskbar;
        _window = window;
        _notifications = notifications;
        _isForeground = isForeground ?? (() => true);
        _model.PropertyChanged += OnChanged;
        _model.AnswerArrived += OnAnswer;
        _model.ApprovalArrived += OnApproval;
        Apply();
    }

    private void OnChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(ConversationViewModel.IsWorking) or nameof(ConversationViewModel.IsEmpty)) Apply();
    }

    private void Apply()
    {
        var working = _model.IsWorking;
        var waiting = _model.State.PendingApprovals.Count > 0;
        if (working == _working && !waiting) return;
        _working = working;
        _taskbar.SetProgress(_window(), waiting ? TaskbarProgress.Paused : working ? TaskbarProgress.Indeterminate : TaskbarProgress.None);
    }

    private void OnAnswer(string text)
    {
        Apply();
        if (_isForeground()) return;
        var title = _model.Session?.Title ?? "";
        _notifications?.Show(new SessionNotification(_model.SessionId, AttentionKind.TurnFinished, title, Shorten(LocalTurnAnswer.Spoken(text))));
    }

    private void OnApproval(LocalApprovalEntry entry)
    {
        _taskbar.SetProgress(_window(), TaskbarProgress.Paused);
        if (_isForeground()) return;
        _taskbar.Flash(_window());
        // Approve only for low-risk requests, bound to this exact request (ApprovalToastPolicy).
        var toast = ApprovalToastPolicy.Build(_model.SessionId, _model.Session?.Title ?? "", _model.Session?.Cwd, entry.Approval);
        if (_notifications is IApprovalNotifications approvals) approvals.ShowApproval(toast);
    }

    private static string Shorten(string text) => text.Length > 180 ? text[..180] + "…" : text;

    public void Dispose()
    {
        _model.PropertyChanged -= OnChanged;
        _model.AnswerArrived -= OnAnswer;
        _model.ApprovalArrived -= OnApproval;
        _taskbar.SetProgress(_window(), TaskbarProgress.None);
    }
}
