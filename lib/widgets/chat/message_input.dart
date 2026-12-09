import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';
import 'outbox/outbox_widgets.dart';

/// Message input field for sending chat messages
class MessageInput extends StatefulWidget {
  final Function(String) onSend;
  final bool isEnabled;
  final String? hintText;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final int queueCount;
  final bool showSendPulse;
  final ValueChanged<String>? onChanged;
  final bool compact;

  /// The agent is generating a reply; with [onStop] a stop button is shown.
  final bool isRunning;

  /// Stops the running generation.
  final VoidCallback? onStop;

  /// A stop request is in flight.
  final bool isStopping;

  const MessageInput({
    super.key,
    required this.onSend,
    this.isEnabled = true,
    this.hintText,
    this.controller,
    this.focusNode,
    this.queueCount = 0,
    this.showSendPulse = false,
    this.onChanged,
    this.compact = false,
    this.isRunning = false,
    this.onStop,
    this.isStopping = false,
  });

  @override
  State<MessageInput> createState() => _MessageInputState();
}

class _MessageInputState extends State<MessageInput> {
  TextEditingController? _ownedController;
  FocusNode? _ownedFocusNode;
  bool _isComposing = false;
  bool _isFocused = false;

  TextEditingController get _controller =>
      widget.controller ?? (_ownedController ??= TextEditingController());

  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  void _syncComposingFromController() {
    final next = _controller.text.trim().isNotEmpty;
    if (next == _isComposing) return;
    if (!mounted) return;
    setState(() {
      _isComposing = next;
    });
  }

  @override
  void dispose() {
    try {
      _controller.removeListener(_syncComposingFromController);
    } catch (_) {}
    _ownedController?.dispose();
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _controller.addListener(_syncComposingFromController);
    _focusNode.addListener(() {
      if (!mounted) return;
      setState(() {
        _isFocused = _focusNode.hasFocus;
      });
    });
    _syncComposingFromController();
  }

  @override
  void didUpdateWidget(covariant MessageInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      try {
        oldWidget.controller?.removeListener(_syncComposingFromController);
      } catch (_) {}
      widget.controller?.addListener(_syncComposingFromController);
      _syncComposingFromController();
    }
  }

  void _handleSubmitted(String text) {
    if (text.trim().isEmpty) return;

    widget.onSend(text);
    _controller.clear();
    widget.onChanged?.call('');
    setState(() {
      _isComposing = false;
    });
  }

  void _clearInput() {
    if (_controller.text.isEmpty) return;
    _controller.clear();
    widget.onChanged?.call('');
    setState(() {
      _isComposing = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final enabled = widget.isEnabled;
    final canSend = enabled && _isComposing;
    final queueCount = widget.queueCount;
    final compact = widget.compact;
    final borderColor = _isFocused
        ? theme.colorScheme.primary
        : Colors.transparent;
    final fieldBg = theme.colorScheme.surfaceContainerHigh;

    return Container(
      padding: compact
          ? const EdgeInsets.fromLTRB(8, 6, 8, 6)
          : const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(
          top: BorderSide(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                decoration: BoxDecoration(
                  color: enabled
                      ? fieldBg
                      : theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(compact ? 18.0 : 24.0),
                  border: Border.all(color: borderColor, width: 1.5),
                ),
                // No vertical padding: the 48dp clear button already sets the
                // height, and the field must not jump when it appears.
                padding: EdgeInsetsDirectional.only(start: compact ? 9 : 12),
                child: Shortcuts(
                  shortcuts: const <ShortcutActivator, Intent>{
                    SingleActivator(LogicalKeyboardKey.enter, control: true):
                        ActivateIntent(),
                    SingleActivator(LogicalKeyboardKey.enter, meta: true):
                        ActivateIntent(),
                    SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
                  },
                  child: Actions(
                    actions: <Type, Action<Intent>>{
                      ActivateIntent: CallbackAction<ActivateIntent>(
                        onInvoke: (_) {
                          if (canSend) {
                            _handleSubmitted(_controller.text);
                          }
                          return null;
                        },
                      ),
                      DismissIntent: CallbackAction<DismissIntent>(
                        onInvoke: (_) {
                          if (_controller.text.trim().isNotEmpty) {
                            _clearInput();
                          } else {
                            _focusNode.unfocus();
                          }
                          return null;
                        },
                      ),
                    },
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 48),
                            child: Align(
                              alignment: AlignmentDirectional.centerStart,
                              heightFactor: 1,
                              child: TextField(
                                controller: _controller,
                                focusNode: _focusNode,
                                enabled: enabled,
                                minLines: 1,
                                maxLines: compact ? 5 : 5,
                                textCapitalization:
                                    TextCapitalization.sentences,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  height: 1.25,
                                  color: theme.colorScheme.onSurface.withValues(
                                    alpha: 0.92,
                                  ),
                                ),
                                decoration: InputDecoration(
                                  hintText:
                                      widget.hintText ??
                                      context.tr(
                                        'chat_input_ask_your_project',
                                        'Ask about your project…',
                                      ),
                                  filled: false,
                                  enabledBorder: InputBorder.none,
                                  focusedBorder: InputBorder.none,
                                  disabledBorder: InputBorder.none,
                                  hintStyle: theme.textTheme.bodyMedium
                                      ?.copyWith(
                                        color: theme
                                            .colorScheme
                                            .onSurfaceVariant
                                            .withValues(alpha: 0.65),
                                      ),
                                  border: InputBorder.none,
                                  isDense: true,
                                  contentPadding: EdgeInsets.symmetric(
                                    horizontal: 2,
                                    vertical: compact ? 5 : 8,
                                  ),
                                ),
                                onChanged: (text) {
                                  widget.onChanged?.call(text);
                                  final next = text.trim().isNotEmpty;
                                  if (next == _isComposing) return;
                                  setState(() {
                                    _isComposing = next;
                                  });
                                },
                                onSubmitted: _handleSubmitted,
                              ),
                            ),
                          ),
                        ),
                        AnimatedSwitcher(
                          duration: const Duration(milliseconds: 160),
                          child: _isComposing
                              ? IconButton(
                                  key: const ValueKey('clear_input_button'),
                                  onPressed: _clearInput,
                                  icon: const Icon(Icons.close_rounded),
                                  iconSize: compact ? 15 : 18,
                                  tooltip: context.tr(
                                    'chat_clear_draft',
                                    'Clear draft',
                                  ),
                                )
                              : const SizedBox(width: 12, height: 48),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (widget.isRunning && widget.onStop != null) ...[
              SizedBox(width: compact ? 2.0 : 4.0),
              _RoundComposerButton(
                key: const ValueKey('chat-stop-button'),
                tooltip: context.tr('chat_stop_generating', 'Stop generating'),
                diameter: compact ? 36 : 44,
                color: theme.colorScheme.errorContainer,
                onTap: widget.isStopping ? null : widget.onStop,
                child: widget.isStopping
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: theme.colorScheme.onErrorContainer,
                        ),
                      )
                    : Icon(
                        Icons.stop_rounded,
                        size: compact ? 18 : 22,
                        color: theme.colorScheme.onErrorContainer,
                      ),
              ),
            ],
            SizedBox(width: compact ? 4.0 : 6.0),
            AnimatedScale(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOut,
              scale: canSend ? 1.0 : 0.96,
              child: _RoundComposerButton(
                key: const ValueKey('chat-send-button'),
                tooltip: context.tr('chat_send', 'Send'),
                diameter: compact ? 36 : 44,
                color: canSend
                    ? theme.colorScheme.primary
                    : theme.colorScheme.surfaceContainerHighest,
                onTap: canSend
                    ? () => _handleSubmitted(_controller.text)
                    : null,
                badge: OutboxCountBadge(
                  count: queueCount,
                  size: 18,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                ),
                child: widget.showSendPulse && canSend
                    ? OutboxSendPulse(
                        child: Icon(
                          Icons.arrow_upward_rounded,
                          size: compact ? 18 : 20,
                          color: theme.colorScheme.onPrimary,
                        ),
                      )
                    : Icon(
                        Icons.arrow_upward_rounded,
                        size: compact ? 18 : 20,
                        color: canSend
                            ? theme.colorScheme.onPrimary
                            : theme.colorScheme.onSurfaceVariant.withValues(
                                alpha: 0.65,
                              ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Round composer action (send / stop): the disc is [diameter] wide, the
/// tappable area is always 48dp, and it announces itself through [tooltip].
class _RoundComposerButton extends StatelessWidget {
  final String tooltip;
  final double diameter;
  final Color color;
  final VoidCallback? onTap;
  final Widget child;
  final Widget? badge;

  const _RoundComposerButton({
    super.key,
    required this.tooltip,
    required this.diameter,
    required this.color,
    required this.onTap,
    required this.child,
    this.badge,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: onTap != null,
        label: tooltip,
        excludeSemantics: true,
        child: InkResponse(
          onTap: onTap,
          radius: 24,
          child: SizedBox(
            width: 48,
            height: 48,
            child: Center(
              child: SizedBox(
                width: diameter,
                height: diameter,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                        child: Center(child: child),
                      ),
                    ),
                    if (badge != null)
                      Positioned(right: -4, top: -4, child: badge!),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
