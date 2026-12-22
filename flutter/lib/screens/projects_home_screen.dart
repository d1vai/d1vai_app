import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../core/auth_expiry_bus.dart';
import '../core/theme/app_spacing.dart';
import '../l10n/app_localizations.dart';
import '../models/project.dart';
import '../providers/auth_provider.dart';
import '../providers/membership_provider.dart';
import '../providers/organization_provider.dart';
import '../providers/project_provider.dart';
import '../services/github_service.dart';
import '../utils/chat_entry.dart';
import '../utils/error_utils.dart';
import '../widgets/adaptive_modal.dart';
import '../widgets/create_project_dialog.dart';
import '../widgets/import_repository_dialog.dart';
import '../widgets/login_required_view.dart';
import '../widgets/organization/workspace_switcher.dart';
import '../widgets/plan/plan_limit_sheet.dart';
import '../widgets/plan/plan_usage_card.dart';
import 'projects/widgets/project_card_tile.dart';

/// Projects — the app's home tab.
///
/// Top to bottom: plan & usage card, search, the project list (cards with
/// status, last update and preview entry), optional GitHub imports. A FAB
/// creates a project; hitting the plan's project limit opens the upgrade
/// sheet instead of an error.
class ProjectsHomeScreen extends StatefulWidget {
  const ProjectsHomeScreen({super.key});

  @override
  State<ProjectsHomeScreen> createState() => _ProjectsHomeScreenState();
}

class _ProjectsHomeScreenState extends State<ProjectsHomeScreen>
    with WidgetsBindingObserver {
  final TextEditingController _searchController = TextEditingController();

  /// Read from the window, not MediaQuery: the shell scaffold around this
  /// screen already removed the keyboard inset from MediaQuery.
  bool _keyboardOpen = false;
  final GitHubService _githubService = GitHubService();

  bool _didAutoLoadAfterLogin = false;
  bool _organizationScopeInitialized = false;
  int? _organizationId;
  Map<String, dynamic>? _githubRepositories;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final provider = context.read<ProjectProvider>();
      // Start from a clean filter; the query lives in this screen's field.
      if (provider.searchQuery.isNotEmpty) provider.setSearchQuery('');
      _maybeLoadData();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _searchController.dispose();
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final open = View.of(context).viewInsets.bottom > 0;
    if (open != _keyboardOpen) setState(() => _keyboardOpen = open);
  }

  void _maybeLoadData() {
    if (_didAutoLoadAfterLogin) return;
    final auth = context.read<AuthProvider>();
    if (!auth.isAuthenticated) return;
    _didAutoLoadAfterLogin = true;
    unawaited(_initializeAuthenticatedData());
  }

  Future<void> _initializeAuthenticatedData() async {
    final organizations = context.read<OrganizationProvider>();
    final projects = context.read<ProjectProvider>();
    final membership = _membershipOrNull();
    await organizations.load(force: true);
    if (!mounted) return;
    _organizationId = organizations.activeOrganizationId;
    _organizationScopeInitialized = true;
    await projects.setOrganization(_organizationId, load: false);
    unawaited(_loadGitHubRepositories());
    unawaited(membership?.ensureLoaded());
    await projects.loadProjects();
  }

  MembershipProvider? _membershipOrNull() {
    try {
      return Provider.of<MembershipProvider>(context, listen: false);
    } catch (_) {
      return null;
    }
  }

  Future<void> _changeOrganizationScope(int? organizationId) async {
    if (!_organizationScopeInitialized || _organizationId == organizationId) {
      return;
    }
    _organizationId = organizationId;
    await context.read<ProjectProvider>().setOrganization(organizationId);
    if (!mounted) return;
    unawaited(_loadGitHubRepositories());
  }

  Future<void> _refresh() async {
    await Future.wait<void>([
      context.read<ProjectProvider>().refresh(),
      _loadGitHubRepositories(),
      _membershipOrNull()?.refresh() ?? Future<void>.value(),
    ]);
  }

  Future<void> _loadGitHubRepositories() async {
    try {
      final payload = await _githubService.getDashboardRepositories();
      if (!mounted) return;
      setState(() => _githubRepositories = payload);
    } catch (_) {
      if (!mounted) return;
      setState(() => _githubRepositories = null);
    }
  }

  List<Map<String, dynamic>> _unimportedGitHubRepositories() {
    final payload = _githubRepositories;
    if (payload == null ||
        payload['connected'] != true ||
        payload['token_valid'] != true) {
      return const <Map<String, dynamic>>[];
    }
    final items = payload['unimported_repositories'];
    if (items is! List) return const <Map<String, dynamic>>[];
    return items
        .whereType<Map>()
        .map((item) => item.cast<String, dynamic>())
        .toList();
  }

  Future<void> _openGitHubRepositoryImport(
    Map<String, dynamic> repository,
  ) async {
    final installationId = (repository['installation_id'] as num?)?.toInt();
    if (installationId == null) return;
    final membership = _membershipOrNull();
    if (membership != null &&
        membership.hasData &&
        !membership.canCreateProject) {
      await showPlanLimitSheet(context, PlanLimitKind.projects);
      return;
    }
    final imported = await showAdaptiveModal<bool>(
      context: context,
      builder: (context) => ImportRepositoryDialog(
        repository: repository,
        installationId: installationId,
      ),
    );
    if (imported == true && mounted) await _refresh();
  }

  Future<void> _createProject() async {
    await CreateProjectDialog.show<void>(context);
    if (!mounted) return;
    unawaited(context.read<ProjectProvider>().refresh());
  }

  void _onSearchChanged(String value) {
    context.read<ProjectProvider>().setSearchQuery(value);
    setState(() {});
  }

  /// Leaves the search field unfocused before navigating, so coming back to
  /// this screen does not reopen the keyboard.
  void _push(String location) {
    FocusManager.instance.primaryFocus?.unfocus();
    context.push(location);
  }

  void _clearSearch() {
    _searchController.clear();
    _onSearchChanged('');
    FocusManager.instance.primaryFocus?.unfocus();
  }

  String _formatTimeAgo(String isoString) {
    try {
      final dateTime = DateTime.parse(isoString);
      final difference = DateTime.now().difference(dateTime);
      if (difference.inMinutes < 1) {
        return context.tr('just_now', 'Just now');
      } else if (difference.inMinutes < 60) {
        return context
            .tr('projects_time_minutes_ago', '{value}m ago')
            .replaceAll('{value}', difference.inMinutes.toString());
      } else if (difference.inHours < 24) {
        return context
            .tr('projects_time_hours_ago', '{value}h ago')
            .replaceAll('{value}', difference.inHours.toString());
      } else if (difference.inDays < 7) {
        return context
            .tr('projects_time_days_ago', '{value}d ago')
            .replaceAll('{value}', difference.inDays.toString());
      }
      return context
          .tr('projects_time_date', '{day}/{month}/{year}')
          .replaceAll('{day}', dateTime.day.toString())
          .replaceAll('{month}', dateTime.month.toString())
          .replaceAll('{year}', dateTime.year.toString());
    } catch (_) {
      return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = context.watch<AuthProvider>().user;
    final projects = context.watch<ProjectProvider>();
    final organizations = context.watch<OrganizationProvider>();

    if (_organizationScopeInitialized &&
        organizations.activeOrganizationId != _organizationId) {
      final next = organizations.activeOrganizationId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_changeOrganizationScope(next));
      });
    }

    if (user != null && !_didAutoLoadAfterLogin) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeLoadData();
      });
    }

    return Scaffold(
      appBar: AppBar(
        titleSpacing: user == null ? null : 8,
        title: user == null
            ? Text(context.tr('nav_projects', 'Projects'))
            : const WorkspaceSwitcher(),
        actions: [
          if (user != null)
            IconButton(
              tooltip: context.tr('dashboard_action_chat', 'Chat'),
              icon: const Icon(Icons.chat_bubble_outline_rounded),
              onPressed: () => _push('/chat'),
            ),
          const SizedBox(width: 4),
        ],
      ),
      // The empty state carries its own "create" button; a second one
      // floating over its text would only cover it.
      // Hidden while the keyboard is open (searching): it would float over
      // the results right above the keyboard.
      floatingActionButton:
          user == null || _showsEmptyState(projects) || _keyboardOpen
          ? null
          : FloatingActionButton.extended(
              key: const ValueKey('projects-home-create'),
              heroTag: 'projects-home-create',
              onPressed: _createProject,
              icon: const Icon(Icons.add_rounded),
              label: Text(context.tr('home_new_project', 'New project')),
            ),
      body: user == null
          ? _buildSignedOut(context)
          : RefreshIndicator(
              onRefresh: _refresh,
              child: _buildBody(context, projects),
            ),
    );
  }

  bool _showsEmptyState(ProjectProvider provider) {
    if (_searchController.text.trim().isNotEmpty) return false;
    if (provider.isInitialLoading) return false;
    if (!_organizationScopeInitialized && provider.projects.isEmpty) {
      return false;
    }
    if (provider.error != null && provider.projects.isEmpty) return false;
    return provider.visibleProjects.isEmpty;
  }

  Widget _buildSignedOut(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: LoginRequiredView(
          variant: LoginRequiredVariant.full,
          message: context.tr(
            'login_required_dashboard_message',
            'Please login first.',
          ),
          onAction: () => context.go('/login'),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, ProjectProvider provider) {
    final theme = Theme.of(context);
    final query = _searchController.text.trim();
    final searching = query.isNotEmpty;
    final initialLoading =
        provider.isInitialLoading ||
        (!_organizationScopeInitialized && provider.projects.isEmpty);
    final visible = provider.visibleProjects;
    final total = provider.filteredProjects.length;
    final githubRepos = searching
        ? const <Map<String, dynamic>>[]
        : _unimportedGitHubRepositories().take(5).toList(growable: false);

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= AppBreakpoints.expanded;
        final maxWidth = wide ? 1080.0 : AppSpacing.contentMaxWidth;
        final horizontal =
            ((constraints.maxWidth - maxWidth) / 2).clamp(
              AppSpacing.page,
              double.infinity,
            ) +
            0.0;
        final padding = EdgeInsets.symmetric(horizontal: horizontal);

        final slivers = <Widget>[
          SliverPadding(
            padding: padding.copyWith(top: AppSpacing.sm),
            sliver: SliverToBoxAdapter(
              child: PlanUsageCard(onOpenPlan: () => _push(kPlanRoute)),
            ),
          ),
          SliverPadding(
            padding: padding.copyWith(top: AppSpacing.lg),
            sliver: SliverToBoxAdapter(
              child: SearchBar(
                key: const ValueKey('projects-home-search'),
                controller: _searchController,
                hintText: context.tr(
                  'projects_search_hint',
                  'Search projects...',
                ),
                leading: const Padding(
                  padding: EdgeInsets.only(left: 8),
                  child: Icon(Icons.search_rounded),
                ),
                trailing: [
                  if (searching)
                    IconButton(
                      key: const ValueKey('projects-home-search-clear'),
                      tooltip: context.tr('clear', 'Clear'),
                      icon: const Icon(Icons.close_rounded),
                      onPressed: _clearSearch,
                    ),
                ],
                onChanged: _onSearchChanged,
                textInputAction: TextInputAction.search,
              ),
            ),
          ),
          SliverPadding(
            padding: padding.copyWith(
              top: AppSpacing.xl,
              bottom: AppSpacing.sm,
            ),
            sliver: SliverToBoxAdapter(
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      searching
                          ? context
                                .tr(
                                  'dashboard_search_results',
                                  'Search Results ({count})',
                                )
                                .replaceAll('{count}', total.toString())
                          : context.tr('home_projects_title', 'Your projects'),
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  if (!searching && total > 0)
                    Text(
                      total.toString(),
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ];

        if (initialLoading) {
          slivers.add(
            SliverPadding(
              padding: padding,
              sliver: const SliverToBoxAdapter(child: _ProjectListSkeleton()),
            ),
          );
        } else if (provider.error != null && provider.projects.isEmpty) {
          slivers.add(
            SliverPadding(
              padding: padding,
              sliver: SliverToBoxAdapter(
                child: _buildErrorState(context, provider),
              ),
            ),
          );
        } else if (visible.isEmpty) {
          slivers.add(
            SliverPadding(
              padding: padding,
              sliver: SliverToBoxAdapter(
                child: searching
                    ? _EmptyState(
                        key: const ValueKey('projects-home-no-results'),
                        icon: Icons.search_off_rounded,
                        title: context.tr(
                          'home_no_results_title',
                          'No matching projects',
                        ),
                        message: context.tr(
                          'home_no_results_hint',
                          'Try a different name, description or tag.',
                        ),
                        actionLabel: context.tr(
                          'home_clear_search',
                          'Clear search',
                        ),
                        onAction: _clearSearch,
                        tonal: true,
                      )
                    : _EmptyState(
                        key: const ValueKey('projects-home-empty'),
                        icon: Icons.rocket_launch_outlined,
                        title: context.tr(
                          'dashboard_no_projects_title',
                          'No projects yet',
                        ),
                        message: context.tr(
                          'home_empty_hint',
                          'Describe what you want to build and d1v sets up the code, database and preview for you.',
                        ),
                        actionLabel: context.tr(
                          'create_project',
                          'Create Project',
                        ),
                        onAction: _createProject,
                      ),
              ),
            ),
          );
        } else {
          slivers.add(
            SliverPadding(
              padding: padding,
              sliver: _buildProjectSliver(
                context,
                visible,
                columns: wide ? 2 : 1,
              ),
            ),
          );
          if (provider.hasMore) {
            slivers.add(
              SliverPadding(
                padding: padding.copyWith(top: AppSpacing.md),
                sliver: SliverToBoxAdapter(
                  child: Center(
                    child: provider.isLoadingMore
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(strokeWidth: 3),
                            ),
                          )
                        : FilledButton.tonal(
                            onPressed: provider.loadMore,
                            child: Text(
                              context.tr('home_show_more', 'Show more'),
                            ),
                          ),
                  ),
                ),
              ),
            );
          }
        }

        if (githubRepos.isNotEmpty) {
          slivers.add(
            SliverPadding(
              padding: padding.copyWith(top: AppSpacing.xl),
              sliver: SliverToBoxAdapter(
                child: _buildGitHubSection(context, githubRepos),
              ),
            ),
          );
        }

        // Room for the FAB.
        slivers.add(const SliverToBoxAdapter(child: SizedBox(height: 96)));

        return CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: slivers,
        );
      },
    );
  }

  Widget _buildProjectCard(BuildContext context, UserProject project) {
    return ProjectCardTile(
      project: project,
      updatedText: _formatTimeAgo(project.updatedAt),
      onTap: () => _push(buildProjectChatDetailRoute(project)),
      onOpenChat: () => _push('/projects/${project.id}/chat'),
      onOpenPreview: () =>
          _push('/projects/${project.id}?tab=chat&chatTab=preview'),
      onOpenTerminal: () {
        final uri = Uri(
          path: '/terminal',
          queryParameters: <String, String>{
            'project': project.id,
            'start': '1',
          },
        );
        context.go(uri.toString());
      },
    );
  }

  Widget _buildProjectSliver(
    BuildContext context,
    List<UserProject> projects, {
    required int columns,
  }) {
    if (columns <= 1) {
      return SliverList.separated(
        itemCount: projects.length,
        separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.md),
        itemBuilder: (context, index) =>
            _buildProjectCard(context, projects[index]),
      );
    }
    final rowCount = (projects.length / columns).ceil();
    return SliverList.separated(
      itemCount: rowCount,
      separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.md),
      itemBuilder: (context, row) {
        final children = <Widget>[];
        for (var c = 0; c < columns; c++) {
          final index = row * columns + c;
          if (c > 0) children.add(const SizedBox(width: AppSpacing.md));
          children.add(
            Expanded(
              child: index < projects.length
                  ? _buildProjectCard(context, projects[index])
                  : const SizedBox.shrink(),
            ),
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        );
      },
    );
  }

  Widget _buildGitHubSection(
    BuildContext context,
    List<Map<String, dynamic>> repos,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr('home_github_title', 'Import from GitHub'),
          style: theme.textTheme.titleMedium,
        ),
        const SizedBox(height: AppSpacing.sm),
        Card(
          child: Column(
            children: [
              for (var i = 0; i < repos.length; i++) ...[
                if (i > 0) const Divider(indent: 56),
                ListTile(
                  leading: Icon(
                    repos[i]['private'] == true
                        ? Icons.lock_outline_rounded
                        : Icons.book_outlined,
                    color: scheme.onSurfaceVariant,
                  ),
                  title: Text(
                    (repos[i]['full_name'] ?? repos[i]['name'] ?? '')
                        .toString(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle:
                      (repos[i]['description'] ?? '').toString().trim().isEmpty
                      ? null
                      : Text(
                          repos[i]['description'].toString().trim(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                  trailing: const Icon(Icons.download_rounded),
                  onTap: () => unawaited(_openGitHubRepositoryImport(repos[i])),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildErrorState(BuildContext context, ProjectProvider provider) {
    final errText =
        provider.error ??
        context.tr('dashboard_unknown_error', 'Unknown error');
    final authExpired = isAuthExpiredText(errText);
    return _EmptyState(
      icon: Icons.cloud_off_rounded,
      title: context.tr(
        'dashboard_projects_load_failed',
        'Failed to load projects',
      ),
      message: errText,
      actionLabel: authExpired
          ? context.tr('projects_action_relogin', 'Re-login')
          : context.tr('retry', 'Retry'),
      onAction: authExpired
          ? () => AuthExpiryBus.trigger(endpoint: '/api/projects')
          : () => unawaited(provider.refresh()),
      tonal: true,
    );
  }
}

class _EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final String actionLabel;
  final VoidCallback onAction;
  final bool tonal;

  const _EmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    required this.actionLabel,
    required this.onAction,
    this.tonal = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
      child: Column(
        children: [
          Container(
            width: 88,
            height: 88,
            decoration: BoxDecoration(
              color: scheme.secondaryContainer,
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 40, color: scheme.onSecondaryContainer),
          ),
          const SizedBox(height: AppSpacing.xl),
          Text(
            title,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: AppSpacing.sm),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          tonal
              ? FilledButton.tonal(
                  onPressed: onAction,
                  child: Text(actionLabel),
                )
              : FilledButton.icon(
                  onPressed: onAction,
                  icon: const Icon(Icons.add_rounded),
                  label: Text(actionLabel),
                ),
        ],
      ),
    );
  }
}

class _ProjectListSkeleton extends StatelessWidget {
  const _ProjectListSkeleton();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget block(double width, double height, {double radius = 8}) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
    return Column(
      children: [
        for (var i = 0; i < 4; i++) ...[
          if (i > 0) const SizedBox(height: AppSpacing.md),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  block(48, 48, radius: 12),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        block(160, 16),
                        const SizedBox(height: 10),
                        block(double.infinity, 12),
                        const SizedBox(height: 18),
                        block(96, 12),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}
