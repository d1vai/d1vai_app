import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_theme.dart';
import '../../../l10n/app_localizations.dart';
import '../../../models/project.dart';

class ProjectCardTile extends StatefulWidget {
  final UserProject project;
  final String updatedText;
  final VoidCallback onTap;
  final VoidCallback? onOpenTerminal;
  final VoidCallback? onOpenChat;

  /// Opens the project's preview; the button is hidden when null or when the
  /// project has no preview URL yet.
  final VoidCallback? onOpenPreview;

  const ProjectCardTile({
    super.key,
    required this.project,
    required this.updatedText,
    required this.onTap,
    this.onOpenTerminal,
    this.onOpenChat,
    this.onOpenPreview,
  });

  @override
  State<ProjectCardTile> createState() => _ProjectCardTileState();
}

class _ProjectCardTileState extends State<ProjectCardTile>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pressController;
  late final CurvedAnimation _pressAnimation;

  String _heroTag(String projectId) => 'project-emoji-$projectId';

  @override
  void initState() {
    super.initState();
    _pressController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 105),
      reverseDuration: const Duration(milliseconds: 240),
    );
    // Built once: a CurvedAnimation registers listeners on its parent, so
    // creating one per build leaks them for as long as the card lives.
    _pressAnimation = CurvedAnimation(
      parent: _pressController,
      curve: Curves.easeOutExpo,
      reverseCurve: Curves.easeOutBack,
    );
  }

  @override
  void dispose() {
    _pressAnimation.dispose();
    _pressController.dispose();
    super.dispose();
  }

  ({Color color, String label}) _statusStyle(
    String status,
    ColorScheme colorScheme,
  ) {
    final loc = AppLocalizations.of(context);
    switch (status) {
      case 'active':
        return (
          color: AppStatusColors.of(context).success,
          label: loc?.translate('project_overview_status_active') ?? 'Active',
        );
      case 'archived':
        return (
          color: colorScheme.onSurfaceVariant,
          label:
              loc?.translate('project_overview_status_archived') ?? 'Archived',
        );
      case 'draft':
        return (
          color: colorScheme.onSurfaceVariant,
          label: loc?.translate('project_overview_status_draft') ?? 'Draft',
        );
      case 'error':
        return (
          color: colorScheme.error,
          label: loc?.translate('dashboard_workspace_status_error') ?? 'Error',
        );
      default:
        return (color: colorScheme.onSurfaceVariant, label: status);
    }
  }

  @override
  Widget build(BuildContext context) {
    final project = widget.project;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final status = _statusStyle(project.status, colorScheme);
    final branch =
        (project.workspaceCurrentBranch ??
                project.repositoryCurrentBranch ??
                project.repositoryDefaultBranch ??
                '')
            .trim();
    final hasProduction =
        (project.latestProdDeploymentUrl ?? '').trim().isNotEmpty ||
        (project.vercelProdDomain ?? '').trim().isNotEmpty;
    final hasPreview =
        widget.onOpenPreview != null &&
        (project.preferredPreviewUrl ?? '').isNotEmpty;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final pressAnimation = _pressAnimation;
    final subtitle = project.projectDescription.isNotEmpty
        ? project.projectDescription
        : (branch.isNotEmpty
              ? branch
              : context.tr('project_card_no_description', 'No description'));

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: pressAnimation,
        builder: (context, child) {
          final progress = reduceMotion ? 0.0 : pressAnimation.value;
          return Transform.translate(
            key: ValueKey('project-card-motion-${project.id}'),
            offset: Offset(0, 1.8 * progress),
            child: Transform.scale(
              key: ValueKey('project-card-scale-${project.id}'),
              scale: 1 - (0.024 * progress),
              alignment: Alignment.center,
              child: child,
            ),
          );
        },
        child: Card(
          child: InkWell(
            onTap: () {
              HapticFeedback.selectionClick();
              widget.onTap();
            },
            onTapDown: (_) => _pressController.forward(),
            onTapCancel: () => _pressController.reverse(),
            onTapUp: (_) => _pressController.reverse(),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Row(
                      children: [
                        Hero(
                          tag: _heroTag(project.id),
                          transitionOnUserGestures: true,
                          createRectTween: (begin, end) =>
                              MaterialRectCenterArcTween(
                                begin: begin,
                                end: end,
                              ),
                          child: Material(
                            color: Colors.transparent,
                            child: Container(
                              width: 48,
                              height: 48,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: colorScheme.secondaryContainer,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Text(
                                project.emoji ?? '📦',
                                style: const TextStyle(fontSize: 24),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                project.projectName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      // Status and last update wrap onto two lines when the
                      // actions leave too little room (large fonts, narrow
                      // phones) instead of cutting the time short.
                      Expanded(
                        child: Wrap(
                          spacing: 12,
                          runSpacing: 2,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: _ProjectStatus(
                                    label: status.label,
                                    color: status.color,
                                  ),
                                ),
                                if (hasProduction) ...[
                                  const SizedBox(width: 8),
                                  Tooltip(
                                    message: context.tr(
                                      'project_card_production',
                                      'Live in production',
                                    ),
                                    child: Icon(
                                      Icons.public_rounded,
                                      size: 16,
                                      color: colorScheme.primary,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            if (widget.updatedText.isNotEmpty)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.schedule_rounded,
                                    size: 14,
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 4),
                                  Flexible(
                                    child: Text(
                                      widget.updatedText,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: colorScheme.onSurfaceVariant,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ),
                      if (hasPreview)
                        IconButton(
                          key: ValueKey('project-preview-${project.id}'),
                          tooltip: context.tr(
                            'project_card_open_preview',
                            'Open preview',
                          ),
                          onPressed: widget.onOpenPreview,
                          icon: const Icon(Icons.open_in_new_rounded, size: 20),
                        ),
                      IconButton(
                        key: ValueKey('project-terminal-${project.id}'),
                        tooltip: context.tr(
                          'terminal_action_open',
                          'Open terminal',
                        ),
                        onPressed: widget.onOpenTerminal ?? widget.onTap,
                        icon: const Icon(Icons.terminal_rounded, size: 20),
                      ),
                      IconButton(
                        key: ValueKey('project-chat-${project.id}'),
                        tooltip: context.tr('chat', 'Chat'),
                        onPressed: widget.onOpenChat ?? widget.onTap,
                        icon: const Icon(
                          Icons.chat_bubble_outline_rounded,
                          size: 20,
                        ),
                      ),
                    ],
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

class _ProjectStatus extends StatelessWidget {
  final String label;
  final Color color;

  const _ProjectStatus({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}
