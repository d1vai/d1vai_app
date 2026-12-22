import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../models/message.dart';
import '../code_highlight_block.dart';
import 'tool_utils.dart';
import '../../adaptive_modal.dart';

import 'package:d1vai_app/l10n/app_localizations.dart';

class ToolDetailSheet {
  static Future<void> show(
    BuildContext context, {
    required ToolMessageContent content,
  }) async {
    final status = coerceToolStatus(content.status, content.input);
    final toolName = content.name;
    final summary = toolSummary(toolName, content.input);
    final details = _ToolDetails.from(toolName, content.input, context.tr);

    await showAdaptiveModal<void>(
      context: context,
      builder: (context) {
        return AdaptiveModalContainer(
          maxWidth: 720,
          child: SafeArea(
            top: false,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              children: [
                _Header(toolName: toolName, status: status, summary: summary),
                const SizedBox(height: 12),
                if (details.primaryLines.isNotEmpty)
                  _Section(
                    title: context.tr('chat_tool_detail_details', 'Details'),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final line in details.primaryLines)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: _KeyValueLine(
                              label: line.label,
                              value: line.value,
                            ),
                          ),
                        if (details.todos != null) ...[
                          const SizedBox(height: 8),
                          _TodoList(todos: details.todos!),
                        ],
                      ],
                    ),
                  ),
                if (details.primaryLines.isNotEmpty) const SizedBox(height: 12),
                _Section(
                  title: context.tr('chat_tool_detail_input', 'Input'),
                  subtitle: context.tr(
                    'chat_tool_detail_parameters',
                    'Parameters',
                  ),
                  trailing: _CopyButton(
                    label: context.tr(
                      'chat_tool_detail_copy_input',
                      'Copy input',
                    ),
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(text: prettyJson(content.input)),
                      );
                      if (!context.mounted) return;
                      _toast(
                        context,
                        context.tr(
                          'chat_tool_detail_input_copied',
                          'Input copied',
                        ),
                      );
                    },
                  ),
                  child: _CodeBlock(
                    text: prettyJson(content.input),
                    terminalStyle: false,
                    language: 'json',
                    maxVisibleLines: 14,
                  ),
                ),
                const SizedBox(height: 12),
                _Section(
                  title: (content.output?.isError == true)
                      ? context.tr(
                          'chat_tool_detail_output_error',
                          'Output (error)',
                        )
                      : context.tr('chat_tool_detail_output', 'Output'),
                  subtitle: (status == 'processing')
                      ? context.tr('chat_tool_detail_running', 'Running…')
                      : context.tr('chat_card_result', 'Result'),
                  trailing: (content.output?.text.trim().isNotEmpty ?? false)
                      ? _CopyButton(
                          label: context.tr(
                            'chat_tool_detail_copy_output',
                            'Copy output',
                          ),
                          onPressed: () async {
                            await Clipboard.setData(
                              ClipboardData(text: content.output!.text),
                            );
                            if (!context.mounted) return;
                            _toast(
                              context,
                              context.tr(
                                'chat_tool_detail_output_copied',
                                'Output copied',
                              ),
                            );
                          },
                        )
                      : null,
                  child:
                      (content.output != null &&
                          content.output!.text.trim().isNotEmpty)
                      ? _CodeBlock(
                          text: content.output!.text,
                          terminalStyle: true,
                          language: null,
                          maxVisibleLines: 20,
                        )
                      : _EmptyOutput(status: status),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  final String toolName;
  final String status;
  final String summary;

  const _Header({
    required this.toolName,
    required this.status,
    required this.summary,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final chip = _StatusChip(status: status);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _ToolIcon(status: status),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                toolName.isEmpty
                    ? context.tr('chat_tool_generic', 'Tool')
                    : toolName,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            chip,
          ],
        ),
        const SizedBox(height: 6),
        Text(
          summary,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _ToolIcon extends StatelessWidget {
  final String status;

  const _ToolIcon({required this.status});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final st = status.toLowerCase();

    final Color accent = switch (st) {
      'processing' => theme.colorScheme.primary,
      'error' => theme.colorScheme.error,
      'warning' => _warningTint(theme),
      _ => theme.colorScheme.tertiary,
    };

    final bg = Color.alphaBlend(
      accent.withValues(
        alpha: theme.brightness == Brightness.dark ? 0.24 : 0.16,
      ),
      theme.colorScheme.surface,
    );

    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: accent.withValues(
            alpha: theme.brightness == Brightness.dark ? 0.28 : 0.22,
          ),
        ),
      ),
      child: Icon(
        Icons.build_rounded,
        size: 18,
        color: accent.withValues(alpha: 0.95),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  final String status;

  const _StatusChip({required this.status});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final st = status.toLowerCase();
    final bg = switch (st) {
      'processing' => theme.colorScheme.primary.withValues(alpha: 0.12),
      'error' => theme.colorScheme.error.withValues(alpha: 0.12),
      'warning' => _warningTint(
        theme,
      ).withValues(alpha: theme.brightness == Brightness.dark ? 0.18 : 0.14),
      _ => theme.colorScheme.surfaceContainerHighest,
    };
    final fg = switch (st) {
      'processing' => theme.colorScheme.primary,
      'error' => theme.colorScheme.error,
      'warning' => _warningTint(theme),
      _ => theme.colorScheme.onSurfaceVariant,
    };
    final label = switch (st) {
      'processing' => context.tr('chat_tool_status_running', 'Running'),
      'error' => context.tr('error', 'Error'),
      'warning' => context.tr('alert_title_warning', 'Warning'),
      _ => context.tr('chat_status_done', 'Done'),
    };

    Widget leading;
    if (st == 'processing') {
      leading = SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          valueColor: AlwaysStoppedAnimation<Color>(fg),
        ),
      );
    } else if (st == 'error') {
      leading = Icon(Icons.error_outline, size: 16, color: fg);
    } else if (st == 'warning') {
      leading = Icon(Icons.warning_amber_rounded, size: 16, color: fg);
    } else {
      leading = Icon(Icons.check_circle_outline, size: 16, color: fg);
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          leading,
          const SizedBox(width: 6),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: fg,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _KeyValueLine extends StatelessWidget {
  final String label;
  final String value;

  const _KeyValueLine({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 96,
          child: Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: SelectableText(
            value,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}

class _TodoList extends StatelessWidget {
  final List<_TodoItem> todos;

  const _TodoList({required this.todos});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr('chat_tool_detail_todos', 'Todos'),
          style: theme.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        for (final t in todos)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  t.status == 'done'
                      ? Icons.check_circle
                      : t.status == 'in_progress'
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  size: 18,
                  color: t.status == 'done'
                      ? _successTint(theme)
                      : t.status == 'in_progress'
                      ? theme.colorScheme.primary
                      : theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    t.content,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.9),
                      height: 1.25,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget child;
  final Widget? trailing;

  const _Section({
    required this.title,
    required this.child,
    this.subtitle,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final border = theme.colorScheme.outlineVariant.withValues(
      alpha: theme.brightness == Brightness.dark ? 0.55 : 0.65,
    );
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: theme.brightness == Brightness.dark ? 0.55 : 0.72,
        ),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.2,
                      ),
                    ),
                    if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.85,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              trailing ?? const SizedBox.shrink(),
            ],
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

class _CopyButton extends StatelessWidget {
  final String label;
  final VoidCallback onPressed;

  const _CopyButton({required this.label, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onPressed,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.copy_rounded,
              size: 16,
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.9),
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.onSurfaceVariant.withValues(
                  alpha: 0.9,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyOutput extends StatelessWidget {
  final String status;

  const _EmptyOutput({required this.status});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final st = status.toLowerCase();
    final isRunning = st == 'processing';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface.withValues(
          alpha: theme.brightness == Brightness.dark ? 0.55 : 0.8,
        ),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7),
        ),
      ),
      child: Row(
        children: [
          if (isRunning)
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                valueColor: AlwaysStoppedAnimation<Color>(
                  theme.colorScheme.primary,
                ),
              ),
            )
          else
            Icon(
              Icons.info_outline,
              size: 16,
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.9),
            ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              isRunning
                  ? context.tr(
                      'chat_tool_detail_waiting_output',
                      'Waiting for output…',
                    )
                  : context.tr('chat_tool_detail_no_output', 'No output'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.85),
                height: 1.2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

void _toast(BuildContext context, String text) {
  final theme = Theme.of(context);
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        text,
        style: TextStyle(color: theme.colorScheme.onInverseSurface),
      ),
      behavior: SnackBarBehavior.floating,
      backgroundColor: theme.colorScheme.inverseSurface,
      duration: const Duration(seconds: 2),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
  );
}

class _CodeBlock extends StatelessWidget {
  final String text;
  final bool terminalStyle;
  final String? language;
  final int maxVisibleLines;

  const _CodeBlock({
    required this.text,
    required this.terminalStyle,
    required this.language,
    required this.maxVisibleLines,
  });

  @override
  Widget build(BuildContext context) {
    return CodeHighlightBlock(
      text: text,
      language: language,
      terminalStyle: terminalStyle,
      maxVisibleLines: maxVisibleLines,
    );
  }
}

class _ToolDetails {
  final List<({String label, String value})> primaryLines;
  final List<_TodoItem>? todos;

  const _ToolDetails({required this.primaryLines, this.todos});

  static _ToolDetails from(
    String toolName,
    dynamic input,
    String Function(String key, String fallback) tr,
  ) {
    final name = toolName.toLowerCase();
    final lines = <({String label, String value})>[];

    String getStr(String key) {
      if (input is Map) {
        final v = input[key];
        if (v == null) return '';
        return v.toString();
      }
      return '';
    }

    switch (name) {
      case 'read':
      case 'write':
      case 'edit':
      case 'multi_edit':
      case 'multiedit':
        {
          final p = getStr('file_path');
          if (p.isNotEmpty) {
            lines.add((label: tr('chat_tool_detail_file', 'File'), value: p));
          }
          break;
        }
      case 'bash':
        {
          final cmd = getStr('command');
          if (cmd.isNotEmpty) {
            lines.add((
              label: tr('chat_tool_detail_command', 'Command'),
              value: cmd,
            ));
          }
          break;
        }
      case 'glob':
      case 'grep':
        {
          final pat = getStr('pattern');
          if (pat.isNotEmpty) {
            lines.add((
              label: tr('chat_tool_detail_pattern', 'Pattern'),
              value: pat,
            ));
          }
          final path = getStr('path');
          if (path.isNotEmpty) {
            lines.add((
              label: tr('chat_tool_detail_path', 'Path'),
              value: path,
            ));
          }
          break;
        }
      case 'websearch':
      case 'web_search':
        {
          final q = getStr('query');
          if (q.isNotEmpty) {
            lines.add((label: tr('chat_tool_detail_query', 'Query'), value: q));
          }
          break;
        }
      case 'webfetch':
      case 'web_fetch':
        {
          final url = getStr('url');
          if (url.isNotEmpty) lines.add((label: 'URL', value: url));
          break;
        }
      case 'todowrite':
      case 'todo_write':
        {
          final todoState = inferTodoWriteState(input);
          if (todoState != null) {
            lines.add((
              label: tr('chat_tool_detail_progress', 'Progress'),
              value: todoState.progressText,
            ));
            if (todoState.state == 'in_progress' &&
                todoState.taskText.isNotEmpty) {
              lines.add((
                label: tr('chat_tool_detail_current', 'Current'),
                value: todoState.taskText,
              ));
            }
            if (todoState.state == 'partial') {
              lines.add((
                label: tr('chat_tool_detail_state', 'State'),
                value: tr(
                  'chat_tool_detail_partially_complete',
                  'Partially complete',
                ),
              ));
            } else if (todoState.state == 'pending') {
              lines.add((
                label: tr('chat_tool_detail_state', 'State'),
                value: tr('chat_tool_detail_pending', 'Pending'),
              ));
            }
          }
          final todos = <_TodoItem>[];
          final todoEntries =
              todoState?.todos ?? const <({String content, String status})>[];
          for (final todo in todoEntries) {
            if (todo.content.isEmpty) continue;
            todos.add(_TodoItem(content: todo.content, status: todo.status));
          }
          return _ToolDetails(
            primaryLines: lines,
            todos: todos.isEmpty ? null : todos,
          );
        }
      case 'task':
        {
          final taskType = getStr('task_type').trim();
          final description = getStr('description').trim();
          final title = getStr('title').trim();
          final goal = getStr('goal').trim();
          final prompt = getStr('prompt').trim();
          final context = getStr('context').trim();

          if (taskType.isNotEmpty) {
            lines.add((
              label: tr('chat_tool_detail_type', 'Type'),
              value: taskType,
            ));
          }
          if (title.isNotEmpty) {
            lines.add((
              label: tr('chat_tool_detail_title', 'Title'),
              value: title,
            ));
          }
          if (description.isNotEmpty) {
            lines.add((
              label: tr('chat_tool_detail_description', 'Description'),
              value: description,
            ));
          }
          if (goal.isNotEmpty) {
            lines.add((
              label: tr('chat_tool_detail_goal', 'Goal'),
              value: goal,
            ));
          }
          if (prompt.isNotEmpty) {
            lines.add((
              label: tr('chat_tool_detail_prompt', 'Prompt'),
              value: prompt,
            ));
          }
          if (context.isNotEmpty) {
            lines.add((
              label: tr('chat_tool_detail_context', 'Context'),
              value: context,
            ));
          }
          break;
        }
      default:
        break;
    }

    return _ToolDetails(primaryLines: lines, todos: null);
  }
}

Color _warningTint(ThemeData theme) {
  return theme.brightness == Brightness.dark
      ? Colors.amber.shade300
      : Colors.amber.shade800;
}

Color _successTint(ThemeData theme) {
  return theme.brightness == Brightness.dark
      ? Colors.green.shade300
      : Colors.green.shade700;
}

class _TodoItem {
  final String content;
  final String status;

  const _TodoItem({required this.content, required this.status});
}
