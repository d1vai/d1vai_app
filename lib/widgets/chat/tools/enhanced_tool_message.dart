import 'package:flutter/material.dart';
import '../../../models/message.dart';
import 'tool_detail_sheet.dart';
import 'tool_utils.dart';

import 'package:d1vai_app/l10n/app_localizations.dart';

/// Enhanced tool message renderer with specialized components for different tool types
class EnhancedToolMessage extends StatelessWidget {
  final ToolMessageContent content;

  const EnhancedToolMessage({super.key, required this.content});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = content.name;
    final status = coerceToolStatus(content.status, content.input);
    final summary = toolSummary(name, content.input);

    final normalized = name.toLowerCase().trim();
    final title = _toolTitle(normalized, fallback: name);
    final subtitle = _toolSubtitle(
      context,
      normalized,
      content.input,
      summaryFallback: summary,
    );

    IconData icon;
    switch (normalized) {
      case 'bash':
        icon = Icons.terminal;
        break;
      case 'read':
        icon = Icons.description_outlined;
        break;
      case 'write':
        icon = Icons.edit_outlined;
        break;
      case 'edit':
      case 'multi_edit':
      case 'multiedit':
        icon = Icons.edit_note;
        break;
      case 'glob':
        icon = Icons.search;
        break;
      case 'grep':
        icon = Icons.find_replace;
        break;
      case 'websearch':
      case 'web_search':
        icon = Icons.travel_explore;
        break;
      case 'webfetch':
      case 'web_fetch':
        icon = Icons.link;
        break;
      case 'todowrite':
      case 'todo_write':
        icon = Icons.checklist;
        break;
      case 'task':
        icon = Icons.task_alt;
        break;
      default:
        icon = Icons.build;
        break;
    }

    final statusWidget = _StatusRight(status: status);

    return InkWell(
      onTap: () {
        ToolDetailSheet.show(context, content: content);
      },
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Icon(
                icon,
                size: 11,
                color: theme.colorScheme.primary.withValues(alpha: 0.82),
              ),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: title,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: 0.84,
                        ),
                        fontWeight: FontWeight.w600,
                        fontSize: 12.5,
                      ),
                    ),
                    TextSpan(
                      text: ' · ',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant.withValues(
                          alpha: 0.56,
                        ),
                        fontWeight: FontWeight.w500,
                        fontSize: 12.5,
                      ),
                    ),
                    TextSpan(
                      text: subtitle,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant.withValues(
                          alpha: 0.82,
                        ),
                        fontWeight: FontWeight.w400,
                        fontSize: 12.5,
                        fontFamily: _subtitleFontFamily(normalized),
                      ),
                    ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 6),
            statusWidget,
          ],
        ),
      ),
    );
  }
}

class _StatusRight extends StatelessWidget {
  final String status;

  const _StatusRight({required this.status});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final st = status.toLowerCase();

    Color fg;
    Color bg;
    Widget icon;
    final bool showLabel;
    String label = '';

    if (st == 'processing') {
      fg = theme.colorScheme.primary;
      bg = theme.colorScheme.primary.withValues(alpha: 0.08);
      icon = SizedBox(
        width: 12,
        height: 12,
        child: CircularProgressIndicator(
          strokeWidth: 1.8,
          valueColor: AlwaysStoppedAnimation<Color>(fg),
        ),
      );
      showLabel = true;
      label = context.tr('chat_tool_status_running', 'Running');
    } else if (st == 'error') {
      fg = theme.colorScheme.error;
      bg = theme.colorScheme.error.withValues(alpha: 0.12);
      icon = Icon(Icons.error_outline, size: 14, color: fg);
      showLabel = true;
      label = context.tr('error', 'Error');
    } else if (st == 'warning') {
      fg = _warningTint(theme);
      bg = _warningTint(
        theme,
      ).withValues(alpha: theme.brightness == Brightness.dark ? 0.18 : 0.14);
      icon = Icon(Icons.warning_amber_rounded, size: 14, color: fg);
      showLabel = true;
      label = context.tr('chat_tool_status_warn', 'Warn');
    } else {
      fg = theme.colorScheme.onSurfaceVariant;
      bg = theme.colorScheme.surfaceContainerHighest;
      icon = Icon(Icons.check_circle_outline, size: 13, color: fg);
      showLabel = false;
    }

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: showLabel ? 7 : 2,
        vertical: showLabel ? 3 : 1,
      ),
      decoration: BoxDecoration(
        color: showLabel ? bg : Colors.transparent,
        borderRadius: BorderRadius.circular(999),
      ),
      child: showLabel
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                icon,
                const SizedBox(width: 3),
                Text(
                  label,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: fg,
                    fontWeight: FontWeight.w600,
                    fontSize: 11,
                  ),
                ),
              ],
            )
          : Icon(Icons.check_circle_outline, size: 14, color: fg),
    );
  }
}

Color _warningTint(ThemeData theme) {
  return theme.brightness == Brightness.dark
      ? Colors.amber.shade300
      : Colors.amber.shade800;
}

String _toolTitle(String normalized, {required String fallback}) {
  switch (normalized) {
    case 'bash':
      return 'Bash';
    case 'read':
      return 'Read';
    case 'write':
      return 'Write';
    case 'edit':
      return 'Edit';
    case 'multi_edit':
    case 'multiedit':
      return 'MultiEdit';
    case 'glob':
      return 'Glob';
    case 'grep':
      return 'Grep';
    case 'websearch':
    case 'web_search':
      return 'WebSearch';
    case 'webfetch':
    case 'web_fetch':
      return 'WebFetch';
    case 'todowrite':
    case 'todo_write':
      return 'TodoWrite';
    case 'task':
      return 'Task';
    default:
      return fallback.isNotEmpty ? fallback : 'Tool';
  }
}

String _toolSubtitle(
  BuildContext context,
  String normalized,
  dynamic input, {
  required String summaryFallback,
}) {
  try {
    if (input is Map) {
      switch (normalized) {
        case 'bash':
          {
            final cmd = input['command']?.toString().trim() ?? '';
            return cmd.isNotEmpty
                ? '\$ ${truncateText(cmd, maxLen: 64)}'
                : summaryFallback;
          }
        case 'read':
        case 'write':
        case 'edit':
          {
            final p = input['file_path']?.toString().trim() ?? '';
            final s = shortenToolFilePath(p, maxSegments: 4);
            return s.isNotEmpty ? s : summaryFallback;
          }
        case 'multi_edit':
        case 'multiedit':
          {
            final p = input['file_path']?.toString().trim() ?? '';
            final edits = input['edits'];
            final n = edits is List ? edits.length : null;
            final base = shortenToolFilePath(p, maxSegments: 4);
            final left = base.isNotEmpty ? base : '(unknown)';
            if (n == null) return left;
            return (n == 1
                    ? context.tr('chat_tool_edits_one', '{file} · 1 edit')
                    : context
                          .tr('chat_tool_edits_count', '{file} · {count} edits')
                          .replaceAll('{count}', '$n'))
                .replaceAll('{file}', left);
          }
        case 'glob':
        case 'grep':
          {
            final pat = input['pattern']?.toString().trim() ?? '';
            return pat.isNotEmpty
                ? truncateText(pat, maxLen: 64)
                : summaryFallback;
          }
        case 'websearch':
        case 'web_search':
          {
            final q = input['query']?.toString().trim() ?? '';
            return q.isNotEmpty ? truncateText(q, maxLen: 64) : summaryFallback;
          }
        case 'webfetch':
        case 'web_fetch':
          {
            final url = input['url']?.toString().trim() ?? '';
            return url.isNotEmpty
                ? truncateText(url, maxLen: 64)
                : summaryFallback;
          }
        case 'todowrite':
        case 'todo_write':
          {
            final header = todoWriteHeader(input);
            if (header == null) return summaryFallback;
            if (header.state == 'done_all') {
              return context
                  .tr('chat_tool_todo_done', 'Done · {progress}')
                  .replaceAll('{progress}', header.progressText);
            }
            if (header.state == 'pending') {
              return context
                  .tr('chat_tool_todo_pending', 'Pending · {progress}')
                  .replaceAll('{progress}', header.progressText);
            }
            if (header.state == 'partial') {
              return context
                  .tr('chat_tool_todo_partial', '{progress} complete')
                  .replaceAll('{progress}', header.progressText);
            }
            final inProgress = context
                .tr('chat_tool_todo_in_progress', 'In progress · {progress}')
                .replaceAll('{progress}', header.progressText);
            return header.taskText.isNotEmpty
                ? '$inProgress · ${header.taskText}'
                : inProgress;
          }
        case 'task':
          {
            final t = input['task_type']?.toString().trim() ?? '';
            final desc = [
              input['description']?.toString().trim() ?? '',
              input['goal']?.toString().trim() ?? '',
              input['title']?.toString().trim() ?? '',
              input['prompt']?.toString().trim() ?? '',
            ].firstWhere((value) => value.isNotEmpty, orElse: () => '');
            final bits = <String>[
              if (t.isNotEmpty) t,
              if (desc.isNotEmpty) truncateText(desc, maxLen: 56),
            ];
            return bits.isNotEmpty ? bits.join(' · ') : summaryFallback;
          }
      }
    }
  } catch (_) {
    // fall through
  }
  return summaryFallback;
}

String? _subtitleFontFamily(String normalized) {
  switch (normalized) {
    case 'bash':
    case 'read':
    case 'write':
    case 'edit':
    case 'multi_edit':
    case 'multiedit':
    case 'glob':
    case 'grep':
    case 'webfetch':
    case 'web_fetch':
      return 'monospace';
    default:
      return null;
  }
}
