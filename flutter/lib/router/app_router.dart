import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import '../screens/splash_screen.dart';
import '../screens/login_screen.dart';
import '../screens/onboarding_screen.dart';
import '../screens/main_screen.dart';
import '../screens/project_detail_screen.dart';
import '../screens/app_detail_screen.dart';
import '../screens/profile_screen.dart';
import '../screens/plan_screen.dart';
import '../screens/language_settings_screen.dart';
import '../screens/chat_screen.dart';
import '../screens/chat_playground_screen.dart';
import '../screens/realtime_analytics_screen.dart';
import '../screens/invites_list_screen.dart';
import '../screens/notification_settings_screen.dart';
import '../screens/help_support_screen.dart';
import '../screens/order_screen.dart';
import '../screens/projects_screen.dart';
import '../screens/settings/api_settings_screen.dart';
import '../screens/settings/account_data_screen.dart';
import '../screens/settings/developer_settings_screen.dart';
import '../screens/doc_detail_screen.dart';
import '../screens/docs_screen.dart';
import '../screens/api_docs_screen.dart';
import '../screens/community_post_link_screen.dart';
import '../screens/local_workspace_screen.dart';
import '../screens/public_user_screen.dart';
import '../screens/organization_screen.dart';
import '../screens/organization_invitation_screen.dart';
import '../providers/auth_provider.dart';

const String _initialRouteOverride = String.fromEnvironment(
  'APP_INITIAL_ROUTE',
  defaultValue: '/',
);

bool _isHideHeaderQuery(GoRouterState state) {
  final value =
      state.uri.queryParameters['hideheader'] ??
      state.uri.queryParameters['hideHeader'];
  return (value ?? '').toLowerCase() == 'true';
}

Page<dynamic> _buildPageWithTransition(
  BuildContext context,
  GoRouterState state,
  Widget child,
) {
  return CustomTransitionPage(
    key: state.pageKey,
    child: child,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      return FadeTransition(
        opacity: CurveTween(curve: Curves.easeInOut).animate(animation),
        child: child,
      );
    },
  );
}

Page<dynamic> _buildChatExpandPage(
  BuildContext context,
  GoRouterState state,
  Widget child,
) {
  return CustomTransitionPage(
    key: state.pageKey,
    child: child,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.985, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );
}

Page<dynamic> _buildProjectDetailPage(
  BuildContext context,
  GoRouterState state,
  Widget child,
) {
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  return CustomTransitionPage(
    key: state.pageKey,
    transitionDuration: reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 420),
    reverseTransitionDuration: reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 320),
    child: child,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      if (reduceMotion) return child;

      final entrance = CurvedAnimation(
        parent: animation,
        curve: const Interval(0, 0.88, curve: Curves.easeOutExpo),
        reverseCurve: Curves.easeInCubic,
      );
      final opacity = Tween<double>(begin: 0.32, end: 1).animate(
        CurvedAnimation(
          parent: animation,
          curve: const Interval(0, 0.62, curve: Curves.easeOutCubic),
          reverseCurve: Curves.easeInCubic,
        ),
      );

      return FadeTransition(
        opacity: opacity,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.018),
            end: Offset.zero,
          ).animate(entrance),
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.992, end: 1).animate(entrance),
            alignment: Alignment.topCenter,
            child: child,
          ),
        ),
      );
    },
  );
}

class _ClearSnackBarsNavigatorObserver extends NavigatorObserver {
  void _clearSnackBars() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final nav = navigator;
      if (nav == null) return;
      final ctx = nav.context;
      final messenger = ScaffoldMessenger.maybeOf(ctx);
      messenger?.clearSnackBars();
    });
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    _clearSnackBars();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    _clearSnackBars();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    _clearSnackBars();
  }
}

GoRouter createAppRouter() {
  return GoRouter(
    observers: [_ClearSnackBarsNavigatorObserver()],
    initialLocation: _resolvedInitialLocation(),
    redirect: (BuildContext context, GoRouterState state) {
      // Use the context provided by GoRouter so that it can read
      // AuthProvider from the widget tree without depending on
      // the app-level BuildContext.
      final authProvider = Provider.of<AuthProvider>(context, listen: false);
      final isAuthenticated = authProvider.isAuthenticated;
      final isLoading = authProvider.isLoading;
      final needsOnboarding = authProvider.needsOnboarding;

      final isLoginPage = state.matchedLocation == '/login';
      final isSplashPage = state.matchedLocation == '/';
      final isOnboardingPage = state.matchedLocation == '/onboarding';
      final inviteCode = state.uri.queryParameters['invite']?.trim();
      final isIOS = Theme.of(context).platform == TargetPlatform.iOS;
      final isMainTab =
          state.matchedLocation == '/dashboard' ||
          state.matchedLocation == '/terminal' ||
          state.matchedLocation == '/community' ||
          state.matchedLocation == '/orders' ||
          state.matchedLocation == '/settings';

      final isPublicStandalone =
          (!isIOS && state.matchedLocation == '/pricing') ||
          (!isIOS && state.matchedLocation == '/plan') ||
          state.matchedLocation == '/local-workspace' ||
          state.matchedLocation == '/docs' ||
          state.matchedLocation == '/api-docs' ||
          state.matchedLocation == '/openapi' ||
          state.matchedLocation.startsWith('/apps/') ||
          state.matchedLocation.startsWith('/docs/') ||
          state.matchedLocation.startsWith('/u/') ||
          state.matchedLocation.startsWith('/c/') ||
          state.matchedLocation.startsWith('/organization-invite/');

      final isPublicSettings =
          state.matchedLocation == '/settings/language' ||
          state.matchedLocation == '/settings/api' ||
          state.matchedLocation == '/settings/help' ||
          state.matchedLocation == '/settings/help/docs';

      // 如果正在加载，保持在当前页面
      if (isLoading && !isSplashPage) {
        return null;
      }

      // 如果未登录且不在登录页，重定向到登录页
      if (!isAuthenticated &&
          !isLoginPage &&
          !isSplashPage &&
          !isMainTab &&
          !isPublicStandalone &&
          !isPublicSettings) {
        return '/login';
      }

      // 如果已登录且需要完成 onboarding，且不在 onboarding 页面，重定向到 onboarding
      if (isAuthenticated && needsOnboarding && !isOnboardingPage) {
        if ((inviteCode ?? '').isNotEmpty) {
          return '/onboarding?invite=${Uri.encodeQueryComponent(inviteCode!)}';
        }
        return '/onboarding';
      }

      // 如果已登录且已完成 onboarding，且在 onboarding 页面，重定向到 dashboard
      if (isAuthenticated && !needsOnboarding && isOnboardingPage) {
        return '/dashboard';
      }

      // 如果已登录且在登录页，重定向到 dashboard
      if (isAuthenticated && isLoginPage) {
        final destination = state.uri.queryParameters['redirect'];
        if (destination != null &&
            destination.startsWith('/') &&
            !destination.startsWith('//')) {
          return destination;
        }
        return '/dashboard';
      }

      return null;
    },
    routes: [
      GoRoute(path: '/', builder: (context, state) => const SplashScreen()),
      GoRoute(
        path: '/login',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          LoginScreen(
            sessionExpired: state.uri.queryParameters['expired'] == '1',
            inviteCode: state.uri.queryParameters['invite'],
          ),
        ),
      ),
      GoRoute(
        path: '/onboarding',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          OnboardingScreen(inviteCode: state.uri.queryParameters['invite']),
        ),
      ),
      GoRoute(
        path: '/dashboard',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          const MainScreen(initialIndex: 0),
        ),
      ),
      GoRoute(
        path: '/terminal',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          MainScreen(
            initialIndex: 1,
            terminalInitialProjectId: state.uri.queryParameters['project'],
            terminalAutoStart: state.uri.queryParameters['start'] == '1',
          ),
        ),
      ),
      GoRoute(
        path: '/community',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          const MainScreen(initialIndex: 2),
        ),
      ),
      GoRoute(
        path: '/docs',
        pageBuilder: (context, state) =>
            _buildPageWithTransition(context, state, const DocsScreen()),
      ),
      GoRoute(
        path: '/docs/:slug',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          DocDetailScreen(
            slug: state.pathParameters['slug']!,
            hideHeader: _isHideHeaderQuery(state),
          ),
        ),
      ),
      GoRoute(
        path: '/c/:slug',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          CommunityPostLinkScreen(slug: state.pathParameters['slug']!),
        ),
      ),
      GoRoute(
        path: '/u/:slug',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          PublicUserScreen(slug: state.pathParameters['slug']!),
        ),
      ),
      GoRoute(
        path: '/organization/:slug',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          OrganizationScreen(slug: state.pathParameters['slug']!),
        ),
      ),
      GoRoute(
        path: '/organization-invite/:token',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          OrganizationInvitationScreen(token: state.pathParameters['token']!),
        ),
      ),
      GoRoute(
        path: '/chat',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          const ChatPlaygroundScreen(),
        ),
      ),
      GoRoute(
        path: '/plan',
        pageBuilder: (context, state) =>
            _buildPageWithTransition(context, state, const PlanScreen()),
      ),
      GoRoute(
        path: '/orders',
        redirect: (context, state) {
          // The plan page replaced the old pricing tab / upgrade drawer.
          final tab = state.uri.queryParameters['tab']?.trim().toLowerCase();
          if (tab == 'price' || tab == 'pricing' || tab == 'plan') {
            return '/plan';
          }
          return null;
        },
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          OrderScreen(initialTab: state.uri.queryParameters['tab']),
        ),
      ),
      GoRoute(
        path: '/settings',
        redirect: (context, state) {
          final tab = state.uri.queryParameters['tab']?.trim().toLowerCase();
          if (tab == 'developer' ||
              tab == 'github' ||
              tab == 'api-key' ||
              tab == 'api_key' ||
              tab == 'apikey') {
            return '/settings/developer';
          }
          return null;
        },
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          MainScreen(
            initialIndex: 3,
            settingsInitialTab: state.uri.queryParameters['tab'],
          ),
        ),
      ),
      GoRoute(
        path: '/settings/language',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          const LanguageSettingsScreen(),
        ),
      ),
      GoRoute(
        path: '/settings/invites',
        pageBuilder: (context, state) =>
            _buildPageWithTransition(context, state, const InvitesListScreen()),
      ),
      GoRoute(
        path: '/settings/notifications',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          const NotificationSettingsScreen(),
        ),
      ),
      GoRoute(
        path: '/settings/help',
        pageBuilder: (context, state) =>
            _buildPageWithTransition(context, state, const HelpSupportScreen()),
      ),
      GoRoute(
        path: '/settings/help/docs',
        redirect: (context, state) => '/settings/help',
      ),
      GoRoute(
        path: '/settings/api',
        pageBuilder: (context, state) =>
            _buildPageWithTransition(context, state, const ApiSettingsScreen()),
      ),
      GoRoute(
        path: '/settings/account-data',
        pageBuilder: (context, state) =>
            _buildPageWithTransition(context, state, const AccountDataScreen()),
      ),
      GoRoute(
        path: '/settings/developer',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          const DeveloperSettingsScreen(),
        ),
      ),
      GoRoute(
        path: '/settings/github',
        redirect: (context, state) => '/settings/developer',
      ),
      GoRoute(
        path: '/projects',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          ProjectsScreen(
            openCreateOnStart: state.uri.queryParameters['create'] == '1',
            initialSearchQuery: state.uri.queryParameters['q'],
          ),
        ),
      ),
      GoRoute(
        path: '/projects/new',
        redirect: (context, state) => '/projects?create=1',
      ),
      GoRoute(
        path: '/projects/:id',
        pageBuilder: (context, state) => _buildProjectDetailPage(
          context,
          state,
          ProjectDetailScreen(
            projectId: state.pathParameters['id']!,
            initialTab: state.uri.queryParameters['tab'],
            initialChatTab: state.uri.queryParameters['chatTab'],
            initialLocalEntryPath: state.uri.queryParameters['localPath'],
          ),
        ),
      ),
      GoRoute(
        path: '/local-workspace',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          LocalWorkspaceScreen(
            requestedPath: state.uri.queryParameters['path'],
            source: state.uri.queryParameters['source'],
          ),
        ),
      ),
      GoRoute(
        path: '/projects/:id/chat',
        pageBuilder: (context, state) => _buildChatExpandPage(
          context,
          state,
          ChatScreen(
            projectId: state.pathParameters['id']!,
            autoprompt: state.uri.queryParameters['autoprompt'],
          ),
        ),
      ),
      GoRoute(
        path: '/projects/:id/analytics/realtime',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          RealtimeAnalyticsScreen(projectId: state.pathParameters['id']!),
        ),
      ),
      GoRoute(
        path: '/apps/:slug',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          AppDetailScreen(slug: state.pathParameters['slug']!),
        ),
      ),
      GoRoute(
        path: '/profile',
        pageBuilder: (context, state) =>
            _buildPageWithTransition(context, state, const ProfileScreen()),
      ),
      GoRoute(path: '/pricing', redirect: (context, state) => '/plan'),
      GoRoute(
        path: '/api-docs',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          ApiDocsScreen(
            title: state.uri.queryParameters['prompt'],
            specUrl: state.uri.queryParameters['spec'],
            hideHeader: _isHideHeaderQuery(state),
          ),
        ),
      ),
      GoRoute(
        path: '/openapi',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context,
          state,
          ApiDocsScreen(
            title: state.uri.queryParameters['prompt'],
            specUrl: state.uri.queryParameters['spec'],
            preferOpenApiShell: true,
            hideHeader: _isHideHeaderQuery(state),
          ),
        ),
      ),
    ],
  );
}

String _resolvedInitialLocation() {
  final route = _initialRouteOverride.trim();
  if (route.isEmpty || !route.startsWith('/')) {
    return '/';
  }
  return route;
}
