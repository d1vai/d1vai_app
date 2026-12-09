import 'package:flutter/material.dart';
import 'timestamp_tooltip.dart';

import 'package:d1vai_app/l10n/app_localizations.dart';

/// Message metadata widget showing status, timestamp, etc.
class MessageMetadata extends StatelessWidget {
  final String role;
  final String? status;
  final DateTime createdAt;
  final VoidCallback? onRetry;
  final bool showTimestamp;

  const MessageMetadata({
    super.key,
    required this.role,
    required this.createdAt,
    this.status,
    this.onRetry,
    this.showTimestamp = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Status indicator
        if (status != null) ...[
          if (status == 'pending')
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                valueColor: AlwaysStoppedAnimation<Color>(
                  theme.colorScheme.primary.withValues(alpha: 0.6),
                ),
              ),
            )
          else if (status == 'failed')
            GestureDetector(
              onTap: onRetry,
              child: Icon(
                Icons.error_outline,
                size: 14,
                color: theme.colorScheme.error,
              ),
            ),
          const SizedBox(width: 4),
        ],
        // Timestamp with tooltip
        if (showTimestamp)
          TimestampTooltip(
            timestamp: createdAt,
            child: Text(
              _formatTime(context, createdAt),
              style: TextStyle(
                fontSize: 10,
                color: theme.colorScheme.onSurfaceVariant.withValues(
                  alpha: 0.6,
                ),
              ),
            ),
          ),
        // Retry button
        if (status == 'failed' && onRetry != null) ...[
          const SizedBox(width: 4),
          GestureDetector(
            onTap: onRetry,
            child: Text(
              context.tr('retry', 'Retry'),
              style: TextStyle(
                fontSize: 10,
                color: theme.colorScheme.primary,
                decoration: TextDecoration.underline,
              ),
            ),
          ),
        ],
      ],
    );
  }

  String _formatTime(BuildContext context, DateTime dateTime) {
    final now = DateTime.now();
    final diff = now.difference(dateTime);

    if (diff.inMinutes < 1) {
      return context.tr('chat_time_now', 'now');
    } else if (diff.inMinutes < 60) {
      return context
          .tr('projects_time_minutes_ago', '{value}m ago')
          .replaceAll('{value}', '${diff.inMinutes}');
    } else if (diff.inHours < 24) {
      return context
          .tr('projects_time_hours_ago', '{value}h ago')
          .replaceAll('{value}', '${diff.inHours}');
    } else {
      return context
          .tr('projects_time_days_ago', '{value}d ago')
          .replaceAll('{value}', '${diff.inDays}');
    }
  }
}
