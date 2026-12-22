// ignore_for_file: unused_field
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../l10n/app_localizations.dart';
import '../../models/message.dart';
import '../../utils/project_file_links.dart';
import 'message_bubble.dart';
import 'message_metadata.dart';
import 'tool_call_group.dart';

/// Message status enum
enum MessageStatus { pending, sent, failed }

/// Enhanced scrollable list of chat messages with advanced features
class MessageList extends StatefulWidget {
  final List<ChatMessage> messages;
  final Function(ChatMessage)? onMessageTap;
  final ScrollController? scrollController;
  final Map<String, MessageStatus>? messageStatuses;
  final Function(ChatMessage)? onRetry;
  final VoidCallback? onLoadMore;
  final bool hasMoreHistory;
  final bool isLoadingMore;
  final bool showTimestamps;
  final String? projectId;
  final ValueChanged<ProjectFileLinkTarget>? onProjectFileTap;

  const MessageList({
    super.key,
    required this.messages,
    this.onMessageTap,
    this.scrollController,
    this.messageStatuses,
    this.onRetry,
    this.onLoadMore,
    this.hasMoreHistory = false,
    this.isLoadingMore = false,
    this.showTimestamps = false,
    this.projectId,
    this.onProjectFileTap,
  });

  @override
  State<MessageList> createState() => _MessageListState();
}

class _MessageListState extends State<MessageList> {
  final ScrollController _scrollController = ScrollController();
  bool _isAtBottom = true;
  bool _loadMoreRequested = false;
  double? _loadMoreStartMaxScroll;
  double? _loadMoreStartPixels;
  int? _loadMoreStartCount;

  /// Built rows by key. While a reply streams in, the parent rebuilds this
  /// list for every chunk although only the last message changed; handing
  /// Flutter the identical widget for the other rows lets it skip them
  /// (no markdown parsing, no layout).
  final Map<String, _CachedRow> _rowCache = <String, _CachedRow>{};

  @override
  void initState() {
    super.initState();
    final controller = widget.scrollController ?? _scrollController;
    controller.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(MessageList oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.projectId != widget.projectId ||
        oldWidget.showTimestamps != widget.showTimestamps ||
        oldWidget.onRetry != widget.onRetry ||
        oldWidget.onMessageTap != widget.onMessageTap ||
        oldWidget.onProjectFileTap != widget.onProjectFileTap) {
      _rowCache.clear();
    }

    if (oldWidget.isLoadingMore && !widget.isLoadingMore) {
      _loadMoreRequested = false;
      final controller = widget.scrollController ?? _scrollController;
      final startMax = _loadMoreStartMaxScroll;
      final startPixels = _loadMoreStartPixels;
      final startCount = _loadMoreStartCount;
      _loadMoreStartMaxScroll = null;
      _loadMoreStartPixels = null;
      _loadMoreStartCount = null;

      if (startMax != null &&
          startPixels != null &&
          startCount != null &&
          widget.messages.length > startCount) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (!controller.hasClients) return;
          final newMax = controller.position.maxScrollExtent;
          final delta = newMax - startMax;
          if (delta.abs() < 1) return;
          final target = (startPixels + delta).clamp(0.0, newMax);
          controller.jumpTo(target);
        });
      }
    }
  }

  @override
  void dispose() {
    final controller = widget.scrollController ?? _scrollController;
    controller.removeListener(_onScroll);
    if (widget.scrollController == null) {
      _scrollController.dispose();
    }
    super.dispose();
  }

  void _maybeRequestLoadMore(ScrollController controller) {
    if (widget.onLoadMore == null) return;
    if (!widget.hasMoreHistory) return;
    if (widget.isLoadingMore) return;
    if (_loadMoreRequested) return;
    if (widget.messages.isEmpty) return;
    if (!controller.hasClients) return;

    _loadMoreRequested = true;
    final maxScroll = controller.position.maxScrollExtent;
    final pixels = controller.position.pixels.clamp(0.0, maxScroll);
    _loadMoreStartMaxScroll = maxScroll;
    _loadMoreStartPixels = pixels;
    _loadMoreStartCount = widget.messages.length;
    widget.onLoadMore!();
  }

  void _onScroll() {
    final controller = widget.scrollController ?? _scrollController;
    if (!controller.hasClients) return;
    final currentScroll = controller.offset;
    // With reverse list, bottom is offset ~= 0.
    final atBottom = currentScroll <= 100;

    if (atBottom != _isAtBottom) {
      setState(() {
        _isAtBottom = atBottom;
      });
    }
  }

  void _scrollToBottom({bool animated = true}) {
    final controller = widget.scrollController ?? _scrollController;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (controller.hasClients) {
        if (animated) {
          controller.animateTo(
            0,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOut,
          );
        } else {
          controller.jumpTo(0);
        }
      }
    });
  }

  List<_RenderItem> _buildRenderItems() {
    final items = <_RenderItem>[];

    for (var i = 0; i < widget.messages.length; i++) {
      final message = widget.messages[i];

      if (!_isToolLikeMessage(message)) {
        items.add(_RenderItem.message(message));
        continue;
      }

      final group = <ChatMessage>[message];
      var j = i + 1;
      while (j < widget.messages.length &&
          _isToolLikeMessage(widget.messages[j])) {
        group.add(widget.messages[j]);
        j += 1;
      }

      if (group.length == 1) {
        items.add(_RenderItem.message(message));
      } else {
        items.add(_RenderItem.toolGroup(group.first.id, group));
      }

      i = j - 1;
    }

    return items;
  }

  Widget _buildRow(_RenderItem item, Set<String> recentThinkingMessageIds) {
    final key = item.key;
    final group = item.toolGroup;
    if (group != null) {
      final cached = _rowCache[key];
      if (cached != null && listEquals(cached.group, group)) {
        return cached.widget;
      }
      final row = RepaintBoundary(
        key: ValueKey<String>(key),
        child: ToolCallGroup(messages: group),
      );
      _rowCache[key] = _CachedRow(widget: row, group: group);
      return row;
    }

    final message = item.message!;
    final isUser = message.role == 'user';
    final messageStatus =
        widget.messageStatuses?[message.id] ?? MessageStatus.sent;
    final highlight = recentThinkingMessageIds.contains(message.id);
    final cached = _rowCache[key];
    if (cached != null &&
        identical(cached.message, message) &&
        cached.status == messageStatus &&
        cached.highlight == highlight) {
      return cached.widget;
    }

    final userAccessory = (isUser && messageStatus != MessageStatus.sent)
        ? _UserSendAccessory(
            status: messageStatus,
            onRetry:
                messageStatus == MessageStatus.failed && widget.onRetry != null
                ? () => widget.onRetry!(message)
                : null,
          )
        : null;

    final row = RepaintBoundary(
      key: ValueKey<String>(key),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MessageBubble(
            message: message,
            isUser: isUser,
            projectId: widget.projectId,
            highlightThinking: highlight,
            userAccessory: userAccessory,
            onProjectFileTap: widget.onProjectFileTap,
            onTap: widget.onMessageTap != null
                ? () => widget.onMessageTap!(message)
                : null,
          ),
          if (widget.showTimestamps) ...[
            const SizedBox(height: 1),
            Align(
              alignment: Alignment.centerLeft,
              child: MessageMetadata(
                role: message.role,
                createdAt: message.createdAt,
                showTimestamp: true,
              ),
            ),
          ],
        ],
      ),
    );
    _rowCache[key] = _CachedRow(
      widget: row,
      message: message,
      status: messageStatus,
      highlight: highlight,
    );
    return row;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final controller = widget.scrollController ?? _scrollController;
    final renderItems = _buildRenderItems();
    final recentThinkingMessageIds = _recentThinkingMessageIds(renderItems);

    // Rows are keyed: the list is reversed, so every new message shifts the
    // index of all older ones, and index-matched rows would hand their state
    // (an expanded answer, an open tool group) to the neighbouring message.
    final indexByKey = <String, int>{
      for (var i = 0; i < renderItems.length; i++)
        renderItems[i].key: renderItems.length - 1 - i,
    };
    if (_rowCache.length > renderItems.length + 32) {
      _rowCache.removeWhere((key, _) => !indexByKey.containsKey(key));
    }

    return Stack(
      children: [
        NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            if (widget.onLoadMore != null &&
                widget.hasMoreHistory &&
                !widget.isLoadingMore) {
              if (notification is OverscrollNotification) {
                // With `reverse: true`, pulling up at the very top produces
                // positive overscroll (pixels > maxScrollExtent).
                if (notification.overscroll > 0) {
                  _maybeRequestLoadMore(controller);
                }
              } else if (notification is ScrollUpdateNotification &&
                  notification.dragDetails != null) {
                final maxScroll = notification.metrics.maxScrollExtent;
                final pixels = notification.metrics.pixels;
                if (maxScroll > 0 && pixels >= maxScroll - 80) {
                  _maybeRequestLoadMore(controller);
                }
              }
            }
            return false;
          },
          child: ListView.builder(
            controller: widget.scrollController ?? _scrollController,
            reverse: true,
            physics: const AlwaysScrollableScrollPhysics(),
            addAutomaticKeepAlives: false,
            addRepaintBoundaries: false,
            padding: const EdgeInsets.only(bottom: 16.0),
            itemCount: renderItems.isEmpty ? 0 : (renderItems.length + 1),
            findChildIndexCallback: (key) {
              if (key is ValueKey<String>) return indexByKey[key.value];
              return null;
            },
            itemBuilder: (context, index) {
              if (index == renderItems.length) {
                return _HistoryHeader(
                  hasMore: widget.hasMoreHistory,
                  loading: widget.isLoadingMore,
                  onTap: widget.hasMoreHistory && !widget.isLoadingMore
                      ? () => _maybeRequestLoadMore(controller)
                      : null,
                );
              }
              return _buildRow(
                renderItems[renderItems.length - 1 - index],
                recentThinkingMessageIds,
              );
            },
          ),
        ),

        if (!_isAtBottom && widget.messages.isNotEmpty)
          Positioned(
            key: const ValueKey('scroll_to_bottom_button'),
            bottom: 16,
            right: 16,
            child: FloatingActionButton.small(
              heroTag: null,
              tooltip: context.tr('chat_scroll_to_latest', 'Scroll to latest'),
              backgroundColor: theme.colorScheme.primary,
              foregroundColor: theme.colorScheme.onPrimary,
              onPressed: _scrollToBottom,
              child: const Icon(Icons.arrow_downward),
            ),
          ),
      ],
    );
  }

  Set<String> _recentThinkingMessageIds(List<_RenderItem> renderItems) {
    if (renderItems.isEmpty) return const <String>{};

    bool isThinkingMessage(ChatMessage message) {
      return message.contents.any(
        (content) => content is ThinkingMessageContent,
      );
    }

    final lastItem = renderItems.last;
    final secondLastItem = renderItems.length > 1
        ? renderItems[renderItems.length - 2]
        : null;
    final ids = <String>{};

    final lastMessage = lastItem.message;
    if (lastMessage != null && isThinkingMessage(lastMessage)) {
      ids.add(lastMessage.id);
    }

    final secondLastMessage = secondLastItem?.message;
    final lastIsToolGroup = lastItem.toolGroup != null;
    final lastIsToolMessage =
        lastMessage != null && _isToolLikeMessage(lastMessage);
    if (secondLastMessage != null &&
        isThinkingMessage(secondLastMessage) &&
        (lastIsToolGroup || lastIsToolMessage)) {
      ids.add(secondLastMessage.id);
    }

    return ids;
  }
}

class _CachedRow {
  final Widget widget;
  final ChatMessage? message;
  final List<ChatMessage>? group;
  final MessageStatus status;
  final bool highlight;

  const _CachedRow({
    required this.widget,
    this.message,
    this.group,
    this.status = MessageStatus.sent,
    this.highlight = false,
  });
}

class _RenderItem {
  final ChatMessage? message;
  final List<ChatMessage>? toolGroup;
  final String type;

  const _RenderItem._({required this.type, this.message, this.toolGroup});

  /// Stable identity of the row across rebuilds.
  String get key => toolGroup != null ? 'g:$type' : 'm:${message!.id}';

  factory _RenderItem.message(ChatMessage message) =>
      _RenderItem._(type: 'message', message: message);

  factory _RenderItem.toolGroup(String key, List<ChatMessage> messages) =>
      _RenderItem._(type: key, toolGroup: messages);
}

bool _isToolLikeContent(MessageContent content) {
  if (content is ToolMessageContent) return true;
  if (content is CodeMessageContent) {
    return (content.subtype ?? '').toLowerCase().trim() == 'tool_result';
  }
  return false;
}

bool _isToolLikeMessage(ChatMessage message) {
  final contents = message.contents;
  if (contents.isEmpty) return false;
  if (message.role == 'assistant') {
    return contents.every(_isToolLikeContent);
  }
  if (message.role == 'user') {
    return contents.every(
      (content) =>
          content is CodeMessageContent &&
          (content.subtype ?? '').toLowerCase().trim() == 'tool_result',
    );
  }
  return false;
}

class _HistoryHeader extends StatelessWidget {
  final bool hasMore;
  final bool loading;
  final VoidCallback? onTap;

  const _HistoryHeader({
    required this.hasMore,
    required this.loading,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final border = theme.colorScheme.outlineVariant.withValues(
      alpha: theme.brightness == Brightness.dark ? 0.55 : 0.65,
    );
    final bg = theme.colorScheme.surfaceContainerHighest.withValues(
      alpha: theme.brightness == Brightness.dark ? 0.55 : 0.72,
    );

    Widget child;
    if (loading) {
      child = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation<Color>(
                theme.colorScheme.primary,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            context.tr('chat_loading_older', 'Loading older messages…'),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.9),
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      );
    } else if (hasMore) {
      child = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.keyboard_arrow_up_rounded,
            size: 18,
            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.9),
          ),
          const SizedBox(width: 6),
          Text(
            context.tr('chat_load_older', 'Load older messages'),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.9),
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      );
    } else {
      child = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.history_toggle_off_rounded,
            size: 16,
            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.9),
          ),
          const SizedBox(width: 6),
          Text(
            context.tr('chat_history_start', 'Start of conversation'),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.9),
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 10, 0, 10),
      child: Center(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          // The pill stays small; while it is a button its tappable area
          // is 48dp high.
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: onTap == null ? 0 : 48),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: border),
                ),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _UserSendAccessory extends StatelessWidget {
  final MessageStatus status;
  final VoidCallback? onRetry;

  const _UserSendAccessory({required this.status, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    if (status == MessageStatus.sent) return const SizedBox.shrink();

    if (status == MessageStatus.pending) {
      return SizedBox(
        width: 16,
        height: 16,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          valueColor: AlwaysStoppedAnimation<Color>(
            theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
          ),
        ),
      );
    }

    // failed
    final bg = theme.colorScheme.error.withValues(
      alpha: theme.brightness == Brightness.dark ? 0.18 : 0.10,
    );
    final fg = theme.colorScheme.error;
    final canRetry = onRetry != null;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: canRetry ? onRetry : null,
        borderRadius: BorderRadius.circular(999),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: canRetry ? 48 : 0),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.error_outline, size: 16, color: fg),
                  const SizedBox(width: 6),
                  Text(
                    canRetry
                        ? context.tr('retry', 'Retry')
                        : context.tr('chat_send_failed', 'Failed'),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Empty state widget for no messages
class EmptyMessageList extends StatelessWidget {
  final String? title;
  final String? message;

  const EmptyMessageList({super.key, this.title, this.message});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.chat_bubble_outline,
              size: 64.0,
              color: Theme.of(
                context,
              ).colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
            ),
            const SizedBox(height: 16.0),
            Text(
              title ?? context.tr('chat_empty_no_messages', 'No messages yet'),
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                color: Theme.of(
                  context,
                ).colorScheme.onSurfaceVariant.withValues(alpha: 0.8),
              ),
            ),
            const SizedBox(height: 8.0),
            Text(
              message ??
                  context.tr(
                    'chat_empty_start_conversation',
                    'Start a conversation with AI',
                  ),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(
                  context,
                ).colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
