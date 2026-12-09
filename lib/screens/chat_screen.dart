import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:d1vai_app/models/message.dart';
import 'package:d1vai_app/models/model_config.dart';
import 'package:d1vai_app/models/outbox.dart';
import 'package:d1vai_app/models/project.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:provider/provider.dart';
import 'package:d1vai_app/services/chat_service.dart';
import 'package:d1vai_app/services/d1vai_service.dart';
import 'package:d1vai_app/services/model_config_service.dart';
import 'package:d1vai_app/services/workspace_service.dart';
import 'package:d1vai_app/l10n/app_localizations.dart';
import 'package:d1vai_app/providers/macos_menu_controller.dart';
import 'package:d1vai_app/providers/project_provider.dart';
import 'package:d1vai_app/utils/billing_errors.dart';
import 'package:d1vai_app/utils/error_utils.dart';
import 'package:d1vai_app/utils/message_parser.dart';
import 'package:d1vai_app/widgets/chat/message_list.dart';
import 'package:d1vai_app/widgets/chat/message_input.dart';
import 'package:d1vai_app/widgets/chat/outbox/outbox_widgets.dart';
import 'package:d1vai_app/widgets/chat/chat_screen_states.dart';
import 'package:d1vai_app/widgets/chat/floating_preview_dock.dart';
import 'package:d1vai_app/widgets/insufficient_balance_dialog.dart';
import 'package:d1vai_app/widgets/plan/plan_limit_sheet.dart';
import 'package:d1vai_app/widgets/chat/status_pill.dart';
import 'package:d1vai_app/widgets/alert.dart';
import 'package:d1vai_app/widgets/app_menu_button.dart';
import 'package:d1vai_app/widgets/progress_widget.dart';
import 'package:d1vai_app/widgets/snackbar_helper.dart';
import 'package:d1vai_app/utils/preview_url.dart';
import 'package:d1vai_app/widgets/chat/project_chat/chat_engine_mode.dart';
import 'package:d1vai_app/widgets/chat/project_chat/project_chat_top_bar.dart';

class _OutboxAborted implements Exception {
  const _OutboxAborted();

  @override
  String toString() => 'outbox_aborted';
}

enum _ChatAppBarAction {
  openOverview,
  openFiles,
  openEnvironment,
  openDatabase,
  openPayment,
  openDeployHistory,
  openAnalytics,
  redeployPreview,
  refresh,
  clearChat,
}

/// The plan's cloud workspace hours are used up: waiting cannot help.
class _WorkspaceLimitReached implements Exception {
  const _WorkspaceLimitReached();
}

class _PendingAppendItem {
  final ChatMessage message;
  final String? wsKey;
  final int delayMs;

  const _PendingAppendItem({
    required this.message,
    this.wsKey,
    this.delayMs = 0,
  });
}

/// Main chat screen for AI conversations
class ChatScreen extends StatefulWidget {
  final String projectId;
  final String? autoprompt;

  const ChatScreen({super.key, required this.projectId, this.autoprompt});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final ChatService _chatService = ChatService();
  final D1vaiService _d1vaiService = D1vaiService();
  late final WorkspaceService _workspaceService;
  final ModelConfigService _modelConfigService = ModelConfigService();
  late final MacosMenuController _macosMenuController;
  final ScrollController _scrollController = ScrollController();
  final List<ChatMessage> _messages = [];
  final Map<String, MessageStatus> _messageStatuses = {};
  final TextEditingController _inputController = TextEditingController();
  final FocusNode _inputFocusNode = FocusNode();

  // Session UI phase (align with ProjectChatTab mobile status label)
  bool _sessionDone = false;
  bool _sessionError = false;

  bool _isLoading = false;
  bool _isLoadingHistory = false;
  bool _isLoadingMoreHistory = false;
  bool _hasMoreHistory = true;
  DateTime? _oldestMessageAt;
  String? _currentSessionId;
  String? _lastSessionModelId;
  String? _lastSessionEngine;

  // Outbox queue (mobile-friendly message queue)
  final List<OutboxItem> _outboxItems = <OutboxItem>[];
  OutboxMode _outboxMode = OutboxMode.idle;
  bool _outboxDrainInFlight = false;
  int _outboxAbortToken = 0;
  final StreamController<void> _outboxSignals =
      StreamController<void>.broadcast(sync: true);
  bool _outboxCollapsed = false;

  // WebSocket runtime (mirrors responsibilities from ProjectChatTab / web ChatSection)
  String? _activeWsSessionId;
  String? _activeWsUrlOverride;
  WebSocket? _webSocket;
  StreamSubscription? _webSocketSubscription;
  Timer? _reconnectTimer;
  int _reconnectAttempts = 0;
  bool _manualWsClose = false;
  bool _autoConnectDisabled = false;
  final Set<String> _seenWsKeys = <String>{};
  final Map<String, int> _recentEventFingerprints = <String, int>{};
  final List<_PendingAppendItem> _pendingAppendQueue = <_PendingAppendItem>[];
  final Set<String> _pendingAppendWsKeys = <String>{};
  Timer? _pendingAppendTimer;
  _WsConnectionState _wsConnState = _WsConnectionState.idle;

  final StringBuffer _assistantDeltaBuffer = StringBuffer();
  int _assistantDeltaChars = 0;
  Timer? _assistantDeltaFlushTimer;

  bool _autopromptHandled = false;

  WorkspaceStateInfo? _workspaceState;
  WorkspacePhase _workspacePhase = WorkspacePhase.unknown;
  String? _workspaceError;

  /// Set while the backend refuses the workspace with a plan limit (40302).
  PlanLimitKind? _planLimit;
  Timer? _workspacePollTimer;
  bool _workspacePollInFlight = false;
  bool _workspaceWarmupInFlight = false;
  int _workspacePollErrorStreak = 0;
  bool _workspaceWarmupVisible = false;
  bool _workspaceWarmupCompleted = false;
  String? _workspaceWarmupMessage;

  List<ModelInfo> _availableModels = <ModelInfo>[];
  String _selectedModelId = '';
  ChatEngineMode _selectedEngineMode = ChatEngineMode.thinkHard;
  bool _isLoadingModels = false;
  bool _isSwitchingModel = false;
  bool _hasLoadedModelConfig = false;
  Timer? _modelConfigRetryTimer;

  String? _miniPreviewUrl;
  int _miniPreviewReloadVersion = 0;
  Timer? _deployStatusPollTimer;
  int _deployStatusPollRun = 0;
  DateTime? _lastPreviewDeployCompletedAt;
  late BuildContext _stableUiContext;

  @override
  void initState() {
    super.initState();
    final cachedProject = Provider.of<ProjectProvider>(
      context,
      listen: false,
    ).getProjectById(widget.projectId);
    _workspaceService = WorkspaceService(
      organizationId: cachedProject?.organizationId,
    );
    _macosMenuController = Provider.of<MacosMenuController>(
      context,
      listen: false,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final cached = Provider.of<ProjectProvider>(
        context,
        listen: false,
      ).getProjectById(widget.projectId);
      if (cached == null) return;
      _macosMenuController.setCurrentProjectContext(
        id: cached.id,
        name: cached.projectName.trim().isEmpty
            ? cached.id
            : cached.projectName,
      );
    });
    unawaited(_bootstrapWorkspaceForProject(cachedProject));
    unawaited(_initialize());
    unawaited(_syncMiniPreviewUrl());
  }

  Future<void> _bootstrapWorkspaceForProject(UserProject? cachedProject) async {
    try {
      final project =
          cachedProject ??
          await _d1vaiService.getUserProjectById(widget.projectId);
      _workspaceService.setOrganization(project.organizationId);
    } catch (_) {}
    if (mounted) await _bootstrapWorkspace();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _stableUiContext = Navigator.of(context, rootNavigator: true).context;
  }

  @override
  void didUpdateWidget(covariant ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.projectId != widget.projectId) {
      _deployStatusPollTimer?.cancel();
      _deployStatusPollRun += 1;
      setState(() {
        _miniPreviewUrl = null;
        _miniPreviewReloadVersion = 0;
      });
      unawaited(_bootstrapWorkspaceForProject(null));
      unawaited(_syncMiniPreviewUrl());
    }
  }

  @override
  void dispose() {
    _macosMenuController.clearCurrentProjectContext(
      expectedId: widget.projectId,
    );
    _assistantDeltaFlushTimer?.cancel();
    _pendingAppendTimer?.cancel();
    _reconnectTimer?.cancel();
    _workspacePollTimer?.cancel();
    _modelConfigRetryTimer?.cancel();
    _deployStatusPollTimer?.cancel();
    _deployStatusPollRun += 1;
    // Ends a drain loop that is still waiting for the workspace.
    _outboxAbortToken += 1;
    _webSocketSubscription?.cancel();
    _outboxSignals.close();
    _inputController.dispose();
    _inputFocusNode.dispose();
    _manualWsClose = true;
    _webSocket?.close(1000, 'dispose');
    _scrollController.dispose();
    super.dispose();
  }

  void _signalOutbox() {
    try {
      _outboxSignals.add(null);
    } catch (_) {}
  }

  void _abortOutboxDrain() {
    _outboxAbortToken += 1;
    _outboxDrainInFlight = false;
    _signalOutbox();
  }

  void _setOutboxMode(OutboxMode next) {
    if (_outboxMode == next) return;
    if (!mounted) {
      _outboxMode = next;
      return;
    }
    setState(() {
      _outboxMode = next;
    });
  }

  bool _isStopping = false;

  /// Session that a stop request should target, if a reply is in progress.
  String? _stoppableSessionId() {
    if (!(_isLoading || _hasActiveStreaming())) return null;
    final sid =
        ((_activeWsSessionId ?? '').trim().isNotEmpty
                ? _activeWsSessionId!
                : (_currentSessionId ?? ''))
            .trim();
    return sid.isEmpty ? null : sid;
  }

  /// Stops the running generation (`POST /api/projects/sessions/{sid}/cancel`).
  Future<void> _stopGeneration() async {
    final sid = _stoppableSessionId();
    if (sid == null || _isStopping) return;
    setState(() => _isStopping = true);
    try {
      await _d1vaiService.cancelProjectSession(sid);
      if (!mounted) return;
      setState(() {
        // The stream normally reports completion itself; make sure the
        // composer returns to idle even if that event is lost.
        _sessionDone = true;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context
                .tr('chat_stop_failed', 'Could not stop: {error}')
                .replaceAll('{error}', humanizeError(e)),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _isStopping = false);
    }
  }

  bool _hasActiveStreaming() {
    final activeSid = (_activeWsSessionId ?? '').trim();
    return _wsConnState == _WsConnectionState.connected &&
        !_autoConnectDisabled &&
        !_sessionDone &&
        !_sessionError &&
        activeSid.isNotEmpty;
  }

  String? _normalizeSessionConfigValue(String? value) {
    final trimmed = value?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  bool _canContinueCurrentSession() {
    final sid = _normalizeSessionConfigValue(_currentSessionId);
    if (sid == null) return false;
    return _normalizeSessionConfigValue(_lastSessionModelId) ==
            _normalizeSessionConfigValue(_selectedModelId) &&
        _normalizeSessionConfigValue(_lastSessionEngine) ==
            _normalizeSessionConfigValue(_selectedEngine);
  }

  void _rememberSessionConfig({String? modelId, String? engine}) {
    _lastSessionModelId = _normalizeSessionConfigValue(modelId);
    _lastSessionEngine = _normalizeSessionConfigValue(engine);
  }

  bool _isTaskIdleForQueue() {
    final working =
        _isLoading ||
        _wsConnState == _WsConnectionState.connecting ||
        _hasActiveStreaming();
    return !working;
  }

  Future<void> _sleepAbortable(Duration d, int token) async {
    final deadline = DateTime.now().add(d);
    while (DateTime.now().isBefore(deadline)) {
      if (_outboxAbortToken != token) throw const _OutboxAborted();
      final remaining = deadline.difference(DateTime.now());
      final step = remaining.inMilliseconds.clamp(0, 120);
      try {
        await Future.any<void>([
          Future<void>.delayed(Duration(milliseconds: step)),
          _outboxSignals.stream.first,
        ]);
      } catch (_) {
        throw const _OutboxAborted();
      }
    }
  }

  Future<void> _waitForWorkspaceReady(int token) async {
    if (_workspacePhase == WorkspacePhase.ready) return;
    _setOutboxMode(OutboxMode.waitingWorkspace);
    while (_workspacePhase != WorkspacePhase.ready) {
      if (_outboxAbortToken != token) throw const _OutboxAborted();
      try {
        await _ensureWorkspaceReadyForSend();
      } catch (_) {}
      if (_workspacePhase == WorkspacePhase.ready) return;
      // Retrying every 700ms would only hammer a backend that keeps
      // answering "hours used up".
      if (_planLimit != null) throw const _WorkspaceLimitReached();
      try {
        await Future.any<void>([
          Future<void>.delayed(const Duration(milliseconds: 700)),
          _outboxSignals.stream.first,
        ]);
      } catch (_) {
        throw const _OutboxAborted();
      }
    }
  }

  Future<bool> _waitForTaskIdle(int token) async {
    if (_isTaskIdleForQueue()) return false;
    _setOutboxMode(OutboxMode.waitingTask);
    while (!_isTaskIdleForQueue()) {
      if (_outboxAbortToken != token) throw const _OutboxAborted();
      try {
        await Future.any<void>([
          Future<void>.delayed(const Duration(milliseconds: 250)),
          _outboxSignals.stream.first,
        ]);
      } catch (_) {
        throw const _OutboxAborted();
      }
    }
    return true;
  }

  void _outboxEnqueue(String prompt) {
    final p = prompt.trim();
    if (p.isEmpty) return;
    final needsCooldown = !_isTaskIdleForQueue();
    setState(() {
      _outboxItems.add(
        OutboxItem(
          id: 'q-${DateTime.now().millisecondsSinceEpoch}-${_outboxItems.length}',
          prompt: p,
          enqueuedAt: DateTime.now(),
          needsCooldownAfterIdle: needsCooldown,
          status: OutboxItemStatus.queued,
        ),
      );
    });
    _signalOutbox();
    unawaited(_drainOutbox());
  }

  void _outboxDelete(OutboxItem item) {
    _abortOutboxDrain();
    setState(() {
      _outboxItems.removeWhere((x) => x.id == item.id);
    });
    _signalOutbox();
    unawaited(_drainOutbox());
  }

  void _outboxUpdate(OutboxItem item, String nextPrompt) {
    final next = nextPrompt.trim();
    _abortOutboxDrain();
    setState(() {
      final idx = _outboxItems.indexWhere((x) => x.id == item.id);
      if (idx == -1) return;
      if (next.isEmpty) {
        _outboxItems.removeAt(idx);
      } else {
        _outboxItems[idx] = _outboxItems[idx].copyWith(
          prompt: next,
          status: OutboxItemStatus.queued,
          error: null,
        );
      }
    });
    _signalOutbox();
    unawaited(_drainOutbox());
  }

  void _outboxClear() {
    _abortOutboxDrain();
    setState(() {
      _outboxItems.clear();
      _outboxMode = OutboxMode.idle;
    });
    unawaited(_maybePowerSaveCloseWebSocket());
  }

  bool _outboxHasFailed() =>
      _outboxItems.any((x) => x.status == OutboxItemStatus.failed);

  Future<void> _maybePowerSaveCloseWebSocket() async {
    if (_outboxItems.isNotEmpty) return;
    if (_hasActiveStreaming()) return;
    if (_pendingAppendQueue.isNotEmpty || _pendingAppendTimer != null) return;
    if (_wsConnState != _WsConnectionState.connected) return;
    await _closeWebSocket(manual: true);
  }

  Future<void> _drainOutbox() async {
    if (_outboxDrainInFlight) return;
    if (_outboxItems.isEmpty) {
      _setOutboxMode(OutboxMode.idle);
      unawaited(_maybePowerSaveCloseWebSocket());
      return;
    }
    if (_outboxHasFailed()) {
      _setOutboxMode(OutboxMode.pausedError);
      return;
    }

    _outboxDrainInFlight = true;
    final token = _outboxAbortToken;
    try {
      final nextIndex = _outboxItems.indexWhere(
        (x) => x.status == OutboxItemStatus.queued,
      );
      if (nextIndex == -1) return;
      final next = _outboxItems[nextIndex];

      try {
        await _waitForWorkspaceReady(token);
        final waited = await _waitForTaskIdle(token);
        if (waited || next.needsCooldownAfterIdle) {
          await _sleepAbortable(const Duration(milliseconds: 1500), token);
        }
      } on _OutboxAborted {
        return;
      } on _WorkspaceLimitReached {
        if (!mounted) return;
        final loc = AppLocalizations.of(context);
        setState(() {
          final i = _outboxItems.indexWhere((x) => x.id == next.id);
          if (i != -1) {
            _outboxItems[i] = _outboxItems[i].copyWith(
              status: OutboxItemStatus.failed,
              error:
                  loc?.translate('plan_limit_workspace_error') ??
                  'Your cloud workspace hours for this month are used up.',
            );
          }
        });
        _showPlanLimit();
        return;
      }
      if (_outboxAbortToken != token) return;
      if (!mounted) return;

      final idx = _outboxItems.indexWhere((x) => x.id == next.id);
      if (idx == -1) return;
      if (_outboxItems[idx].status != OutboxItemStatus.queued) return;

      _setOutboxMode(OutboxMode.dispatching);
      setState(() {
        _outboxItems[idx] = _outboxItems[idx].copyWith(
          status: OutboxItemStatus.running,
          error: null,
        );
      });

      try {
        await _dispatchPrompt(next.prompt);
        if (!mounted) return;
        setState(() {
          _outboxItems.removeWhere((x) => x.id == next.id);
        });
      } catch (e) {
        if (!mounted) return;
        setState(() {
          final i = _outboxItems.indexWhere((x) => x.id == next.id);
          if (i != -1) {
            _outboxItems[i] = _outboxItems[i].copyWith(
              status: OutboxItemStatus.failed,
              error: e.toString(),
            );
          }
          _outboxMode = OutboxMode.pausedError;
        });
      }
    } finally {
      _outboxDrainInFlight = false;
      if (_outboxAbortToken == token) {
        if (_outboxHasFailed()) {
          _setOutboxMode(OutboxMode.pausedError);
        } else if (_outboxItems.isEmpty) {
          _setOutboxMode(OutboxMode.idle);
        } else {
          _setOutboxMode(OutboxMode.idle);
          unawaited(_drainOutbox());
        }
      }
      _signalOutbox();
    }
  }

  Future<void> _initialize() async {
    await _loadEngineModePreference();
    await _refreshHistory(attemptReconnect: true);
    await _maybeRunAutoprompt();
  }

  String get _selectedEngine =>
      _selectedEngineMode == ChatEngineMode.fast ? 'claude' : 'codex';

  ChatEngineMode _engineModeFromStoredValue(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'fast':
      case 'claude':
        return ChatEngineMode.fast;
      case 'think_hard':
      case 'codex':
      default:
        return ChatEngineMode.thinkHard;
    }
  }

  String _engineModeStorageValue(ChatEngineMode mode) {
    return mode == ChatEngineMode.fast ? 'fast' : 'think_hard';
  }

  Future<void> _loadEngineModePreference() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = (prefs.getString(chatEngineModeCacheKey) ?? '').trim();
      final legacyRaw = (prefs.getString('project_chat_engine_mode') ?? '')
          .trim();
      final next = _engineModeFromStoredValue(raw.isNotEmpty ? raw : legacyRaw);
      await prefs.setString(
        chatEngineModeCacheKey,
        _engineModeStorageValue(next),
      );
      await prefs.remove('project_chat_engine_mode');
      if (!mounted) {
        _selectedEngineMode = next;
        return;
      }
      setState(() {
        _selectedEngineMode = next;
      });
    } catch (_) {}
  }

  Future<void> _syncMiniPreviewUrl({bool bumpVersion = false}) async {
    try {
      final cachedProject = Provider.of<ProjectProvider>(
        context,
        listen: false,
      ).getProjectById(widget.projectId);
      final cachedUrl =
          (cachedProject?.preferredPreviewUrl ??
                  cachedProject?.latestProdDeploymentUrl ??
                  '')
              .trim();
      if (cachedUrl.isNotEmpty &&
          cachedUrl != (_miniPreviewUrl ?? '').trim() &&
          mounted) {
        setState(() {
          _miniPreviewUrl = cachedUrl;
          _miniPreviewReloadVersion += 1;
        });
      }
    } catch (_) {}

    try {
      final project = await _d1vaiService.getUserProjectById(widget.projectId);
      final next =
          (project.preferredPreviewUrl ?? project.latestProdDeploymentUrl ?? '')
              .trim();
      final projectName = project.projectName.trim().isEmpty
          ? project.id
          : project.projectName.trim();
      if (mounted) {
        Provider.of<MacosMenuController>(
          context,
          listen: false,
        ).setCurrentProjectContext(id: project.id, name: projectName);
      }
      if (!mounted) return;
      if (next.isEmpty) {
        if ((_miniPreviewUrl ?? '').isNotEmpty || bumpVersion) {
          setState(() {
            _miniPreviewUrl = null;
            if (bumpVersion) _miniPreviewReloadVersion += 1;
          });
        }
        return;
      }

      final changed = next != (_miniPreviewUrl ?? '').trim();
      if (!changed && !bumpVersion) return;
      setState(() {
        _miniPreviewUrl = next;
        if (changed || bumpVersion) {
          _miniPreviewReloadVersion += 1;
        }
      });
    } catch (_) {
      if (!mounted || !bumpVersion) return;
      setState(() {
        _miniPreviewReloadVersion += 1;
      });
    }
  }

  void _refreshMiniPreview({bool fetchLatestUrl = false}) {
    if (fetchLatestUrl) {
      unawaited(_syncMiniPreviewUrl(bumpVersion: true));
      return;
    }
    if (!mounted) return;
    setState(() {
      _miniPreviewReloadVersion += 1;
    });
  }

  void _scheduleWorkspacePoll(WorkspacePhase phase) {
    _workspacePollTimer?.cancel();
    if (!mounted) return;

    Duration delay;
    switch (phase) {
      case WorkspacePhase.ready:
        delay = const Duration(minutes: 10);
        break;
      case WorkspacePhase.starting:
      case WorkspacePhase.syncing:
      case WorkspacePhase.unknown:
        delay = const Duration(seconds: 5);
        break;
      case WorkspacePhase.standby:
      case WorkspacePhase.archived:
        delay = const Duration(minutes: 1);
        break;
      case WorkspacePhase.error:
        delay = Duration(
          milliseconds: (5000 * (1 << _workspacePollErrorStreak.clamp(0, 6)))
              .clamp(5000, 5 * 60 * 1000),
        );
        break;
    }

    _workspacePollTimer = Timer(delay, () {
      if (!mounted) return;
      unawaited(_refreshWorkspaceStatus(bypassCache: true));
    });
  }

  Future<void> _refreshWorkspaceStatus({required bool bypassCache}) async {
    if (_workspacePollInFlight) return;
    _workspacePollInFlight = true;
    try {
      final st = await _workspaceService.getWorkspaceStatus(
        bypassCache: bypassCache,
      );
      if (!mounted) return;
      final phase = normalizeWorkspacePhase(st);
      // Polls mostly repeat the last answer: rebuild only on a change.
      final previous = _workspaceState;
      final changed =
          phase != _workspacePhase ||
          _workspaceError != null ||
          _planLimit != null ||
          previous == null ||
          previous.status != st.status ||
          previous.ip != st.ip ||
          previous.port != st.port;
      if (changed) {
        setState(() {
          _workspaceState = st;
          _workspacePhase = phase;
          _workspaceError = null;
          _planLimit = null;
        });
      }
      if (phase == WorkspacePhase.ready) {
        unawaited(_loadModelConfigIfPossible());
      }
      _signalOutbox();
      unawaited(_drainOutbox());
      _workspacePollErrorStreak = 0;
      _scheduleWorkspacePoll(phase);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _workspacePhase = WorkspacePhase.error;
        _workspaceError = humanizeError(e);
        _planLimit = planLimitKindOf(e);
      });
      _signalOutbox();
      _workspacePollErrorStreak += 1;
      _scheduleWorkspacePoll(WorkspacePhase.error);
    } finally {
      _workspacePollInFlight = false;
    }
  }

  Future<void> _bootstrapWorkspace() async {
    // Models come from the backend and do not need a running workspace.
    unawaited(_loadModelConfigIfPossible());
    await _refreshWorkspaceStatus(bypassCache: true);
    // Best-effort warmup in background to improve first-send UX.
    if (_workspacePhase != WorkspacePhase.ready) {
      unawaited(_maybeWarmupWorkspace());
    }
  }

  Future<void> _maybeWarmupWorkspace() async {
    if (_workspaceWarmupInFlight) return;
    if (_workspacePhase == WorkspacePhase.ready) return;
    _workspaceWarmupInFlight = true;
    try {
      final conn = await _workspaceService.ensureWorkspaceReady();
      if (!mounted) return;
      setState(() {
        _workspaceState = WorkspaceStateInfo(
          status: conn.rawStatus ?? _workspaceState?.status,
          ip: conn.ip,
          port: conn.port,
        );
        _workspacePhase = WorkspacePhase.ready;
        _workspaceError = null;
        _planLimit = null;
      });
      unawaited(_loadModelConfigIfPossible());
      _signalOutbox();
      unawaited(_drainOutbox());
      _workspacePollErrorStreak = 0;
      _scheduleWorkspacePoll(WorkspacePhase.ready);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _workspacePhase = WorkspacePhase.error;
        _workspaceError = humanizeError(e);
        _planLimit = planLimitKindOf(e);
      });
      _signalOutbox();
      _workspacePollErrorStreak += 1;
      _scheduleWorkspacePoll(WorkspacePhase.error);
    } finally {
      _workspaceWarmupInFlight = false;
    }
  }

  List<String> _workspaceWarmupTips() {
    final loc = AppLocalizations.of(context);
    switch (_workspacePhase) {
      case WorkspacePhase.ready:
        return <String>[
          loc?.translate('workspace_tip_online') ?? 'Workspace online',
          loc?.translate('workspace_tip_sync_model') ??
              'Syncing model settings',
          loc?.translate('workspace_tip_ready_send') ?? 'Ready to send',
        ];
      case WorkspacePhase.starting:
        return <String>[
          loc?.translate('workspace_tip_checking_status') ??
              'Checking workspace status',
          loc?.translate('workspace_tip_starting_container') ??
              'Starting workspace container',
          loc?.translate('workspace_tip_prepare_session') ??
              'Preparing execution session',
        ];
      case WorkspacePhase.syncing:
        return <String>[
          loc?.translate('workspace_tip_online') ?? 'Workspace online',
          loc?.translate('workspace_tip_sync_files') ??
              'Syncing files and runtime',
          loc?.translate('workspace_tip_prepare_session') ??
              'Preparing execution session',
        ];
      case WorkspacePhase.standby:
      case WorkspacePhase.archived:
        return <String>[
          loc?.translate('workspace_tip_sleeping') ?? 'Workspace sleeping',
          loc?.translate('workspace_tip_waking_up') ?? 'Waking workspace up',
          loc?.translate('workspace_tip_prepare_session') ??
              'Preparing execution session',
        ];
      case WorkspacePhase.error:
        return <String>[
          loc?.translate('workspace_tip_warmup_failed') ??
              'Workspace warmup failed',
          loc?.translate('workspace_tip_retry_startup') ??
              'Retrying workspace startup',
          loc?.translate('workspace_tip_prepare_session') ??
              'Preparing execution session',
        ];
      case WorkspacePhase.unknown:
        return <String>[
          loc?.translate('workspace_tip_checking_status') ??
              'Checking workspace status',
          loc?.translate('workspace_tip_prepare_workspace') ??
              'Preparing workspace',
          loc?.translate('workspace_tip_prepare_session') ??
              'Preparing execution session',
        ];
    }
  }

  void _showWorkspaceWarmupUi() {
    final loc = AppLocalizations.of(_stableUiContext);
    if (_workspaceWarmupVisible) return;
    if (!mounted) return;
    setState(() {
      _workspaceWarmupVisible = true;
      _workspaceWarmupCompleted = false;
      _workspaceWarmupMessage =
          loc?.translate('workspace_warmup_inline_starting') ??
          'Workspace is starting. Your message will send automatically.';
    });
    SnackBarHelper.showInfo(
      _stableUiContext,
      title: loc?.translate('workspace_title') ?? 'Workspace',
      message:
          loc?.translate('workspace_warmup_notice_starting') ??
          'Workspace is starting. Sending will continue automatically.',
      position: SnackBarPosition.top,
      duration: const Duration(seconds: 3),
    );
  }

  void _completeWorkspaceWarmupUi() {
    final loc = AppLocalizations.of(_stableUiContext);
    if (!_workspaceWarmupVisible || !mounted) return;
    setState(() {
      _workspaceWarmupCompleted = true;
      _workspaceWarmupMessage =
          loc?.translate('workspace_warmup_inline_ready') ??
          'Workspace ready. Sending your message...';
    });
  }

  void _hideWorkspaceWarmupUi() {
    if (!mounted) return;
    setState(() {
      _workspaceWarmupVisible = false;
      _workspaceWarmupCompleted = false;
      _workspaceWarmupMessage = null;
    });
  }

  Future<void> _ensureWorkspaceReadyForSend() async {
    if (_workspacePhase == WorkspacePhase.ready) return;
    // Quick status check before a potentially long ensure call.
    await _refreshWorkspaceStatus(bypassCache: false);
    if (_workspacePhase == WorkspacePhase.ready) return;
    _showWorkspaceWarmupUi();
    try {
      await _maybeWarmupWorkspace();
      if (_workspacePhase != WorkspacePhase.ready) {
        throw Exception(_workspaceError ?? 'Workspace is not ready');
      }
      _completeWorkspaceWarmupUi();
    } catch (_) {
      _hideWorkspaceWarmupUi();
      rethrow;
    }
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 700), () {
        if (mounted && _workspacePhase == WorkspacePhase.ready) {
          _hideWorkspaceWarmupUi();
        }
      }),
    );
    unawaited(_loadModelConfigIfPossible());
  }

  void _scheduleModelConfigRetry() {
    _modelConfigRetryTimer?.cancel();
    _modelConfigRetryTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      if (_hasLoadedModelConfig || _isLoadingModels) return;
      unawaited(_loadModelConfigIfPossible());
    });
  }

  Future<void> _loadModelConfigIfPossible() async {
    if (!mounted) return;
    if (_hasLoadedModelConfig || _isLoadingModels) return;

    setState(() {
      _isLoadingModels = true;
    });

    try {
      final config = await _modelConfigService.getModelConfig(retries: 0);
      if (!mounted) return;
      final models = config.availableModels;
      final firstModel = models.isNotEmpty ? models.first.id.trim() : '';
      final apiModel = config.model.trim();
      final cached = (await _modelConfigService.getCachedModel())?.trim() ?? '';
      final preferred = cached.isNotEmpty ? cached : apiModel;
      final exists =
          preferred.isNotEmpty && models.any((m) => m.id.trim() == preferred);
      final selected = exists ? preferred : firstModel;

      setState(() {
        _availableModels = models;
        _selectedModelId = selected;
        _hasLoadedModelConfig = true;
        _isLoadingModels = false;
      });

      if (selected.isNotEmpty) {
        await _modelConfigService.setCachedModel(selected);
        if (apiModel != selected) {
          try {
            await _modelConfigService.setModelConfig(selected, retries: 0);
          } catch (_) {}
        }
      }
      _modelConfigRetryTimer?.cancel();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _availableModels = <ModelInfo>[];
        _selectedModelId = '';
        _hasLoadedModelConfig = false;
        _isLoadingModels = false;
      });
      _scheduleModelConfigRetry();
    }
  }

  Future<void> _handleModelChanged(String modelId) async {
    final next = modelId.trim();
    if (next.isEmpty || next == _selectedModelId || _isSwitchingModel) return;
    if (!mounted) return;

    setState(() {
      _isSwitchingModel = true;
    });

    try {
      await _modelConfigService.setModelConfig(next, retries: 0);
      await _modelConfigService.setCachedModel(next);
      await _resetExecuteSessionForModelSwitch();
      if (!mounted) return;
      final switchedLabel = _modelLabelFor(next);
      final loc = AppLocalizations.of(_stableUiContext);
      final template =
          loc?.translate('model_switch_success') ?? 'Switched to {model}';
      setState(() {
        _selectedModelId = next;
      });
      SnackBarHelper.showSuccess(
        _stableUiContext,
        title: loc?.translate('model_switch_title') ?? 'Model',
        message: template.replaceAll('{model}', switchedLabel),
        position: SnackBarPosition.top,
        duration: const Duration(seconds: 2),
      );
    } catch (e) {
      if (!mounted) return;
      final loc = AppLocalizations.of(_stableUiContext);
      ScaffoldMessenger.of(_stableUiContext).showSnackBar(
        SnackBar(
          content: Text(
            (loc?.translate('model_switch_failed') ??
                    'Failed to switch model: {error}')
                .replaceAll('{error}', humanizeError(e)),
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isSwitchingModel = false;
        });
      }
    }
  }

  Future<void> _handleEngineChanged(ChatEngineMode nextMode) async {
    if (nextMode == _selectedEngineMode || _isSwitchingModel) return;
    if (!mounted) return;

    final loc = AppLocalizations.of(_stableUiContext);
    setState(() {
      _selectedEngineMode = nextMode;
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        chatEngineModeCacheKey,
        _engineModeStorageValue(nextMode),
      );
      await prefs.remove('project_chat_engine_mode');
      await _resetExecuteSessionForModelSwitch();
      if (!mounted) return;
      final modeLabel = nextMode == ChatEngineMode.fast
          ? (loc?.translate('project_chat_engine_fast') ?? 'Fast')
          : (loc?.translate('project_chat_engine_think_hard') ?? 'Think Hard');
      final template =
          loc?.translate('project_chat_engine_switch_success') ??
          'Switched to {mode}';
      SnackBarHelper.showSuccess(
        _stableUiContext,
        title: loc?.translate('project_chat_engine_title') ?? 'Engine',
        message: template.replaceAll('{mode}', modeLabel),
        position: SnackBarPosition.top,
        duration: const Duration(seconds: 2),
      );
    } catch (_) {}
  }

  Future<void> _redeployPreviewFromChatScreen() async {
    final loc = AppLocalizations.of(_stableUiContext);
    try {
      final res = await _d1vaiService.deployProjectPreview(widget.projectId);
      final nextUrl = (preferredPreviewUrlFromPayload(res) ?? '').trim();
      if (!mounted) return;
      SnackBarHelper.showSuccess(
        _stableUiContext,
        title: loc?.translate('redeploy_started_title') ?? 'Redeploy started',
        message: nextUrl.isNotEmpty
            ? nextUrl
            : (loc?.translate('redeploy_started_message') ??
                  'Preview deploy started'),
        position: SnackBarPosition.top,
      );
      _startPreviewStatusPolling(immediate: true);
    } catch (e) {
      _stopPreviewStatusPolling();
      if (!mounted) return;
      SnackBarHelper.showError(
        _stableUiContext,
        title: loc?.translate('redeploy_failed_title') ?? 'Redeploy failed',
        message: humanizeError(e),
        position: SnackBarPosition.top,
      );
    }
  }

  Future<void> _resetExecuteSessionForModelSwitch() async {
    await _closeWebSocket(manual: true);
    if (!mounted) {
      _currentSessionId = null;
      _lastSessionModelId = null;
      _lastSessionEngine = null;
      _sessionDone = false;
      _sessionError = false;
      _autoConnectDisabled = false;
      return;
    }
    setState(() {
      _currentSessionId = null;
      _lastSessionModelId = null;
      _lastSessionEngine = null;
      _sessionDone = false;
      _sessionError = false;
      _autoConnectDisabled = false;
    });
  }

  String _modelLabelFor(String modelId) {
    final id = modelId.trim();
    if (id.isEmpty) {
      return mounted
          ? context.tr('project_chat_model_placeholder', 'Model')
          : 'Model';
    }
    for (final model in _availableModels) {
      if (model.id.trim() == id) {
        final name = model.name.trim();
        return name.isEmpty ? id : name;
      }
    }
    return id;
  }

  Future<void> _maybeRunAutoprompt() async {
    final autoprompt = widget.autoprompt?.trim();
    if (_autopromptHandled) return;
    if (autoprompt == null || autoprompt.isEmpty) return;
    _autopromptHandled = true;
    // Align with web: autoprompt should always start a new session.
    await _sendMessage(autoprompt, forceNewSession: true);
  }

  Future<void> _refreshHistory({required bool attemptReconnect}) async {
    if (_isLoadingHistory) return;
    final disableAutoConnect = _autoConnectDisabled;
    String? lastType;
    DateTime? lastAt;
    var historyOk = false;
    var nextAutoConnectDisabled = _autoConnectDisabled;
    const staleWindow = Duration(minutes: 15);
    setState(() {
      _isLoadingHistory = true;
      _isLoadingMoreHistory = false;
      _hasMoreHistory = true;
      _oldestMessageAt = null;
    });

    // Close WS to avoid mixing old runs with refreshed history.
    await _closeWebSocket(manual: true);

    try {
      const limit = 60;
      final history = await _chatService.getChatHistory(
        projectId: widget.projectId,
        limit: limit,
        messageType: 'all',
        includePayload: true,
      );
      if (!mounted) return;
      historyOk = true;
      history.sort((a, b) => a.createdAt.compareTo(b.createdAt));

      final merged = MessageParser.prepareHistoryMessages(history);

      Map<String, dynamic>? payloadMap(dynamic p) {
        if (p is Map<String, dynamic>) return p;
        if (p is String) {
          final s = p.trim();
          if (!(s.startsWith('{') || s.startsWith('['))) return null;
          try {
            final v = jsonDecode(s);
            if (v is Map) {
              return v.map((k, val) => MapEntry(k.toString(), val));
            }
          } catch (_) {}
        }
        return null;
      }

      ChatHistoryEntry? latest;
      for (final e in history) {
        if (latest == null || e.createdAt.isAfter(latest.createdAt)) {
          latest = e;
        }
      }
      String? normalizeType(ChatHistoryEntry? e) {
        if (e == null) return null;
        final pm = payloadMap(e.payload);
        final raw = (pm?['type'] ?? e.messageType)?.toString();
        final t = raw?.trim().toLowerCase();
        return t != null && t.isNotEmpty ? t : null;
      }

      final terminalTypes = <String>{
        'complete',
        'result',
        'error',
        'cancelled',
      };
      final latestType = normalizeType(latest);
      nextAutoConnectDisabled =
          latestType != null && terminalTypes.contains(latestType)
          ? true
          : _autoConnectDisabled;
      final nextSessionDone =
          latestType == 'complete' ||
          latestType == 'result' ||
          latestType == 'cancelled';
      final nextSessionError = latestType == 'error';

      ChatHistoryEntry? newestWithSession;
      ChatHistoryEntry? newestPromptForSession;
      for (final e in history) {
        final pm = payloadMap(e.payload);
        if (pm == null) continue;
        final sid = pm['session_id'];
        if (sid is! String || sid.isEmpty) continue;
        if (newestWithSession == null ||
            e.createdAt.isAfter(newestWithSession.createdAt)) {
          newestWithSession = e;
        }
      }
      final nextSessionId =
          payloadMap(newestWithSession?.payload)?['session_id'] as String?;
      if (nextSessionId != null && nextSessionId.isNotEmpty) {
        for (final e in history.reversed) {
          if ((e.messageType ?? '').trim() != 'prompt') continue;
          final pm = payloadMap(e.payload);
          if (pm == null) continue;
          final sid = pm['session_id'];
          if (sid is String && sid.trim() == nextSessionId) {
            newestPromptForSession = e;
            break;
          }
        }
      }

      final hydrated = MessageParser.mergeRefreshedHistoryWithLocal(
        merged,
        _messages,
      );

      setState(() {
        _messages
          ..clear()
          ..addAll(hydrated);
        _messageStatuses.clear();
        _isLoadingHistory = false;
        _hasMoreHistory = history.length >= limit;
        _oldestMessageAt = history.isNotEmpty ? history.first.createdAt : null;
        _autoConnectDisabled = nextAutoConnectDisabled;
        _sessionDone = nextSessionDone;
        _sessionError = nextSessionError;
        _currentSessionId = (nextSessionId != null && nextSessionId.isNotEmpty)
            ? nextSessionId
            : _currentSessionId;
        _lastSessionModelId = _normalizeSessionConfigValue(
          payloadMap(newestPromptForSession?.payload)?['model']?.toString(),
        );
        _lastSessionEngine = _normalizeSessionConfigValue(
          payloadMap(newestPromptForSession?.payload)?['engine']?.toString(),
        );
      });

      ChatHistoryEntry? newestNonIgnorable;
      for (final e in history) {
        final t = normalizeType(e);
        if (t == null) continue;
        if (t == 'history_complete' ||
            t == 'deployment_start' ||
            t == 'deployment_complete' ||
            t == 'deployment_success') {
          continue;
        }
        if (newestNonIgnorable == null ||
            e.createdAt.isAfter(newestNonIgnorable.createdAt)) {
          newestNonIgnorable = e;
        }
      }
      lastType = normalizeType(newestNonIgnorable);
      lastAt = newestNonIgnorable?.createdAt;

      if (attemptReconnect &&
          !nextAutoConnectDisabled &&
          nextSessionId != null &&
          nextSessionId.isNotEmpty &&
          newestWithSession != null &&
          DateTime.now().difference(newestWithSession.createdAt).inMinutes <=
              10) {
        await _ensureWebSocketOpen(nextSessionId);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoadingHistory = false;
      });
      final msg = humanizeError(e);
      final loc = AppLocalizations.of(_stableUiContext);
      showDialog(
        context: _stableUiContext,
        builder: (context) => Alert(
          variant: AlertVariant.destructive,
          child: AlertDescription(
            text:
                (loc?.translate('chat_history_load_failed') ??
                        'Failed to load chat history: {error}')
                    .replaceAll('{error}', msg),
          ),
        ),
      );
    } finally {
      final canAttemptReconnect =
          attemptReconnect &&
          mounted &&
          !(disableAutoConnect || nextAutoConnectDisabled);
      final last = lastAt;
      final isStale =
          last != null && DateTime.now().difference(last) > staleWindow;
      if (canAttemptReconnect && !isStale) {
        try {
          final active = await _chatService.getActiveProjectSession(
            projectId: widget.projectId,
          );

          if (mounted) {
            final sid = active?['session_id']?.toString().trim();
            final status = active?['status']?.toString().trim();
            final wsUrl = active?['websocket_url']?.toString();

            final shouldReconnect =
                (sid != null && sid.isNotEmpty) &&
                status == 'running' &&
                !(historyOk &&
                    lastType != null &&
                    <String>{
                      'complete',
                      'result',
                      'error',
                      'cancelled',
                    }.contains(lastType));

            if (shouldReconnect) {
              _currentSessionId = sid;
              await _ensureWebSocketOpen(sid, websocketUrlOverride: wsUrl);
            }
          }
        } catch (_) {
          // best-effort
        }
      }
    }
  }

  Future<void> _loadMoreHistory() async {
    if (_isLoadingHistory || _isLoadingMoreHistory) return;
    if (!_hasMoreHistory) return;

    final before = _oldestMessageAt;
    if (before == null) return;

    setState(() {
      _isLoadingMoreHistory = true;
    });

    try {
      const limit = 60;
      final history = await _chatService.getChatHistory(
        projectId: widget.projectId,
        limit: limit,
        messageType: 'all',
        includePayload: true,
        beforeTs: before.toUtc().toIso8601String(),
      );
      if (!mounted) return;
      history.sort((a, b) => a.createdAt.compareTo(b.createdAt));

      final older = MessageParser.prepareHistoryMessages(history);
      final existingIds = _messages.map((m) => m.id).toSet();
      final deduped = older.where((m) => !existingIds.contains(m.id)).toList();
      final merged = MessageParser.dedupeRepeatedResultMessages(
        MessageParser.mergeToolResultsIntoPrevToolCalls([
          ...deduped,
          ..._messages,
        ]),
      );
      final prepended = MessageParser.prependOlderMessages(deduped, _messages);
      final finalMessages = MessageParser.dedupeRepeatedResultMessages(
        MessageParser.mergeToolResultsIntoPrevToolCalls(prepended),
      );

      setState(() {
        _messages
          ..clear()
          ..addAll(finalMessages.isNotEmpty ? finalMessages : merged);
        _isLoadingMoreHistory = false;
        _hasMoreHistory = history.length >= limit;
        _oldestMessageAt = history.isNotEmpty
            ? history.first.createdAt
            : _oldestMessageAt;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoadingMoreHistory = false;
        _hasMoreHistory = false;
      });
    }
  }

  Future<void> _closeWebSocket({required bool manual}) async {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectAttempts = 0;
    _manualWsClose = manual;

    try {
      await _webSocketSubscription?.cancel();
    } catch (_) {}
    _webSocketSubscription = null;

    try {
      await _webSocket?.close(1000, manual ? 'manual_close' : 'close');
    } catch (_) {}
    _webSocket = null;
    _activeWsSessionId = null;
    _activeWsUrlOverride = null;
    _pendingAppendTimer?.cancel();
    _pendingAppendTimer = null;
    _pendingAppendQueue.clear();
    _pendingAppendWsKeys.clear();
    if (mounted) {
      setState(() {
        _wsConnState = _WsConnectionState.idle;
      });
    }
  }

  Map<String, dynamic>? _decodeWsPayload(dynamic data) {
    try {
      if (data is String) {
        final obj = jsonDecode(data);
        return obj is Map<String, dynamic> ? obj : null;
      }
      if (data is Map<String, dynamic>) return data;
    } catch (_) {}
    return null;
  }

  bool _sameRenderableMessage(ChatMessage a, ChatMessage b) {
    if (a.role != b.role) return false;
    return MessageParser.stableStringify(a.toJson()) ==
        MessageParser.stableStringify(b.toJson());
  }

  List<ChatMessage> _appendIfDifferentFromPrevious(
    List<ChatMessage> messages,
    ChatMessage nextMessage,
  ) {
    if (messages.isNotEmpty &&
        _sameRenderableMessage(messages.last, nextMessage)) {
      return messages;
    }
    return [...messages, nextMessage];
  }

  void _flushNextPendingAppend() {
    _pendingAppendTimer?.cancel();
    _pendingAppendTimer = null;
    if (_pendingAppendQueue.isEmpty || !mounted) return;

    final item = _pendingAppendQueue.removeAt(0);
    final wsKey = item.wsKey;
    if (wsKey != null && wsKey.isNotEmpty) {
      _pendingAppendWsKeys.remove(wsKey);
    }

    setState(() {
      if (wsKey != null &&
          wsKey.isNotEmpty &&
          _messages.any((message) => message.meta?['wsKey'] == wsKey)) {
        return;
      }
      final next = _appendIfDifferentFromPrevious(_messages, item.message);
      final deduped = MessageParser.dedupeRepeatedResultMessages(next);
      _messages
        ..clear()
        ..addAll(deduped);
    });
    _scrollToBottom();

    if (_pendingAppendQueue.isNotEmpty) {
      final head = _pendingAppendQueue.first;
      _pendingAppendTimer = Timer(
        Duration(milliseconds: head.delayMs.clamp(0, 120)),
        _flushNextPendingAppend,
      );
    }
  }

  void _enqueuePendingAppend(
    ChatMessage message, {
    String? wsKey,
    int delayMs = 0,
  }) {
    final normalizedKey = (wsKey ?? '').trim();
    if (normalizedKey.isNotEmpty &&
        _pendingAppendWsKeys.contains(normalizedKey)) {
      return;
    }
    final pendingLast = _pendingAppendQueue.isNotEmpty
        ? _pendingAppendQueue.last.message
        : null;
    if (pendingLast != null && _sameRenderableMessage(pendingLast, message)) {
      return;
    }
    if (normalizedKey.isNotEmpty) {
      _pendingAppendWsKeys.add(normalizedKey);
    }
    _pendingAppendQueue.add(
      _PendingAppendItem(
        message: message,
        wsKey: normalizedKey.isEmpty ? null : normalizedKey,
        delayMs: delayMs,
      ),
    );

    if (_pendingAppendTimer == null) {
      final head = _pendingAppendQueue.first;
      _pendingAppendTimer = Timer(
        Duration(milliseconds: head.delayMs.clamp(0, 120)),
        _flushNextPendingAppend,
      );
    }
  }

  void _flushAssistantDelta({bool scroll = true}) {
    if (_assistantDeltaChars == 0) return;
    _assistantDeltaFlushTimer?.cancel();
    _assistantDeltaFlushTimer = null;

    final text = _assistantDeltaBuffer.toString();
    _assistantDeltaBuffer.clear();
    _assistantDeltaChars = 0;

    if (text.isEmpty) return;
    setState(() {
      if (_messages.isNotEmpty) {
        final last = _messages.last;
        if (last.role != 'user' &&
            last.contents.isNotEmpty &&
            last.contents.first is TextMessageContent) {
          final first = last.contents.first as TextMessageContent;
          _messages[_messages.length - 1] = last.copyWith(
            contents: [
              TextMessageContent(text: '${first.text}$text'),
              ...last.contents.skip(1),
            ],
          );
          return;
        }
      }
      _messages.add(
        ChatMessage(
          id: 'asst-${DateTime.now().millisecondsSinceEpoch}',
          role: 'assistant',
          createdAt: DateTime.now(),
          contents: [TextMessageContent(text: text)],
        ),
      );
    });
    if (scroll) _scrollToBottom();
  }

  void _appendAssistantDelta(String delta) {
    if (delta.isEmpty) return;
    _assistantDeltaBuffer.write(delta);
    _assistantDeltaChars += delta.length;
    _assistantDeltaFlushTimer ??= Timer(
      const Duration(milliseconds: 60),
      () => _flushAssistantDelta(scroll: true),
    );
  }

  void _finalizePrevToolDone() {
    _markLastProcessingToolStatus('done');
  }

  void _markLastProcessingToolStatus(String nextStatus) {
    final next = nextStatus.toLowerCase();
    for (var mi = _messages.length - 1; mi >= 0; mi--) {
      final msg = _messages[mi];
      final contents = msg.contents;
      for (var ci = contents.length - 1; ci >= 0; ci--) {
        final c = contents[ci];
        if (c is! ToolMessageContent) continue;
        final cur = (c.status ?? '').toLowerCase();
        if (cur != 'processing') continue;
        final nextContents = List<MessageContent>.from(contents);
        nextContents[ci] = c.copyWith(status: next);
        setState(() {
          _messages[mi] = msg.copyWith(contents: nextContents);
        });
        return;
      }
    }
  }

  void _markLastToolOutcome(String nextStatus) {
    final next = nextStatus.toLowerCase();
    for (var mi = _messages.length - 1; mi >= 0; mi--) {
      final msg = _messages[mi];
      final contents = msg.contents;
      for (var ci = contents.length - 1; ci >= 0; ci--) {
        final c = contents[ci];
        if (c is! ToolMessageContent) continue;
        final cur = (c.status ?? '').toLowerCase();
        final shouldUpdate = next == 'error'
            ? cur != 'error'
            : next == 'warning'
            ? cur != 'warning' && cur != 'error'
            : cur != 'done' && cur != 'error' && cur != 'warning';
        if (!shouldUpdate) return;
        final nextContents = List<MessageContent>.from(contents);
        nextContents[ci] = c.copyWith(status: next);
        setState(() {
          _messages[mi] = msg.copyWith(contents: nextContents);
        });
        return;
      }
    }
  }

  void _upsertToolMessage(ToolMessageContent tool) {
    final toolId = (tool.id ?? '').trim();
    if (toolId.isNotEmpty) {
      for (var mi = _messages.length - 1; mi >= 0; mi--) {
        final msg = _messages[mi];
        final contents = msg.contents;
        for (var ci = contents.length - 1; ci >= 0; ci--) {
          final c = contents[ci];
          if (c is! ToolMessageContent || (c.id ?? '').trim() != toolId) {
            continue;
          }
          final prevOutput = c.output?.text ?? '';
          final nextOutput = tool.output?.text ?? '';
          final mergedOutput = prevOutput.isNotEmpty && nextOutput.isNotEmpty
              ? (prevOutput.endsWith(nextOutput)
                    ? prevOutput
                    : '$prevOutput$nextOutput')
              : (nextOutput.isNotEmpty ? nextOutput : prevOutput);
          final nextContents = List<MessageContent>.from(contents);
          nextContents[ci] = c.copyWith(
            name: tool.name,
            input: tool.input,
            status: tool.status ?? c.status,
            output: mergedOutput.isEmpty
                ? c.output
                : ToolOutput(
                    text: mergedOutput,
                    isError: tool.output?.isError ?? c.output?.isError ?? false,
                  ),
          );
          setState(() {
            _messages[mi] = msg.copyWith(contents: nextContents);
          });
          return;
        }
      }
    }

    setState(() {
      _messages.add(
        ChatMessage(
          id: 'tool-${DateTime.now().millisecondsSinceEpoch}',
          role: 'assistant',
          createdAt: DateTime.now(),
          contents: [tool],
        ),
      );
    });
  }

  bool _userPayloadHasToolResult(Map<String, dynamic> payload) {
    try {
      final message = payload['message'];
      if (message is! Map<String, dynamic>) return false;
      final content = message['content'];
      if (content is! List) return false;
      return content.any(
        (it) => it is Map<String, dynamic> && it['type'] == 'tool_result',
      );
    } catch (_) {
      return false;
    }
  }

  bool _userPayloadIsToolResultError(Map<String, dynamic> payload) {
    try {
      final message = payload['message'];
      if (message is! Map<String, dynamic>) return false;
      final content = message['content'];
      if (content is! List) return false;
      for (final it in content) {
        if (it is Map<String, dynamic> &&
            it['type'] == 'tool_result' &&
            it['is_error'] == true) {
          return true;
        }
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  void _appendCancelledNotice() {
    if (!mounted) return;
    final text = context.tr(
      'chat_request_cancelled',
      'Request cancelled by user.',
    );
    if (_messages.isNotEmpty) {
      final last = _messages.last;
      if (last.role == 'warning' &&
          last.contents.isNotEmpty &&
          last.contents.first is TextMessageContent) {
        final existing = (last.contents.first as TextMessageContent).text
            .trim();
        if (existing == text) return;
      }
    }
    _enqueuePendingAppend(
      ChatMessage(
        id: 'cancelled-${DateTime.now().millisecondsSinceEpoch}',
        role: 'warning',
        createdAt: DateTime.now(),
        contents: [TextMessageContent(text: text)],
      ),
      wsKey: 'cancelled_notice',
    );
  }

  void _handleWsPayload(Map<String, dynamic> payload) {
    final type = payload['type']?.toString();
    final fingerprint = MessageParser.eventFingerprint(payload, type);
    if (fingerprint != null) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final seenAt = _recentEventFingerprints[fingerprint];
      if (seenAt != null && nowMs - seenAt < 8000) return;
      _recentEventFingerprints[fingerprint] = nowMs;
      if (_recentEventFingerprints.length > 400) {
        _recentEventFingerprints.removeWhere(
          (_, value) => nowMs - value > 15000,
        );
      }
    }

    if (type == 'system' || MessageParser.isSystemPayload(payload)) return;

    // History frames are ignored; history is loaded via HTTP.
    if (type == 'history' || type == 'history_complete') return;

    // Proxy status can disable auto-connect.
    if (type == 'proxy_status') {
      final st = payload['status']?.toString();
      if (st == 'remote_connect_failed') {
        _autoConnectDisabled = true;
      }
      return;
    }

    // Web filters these from history; treat them as non-chat side-effect frames.
    if (type == 'deployment_start') {
      final doneAt = _lastPreviewDeployCompletedAt;
      if (doneAt != null && DateTime.now().difference(doneAt).inSeconds < 12) {
        return;
      }
      _startPreviewStatusPolling();
      return;
    }

    if (type == 'deployment_complete' || type == 'deployment_success') {
      String? url;
      try {
        final msg = payload['message'];
        if (msg is Map) {
          url = preferredPreviewUrlFromPayload(
            msg.map((key, value) => MapEntry(key.toString(), value)),
          );
        }
        url ??= preferredPreviewUrlFromPayload(payload);
      } catch (_) {}
      _completePreviewDeployment(url?.trim());
      return;
    }

    // Best-effort de-dup (skip for deltas and allow assistant_message to overwrite).
    try {
      if (type != 'content_block_delta' &&
          type != 'message_delta' &&
          type != 'assistant_message') {
        String? wsKey;
        final uuid = payload['uuid'];
        if (uuid is String && uuid.isNotEmpty) {
          wsKey = uuid;
        } else if (payload['message'] is Map<String, dynamic>) {
          final mid = (payload['message'] as Map<String, dynamic>)['id'];
          if (mid is String && mid.isNotEmpty) wsKey = mid;
        } else {
          final id = payload['id'];
          if (id is String && id.isNotEmpty) wsKey = id;
        }
        wsKey = MessageParser.deriveRenderableWsKey(payload, wsKey, type);
        if (wsKey != null) {
          if (_seenWsKeys.contains(wsKey)) return;
          _seenWsKeys.add(wsKey);
          if (_seenWsKeys.length > 500) _seenWsKeys.clear();
        }
      }
    } catch (_) {}

    // Ensure any buffered deltas are rendered before applying a new non-delta frame.
    if (type != 'content_block_delta' && type != 'message_delta') {
      _flushAssistantDelta(scroll: false);
    }

    if (type == 'content_block_delta' || type == 'message_delta') {
      final delta = MessageParser.normalizeOpcodeText(payload);
      if (delta != null && delta.isNotEmpty) _appendAssistantDelta(delta);
      return;
    }

    if (type == 'assistant_message') {
      // Any newer non-error message means older tool rows should not stay "processing".
      _finalizePrevToolDone();
      final contents = MessageParser.createMessageContentsFromPayload(payload);
      if (contents.isEmpty) return;
      setState(() {
        if (_messages.isNotEmpty && _messages.last.role != 'user') {
          final last = _messages.last;
          _messages[_messages.length - 1] = last.copyWith(
            contents: contents,
            createdAt: DateTime.now(),
          );
        } else {
          _messages.add(
            ChatMessage(
              id: 'asst-${DateTime.now().millisecondsSinceEpoch}',
              role: 'assistant',
              createdAt: DateTime.now(),
              contents: contents,
              meta: {
                if (MessageParser.payloadTurnId(payload) != null)
                  'turnId': MessageParser.payloadTurnId(payload),
              },
            ),
          );
        }
        final next = MessageParser.dedupeRepeatedResultMessages(_messages);
        _messages
          ..clear()
          ..addAll(next);
      });
      _scrollToBottom();
      return;
    }

    if (type == 'assistant') {
      // Structured assistant content (may include tool_use); close previous processing tools.
      _finalizePrevToolDone();
    }

    if (type == 'tool_start' ||
        type == 'tool_output_delta' ||
        type == 'tool_end') {
      final contents = MessageParser.createMessageContentsFromPayload(payload);
      final tool = contents.whereType<ToolMessageContent>().isNotEmpty
          ? contents.whereType<ToolMessageContent>().first
          : null;
      if (tool == null) return;
      _upsertToolMessage(tool);
      _scrollToBottom();
      return;
    }

    if (type == 'tool_result' || type == 'task_update') {
      if (type == 'task_update') {
        _finalizePrevToolDone();
      }
      if (type == 'tool_result') {
        final isErr = payload['is_error'] == true;
        _markLastToolOutcome(isErr ? 'error' : 'done');
      }
      final contents = MessageParser.createMessageContentsFromPayload(payload);
      if (contents.isEmpty) return;
      final toolMsg = ChatMessage(
        id: 'tool-${DateTime.now().millisecondsSinceEpoch}',
        role: 'assistant',
        createdAt: DateTime.now(),
        contents: contents,
      );
      setState(() {
        final next = MessageParser.mergeToolResultsIntoPrevToolCalls([
          ..._messages,
          toolMsg,
        ]);
        _messages
          ..clear()
          ..addAll(next);
      });
      _scrollToBottom();
      return;
    }

    if (type == 'result' ||
        type == 'complete' ||
        type == 'error' ||
        type == 'session_failure' ||
        type == 'cancelled') {
      if (type == 'result') {
        _finalizePrevToolDone();
        final contents = MessageParser.createMessageContentsFromPayload(
          payload,
        );
        if (contents.isNotEmpty) {
          final turnId = MessageParser.payloadTurnId(payload);
          final resultWsKey = turnId != null ? 'result:$turnId' : null;
          setState(() {
            if (resultWsKey != null &&
                _messages.any(
                  (message) => message.meta?['wsKey'] == resultWsKey,
                )) {
              return;
            }
            final next = _appendIfDifferentFromPrevious(
              _messages,
              ChatMessage(
                id: 'res-${DateTime.now().millisecondsSinceEpoch}',
                role: 'assistant',
                createdAt: DateTime.now(),
                contents: contents,
                meta: <String, dynamic>{
                  ...?(turnId == null
                      ? null
                      : <String, dynamic>{'turnId': turnId}),
                  ...?(resultWsKey == null
                      ? null
                      : <String, dynamic>{'wsKey': resultWsKey}),
                },
              ),
            );
            final deduped = MessageParser.dedupeRepeatedResultMessages(next);
            _messages
              ..clear()
              ..addAll(deduped);
          });
          _scrollToBottom();
        }
        _sessionDone = true;
        _sessionError = false;
      } else if (type == 'error' || type == 'session_failure') {
        _markLastToolOutcome('error');
        _sessionError = true;
        _sessionDone = false;
      } else if (type == 'cancelled') {
        _markLastToolOutcome('warning');
        _sessionDone = true;
        _sessionError = false;
        _appendCancelledNotice();
      } else {
        _finalizePrevToolDone();
        _sessionDone = true;
        _sessionError = false;
      }
      _autoConnectDisabled = true;
      if (mounted) {
        setState(() {});
      }
      if (type == 'result' || type == 'complete' || type == 'cancelled') {
        _refreshMiniPreview(fetchLatestUrl: false);
      }
      _signalOutbox();
      unawaited(_drainOutbox());
      unawaited(_maybePowerSaveCloseWebSocket());
      return;
    }

    // Some servers emit tool results wrapped as `type=user` with tool_result blocks.
    if (type == 'user' && _userPayloadHasToolResult(payload)) {
      final isErr = _userPayloadIsToolResultError(payload);
      _markLastToolOutcome(isErr ? 'error' : 'done');
      final contents = MessageParser.createMessageContentsFromPayload(payload);
      if (contents.isNotEmpty) {
        final toolMsg = ChatMessage(
          id: 'ws-${DateTime.now().millisecondsSinceEpoch}',
          role: 'assistant',
          createdAt: DateTime.now(),
          contents: contents,
          meta: {
            if (MessageParser.payloadTurnId(payload) != null)
              'turnId': MessageParser.payloadTurnId(payload),
          },
        );
        setState(() {
          final next = MessageParser.dedupeRepeatedResultMessages(
            MessageParser.mergeToolResultsIntoPrevToolCalls([
              ..._messages,
              toolMsg,
            ]),
          );
          _messages
            ..clear()
            ..addAll(next);
        });
        _scrollToBottom();
        return;
      }
    }

    final contents = MessageParser.createMessageContentsFromPayload(payload);
    if (contents.isEmpty) return;
    final turnId = MessageParser.payloadTurnId(payload);
    final wsKey =
        MessageParser.deriveRenderableWsKey(payload, null, type) ??
        (turnId != null && type != null ? '$type:$turnId' : null);
    _enqueuePendingAppend(
      ChatMessage(
        id: 'ws-${DateTime.now().millisecondsSinceEpoch}',
        role: 'assistant',
        createdAt: DateTime.now(),
        contents: contents,
        meta: <String, dynamic>{
          ...?(turnId == null ? null : <String, dynamic>{'turnId': turnId}),
          ...?(wsKey == null ? null : <String, dynamic>{'wsKey': wsKey}),
        },
      ),
      wsKey: wsKey,
    );
  }

  void _stopPreviewStatusPolling() {
    _deployStatusPollRun += 1;
    _deployStatusPollTimer?.cancel();
    _deployStatusPollTimer = null;
  }

  void _completePreviewDeployment(String? nextUrl) {
    _stopPreviewStatusPolling();
    _lastPreviewDeployCompletedAt = DateTime.now();
    final resolvedUrl = (nextUrl ?? '').trim();
    if (mounted && resolvedUrl.isNotEmpty) {
      setState(() {
        _miniPreviewUrl = resolvedUrl;
        _miniPreviewReloadVersion += 1;
      });
    }
    _refreshMiniPreview(fetchLatestUrl: true);
  }

  void _startPreviewStatusPolling({bool immediate = false}) {
    _stopPreviewStatusPolling();
    final run = _deployStatusPollRun;
    final deadlineAt = DateTime.now().add(const Duration(minutes: 10));

    Future<void> poll() async {
      if (!mounted || run != _deployStatusPollRun) return;
      try {
        final status = await _d1vaiService.getProjectPreviewStatus(
          widget.projectId,
        );
        if (!mounted || run != _deployStatusPollRun) return;

        final success = status['success'] == true;
        final message = (status['message'] ?? '').toString().trim();
        final upperMessage = message.toUpperCase();
        final nextUrl = (preferredPreviewUrlFromPayload(status) ?? '').trim();

        if (success) {
          _completePreviewDeployment(nextUrl);
          return;
        }

        if (upperMessage.contains('FAILED') ||
            upperMessage.contains('ERROR') ||
            upperMessage.contains('CANCELED')) {
          _stopPreviewStatusPolling();
          if (!mounted) return;
          final loc = AppLocalizations.of(_stableUiContext);
          SnackBarHelper.showError(
            _stableUiContext,
            title: loc?.translate('redeploy_failed_title') ?? 'Redeploy failed',
            message: message.isNotEmpty
                ? message
                : (loc?.translate('chat_preview_deploy_incomplete') ??
                      'Preview deployment did not complete successfully'),
            position: SnackBarPosition.top,
          );
          return;
        }
      } catch (_) {
        if (!mounted || run != _deployStatusPollRun) return;
      }

      if (DateTime.now().isAfter(deadlineAt)) {
        _stopPreviewStatusPolling();
        if (!mounted) return;
        final loc = AppLocalizations.of(_stableUiContext);
        SnackBarHelper.showInfo(
          _stableUiContext,
          title: loc?.translate('redeploy_started_title') ?? 'Redeploy started',
          message:
              loc?.translate('chat_preview_deploy_building') ??
              'Preview deployment is still building. Check back in a moment.',
          position: SnackBarPosition.top,
          duration: const Duration(seconds: 3),
        );
        return;
      }

      _deployStatusPollTimer = Timer(const Duration(seconds: 4), () {
        unawaited(poll());
      });
    }

    _deployStatusPollTimer = Timer(
      immediate ? Duration.zero : const Duration(seconds: 4),
      () {
        unawaited(poll());
      },
    );
  }

  void _scheduleReconnect() {
    if (!mounted) return;
    if (_manualWsClose || _autoConnectDisabled) return;
    final sid = _activeWsSessionId;
    if (sid == null || sid.isEmpty) return;

    // Backend uses 4401/4404 for auth/ownership errors; don't retry those.
    final code = _webSocket?.closeCode;
    if (code == 4401 || code == 4404) return;

    if (_reconnectAttempts >= 3) return;
    final delayMs = (1000 * (1 << _reconnectAttempts)).clamp(1000, 30000);
    _reconnectAttempts += 1;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(Duration(milliseconds: delayMs), () {
      if (!mounted) return;
      unawaited(
        _ensureWebSocketOpen(sid, websocketUrlOverride: _activeWsUrlOverride),
      );
    });
  }

  Future<void> _ensureWebSocketOpen(
    String sessionId, {
    String? websocketUrlOverride,
  }) async {
    if (!mounted) return;

    final trimmedOverride = websocketUrlOverride?.trim();

    if (_webSocket != null &&
        _activeWsSessionId == sessionId &&
        _webSocket!.readyState == WebSocket.open) {
      if (trimmedOverride != null && trimmedOverride.isNotEmpty) {
        _activeWsUrlOverride = trimmedOverride;
      }
      return;
    }

    final prevSessionId = _activeWsSessionId;

    if (_webSocket != null) {
      await _closeWebSocket(manual: true);
    }

    _reconnectTimer?.cancel();
    _manualWsClose = false;
    _activeWsSessionId = sessionId;
    if (trimmedOverride != null && trimmedOverride.isNotEmpty) {
      _activeWsUrlOverride = trimmedOverride;
    } else if (prevSessionId != sessionId) {
      _activeWsUrlOverride = null;
    }
    setState(() {
      _wsConnState = _WsConnectionState.connecting;
    });

    try {
      await _webSocketSubscription?.cancel();
    } catch (_) {}
    _webSocketSubscription = null;

    try {
      final wsUrl = await _chatService.buildProjectSessionWebSocketUrl(
        sessionId: sessionId,
        websocketUrlOverride: _activeWsUrlOverride,
      );
      final ws = await connectChatSocket(wsUrl);
      if (!mounted) {
        await ws.close(1000, 'unmounted');
        return;
      }
      _webSocket = ws;
      _reconnectAttempts = 0;
      setState(() {
        _wsConnState = _WsConnectionState.connected;
      });

      _webSocketSubscription = ws.listen(
        (data) {
          final obj = _decodeWsPayload(data);
          if (obj != null) _handleWsPayload(obj);
        },
        onError: (_) {
          if (!mounted) return;
          setState(() {
            _wsConnState = _WsConnectionState.failed;
          });
          _scheduleReconnect();
        },
        onDone: () {
          if (!mounted) return;
          setState(() {
            _wsConnState = _WsConnectionState.failed;
          });
          _scheduleReconnect();
        },
        cancelOnError: true,
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _wsConnState = _WsConnectionState.failed;
      });
      _scheduleReconnect();
    }
  }

  String _taskLabel() {
    final loc = AppLocalizations.of(context);
    final working =
        _isLoading ||
        _wsConnState == _WsConnectionState.connecting ||
        (_wsConnState == _WsConnectionState.connected &&
            !_autoConnectDisabled &&
            !_sessionDone &&
            !_sessionError &&
            (_activeWsSessionId ?? '').trim().isNotEmpty);
    return _sessionError
        ? (loc?.translate('chat_status_error') ?? 'Error')
        : _sessionDone
        ? (loc?.translate('chat_status_done') ?? 'Done')
        : working
        ? (loc?.translate('chat_status_working') ?? 'Working')
        : (loc?.translate('chat_status_ready') ?? 'Ready');
  }

  String _taskStatusToken() {
    final working =
        _isLoading ||
        _wsConnState == _WsConnectionState.connecting ||
        (_wsConnState == _WsConnectionState.connected &&
            !_autoConnectDisabled &&
            !_sessionDone &&
            !_sessionError &&
            (_activeWsSessionId ?? '').trim().isNotEmpty);
    if (_sessionError) return 'error';
    if (_sessionDone) return 'done';
    if (working) return 'working';
    return 'ready';
  }

  /// Send a message
  Future<void> _sendMessage(String text, {bool forceNewSession = false}) async {
    final prompt = text.trim();
    if (prompt.isEmpty) return;

    // Hours used up: queueing would wait for a workspace that cannot start.
    // Explain, keep the draft, and re-check in case the plan just changed.
    if (_planLimit == PlanLimitKind.workspace) {
      _restoreDraft(prompt);
      _showPlanLimit();
      unawaited(_refreshWorkspaceStatus(bypassCache: true));
      return;
    }

    final shouldQueue =
        !forceNewSession &&
        (_outboxItems.isNotEmpty ||
            _workspacePhase != WorkspacePhase.ready ||
            !_isTaskIdleForQueue() ||
            _outboxMode == OutboxMode.dispatching);
    if (shouldQueue) {
      _outboxEnqueue(prompt);
      return;
    }

    await _dispatchPrompt(prompt, forceNewSession: forceNewSession);
  }

  void _showPlanLimit([PlanLimitKind? kind]) {
    if (!mounted) return;
    unawaited(
      showPlanLimitSheet(
        context,
        kind ?? _planLimit ?? PlanLimitKind.workspace,
      ),
    );
  }

  /// Puts [prompt] back into the composer, which clears itself on send.
  void _restoreDraft(String prompt) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _inputController.text.trim().isNotEmpty) return;
      _inputController.value = TextEditingValue(
        text: prompt,
        selection: TextSelection.collapsed(offset: prompt.length),
      );
    });
  }

  /// Reports a failed send: the upgrade sheet for plan limits, the top-up
  /// dialog for an empty wallet, otherwise a snack bar with the reason.
  Future<void> _reportSendFailure(Object e, {required String prompt}) async {
    final limit = planLimitKindOf(e) ?? _planLimit;
    if (limit != null) {
      _restoreDraft(prompt);
      _showPlanLimit(limit);
      return;
    }
    if (isInsufficientBalanceError(e)) {
      await showInsufficientBalanceDialog(context);
      return;
    }
    final loc = AppLocalizations.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          (loc?.translate('chat_send_failed_message') ??
                  'Failed to send message: {error}')
              .replaceAll('{error}', humanizeError(e)),
        ),
      ),
    );
  }

  Future<void> _dispatchPrompt(
    String prompt, {
    bool forceNewSession = false,
  }) async {
    if (_isLoading) return;
    setState(() {
      _isLoading = true;
      _sessionDone = false;
      _sessionError = false;
      _autoConnectDisabled = false;
    });

    final tempId = 'user-${DateTime.now().millisecondsSinceEpoch}';
    final userMessage = ChatMessage(
      id: tempId,
      role: 'user',
      createdAt: DateTime.now(),
      contents: [TextMessageContent(text: prompt)],
    );

    setState(() {
      _messages.add(userMessage);
      _messageStatuses[tempId] = MessageStatus.pending;
    });

    _scrollToBottom(force: true);

    try {
      await _ensureWorkspaceReadyForSend();
      final isNew = forceNewSession || !_canContinueCurrentSession();
      final response = await _chatService.executeSession(
        projectId: widget.projectId,
        prompt: prompt,
        sessionType: isNew ? 'new' : 'continue',
        sessionId: isNew ? null : _currentSessionId,
        model: _selectedModelId.trim().isEmpty ? null : _selectedModelId.trim(),
        engine: _selectedEngine,
        optimisticMessage: prompt,
      );

      if (!mounted) return;
      final sid = response.sessionId;

      setState(() {
        _currentSessionId = sid;
        _isLoading = false;
        _messageStatuses[tempId] = MessageStatus.sent;
        _autoConnectDisabled = false;
      });
      _rememberSessionConfig(
        modelId: _selectedModelId,
        engine: _selectedEngine,
      );

      await _ensureWebSocketOpen(sid);
      _signalOutbox();
      unawaited(_drainOutbox());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _messageStatuses[tempId] = MessageStatus.failed;
      });
      await _reportSendFailure(e, prompt: prompt);
      _signalOutbox();
      unawaited(_drainOutbox());
    }
  }

  Future<void> _retryMessage(ChatMessage message) async {
    if (_isLoading) return;
    final first = message.contents.isNotEmpty ? message.contents.first : null;
    if (first is! TextMessageContent) return;
    final prompt = first.text.trim();
    if (prompt.isEmpty) return;

    setState(() {
      _isLoading = true;
      _messageStatuses[message.id] = MessageStatus.pending;
      _sessionDone = false;
      _sessionError = false;
      _autoConnectDisabled = false;
    });

    try {
      await _ensureWorkspaceReadyForSend();
      final response = await _chatService.executeSession(
        projectId: widget.projectId,
        prompt: prompt,
        sessionType: 'new',
        model: _selectedModelId.trim().isEmpty ? null : _selectedModelId.trim(),
        engine: _selectedEngine,
        optimisticMessage: prompt,
      );
      if (!mounted) return;
      final sid = response.sessionId;
      setState(() {
        _currentSessionId = sid;
        _isLoading = false;
        _messageStatuses[message.id] = MessageStatus.sent;
        _autoConnectDisabled = false;
      });
      _rememberSessionConfig(
        modelId: _selectedModelId,
        engine: _selectedEngine,
      );
      await _ensureWebSocketOpen(sid);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _messageStatuses[message.id] = MessageStatus.failed;
      });
      await _reportSendFailure(e, prompt: '');
    }
  }

  /// Brings the newest message into view.
  ///
  /// The list is reversed, so at offset 0 it stays pinned to the bottom on
  /// its own while a reply streams in. Streaming updates therefore only
  /// snap back when the reader is still near the bottom (no animation: one
  /// started per chunk would overlap and stutter) and never pull back
  /// someone who scrolled up to read. [force] is for the user's own send.
  void _scrollToBottom({bool force = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      if (position.pixels <= 0) return;
      if (force) {
        _scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      } else if (position.pixels <= 160 &&
          !position.isScrollingNotifier.value) {
        _scrollController.jumpTo(0);
      }
    });
  }

  Future<void> _showClearChatDialog() async {
    final loc = AppLocalizations.of(context);
    final shouldClear = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(loc?.translate('chat_clear_title') ?? 'Clear Chat'),
        content: Text(
          loc?.translate('chat_clear_message') ??
              'Are you sure you want to clear all messages?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(loc?.translate('cancel') ?? 'Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(loc?.translate('chat_clear_action') ?? 'Clear'),
          ),
        ],
      ),
    );
    if (shouldClear != true || !mounted) return;
    setState(() {
      _messages.clear();
    });
  }

  void _handleAppBarAction(_ChatAppBarAction action) {
    switch (action) {
      case _ChatAppBarAction.openOverview:
        context.push('/projects/${widget.projectId}?tab=overview');
        break;
      case _ChatAppBarAction.openFiles:
        context.push('/projects/${widget.projectId}?tab=chat&chatTab=code');
        break;
      case _ChatAppBarAction.openEnvironment:
        context.push('/projects/${widget.projectId}?tab=environment');
        break;
      case _ChatAppBarAction.openDatabase:
        context.push('/projects/${widget.projectId}?tab=database');
        break;
      case _ChatAppBarAction.openPayment:
        context.push('/projects/${widget.projectId}?tab=payment');
        break;
      case _ChatAppBarAction.openDeployHistory:
        context.push('/projects/${widget.projectId}?tab=deployment');
        break;
      case _ChatAppBarAction.openAnalytics:
        context.push('/projects/${widget.projectId}?tab=analytics');
        break;
      case _ChatAppBarAction.redeployPreview:
        unawaited(_redeployPreviewFromChatScreen());
        break;
      case _ChatAppBarAction.refresh:
        unawaited(_refreshHistory(attemptReconnect: true));
        _refreshMiniPreview(fetchLatestUrl: true);
        break;
      case _ChatAppBarAction.clearChat:
        unawaited(_showClearChatDialog());
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final heroTag = 'project-chat-messages-${widget.projectId}';

    final fastHint =
        loc?.translate('project_chat_engine_fast_hint') ??
        'Use Claude for quicker responses';
    final thinkHardHint =
        loc?.translate('project_chat_engine_think_hard_hint') ??
        'Use Codex for deeper reasoning';
    final screenWidth = MediaQuery.sizeOf(context).width;
    final desktopModelWidth = screenWidth >= 900 ? 156.0 : 132.0;
    // On a phone the model and engine controls get their own row: next to
    // the back button and the menu they left the title about 40dp
    // ("Ch…") and cut the status pill.
    final compactBar = screenWidth < 600;

    Widget modelSelector({required double minWidth, required double width}) {
      return ProjectChatModelSelector(
        models: _availableModels,
        selectedModelId: _selectedModelId,
        isLoading: _isLoadingModels || _isSwitchingModel,
        minWidth: minWidth,
        maxWidth: width,
        width: width,
        onChanged:
            (_isLoadingModels || _isSwitchingModel || _availableModels.isEmpty)
            ? null
            : (value) => unawaited(_handleModelChanged(value)),
      );
    }

    final engineSegment = ProjectChatEngineModeSegment(
      value: _selectedEngineMode,
      fastTooltip: fastHint,
      thinkHardTooltip: thinkHardHint,
      onChanged: (_isLoadingModels || _isSwitchingModel)
          ? null
          : (value) => unawaited(_handleEngineChanged(value)),
    );

    return Scaffold(
      appBar: AppBar(
        bottom: compactBar
            ? PreferredSize(
                preferredSize: const Size.fromHeight(52),
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 8, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, constraints) => Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: modelSelector(
                              minWidth: 104,
                              width: constraints.maxWidth.clamp(104.0, 320.0),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      engineSegment,
                    ],
                  ),
                ),
              )
            : null,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              loc?.translate('chat_with_ai_title') ?? 'Chat with AI',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 160),
              switchInCurve: Curves.easeOut,
              switchOutCurve: Curves.easeIn,
              transitionBuilder: (child, anim) => FadeTransition(
                opacity: anim,
                child: SizeTransition(
                  sizeFactor: anim,
                  axis: Axis.vertical,
                  alignment: Alignment.topCenter,
                  child: child,
                ),
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                child: ChatStatusPill(
                  key: ValueKey(_taskLabel()),
                  label: _taskLabel(),
                  statusToken: _taskStatusToken(),
                  isError: _sessionError,
                ),
              ),
            ),
          ],
        ),
        actions: [
          if (!compactBar) ...[
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Center(
                child: modelSelector(minWidth: 104, width: desktopModelWidth),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Center(child: engineSegment),
            ),
          ],
          AppMenuButton<_ChatAppBarAction>(
            tooltip: loc?.translate('chat_menu_more') ?? 'More',
            actions: [
              AppMenuAction(
                value: _ChatAppBarAction.openOverview,
                label: loc?.translate('chat_menu_overview') ?? 'Overview',
                icon: Icons.dashboard_outlined,
              ),
              AppMenuAction(
                value: _ChatAppBarAction.openFiles,
                label: loc?.translate('chat_menu_view_files') ?? 'View Files',
                icon: Icons.folder_open_outlined,
              ),
              AppMenuAction(
                value: _ChatAppBarAction.openEnvironment,
                label: loc?.translate('chat_menu_environment') ?? 'Environment',
                icon: Icons.key_outlined,
              ),
              AppMenuAction(
                value: _ChatAppBarAction.openDatabase,
                label: loc?.translate('chat_menu_database') ?? 'Database',
                icon: Icons.storage_outlined,
              ),
              AppMenuAction(
                value: _ChatAppBarAction.openPayment,
                label: loc?.translate('chat_menu_payment') ?? 'Payment',
                icon: Icons.payment_outlined,
              ),
              AppMenuAction(
                value: _ChatAppBarAction.openDeployHistory,
                label:
                    loc?.translate('chat_menu_deploy_history') ??
                    'Deploy History',
                icon: Icons.history_outlined,
              ),
              AppMenuAction(
                value: _ChatAppBarAction.openAnalytics,
                label: loc?.translate('chat_menu_analytics') ?? 'Analytics',
                icon: Icons.analytics_outlined,
              ),
              const AppMenuAction.divider(),
              AppMenuAction(
                value: _ChatAppBarAction.redeployPreview,
                label:
                    loc?.translate('chat_menu_redeploy_preview') ??
                    'Redeploy Preview',
                icon: Icons.rocket_launch_outlined,
              ),
              AppMenuAction(
                value: _ChatAppBarAction.refresh,
                label:
                    loc?.translate('chat_menu_refresh_history') ??
                    'Refresh History',
                icon: Icons.refresh,
              ),
              AppMenuAction(
                value: _ChatAppBarAction.clearChat,
                label: loc?.translate('chat_clear_title') ?? 'Clear Chat',
                icon: Icons.clear_all,
              ),
            ],
            onSelected: _handleAppBarAction,
          ),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
              // Messages list
              Expanded(
                child: Hero(
                  tag: heroTag,
                  transitionOnUserGestures: true,
                  child: Material(
                    color: theme.colorScheme.surface,
                    child: _messages.isEmpty
                        ? _isLoadingHistory
                              ? const ChatScreenLoadingState()
                              : ChatScreenEmptyState(
                                  onQuickAction: _sendMessage,
                                )
                        : MessageList(
                            messages: _messages,
                            scrollController: _scrollController,
                            messageStatuses: _messageStatuses,
                            onRetry: _retryMessage,
                            onLoadMore: _loadMoreHistory,
                            hasMoreHistory: _hasMoreHistory,
                            isLoadingMore: _isLoadingMoreHistory,
                            projectId: widget.projectId,
                          ),
                  ),
                ),
              ),
              if (_planLimit == PlanLimitKind.workspace)
                _PlanLimitBanner(onUpgrade: _showPlanLimit),
              OutboxBar(
                count: _outboxItems.length,
                mode: _outboxMode,
                collapsed: _outboxCollapsed,
                onToggleCollapsed: () {
                  setState(() {
                    _outboxCollapsed = !_outboxCollapsed;
                  });
                },
                onOpen: () {
                  if (_outboxItems.isEmpty) return;
                  showOutboxSheet(
                    context,
                    items: _outboxItems,
                    mode: _outboxMode,
                    onClear: _outboxClear,
                    onDelete: _outboxDelete,
                    onUpdate: _outboxUpdate,
                  );
                },
              ),
              // Message input
              MessageInput(
                onSend: _sendMessage,
                isEnabled: !_isLoading,
                hintText:
                    loc?.translate('chat_input_hint') ?? 'Type your message...',
                controller: _inputController,
                focusNode: _inputFocusNode,
                queueCount: _outboxItems.length,
                showSendPulse: _outboxMode == OutboxMode.dispatching,
                isRunning: _stoppableSessionId() != null,
                isStopping: _isStopping,
                onStop: _stopGeneration,
              ),
            ],
          ),
          if ((_miniPreviewUrl ?? '').trim().isNotEmpty)
            Positioned.fill(
              child: FloatingPreviewDock(
                previewUrl: (_miniPreviewUrl ?? '').trim(),
                reloadVersion: _miniPreviewReloadVersion,
                topDock: 8,
              ),
            ),
          if (_workspaceWarmupVisible)
            Positioned(
              left: 16,
              right: 16,
              bottom: 18,
              child: IgnorePointer(
                ignoring: true,
                child: Material(
                  color: Colors.transparent,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if ((_workspaceWarmupMessage ?? '').trim().isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surface,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            _workspaceWarmupMessage!,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      ProgressWidget(
                        tipList: _workspaceWarmupTips(),
                        completed: _workspaceWarmupCompleted,
                        preCompleteDuration: const Duration(seconds: 12),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

enum _WsConnectionState { idle, connecting, connected, failed }

/// Shown above the composer while the plan's cloud workspace hours are used
/// up, so the reason nothing can be sent is on screen before the user tries.
class _PlanLimitBanner extends StatelessWidget {
  final VoidCallback onUpgrade;

  const _PlanLimitBanner({required this.onUpgrade});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      key: const ValueKey('chat-plan-limit-banner'),
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 8, 4),
        child: Row(
          children: [
            Icon(
              Icons.hourglass_disabled_outlined,
              size: 20,
              color: scheme.onErrorContainer,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                context.tr(
                  'plan_limit_workspace_title',
                  'Cloud workspace hours used up',
                ),
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: scheme.onErrorContainer,
                ),
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: onUpgrade,
              style: TextButton.styleFrom(
                foregroundColor: scheme.onErrorContainer,
              ),
              child: Text(context.tr('plan_action_upgrade', 'Upgrade')),
            ),
          ],
        ),
      ),
    );
  }
}
