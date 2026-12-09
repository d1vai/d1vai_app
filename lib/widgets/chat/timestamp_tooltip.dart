import 'package:flutter/material.dart';

import 'package:d1vai_app/l10n/app_localizations.dart';

/// Tooltip for displaying timestamp on hover/tap
class TimestampTooltip extends StatelessWidget {
  final DateTime timestamp;
  final Widget child;

  const TimestampTooltip({
    super.key,
    required this.timestamp,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: _formatFullDateTime(context, timestamp),
      child: child,
    );
  }

  String _formatFullDateTime(BuildContext context, DateTime dateTime) {
    final now = DateTime.now();
    final difference = now.difference(dateTime);

    String dateStr;
    if (difference.inDays == 0) {
      dateStr = context.tr('chat_time_today', 'Today');
    } else if (difference.inDays == 1) {
      dateStr = context.tr('chat_time_yesterday', 'Yesterday');
    } else if (difference.inDays < 7) {
      dateStr = context
          .tr('invites_time_days_ago_plural', '{value} days ago')
          .replaceAll('{value}', '${difference.inDays}');
    } else {
      dateStr = '${dateTime.day}/${dateTime.month}/${dateTime.year}';
    }

    final time =
        '${dateTime.hour.toString().padLeft(2, '0')}:'
        '${dateTime.minute.toString().padLeft(2, '0')}';

    return context
        .tr('chat_time_date_at_time', '{date} at {time}')
        .replaceAll('{date}', dateStr)
        .replaceAll('{time}', time);
  }
}
