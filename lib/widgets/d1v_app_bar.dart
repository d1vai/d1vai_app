import 'package:flutter/material.dart';

import 'd1v_tab_bar_view.dart';

/// App bar used by the main screens.
///
/// Renders a standard Material 3 [AppBar] (surface colour, tint when content
/// scrolls under it). The `enableGlassmorphism` / `enableBreathing` flags are
/// kept for source compatibility and are no-ops.
class D1VAppBar extends StatelessWidget implements PreferredSizeWidget {
  final TabController? controller;
  final List<D1VTab>? tabs;
  final Widget? title;
  final List<Widget>? actions;
  final bool enableGlassmorphism;
  final bool enableBreathing;
  final double elevation;

  const D1VAppBar({
    super.key,
    this.controller,
    this.tabs,
    this.title,
    this.actions,
    this.enableGlassmorphism = true,
    this.enableBreathing = true,
    this.elevation = 0,
  });

  @override
  Size get preferredSize {
    final tabBarHeight = tabs != null ? kToolbarHeight : 0;
    return Size.fromHeight(kToolbarHeight + tabBarHeight);
  }

  @override
  Widget build(BuildContext context) {
    return AppBar(
      title: title,
      actions: actions,
      bottom: tabs != null
          ? D1VTabBar(controller: controller, tabs: tabs!)
          : null,
    );
  }
}

/// Same as [D1VAppBar] without tabs.
class D1VSimpleAppBar extends StatelessWidget implements PreferredSizeWidget {
  final Widget? title;
  final List<Widget>? actions;
  final Widget? leading;
  final bool enableGlassmorphism;
  final bool enableBreathing;

  const D1VSimpleAppBar({
    super.key,
    this.title,
    this.actions,
    this.leading,
    this.enableGlassmorphism = true,
    this.enableBreathing = true,
  });

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return AppBar(title: title, actions: actions, leading: leading);
  }
}
