import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/theme/app_spacing.dart';
import '../l10n/app_localizations.dart';
import 'account_screen.dart';
import 'community_screen.dart';
import 'projects_home_screen.dart';
import 'terminal_screen.dart';

/// App shell with the four top-level destinations:
/// Projects (home), Terminal, Community, Account.
///
/// Phones get a Material 3 [NavigationBar]; from the medium window size
/// class up (tablets, landscape, desktop) a [NavigationRail] is used.
class MainScreen extends StatefulWidget {
  final int initialIndex;
  final String? settingsInitialTab;
  final String? terminalInitialProjectId;
  final bool terminalAutoStart;

  const MainScreen({
    super.key,
    this.initialIndex = 0,
    this.settingsInitialTab,
    this.terminalInitialProjectId,
    this.terminalAutoStart = false,
  });

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _Destination {
  final String label;
  final IconData icon;
  final IconData selectedIcon;

  const _Destination(this.label, this.icon, this.selectedIcon);
}

class _MainScreenState extends State<MainScreen> {
  late int _index;

  /// Tabs are built on first visit and then kept alive.
  final Set<int> _visited = <int>{};

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, 3).toInt();
    _visited.add(_index);
  }

  @override
  void didUpdateWidget(covariant MainScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialIndex != widget.initialIndex) {
      _select(widget.initialIndex.clamp(0, 3).toInt(), haptics: false);
    }
  }

  void _select(int index, {bool haptics = true}) {
    if (index == _index) {
      if (haptics) HapticFeedback.lightImpact();
      return;
    }
    if (haptics) HapticFeedback.selectionClick();
    setState(() {
      _index = index;
      _visited.add(index);
    });
  }

  Widget _buildTab(int index) {
    if (!_visited.contains(index)) return const SizedBox.shrink();
    switch (index) {
      case 0:
        return const ProjectsHomeScreen();
      case 1:
        return TerminalScreen(
          initialProjectId: widget.terminalInitialProjectId,
          autoStart: widget.terminalAutoStart,
        );
      case 2:
        return const CommunityScreen();
      default:
        return const AccountScreen();
    }
  }

  List<_Destination> _destinations(BuildContext context) {
    return [
      _Destination(
        context.tr('nav_projects', 'Projects'),
        Icons.folder_outlined,
        Icons.folder_rounded,
      ),
      _Destination(
        context.tr('terminal', 'Terminal'),
        Icons.terminal_outlined,
        Icons.terminal_rounded,
      ),
      _Destination(
        context.tr('community', 'Community'),
        Icons.people_alt_outlined,
        Icons.people_alt_rounded,
      ),
      _Destination(
        context.tr('nav_account', 'Account'),
        Icons.account_circle_outlined,
        Icons.account_circle_rounded,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final destinations = _destinations(context);
    final useRail = !AppBreakpoints.isCompact(context);
    final extendedRail =
        MediaQuery.sizeOf(context).width >= 1240; // large window class

    final stack = IndexedStack(
      index: _index,
      children: [for (var i = 0; i < 4; i++) _buildTab(i)],
    );

    final Widget scaffold = useRail
        ? Scaffold(
            body: Row(
              children: [
                SafeArea(
                  right: false,
                  child: NavigationRail(
                    key: const ValueKey('main-nav-rail'),
                    extended: extendedRail,
                    labelType: extendedRail
                        ? NavigationRailLabelType.none
                        : NavigationRailLabelType.all,
                    selectedIndex: _index,
                    onDestinationSelected: _select,
                    leading: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        'd1v',
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ),
                    destinations: [
                      for (var i = 0; i < destinations.length; i++)
                        NavigationRailDestination(
                          icon: Icon(
                            destinations[i].icon,
                            key: ValueKey('main-nav-item-$i'),
                          ),
                          selectedIcon: Icon(
                            destinations[i].selectedIcon,
                            key: ValueKey('main-nav-item-$i'),
                          ),
                          label: Text(destinations[i].label),
                        ),
                    ],
                  ),
                ),
                const VerticalDivider(width: 1),
                Expanded(child: stack),
              ],
            ),
          )
        : Scaffold(
            body: stack,
            bottomNavigationBar: NavigationBar(
              key: const ValueKey('main-nav-bar'),
              selectedIndex: _index,
              onDestinationSelected: _select,
              destinations: [
                for (var i = 0; i < destinations.length; i++)
                  NavigationDestination(
                    key: ValueKey('main-nav-item-$i'),
                    icon: Icon(destinations[i].icon),
                    selectedIcon: Icon(destinations[i].selectedIcon),
                    label: destinations[i].label,
                    tooltip: destinations[i].label,
                  ),
              ],
            ),
          );

    return PopScope(
      // System back returns to Projects first, then leaves the app.
      canPop: _index == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _index != 0) _select(0, haptics: false);
      },
      child: Shortcuts(
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.digit1, meta: true): _NavIntent(0),
          SingleActivator(LogicalKeyboardKey.digit2, meta: true): _NavIntent(1),
          SingleActivator(LogicalKeyboardKey.digit3, meta: true): _NavIntent(2),
          SingleActivator(LogicalKeyboardKey.digit4, meta: true): _NavIntent(3),
        },
        child: Actions(
          actions: <Type, Action<Intent>>{
            _NavIntent: CallbackAction<_NavIntent>(
              onInvoke: (intent) {
                _select(intent.index);
                return null;
              },
            ),
          },
          child: scaffold,
        ),
      ),
    );
  }
}

class _NavIntent extends Intent {
  final int index;

  const _NavIntent(this.index);
}
