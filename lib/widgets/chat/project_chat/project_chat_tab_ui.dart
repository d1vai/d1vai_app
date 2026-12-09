part of '../../project_chat/project_chat_tab.dart';

mixin _ProjectChatTabUI on _ProjectChatTabStateBase {
  bool _isMobile(BuildContext context) {
    return MediaQuery.of(context).size.width < 768;
  }

  ChatModelLoadState _modelLoadState() => resolveChatModelLoadState(
    isLoadingModels: _isLoadingModels,
    isSwitchingModel: _isSwitchingModel,
    hasLoadedModelConfig: _hasLoadedModelConfig,
    modelConfigError: _modelConfigError,
  );

  List<String> _workspaceWarmupTips() {
    final loc = AppLocalizations.of(context);
    switch (_workspacePhase) {
      case WorkspacePhase.ready:
        return <String>[
          loc?.translate('workspace_tip_online_short') ?? 'Online',
          loc?.translate('workspace_tip_sync_model_short') ?? 'Syncing model',
          loc?.translate('chat_status_ready') ?? 'Ready',
        ];
      case WorkspacePhase.starting:
        return <String>[
          loc?.translate('workspace_tip_checking_short') ?? 'Checking',
          loc?.translate('workspace_tip_starting_workspace_short') ??
              'Starting workspace',
          loc?.translate('workspace_tip_opening_session_short') ??
              'Opening session',
        ];
      case WorkspacePhase.syncing:
        return <String>[
          loc?.translate('workspace_tip_online_short') ?? 'Online',
          loc?.translate('workspace_tip_sync_files_short') ?? 'Syncing files',
          loc?.translate('workspace_tip_opening_session_short') ??
              'Opening session',
        ];
      case WorkspacePhase.standby:
      case WorkspacePhase.archived:
        return <String>[
          loc?.translate('workspace_tip_sleeping_short') ?? 'Sleeping',
          loc?.translate('workspace_tip_waking_up_short') ?? 'Waking up',
          loc?.translate('workspace_tip_opening_session_short') ??
              'Opening session',
        ];
      case WorkspacePhase.error:
        return <String>[
          loc?.translate('workspace_tip_start_failed_short') ?? 'Start failed',
          loc?.translate('workspace_tip_retrying_short') ?? 'Retrying',
          loc?.translate('workspace_tip_opening_session_short') ??
              'Opening session',
        ];
      case WorkspacePhase.unknown:
        return <String>[
          loc?.translate('workspace_tip_checking_short') ?? 'Checking',
          loc?.translate('workspace_tip_preparing_short') ?? 'Preparing',
          loc?.translate('workspace_tip_opening_session_short') ??
              'Opening session',
        ];
    }
  }

  String _statusLabel() {
    final loc = AppLocalizations.of(context);
    if (_isDeploying) return loc?.translate('deploying_title') ?? 'Deploying';
    if (_outboxItems.isNotEmpty) {
      if (_outboxMode == OutboxMode.dispatching) {
        return loc?.translate('chat_status_sending') ?? 'Sending';
      }
      if (_outboxMode == OutboxMode.pausedError) {
        return loc?.translate('chat_status_queue_paused') ?? 'Queue paused';
      }
      if (_outboxMode == OutboxMode.waitingWorkspace) {
        return loc?.translate('chat_status_waking') ?? 'Waking';
      }
      if (_outboxMode == OutboxMode.waitingModel) {
        return loc?.translate('chat_status_loading_model') ?? 'Loading model';
      }
      if (_outboxMode == OutboxMode.waitingTask) {
        return loc?.translate('chat_status_waiting') ?? 'Waiting';
      }
      return _outboxItems.length > 1
          ? (loc?.translate('chat_status_queued_count') ?? 'Queued {count}')
                .replaceAll('{count}', '${_outboxItems.length}')
          : (loc?.translate('chat_status_queued') ?? 'Queued');
    }
    final working =
        _isChatLoading ||
        _wsConnState == WsConnectionState.connecting ||
        (_wsConnState == WsConnectionState.connected &&
            !_autoConnectDisabled &&
            !_sessionDone &&
            !_sessionError &&
            (_activeWsSessionId ?? '').trim().isNotEmpty);
    if (_sessionError) return loc?.translate('chat_status_check') ?? 'Check';
    if (_sessionDone) {
      final finished = _lastSessionFinishedAt;
      if (finished != null &&
          DateTime.now().difference(finished) < const Duration(seconds: 8)) {
        return loc?.translate('chat_status_ready') ?? 'Ready';
      }
      return loc?.translate('chat_status_done') ?? 'Done';
    }
    if (_sessionThinking) {
      return loc?.translate('chat_status_thinking') ?? 'Thinking';
    }
    if (working) return loc?.translate('chat_status_working') ?? 'Working';
    if (_workspacePhase == WorkspacePhase.error) {
      return loc?.translate('workspace_title') ?? 'Workspace';
    }
    if (_workspacePhase != WorkspacePhase.ready) {
      return loc?.translate('chat_status_preparing') ?? 'Preparing';
    }
    if (_isLoadingModels || _isSwitchingModel) {
      return loc?.translate('chat_status_loading_model') ?? 'Loading model';
    }
    return loc?.translate('chat_status_ready') ?? 'Ready';
  }

  String _statusToken() {
    if (_isDeploying) return 'deploying';
    if (_outboxItems.isNotEmpty) {
      if (_outboxMode == OutboxMode.dispatching) return 'sending';
      if (_outboxMode == OutboxMode.pausedError) return 'queue_paused';
      if (_outboxMode == OutboxMode.waitingWorkspace) return 'waking';
      if (_outboxMode == OutboxMode.waitingModel) return 'loading_model';
      if (_outboxMode == OutboxMode.waitingTask) return 'waiting';
      return 'queued';
    }
    final working =
        _isChatLoading ||
        _wsConnState == WsConnectionState.connecting ||
        (_wsConnState == WsConnectionState.connected &&
            !_autoConnectDisabled &&
            !_sessionDone &&
            !_sessionError &&
            (_activeWsSessionId ?? '').trim().isNotEmpty);
    if (_sessionError) return 'error';
    if (_sessionDone) return 'done';
    if (_sessionThinking) return 'thinking';
    if (working) return 'working';
    if (_workspacePhase == WorkspacePhase.error) return 'workspace';
    if (_workspacePhase != WorkspacePhase.ready) return 'preparing';
    if (_isLoadingModels || _isSwitchingModel) return 'loading_model';
    return 'ready';
  }

  String? _statusBannerTitle() {
    final loc = AppLocalizations.of(context);
    if (_isDeploying) return loc?.translate('deploying_title') ?? 'Deploying';
    if (_workspaceWarmupVisible) {
      return _workspaceWarmupCompleted
          ? (loc?.translate('workspace_banner_ready') ?? 'Workspace ready')
          : (loc?.translate('workspace_banner_starting') ??
                'Starting workspace');
    }
    if (_workspacePhase == WorkspacePhase.error) {
      return loc?.translate('workspace_banner_issue') ?? 'Workspace issue';
    }
    if (_outboxItems.isNotEmpty) {
      if (_outboxMode == OutboxMode.pausedError) {
        return loc?.translate('chat_status_queue_paused') ?? 'Queue paused';
      }
      if (_outboxMode == OutboxMode.dispatching) {
        return loc?.translate('chat_banner_sending_next') ?? 'Sending next';
      }
      if (_outboxMode == OutboxMode.waitingWorkspace) {
        return loc?.translate('chat_banner_waking_workspace') ??
            'Waking workspace';
      }
      if (_outboxMode == OutboxMode.waitingModel) {
        return loc?.translate('chat_status_loading_model') ?? 'Loading model';
      }
      if (_outboxMode == OutboxMode.waitingTask) {
        return loc?.translate('chat_banner_waiting_current_run') ??
            'Waiting for current run';
      }
      return _outboxItems.length > 1
          ? (loc?.translate('chat_banner_queued_count') ?? '{count} queued')
                .replaceAll('{count}', '${_outboxItems.length}')
          : (loc?.translate('chat_banner_queued_one') ?? '1 queued');
    }
    if (_sessionThinking) {
      return loc?.translate('chat_status_thinking') ?? 'Thinking';
    }
    if (_wsConnState == WsConnectionState.connecting) {
      return loc?.translate('chat_banner_reconnecting') ?? 'Reconnecting';
    }
    if (_sessionDone &&
        _lastSessionFinishedAt != null &&
        DateTime.now().difference(_lastSessionFinishedAt!) <
            const Duration(seconds: 8)) {
      return loc?.translate('chat_status_done') ?? 'Done';
    }
    if (_isLoadingModels || _isSwitchingModel) {
      return loc?.translate('chat_status_loading_model') ?? 'Loading model';
    }
    switch (_workspacePhase) {
      case WorkspacePhase.ready:
        return null;
      case WorkspacePhase.starting:
      case WorkspacePhase.syncing:
      case WorkspacePhase.standby:
      case WorkspacePhase.archived:
      case WorkspacePhase.unknown:
      case WorkspacePhase.error:
        return loc?.translate('workspace_title') ?? 'Workspace';
    }
  }

  String? _statusBannerMessage() {
    final loc = AppLocalizations.of(context);
    if (_isDeploying) {
      final framework = (_deployFramework ?? '').trim();
      return framework.isEmpty
          ? (loc?.translate('chat_banner_preview_rebuilding') ??
                'Preview is rebuilding.')
          : (loc?.translate('chat_banner_preview_rebuilding_framework') ??
                    '{framework} preview is rebuilding.')
                .replaceAll('{framework}', framework);
    }
    if (_workspaceWarmupVisible) {
      return _workspaceWarmupMessage ??
          (loc?.translate('workspace_banner_starting_now') ??
              'Starting now. Your message will send next.');
    }
    if (_workspacePhase == WorkspacePhase.error) {
      final error = (_workspaceError ?? '').trim();
      return error.isEmpty
          ? (loc?.translate('workspace_banner_retrying_background') ??
                'Start failed. Retrying in the background.')
          : error;
    }
    if (_outboxItems.isNotEmpty) {
      final firstPrompt = _outboxItems.first.prompt.trim();
      if (_outboxMode == OutboxMode.pausedError) {
        return loc?.translate('chat_banner_one_prompt_failed') ??
            'One queued prompt failed.';
      }
      if (_outboxMode == OutboxMode.dispatching) {
        return firstPrompt.isEmpty
            ? (loc?.translate('chat_banner_sending_next_prompt') ??
                  'Sending next prompt.')
            : firstPrompt;
      }
      if (_outboxMode == OutboxMode.waitingWorkspace) {
        return loc?.translate('chat_banner_queue_resume_workspace') ??
            'Queue resumes when the workspace is ready.';
      }
      if (_outboxMode == OutboxMode.waitingModel) {
        return loc?.translate('chat_banner_queue_resume_model') ??
            'Queue resumes when the model is ready.';
      }
      if (_outboxMode == OutboxMode.waitingTask) {
        return loc?.translate('chat_banner_queue_resume_run') ??
            'Queue resumes after the current run.';
      }
      return firstPrompt.isEmpty
          ? (loc?.translate('chat_banner_next_prompt_queued') ??
                'Next prompt is queued.')
          : firstPrompt;
    }
    if (_sessionThinking) {
      return loc?.translate('chat_banner_working_request') ??
          'Working through your request.';
    }
    if (_wsConnState == WsConnectionState.connecting) {
      return loc?.translate('chat_banner_restoring_output') ??
          'Restoring live output.';
    }
    if (_sessionDone &&
        _lastSessionFinishedAt != null &&
        DateTime.now().difference(_lastSessionFinishedAt!) <
            const Duration(seconds: 8)) {
      return loc?.translate('chat_banner_send_next_message') ??
          'You can send the next message.';
    }
    if (_isLoadingModels || _isSwitchingModel) {
      return loc?.translate('chat_banner_updating_model') ??
          'Updating model settings.';
    }
    switch (_workspacePhase) {
      case WorkspacePhase.starting:
        return loc?.translate('workspace_banner_starting_message') ??
            'Starting workspace.';
      case WorkspacePhase.syncing:
        return loc?.translate('workspace_banner_syncing_files') ??
            'Syncing files.';
      case WorkspacePhase.standby:
      case WorkspacePhase.archived:
        return loc?.translate('workspace_banner_sleeping_needed') ??
            'Sleeping until needed.';
      case WorkspacePhase.unknown:
        return loc?.translate('workspace_banner_checking_status') ??
            'Checking status.';
      case WorkspacePhase.ready:
      case WorkspacePhase.error:
        return null;
    }
  }

  IconData _statusBannerIcon() {
    if (_isDeploying) return Icons.rocket_launch_outlined;
    if (_workspaceWarmupVisible) return Icons.memory_rounded;
    if (_workspacePhase == WorkspacePhase.error) {
      return Icons.error_outline_rounded;
    }
    if (_outboxItems.isNotEmpty) {
      if (_outboxMode == OutboxMode.pausedError) {
        return Icons.pause_circle_outline_rounded;
      }
      if (_outboxMode == OutboxMode.dispatching) return Icons.send_rounded;
      if (_outboxMode == OutboxMode.waitingWorkspace) {
        return Icons.cloud_sync_outlined;
      }
      if (_outboxMode == OutboxMode.waitingModel) return Icons.tune_rounded;
      if (_outboxMode == OutboxMode.waitingTask) {
        return Icons.hourglass_top_rounded;
      }
      return Icons.queue_rounded;
    }
    if (_sessionThinking) return Icons.psychology_alt_outlined;
    if (_wsConnState == WsConnectionState.connecting) {
      return Icons.wifi_tethering_rounded;
    }
    if (_sessionDone) return Icons.check_circle_outline_rounded;
    return Icons.info_outline_rounded;
  }

  Color _statusBannerAccent(BuildContext context) {
    final theme = Theme.of(context);
    if (_workspacePhase == WorkspacePhase.error || _sessionError) {
      return theme.colorScheme.error;
    }
    if (_isDeploying) return theme.colorScheme.tertiary;
    if (_sessionDone) return Colors.green;
    return theme.colorScheme.primary;
  }

  bool _statusBannerBusy() {
    return _isDeploying ||
        _workspaceWarmupVisible ||
        _sessionThinking ||
        _wsConnState == WsConnectionState.connecting ||
        _outboxMode == OutboxMode.dispatching ||
        _outboxMode == OutboxMode.waitingWorkspace ||
        _outboxMode == OutboxMode.waitingModel ||
        _outboxMode == OutboxMode.waitingTask;
  }

  List<QuickActionItem> _quickActions() {
    if (_workspacePhase == WorkspacePhase.error) {
      return <QuickActionItem>[
        QuickActionItem(
          label: context.tr(
            'project_chat_quick_check_workspace',
            'Check workspace',
          ),
          icon: Icons.memory_rounded,
          prompt: context.tr(
            'project_chat_quick_check_workspace_prompt',
            'Check the current workspace status and tell me what is wrong.',
          ),
        ),
        QuickActionItem(
          label: context.tr(
            'project_chat_quick_recover_startup',
            'Recover startup',
          ),
          icon: Icons.build_circle_outlined,
          prompt: context.tr(
            'project_chat_quick_recover_startup_prompt',
            'Help me recover the workspace startup failure with the smallest safe fix.',
          ),
        ),
        QuickActionItem(
          label: context.tr(
            'project_chat_quick_summarize_errors',
            'Summarize errors',
          ),
          icon: Icons.error_outline_rounded,
          prompt: context.tr(
            'project_chat_quick_summarize_errors_prompt',
            'Summarize the latest errors and what I should do next.',
          ),
        ),
      ];
    }
    if ((_previewUrl ?? '').trim().isEmpty) {
      return <QuickActionItem>[
        QuickActionItem(
          label: context.tr(
            'project_chat_quick_deploy_preview',
            'Deploy preview',
          ),
          icon: Icons.rocket_launch_outlined,
          prompt: context.tr(
            'project_chat_quick_deploy_preview_prompt',
            'Help me get a preview deployed for this project.',
          ),
        ),
        QuickActionItem(
          label: context.tr(
            'project_chat_quick_inspect_project',
            'Inspect project',
          ),
          icon: Icons.search_rounded,
          prompt: context.tr(
            'project_chat_quick_inspect_project_prompt',
            'Inspect this project and tell me what it currently contains.',
          ),
        ),
        QuickActionItem(
          label: context.tr(
            'project_chat_quick_suggest_first_step',
            'Suggest first step',
          ),
          icon: Icons.flag_outlined,
          prompt: context.tr(
            'project_chat_quick_suggest_first_step_prompt',
            'What is the best next step to make this project usable?',
          ),
        ),
      ];
    }
    if (_outboxItems.isNotEmpty) {
      return <QuickActionItem>[
        QuickActionItem(
          label: context.tr('project_chat_quick_review_queue', 'Review queue'),
          icon: Icons.queue_rounded,
          prompt: context.tr(
            'project_chat_quick_review_queue_prompt',
            'Review the queued prompts and tell me if they can be merged.',
          ),
        ),
        QuickActionItem(
          label: context.tr(
            'project_chat_quick_refine_request',
            'Refine request',
          ),
          icon: Icons.edit_note_rounded,
          prompt: context.tr(
            'project_chat_quick_refine_request_prompt',
            'Help me rewrite my next request so it is clearer and more specific.',
          ),
        ),
        QuickActionItem(
          label: context.tr(
            'project_chat_quick_summarize_progress',
            'Summarize progress',
          ),
          icon: Icons.splitscreen_rounded,
          prompt: context.tr(
            'project_chat_quick_summarize_progress_prompt',
            'Summarize what has already finished and what is still queued.',
          ),
        ),
      ];
    }
    return <QuickActionItem>[
      QuickActionItem(
        label: context.tr('project_chat_quick_debug_issue', 'Debug issue'),
        icon: Icons.bug_report_outlined,
        prompt: context.tr(
          'project_chat_quick_debug_issue_prompt',
          'Help me debug the current issue in this project.',
        ),
      ),
      QuickActionItem(
        label: context.tr('project_chat_quick_explain_code', 'Explain code'),
        icon: Icons.code_rounded,
        prompt: context.tr(
          'project_chat_quick_explain_code_prompt',
          'Explain the relevant code in this project.',
        ),
      ),
      QuickActionItem(
        label: context.tr(
          'project_chat_quick_review_changes',
          'Review changes',
        ),
        icon: Icons.rate_review_outlined,
        prompt: context.tr(
          'project_chat_quick_review_changes_prompt',
          'Review the current project changes and point out risks.',
        ),
      ),
      QuickActionItem(
        label: context.tr('project_chat_quick_improve_ux', 'Improve UX'),
        icon: Icons.auto_awesome_rounded,
        prompt: context.tr(
          'project_chat_quick_improve_ux_prompt',
          'Suggest the most valuable UX improvements for this project.',
        ),
      ),
    ];
  }

  String _quickActionsTitle() {
    if (_workspacePhase == WorkspacePhase.error) {
      return context.tr('project_chat_quick_title_recovery', 'Recovery');
    }
    if ((_previewUrl ?? '').trim().isEmpty) {
      return context.tr('project_analytics_preview', 'Preview');
    }
    if (_outboxItems.isNotEmpty) {
      return context.tr('project_chat_quick_title_queue', 'Queue');
    }
    return context.tr('project_chat_quick_title_shortcuts', 'Shortcuts');
  }

  void _openMobileChat() {
    if (_showMobileChat) return;
    HapticFeedback.lightImpact();
    setState(() {
      _showMobileChat = true;
      _mobileChatSheetExtent = 0.7;
      _mobileChatSheetStage = _sheetStageForExtent(_mobileChatSheetExtent);
    });
    _initializeChat();
    unawaited(_presentMobileChatSheet());
  }

  void _closeMobileChat() {
    if (!_showMobileChat) return;
    HapticFeedback.lightImpact();
    unawaited(Navigator.of(context, rootNavigator: true).maybePop());
  }

  int _sheetStageForExtent(double extent) {
    if (extent >= 0.88) return 2;
    if (extent >= 0.66) return 1;
    return 0;
  }

  bool _handleChatSheetNotification(
    DraggableScrollableNotification notification,
  ) {
    final nextExtent = notification.extent.clamp(0.0, 1.0);
    final nextStage = _sheetStageForExtent(nextExtent);
    final extentChanged = (_mobileChatSheetExtent - nextExtent).abs() > 0.015;
    final stageChanged = nextStage != _mobileChatSheetStage;

    if (!extentChanged && !stageChanged) return false;

    if (stageChanged) {
      HapticFeedback.selectionClick();
    }

    if (!mounted) {
      _mobileChatSheetExtent = nextExtent;
      _mobileChatSheetStage = nextStage;
      return false;
    }

    setState(() {
      _mobileChatSheetExtent = nextExtent;
      _mobileChatSheetStage = nextStage;
    });
    return false;
  }

  Future<void> _presentMobileChatSheet() async {
    final hostContext = context;
    final theme = Theme.of(hostContext);
    await showAdaptiveDraggableSheet<void>(
      context: hostContext,
      barrierDismissible: true,
      enableDrag: false,
      barrierColor: Colors.black.withValues(
        alpha: theme.brightness == Brightness.dark ? 0.46 : 0.34,
      ),
      builder: (sheetContext) => _buildChatSheetContent(sheetContext),
    );

    if (!mounted) return;
    setState(() {
      _showMobileChat = false;
    });
  }

  Widget _buildChatSheetContent(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final expandT = ((_mobileChatSheetExtent - 0.5) / 0.45).clamp(0.0, 1.0);
    final radius = lerpDouble(26, 16, expandT) ?? 18;
    final borderAlpha = isDark ? 0.76 - 0.16 * expandT : 0.9 - 0.2 * expandT;
    final glowAlpha = isDark ? 0.18 + 0.08 * expandT : 0.08 + 0.06 * expandT;

    return NotificationListener<DraggableScrollableNotification>(
      onNotification: _handleChatSheetNotification,
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        builder: (context, scrollController) {
          return AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              borderRadius: BorderRadius.vertical(top: Radius.circular(radius)),
              border: Border.all(
                color: theme.colorScheme.outlineVariant.withValues(
                  alpha: borderAlpha,
                ),
              ),
              boxShadow: [
                BoxShadow(
                  color: theme.colorScheme.shadow.withValues(
                    alpha: isDark
                        ? 0.28 + 0.04 * expandT
                        : 0.12 + 0.03 * expandT,
                  ),
                  blurRadius: 26,
                  offset: const Offset(0, -10),
                ),
                BoxShadow(
                  color: theme.colorScheme.primary.withValues(alpha: glowAlpha),
                  blurRadius: isDark ? 24 : 18,
                  offset: const Offset(0, -2),
                ),
              ],
            ),
            child: ChatBottomSheet(
              projectId: widget.projectId,
              messages: _chatMessages,
              isLoading: _isChatLoading,
              isRunning: _stoppableSessionId() != null,
              isStopping: _isStoppingChat,
              onStop: _stopChatGeneration,
              isLoadingHistory: _isLoadingHistory,
              isDeploying: _isDeploying,
              outboxItems: _outboxItems,
              outboxMode: _outboxMode,
              onOutboxClear: _outboxClear,
              onOutboxDelete: _outboxDelete,
              onOutboxUpdate: _outboxUpdate,
              heroTag: 'project-chat-messages-${widget.projectId}',
              statusLabel: _statusLabel(),
              statusToken: _statusToken(),
              statusIsError: _sessionError,
              bannerTitle: _statusBannerTitle(),
              bannerMessage: _statusBannerMessage(),
              bannerIcon: _statusBannerIcon(),
              bannerAccent: _statusBannerAccent(context),
              bannerBusy: _statusBannerBusy(),
              messageStatuses: _messageStatuses,
              onRetry: _retryMessage,
              onLoadMore: _loadMoreHistory,
              onRefreshHistory: () => unawaited(_loadChatHistory()),
              hasMoreHistory: _hasMoreHistory,
              isLoadingMore: _isLoadingMoreHistory,
              scrollController: _chatScrollController,
              inputController: _chatInputController,
              inputFocusNode: _chatInputFocusNode,
              onInputChanged: (text) => unawaited(_persistChatDraft(text)),
              quickActions: _quickActions(),
              quickActionsTitle: _quickActionsTitle(),
              onSendMessage: _sendChatMessage,
              onOpenFullScreen: () {
                GoRouter.of(context).push('/projects/${widget.projectId}/chat');
              },
              onClose: _closeMobileChat,
              isModelReady: _selectedModelId.trim().isNotEmpty,
              isModelLoading: _modelLoadState() == ChatModelLoadState.loading,
              modelLoadFailed: _modelLoadState() == ChatModelLoadState.failed,
              onRetryModelLoad: _retryModelConfig,
              models: _availableModels,
              selectedModelId: _selectedModelId,
              selectedEngineMode: _selectedEngineMode,
              onModelChanged: (v) => unawaited(_handleModelChanged(v)),
              onEngineChanged: (v) => unawaited(_handleEngineChanged(v)),
              onProjectFileTap: _handleProjectFileLinkTap,
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final isMobile = _isMobile(context);
    final child = isMobile
        ? _buildChatTabMobile(context)
        : _buildChatTabDesktop(context);
    return Stack(
      children: [
        child,
        if (_workspaceWarmupVisible) _buildWorkspaceWarmupOverlay(context),
      ],
    );
  }

  Widget _buildWorkspaceWarmupOverlay(BuildContext context) {
    return Positioned(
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
                    color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _workspaceWarmupMessage!,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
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
    );
  }

  Widget _buildChatTabMobile(BuildContext context) {
    return Stack(
      children: [
        Column(
          children: [
            ProjectChatTopBar(
              currentIndex: _currentChatTabIndex,
              previewUrl: _previewUrl,
              codeTabController: _codeTabTopBarController,
              onTabSelected: (index) {
                setState(() {
                  _currentChatTabIndex = index;
                });
                _trackTabSelection();
                _trackPreviewOpenedIfNeeded();
              },
              onRefreshPreview: _handleRefreshPreview,
              onOpenInNewTab: _handleOpenInNewTab,
            ),
            Expanded(
              child: IndexedStack(
                index: _currentChatTabIndex,
                children: [_buildChatPreviewTabMobile(), _buildChatCodeTab()],
              ),
            ),
          ],
        ),
        Positioned(
          bottom: 12,
          right: 12,
          child: FloatingChatButton(
            onPressed: _openMobileChat,
            statusLabel: _statusLabel(),
            isError: _sessionError,
            isDone: _sessionDone,
            isWorking:
                _isChatLoading ||
                _wsConnState == WsConnectionState.connecting ||
                (_wsConnState == WsConnectionState.connected &&
                    !_autoConnectDisabled &&
                    !_sessionDone &&
                    !_sessionError &&
                    (_activeWsSessionId ?? '').trim().isNotEmpty),
            isThinking: _sessionThinking,
            isDeploying: _isDeploying,
            secondaryLabel: _statusBannerTitle(),
          ),
        ),
      ],
    );
  }

  Widget _buildChatTabDesktop(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final effectiveSidebarWidth = _effectiveDesktopChatPaneWidth(
          constraints.maxWidth,
        );
        final sidebarWidth = _desktopChatPaneCollapsed
            ? _desktopChatPaneCollapsedWidth
            : effectiveSidebarWidth;
        final theme = Theme.of(context);
        final cs = theme.colorScheme;
        final leftBorderColor = cs.outlineVariant.withValues(alpha: 0.42);

        return Container(
          decoration: BoxDecoration(
            color: Color.alphaBlend(
              cs.surfaceContainerLow.withValues(
                alpha: theme.brightness == Brightness.dark ? 0.46 : 0.78,
              ),
              cs.surface,
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: 0.22),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Row(
            children: [
              Expanded(
                child: Container(
                  color: cs.surface,
                  child: Column(
                    children: [
                      ProjectChatTopBar(
                        currentIndex: _currentChatTabIndex,
                        previewUrl: _previewUrl,
                        codeTabController: _codeTabTopBarController,
                        onTabSelected: (index) {
                          setState(() {
                            _currentChatTabIndex = index;
                          });
                          _trackTabSelection();
                          _trackPreviewOpenedIfNeeded();
                        },
                        onRefreshPreview: _handleRefreshPreview,
                        onOpenInNewTab: _handleOpenInNewTab,
                      ),
                      Expanded(
                        child: IndexedStack(
                          index: _currentChatTabIndex,
                          children: [
                            _buildChatPreviewTab(),
                            _buildChatCodeTab(),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (!_desktopChatPaneCollapsed)
                _DesktopChatPaneResizeHandle(
                  onDragDelta: (delta) {
                    _setDesktopChatPaneWidthForViewport(
                      effectiveSidebarWidth - delta,
                      constraints.maxWidth,
                      persist: false,
                    );
                  },
                  onDragEnd: () => unawaited(
                    _persistDesktopChatPaneWidth(_desktopChatPaneWidth),
                  ),
                  onDoubleTap: () {
                    _resetDesktopChatPaneWidth(constraints.maxWidth);
                  },
                ),
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                width: sidebarWidth,
                decoration: BoxDecoration(
                  color: Color.alphaBlend(
                    cs.surfaceContainerLowest.withValues(alpha: 0.72),
                    cs.surface,
                  ),
                  border: Border(left: BorderSide(color: leftBorderColor)),
                ),
                child: _desktopChatPaneCollapsed
                    ? _buildCollapsedDesktopChatRail(context)
                    : Column(
                        children: [
                          Expanded(
                            child: ChatBottomSheet(
                              title: context.tr(
                                'project_chat_history_title',
                                'History',
                              ),
                              compactChrome: true,
                              headerActions: [
                                IconButton(
                                  icon: const Icon(
                                    Icons.keyboard_double_arrow_right_rounded,
                                  ),
                                  onPressed: () =>
                                      _setDesktopChatPaneCollapsed(true),
                                  iconSize: 18,
                                  tooltip: context.tr(
                                    'project_chat_collapse_messages',
                                    'Collapse messages',
                                  ),
                                  visualDensity: VisualDensity.compact,
                                ),
                              ],
                              projectId: widget.projectId,
                              messages: _chatMessages,
                              isLoading: _isChatLoading,
                              isRunning: _stoppableSessionId() != null,
                              isStopping: _isStoppingChat,
                              onStop: _stopChatGeneration,
                              isLoadingHistory: _isLoadingHistory,
                              isDeploying: _isDeploying,
                              outboxItems: _outboxItems,
                              outboxMode: _outboxMode,
                              onOutboxClear: _outboxClear,
                              onOutboxDelete: _outboxDelete,
                              onOutboxUpdate: _outboxUpdate,
                              heroTag:
                                  'project-chat-messages-${widget.projectId}',
                              statusLabel: _statusLabel(),
                              statusToken: _statusToken(),
                              statusIsError: _sessionError,
                              bannerTitle: _statusBannerTitle(),
                              bannerMessage: _statusBannerMessage(),
                              bannerIcon: _statusBannerIcon(),
                              bannerAccent: _statusBannerAccent(context),
                              bannerBusy: _statusBannerBusy(),
                              messageStatuses: _messageStatuses,
                              onRetry: _retryMessage,
                              onLoadMore: _loadMoreHistory,
                              onRefreshHistory: () =>
                                  unawaited(_loadChatHistory()),
                              hasMoreHistory: _hasMoreHistory,
                              isLoadingMore: _isLoadingMoreHistory,
                              scrollController: _chatScrollController,
                              inputController: _chatInputController,
                              inputFocusNode: _chatInputFocusNode,
                              onInputChanged: (text) =>
                                  unawaited(_persistChatDraft(text)),
                              quickActions: _quickActions(),
                              quickActionsTitle: _quickActionsTitle(),
                              onSendMessage: _sendChatMessage,
                              isModelReady: _selectedModelId.trim().isNotEmpty,
                              isModelLoading:
                                  _modelLoadState() ==
                                  ChatModelLoadState.loading,
                              modelLoadFailed:
                                  _modelLoadState() ==
                                  ChatModelLoadState.failed,
                              onRetryModelLoad: _retryModelConfig,
                              models: _availableModels,
                              selectedModelId: _selectedModelId,
                              selectedEngineMode: _selectedEngineMode,
                              onModelChanged: (v) =>
                                  unawaited(_handleModelChanged(v)),
                              onEngineChanged: (v) =>
                                  unawaited(_handleEngineChanged(v)),
                              onProjectFileTap: _handleProjectFileLinkTap,
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCollapsedDesktopChatRail(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final statusColor = _sessionError
        ? cs.error
        : _isChatLoading || _sessionThinking || _outboxItems.isNotEmpty
        ? cs.primary
        : cs.onSurfaceVariant;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _setDesktopChatPaneCollapsed(false),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          child: Column(
            children: [
              Tooltip(
                message: context.tr(
                  'project_chat_show_messages',
                  'Show messages',
                ),
                child: IconButton(
                  icon: const Icon(
                    Icons.keyboard_double_arrow_left_rounded,
                    size: 18,
                  ),
                  onPressed: () => _setDesktopChatPaneCollapsed(false),
                  visualDensity: VisualDensity.compact,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                width: 30,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: statusColor.withValues(alpha: 0.18),
                  ),
                ),
                child: Center(
                  child: Text(
                    '${_chatMessages.length}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: statusColor,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
              const Spacer(),
              Icon(
                Icons.chat_bubble_outline_rounded,
                size: 18,
                color: cs.onSurfaceVariant,
              ),
              const SizedBox(height: 6),
              Text(
                _statusLabel(),
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: cs.onSurfaceVariant,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildChatPreviewTabMobile() {
    final theme = Theme.of(context);
    final previewUrl = _previewUrl;
    if (previewUrl == null || previewUrl.trim().isEmpty) {
      return NoPreviewAvailableView(
        onRedeploy: () => unawaited(triggerPreviewRedeploy()),
        onOpenCode: () {
          setState(() {
            _currentChatTabIndex = 1;
          });
        },
        isDeploying: _isDeploying,
      );
    }

    return Column(
      children: [
        Expanded(
          child: Container(
            color: theme.colorScheme.surfaceContainerHighest,
            child: ProjectChatWebView(
              key: ValueKey('preview-${previewUrl.trim()}-$_previewKey'),
              url: previewUrl.trim(),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildChatPreviewTab() {
    final theme = Theme.of(context);
    final previewUrl = _previewUrl;
    if (previewUrl == null || previewUrl.trim().isEmpty) {
      return NoPreviewAvailableView(
        onRedeploy: () => unawaited(triggerPreviewRedeploy()),
        onOpenCode: () {
          setState(() {
            _currentChatTabIndex = 1;
          });
        },
        isDeploying: _isDeploying,
      );
    }

    return Column(
      children: [
        Expanded(
          child: Container(
            color: theme.colorScheme.surfaceContainerHighest,
            child: ProjectChatWebView(
              key: ValueKey('preview-${previewUrl.trim()}-$_previewKey'),
              url: previewUrl.trim(),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildChatCodeTab() {
    return ProjectChatCodeTab(
      projectId: widget.projectId,
      topBarController: _codeTabTopBarController,
      initialLocalEntryPath: widget.initialLocalEntryPath,
      pendingProjectFileRequest: _pendingProjectFileRequest,
      onDetachLocalWorkspace: () {
        final uri = Uri(
          path: '/projects/${widget.projectId}',
          queryParameters: const {'tab': 'chat', 'chatTab': 'code'},
        );
        context.go(uri.toString());
      },
      onAsk: (question) {
        _sendFirstMessage(question);
        setState(() {
          _currentChatTabIndex = 0;
        });
      },
    );
  }

  void _handleRefreshPreview() {
    setState(() {
      _previewKey += 1;
      _currentChatTabIndex = 0;
    });
    _trackTabSelection();
    _trackPreviewOpenedIfNeeded();
  }

  void _handleOpenInNewTab() {
    final previewUrl = _previewUrl;
    if (previewUrl == null || previewUrl.trim().isEmpty) {
      SnackBarHelper.showInfo(
        context,
        title: context.tr(
          'project_chat_no_preview_url_title',
          'No Preview URL',
        ),
        message: context.tr(
          'project_chat_no_preview_url_message',
          'Preview URL is not available',
        ),
      );
      return;
    }

    final uri = Uri.tryParse(previewUrl.trim());
    if (uri != null) {
      launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }
}

class _DesktopChatPaneResizeHandle extends StatefulWidget {
  final ValueChanged<double> onDragDelta;
  final VoidCallback? onDragEnd;
  final VoidCallback onDoubleTap;

  const _DesktopChatPaneResizeHandle({
    required this.onDragDelta,
    this.onDragEnd,
    required this.onDoubleTap,
  });

  @override
  State<_DesktopChatPaneResizeHandle> createState() =>
      _DesktopChatPaneResizeHandleState();
}

class _DesktopChatPaneResizeHandleState
    extends State<_DesktopChatPaneResizeHandle> {
  bool _hovering = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = theme.colorScheme.primary.withValues(
      alpha: _dragging
          ? 0.92
          : _hovering
          ? 0.58
          : 0.22,
    );

    return MouseRegion(
      cursor: SystemMouseCursors.resizeLeftRight,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: widget.onDoubleTap,
        onHorizontalDragStart: (_) {
          setState(() {
            _dragging = true;
          });
        },
        onHorizontalDragUpdate: (details) {
          widget.onDragDelta(details.delta.dx);
        },
        onHorizontalDragEnd: (_) {
          setState(() {
            _dragging = false;
          });
          widget.onDragEnd?.call();
        },
        onHorizontalDragCancel: () {
          setState(() {
            _dragging = false;
          });
        },
        child: SizedBox(
          width: 10,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: _dragging ? 3 : 2,
              height: 60,
              decoration: BoxDecoration(
                color: accent,
                borderRadius: BorderRadius.circular(999),
                boxShadow: _hovering || _dragging
                    ? [
                        BoxShadow(
                          color: accent.withValues(alpha: 0.26),
                          blurRadius: 12,
                          spreadRadius: 0,
                        ),
                      ]
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
