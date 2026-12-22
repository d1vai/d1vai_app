import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../models/message.dart';
import '../../models/model_config.dart';
import '../../models/outbox.dart';
import '../../utils/project_file_links.dart';
import 'message_list.dart';
import 'message_input.dart';
import 'quick_actions.dart';
import 'message_skeleton.dart';
import 'project_chat/chat_engine_mode.dart';
import 'project_chat/project_chat_top_bar.dart';
import 'status_pill.dart';
import 'outbox/outbox_widgets.dart';

import 'package:d1vai_app/l10n/app_localizations.dart';

/// Bottom sheet chat interface for mobile devices
class ChatBottomSheet extends StatefulWidget {
  final String title;
  final List<ChatMessage> messages;
  final bool isLoading;
  final bool isLoadingHistory;
  final bool isDeploying;
  final ScrollController? scrollController;
  final Function(String) onSendMessage;
  final List<OutboxItem> outboxItems;
  final OutboxMode outboxMode;
  final VoidCallback? onOutboxClear;
  final void Function(OutboxItem item)? onOutboxDelete;
  final void Function(OutboxItem item, String nextPrompt)? onOutboxUpdate;
  final Map<String, MessageStatus>? messageStatuses;
  final Function(ChatMessage)? onRetry;
  final VoidCallback? onLoadMore;
  final VoidCallback? onRefreshHistory;
  final bool hasMoreHistory;
  final bool isLoadingMore;
  final VoidCallback? onClose;
  final VoidCallback? onOpenFullScreen;
  final List<Widget> headerActions;
  final String? heroTag;
  final String? statusLabel;
  final String? statusToken;
  final bool statusIsError;
  final bool isModelReady;
  final bool isModelLoading;

  /// The model list could not be loaded; shows an error with [onRetryModelLoad].
  final bool modelLoadFailed;
  final VoidCallback? onRetryModelLoad;
  final List<ModelInfo> models;
  final String selectedModelId;
  final ChatEngineMode selectedEngineMode;
  final ValueChanged<String>? onModelChanged;
  final ValueChanged<ChatEngineMode>? onEngineChanged;
  final TextEditingController? inputController;
  final FocusNode? inputFocusNode;
  final ValueChanged<String>? onInputChanged;
  final List<QuickActionItem> quickActions;
  final String? quickActionsTitle;
  final String? bannerTitle;
  final String? bannerMessage;
  final IconData bannerIcon;
  final Color? bannerAccent;
  final bool bannerBusy;
  final bool compactChrome;
  final String? projectId;
  final ValueChanged<ProjectFileLinkTarget>? onProjectFileTap;

  /// The agent is generating; shows the stop button when [onStop] is set.
  final bool isRunning;
  final bool isStopping;
  final VoidCallback? onStop;

  const ChatBottomSheet({
    super.key,
    this.title = 'Chat',
    required this.messages,
    this.isLoading = false,
    this.isLoadingHistory = false,
    this.isDeploying = false,
    this.scrollController,
    required this.onSendMessage,
    this.outboxItems = const <OutboxItem>[],
    this.outboxMode = OutboxMode.idle,
    this.onOutboxClear,
    this.onOutboxDelete,
    this.onOutboxUpdate,
    this.messageStatuses,
    this.onRetry,
    this.onLoadMore,
    this.onRefreshHistory,
    this.hasMoreHistory = false,
    this.isLoadingMore = false,
    this.onClose,
    this.onOpenFullScreen,
    this.headerActions = const <Widget>[],
    this.heroTag,
    this.statusLabel,
    this.statusToken,
    this.statusIsError = false,
    this.isModelReady = true,
    this.isModelLoading = false,
    this.modelLoadFailed = false,
    this.onRetryModelLoad,
    this.models = const <ModelInfo>[],
    this.selectedModelId = '',
    this.selectedEngineMode = ChatEngineMode.thinkHard,
    this.onModelChanged,
    this.onEngineChanged,
    this.inputController,
    this.inputFocusNode,
    this.onInputChanged,
    this.quickActions = const <QuickActionItem>[],
    this.quickActionsTitle,
    this.bannerTitle,
    this.bannerMessage,
    this.bannerIcon = Icons.info_outline_rounded,
    this.bannerAccent,
    this.bannerBusy = false,
    this.compactChrome = false,
    this.projectId,
    this.onProjectFileTap,
    this.isRunning = false,
    this.isStopping = false,
    this.onStop,
  });

  @override
  State<ChatBottomSheet> createState() => _ChatBottomSheetState();
}

class _ChatBottomSheetState extends State<ChatBottomSheet> {
  bool _outboxCollapsed = false;

  void _handleSubmitted(String text) {
    if (text.trim().isEmpty) return;

    widget.onSendMessage(text);
  }

  void _openOutbox() {
    final items = widget.outboxItems;
    if (items.isEmpty) return;
    showOutboxSheet(
      context,
      items: items,
      mode: widget.outboxMode,
      onClear: widget.onOutboxClear ?? () {},
      onDelete: widget.onOutboxDelete ?? (_) {},
      onUpdate: widget.onOutboxUpdate ?? (item, nextPrompt) {},
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final compactChrome = widget.compactChrome;
    final headerDividerColor = theme.colorScheme.outline.withValues(
      alpha: compactChrome ? 0.22 : 0.35,
    );

    final statusText = widget.statusLabel?.trim() ?? '';
    final showStatus = statusText.isNotEmpty;
    final fastHint = context.tr(
      'project_chat_engine_fast_hint',
      'Use Claude for quicker responses',
    );
    final thinkHardHint = context.tr(
      'project_chat_engine_think_hard_hint',
      'Use Codex for deeper reasoning',
    );
    final bannerTitle = widget.bannerTitle?.trim() ?? '';
    final bannerMessage = widget.bannerMessage?.trim() ?? '';
    final showBanner = bannerTitle.isNotEmpty || bannerMessage.isNotEmpty;

    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: compactChrome
            ? BorderRadius.zero
            : const BorderRadius.vertical(top: Radius.circular(16)),
      ),
      child: Column(
        children: [
          if (!compactChrome) ...[
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: theme.colorScheme.onSurfaceVariant.withValues(
                    alpha: 0.25,
                  ),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
            const SizedBox(height: 4),
          ],
          // Header
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: compactChrome ? 12 : 16,
              vertical: compactChrome ? 6 : 12,
            ),
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              border: Border(bottom: BorderSide(color: headerDividerColor)),
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compactHeader =
                    compactChrome || constraints.maxWidth < 460;
                final regularModelWidth = math.min(
                  172.0,
                  constraints.maxWidth * 0.36,
                );
                // The selector has a fixed width, so it has to grow with the
                // text size or the model name is cut to "GP…".
                final textScale = MediaQuery.textScalerOf(context).scale(1);
                final compactModelWidth = math.min(
                  (compactChrome ? 124.0 : 112.0) * textScale,
                  constraints.maxWidth * (compactChrome ? 0.34 : 0.46),
                );
                final refreshButton = widget.onRefreshHistory == null
                    ? null
                    : IconButton(
                        icon: widget.isLoadingHistory
                            ? SizedBox(
                                width: 15,
                                height: 15,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.8,
                                  valueColor: AlwaysStoppedAnimation<Color>(
                                    theme.colorScheme.onSurfaceVariant
                                        .withValues(alpha: 0.74),
                                  ),
                                ),
                              )
                            : const Icon(Icons.refresh_rounded),
                        onPressed: widget.isLoadingHistory
                            ? null
                            : widget.onRefreshHistory,
                        iconSize: compactChrome ? 16 : 18,
                        tooltip: context.tr(
                          'chat_menu_refresh_history',
                          'Refresh History',
                        ),
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 28,
                          height: 28,
                        ),
                      );
                final titleRow = Row(
                  children: [
                    Text(
                      widget.title == 'Chat'
                          ? context.tr('chat', 'Chat')
                          : widget.title,
                      style:
                          (compactChrome
                                  ? theme.textTheme.labelLarge
                                  : theme.textTheme.titleMedium)
                              ?.copyWith(
                                fontWeight: compactChrome
                                    ? FontWeight.w700
                                    : FontWeight.w600,
                                fontSize: compactChrome ? 12.5 : null,
                              ),
                    ),
                    if (widget.onOpenFullScreen != null) ...[
                      const SizedBox(width: 4),
                      IconButton(
                        icon: const Icon(Icons.open_in_full),
                        onPressed: widget.onOpenFullScreen,
                        iconSize: 18,
                        tooltip: context.tr(
                          'chat_open_full_screen',
                          'Full screen',
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                    if (widget.headerActions.isNotEmpty) ...[
                      const SizedBox(width: 4),
                      ...widget.headerActions,
                    ],
                    if (widget.onClose != null) ...[
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: widget.onClose,
                        iconSize: 20,
                        tooltip: context.tr('close', 'Close'),
                      ),
                    ],
                  ],
                );
                final controlsRow = Row(
                  children: [
                    Flexible(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: ProjectChatModelSelector(
                          models: widget.models,
                          selectedModelId: widget.selectedModelId,
                          isLoading: widget.isModelLoading,
                          onChanged: widget.onModelChanged,
                          minWidth: compactHeader ? 72 : 92,
                          maxWidth: compactHeader
                              ? compactModelWidth
                              : regularModelWidth,
                          width: compactHeader
                              ? compactModelWidth
                              : regularModelWidth,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      // A fixed small pill: on a phone it takes its own
                      // width so the model name and the status share the
                      // rest instead of being cut to "GP…".
                      flex: compactHeader ? 0 : 1,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: ProjectChatEngineModeSegment(
                            value: widget.selectedEngineMode,
                            fastTooltip: fastHint,
                            thinkHardTooltip: thinkHardHint,
                            onChanged: widget.isModelLoading
                                ? null
                                : widget.onEngineChanged,
                          ),
                        ),
                      ),
                    ),
                    if (showStatus) ...[
                      const SizedBox(width: 8),
                      Flexible(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 160),
                            switchInCurve: Curves.easeOut,
                            switchOutCurve: Curves.easeIn,
                            transitionBuilder: (child, anim) => FadeTransition(
                              opacity: anim,
                              child: SizeTransition(
                                sizeFactor: anim,
                                axis: Axis.horizontal,
                                alignment: Alignment.centerLeft,
                                child: child,
                              ),
                            ),
                            child: ChatStatusPill(
                              key: ValueKey(statusText),
                              label: statusText,
                              statusToken: widget.statusToken,
                              isError: widget.statusIsError,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                );

                if (compactChrome) {
                  return Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                widget.title == 'Chat'
                                    ? context.tr('chat', 'Chat')
                                    : widget.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelLarge?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12.5,
                                  letterSpacing: 0.15,
                                ),
                              ),
                            ),
                            if (showStatus) ...[
                              const SizedBox(width: 8),
                              Flexible(
                                child: AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 160),
                                  switchInCurve: Curves.easeOut,
                                  switchOutCurve: Curves.easeIn,
                                  transitionBuilder: (child, anim) =>
                                      FadeTransition(
                                        opacity: anim,
                                        child: SizeTransition(
                                          sizeFactor: anim,
                                          axis: Axis.horizontal,
                                          alignment: Alignment.centerLeft,
                                          child: child,
                                        ),
                                      ),
                                  child: ChatStatusPill(
                                    key: ValueKey(statusText),
                                    label: statusText,
                                    statusToken: widget.statusToken,
                                    isError: widget.statusIsError,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      ProjectChatModelSelector(
                        models: widget.models,
                        selectedModelId: widget.selectedModelId,
                        isLoading: widget.isModelLoading,
                        onChanged: widget.onModelChanged,
                        minWidth: 82,
                        maxWidth: compactModelWidth,
                        width: compactModelWidth,
                      ),
                      const SizedBox(width: 6),
                      ProjectChatEngineModeSegment(
                        value: widget.selectedEngineMode,
                        fastTooltip: fastHint,
                        thinkHardTooltip: thinkHardHint,
                        onChanged: widget.isModelLoading
                            ? null
                            : widget.onEngineChanged,
                      ),
                      if (widget.isModelLoading) ...[
                        const SizedBox(width: 6),
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              theme.colorScheme.onSurfaceVariant.withValues(
                                alpha: 0.72,
                              ),
                            ),
                          ),
                        ),
                      ],
                      if (refreshButton != null) ...[
                        const SizedBox(width: 4),
                        refreshButton,
                      ],
                      for (final action in widget.headerActions) ...[
                        const SizedBox(width: 4),
                        action,
                      ],
                    ],
                  );
                }

                if (compactHeader) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      titleRow,
                      const SizedBox(height: 8),
                      controlsRow,
                    ],
                  );
                }

                return Row(
                  children: [
                    Expanded(child: titleRow),
                    const SizedBox(width: 8),
                    Flexible(child: controlsRow),
                  ],
                );
              },
            ),
          ),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, animation) {
              return FadeTransition(
                opacity: animation,
                child: SizeTransition(
                  sizeFactor: animation,
                  alignment: Alignment.topCenter,
                  child: child,
                ),
              );
            },
            child: !showBanner
                ? const SizedBox.shrink()
                : _ChatStatusBanner(
                    key: ValueKey('$bannerTitle|$bannerMessage'),
                    title: bannerTitle,
                    message: bannerMessage,
                    icon: widget.bannerIcon,
                    accent: widget.bannerAccent ?? theme.colorScheme.primary,
                    busy: widget.bannerBusy,
                    compact: compactChrome,
                  ),
          ),

          // Messages list
          Expanded(
            child: _wrapHero(
              context,
              child: widget.messages.isEmpty
                  ? widget.isLoadingHistory
                        ? _buildLoadingState()
                        : _buildEmptyState()
                  : MessageList(
                      key: const ValueKey('chat_bottom_sheet_message_list'),
                      messages: widget.messages,
                      scrollController: widget.scrollController,
                      messageStatuses: widget.messageStatuses,
                      onRetry: widget.onRetry,
                      onLoadMore: widget.onLoadMore,
                      hasMoreHistory: widget.hasMoreHistory,
                      isLoadingMore: widget.isLoadingMore,
                      projectId: widget.projectId,
                      onProjectFileTap: widget.onProjectFileTap,
                    ),
            ),
          ),

          // Outbox bar (queue)
          OutboxBar(
            count: widget.outboxItems.length,
            mode: widget.outboxMode,
            collapsed: _outboxCollapsed,
            onToggleCollapsed: () {
              setState(() {
                _outboxCollapsed = !_outboxCollapsed;
              });
            },
            onOpen: _openOutbox,
          ),

          if (widget.modelLoadFailed)
            _ModelLoadErrorBar(onRetry: widget.onRetryModelLoad),

          // Input field
          MessageInput(
            onSend: _handleSubmitted,
            isEnabled:
                !widget.isLoading &&
                widget.isModelReady &&
                !widget.isModelLoading,
            hintText: widget.isModelLoading
                ? context.tr('chat_input_model_loading', 'Model is loading…')
                : (widget.isModelReady
                      ? context.tr(
                          'chat_input_ask_project',
                          'Ask about this project…',
                        )
                      : context.tr(
                          'chat_input_model_not_ready',
                          'Model not ready',
                        )),
            controller: widget.inputController,
            focusNode: widget.inputFocusNode,
            onChanged: widget.onInputChanged,
            queueCount: widget.outboxItems.length,
            showSendPulse: widget.outboxMode == OutboxMode.dispatching,
            compact: compactChrome,
            isRunning: widget.isRunning,
            isStopping: widget.isStopping,
            onStop: widget.onStop,
          ),
        ],
      ),
    );
  }

  Widget _wrapHero(BuildContext context, {required Widget child}) {
    final tag = widget.heroTag;
    if (tag == null || tag.trim().isEmpty) return child;
    final theme = Theme.of(context);
    return Hero(
      tag: tag,
      transitionOnUserGestures: true,
      child: Material(
        color: theme.colorScheme.surface,
        child: ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
          child: child,
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    final theme = Theme.of(context);
    final compactChrome = widget.compactChrome;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Use the whole message area: a cap below it clipped the last row of
        // wrapped quick actions on phones.
        final maxH = constraints.maxHeight.clamp(0.0, 560.0);
        final compact = compactChrome || maxH < 180;
        return Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxH, maxWidth: 520),
            child: SingleChildScrollView(
              physics: const ClampingScrollPhysics(),
              padding: EdgeInsets.symmetric(
                vertical: compact ? 6 : 0,
                horizontal: 0,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.smart_toy,
                    size: compact ? 30.0 : 44.0,
                    color: theme.colorScheme.primary.withValues(alpha: 0.55),
                  ),
                  SizedBox(height: compact ? 8 : 12),
                  Text(
                    compactChrome
                        ? context.tr('chat_empty_start_run', 'Start a run')
                        : context.tr('chat_empty_ask', 'Ask'),
                    style:
                        (compactChrome
                                ? theme.textTheme.titleMedium
                                : theme.textTheme.titleLarge)
                            ?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    compactChrome
                        ? context.tr(
                            'chat_empty_start_run_subtitle',
                            'Ask about the project, inspect files, or run a fix.',
                          )
                        : context.tr(
                            'chat_empty_ask_subtitle',
                            'Ask about the project or paste code.',
                          ),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.9,
                      ),
                      height: 1.2,
                    ),
                  ),
                  SizedBox(height: compact ? 8 : 12),
                  QuickActions(
                    onSelect: _handleSubmitted,
                    actions: widget.quickActions.isEmpty
                        ? null
                        : widget.quickActions,
                    title: widget.quickActionsTitle,
                    dense: true,
                    showTitle: false,
                    animateIn: false,
                    enableBreathing: false,
                    padding: EdgeInsets.zero,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildLoadingState() {
    final compactChrome = widget.compactChrome;
    return Column(
      children: [
        // Quick actions
        Padding(
          padding: EdgeInsets.all(compactChrome ? 10 : 16),
          child: QuickActions(
            onSelect: _handleSubmitted,
            actions: widget.quickActions.isEmpty ? null : widget.quickActions,
            title: widget.quickActionsTitle,
            dense: true,
            showTitle: false,
            animateIn: false,
            enableBreathing: false,
            padding: EdgeInsets.zero,
          ),
        ),
        // Loading skeleton
        Expanded(
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compactChrome ? 10.0 : 16.0,
            ),
            child: SingleChildScrollView(
              child: Column(
                children: [
                  MessageSkeleton(isUser: true, delay: 0),
                  MessageSkeleton(isUser: false, delay: 150),
                  MessageSkeleton(isUser: true, delay: 300),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ModelLoadErrorBar extends StatelessWidget {
  final VoidCallback? onRetry;

  const _ModelLoadErrorBar({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('chat_model_load_error'),
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      decoration: BoxDecoration(
        color: cs.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            Icons.error_outline_rounded,
            size: 18,
            color: cs.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              context.tr('chat_model_load_failed', "Couldn't load models."),
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: cs.onErrorContainer),
            ),
          ),
          TextButton(
            onPressed: onRetry,
            style: TextButton.styleFrom(foregroundColor: cs.onErrorContainer),
            child: Text(context.tr('retry', 'Retry')),
          ),
        ],
      ),
    );
  }
}

class _ChatStatusBanner extends StatelessWidget {
  final String title;
  final String message;
  final IconData icon;
  final Color accent;
  final bool busy;
  final bool compact;

  const _ChatStatusBanner({
    super.key,
    required this.title,
    required this.message,
    required this.icon,
    required this.accent,
    required this.busy,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final bg = Color.alphaBlend(
      accent.withValues(alpha: isDark ? 0.10 : 0.08),
      theme.colorScheme.surface,
    );
    final border = Color.alphaBlend(
      accent.withValues(alpha: isDark ? 0.24 : 0.18),
      theme.colorScheme.outlineVariant.withValues(alpha: 0.45),
    );

    return Container(
      width: double.infinity,
      margin: compact
          ? const EdgeInsets.fromLTRB(8, 8, 8, 2)
          : const EdgeInsets.fromLTRB(12, 10, 12, 4),
      padding: compact
          ? const EdgeInsets.fromLTRB(10, 8, 10, 8)
          : const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(compact ? 12 : 14),
        border: Border.all(color: border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: compact ? 26 : 30,
            height: compact ? 26 : 30,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: isDark ? 0.16 : 0.12),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Icon(icon, size: compact ? 14 : 16, color: accent),
          ),
          SizedBox(width: compact ? 8 : 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            (compact
                                    ? theme.textTheme.labelMedium
                                    : theme.textTheme.labelLarge)
                                ?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  color: theme.colorScheme.onSurface,
                                ),
                      ),
                    ),
                    if (busy) ...[
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          valueColor: AlwaysStoppedAnimation<Color>(accent),
                        ),
                      ),
                    ],
                  ],
                ),
                if (message.isNotEmpty) ...[
                  SizedBox(height: compact ? 3 : 4),
                  Text(
                    message,
                    maxLines: compact ? 1 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      height: 1.3,
                      color: theme.colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.9,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
