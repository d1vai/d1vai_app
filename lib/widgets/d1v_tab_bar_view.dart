import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';

/// D1V 高级 TabBarView 组件
///
/// 特性：
/// - 呼吸感动效（脉动、发光）
/// - 火紫色主题（Light/Dark Mode 自适应）
/// - 仪式感交互（触觉反馈、流畅转场）
/// - 完全兼容系统 TabBarView API
class D1VTabBarView extends StatelessWidget {
  final TabController? controller;
  final List<Widget> children;
  final ScrollPhysics? physics;
  final DragStartBehavior dragStartBehavior;

  const D1VTabBarView({
    super.key,
    this.controller,
    required this.children,
    this.physics,
    this.dragStartBehavior = DragStartBehavior.start,
  });

  @override
  Widget build(BuildContext context) {
    return _HapticTabBarView(
      controller: controller,
      physics: physics,
      dragStartBehavior: dragStartBehavior,
      children: children,
    );
  }
}

/// 带触觉反馈的 TabBarView
class _HapticTabBarView extends StatefulWidget {
  final TabController? controller;
  final List<Widget> children;
  final ScrollPhysics? physics;
  final DragStartBehavior dragStartBehavior;

  const _HapticTabBarView({
    this.controller,
    required this.children,
    this.physics,
    required this.dragStartBehavior,
  });

  @override
  State<_HapticTabBarView> createState() => _HapticTabBarViewState();
}

class _HapticTabBarViewState extends State<_HapticTabBarView> {
  int? _previousIndex;

  @override
  void initState() {
    super.initState();
    widget.controller?.addListener(_handleTabChange);
    _previousIndex = widget.controller?.index;
  }

  @override
  void didUpdateWidget(_HapticTabBarView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_handleTabChange);
      widget.controller?.addListener(_handleTabChange);
      _previousIndex = widget.controller?.index;
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_handleTabChange);
    super.dispose();
  }

  void _handleTabChange() {
    final currentIndex = widget.controller?.index;
    if (currentIndex != null && currentIndex != _previousIndex) {
      // 触觉反馈
      HapticFeedback.selectionClick();
      _previousIndex = currentIndex;
    }
  }

  @override
  Widget build(BuildContext context) {
    return TabBarView(
      controller: widget.controller,
      physics: widget.physics,
      dragStartBehavior: widget.dragStartBehavior,
      children: widget.children,
    );
  }
}

/// D1V 高级 TabBar 组件
///
/// 特性：
/// - 呼吸动画指示器
/// - 发光效果
/// - 火紫色主题
/// - 微妙的缩放交互
class D1VTabBar extends StatefulWidget implements PreferredSizeWidget {
  final TabController? controller;
  final List<Widget> tabs;
  final bool isScrollable;
  final EdgeInsetsGeometry? padding;
  final Color? labelColor;
  final Color? unselectedLabelColor;
  final TextStyle? labelStyle;
  final TextStyle? unselectedLabelStyle;
  final EdgeInsetsGeometry? labelPadding;
  final void Function(int)? onTap;

  /// 是否启用呼吸动画（默认 true）
  final bool enableBreathing;

  /// 呼吸周期（毫秒，默认 3000）
  final int breathingDuration;

  const D1VTabBar({
    super.key,
    this.controller,
    required this.tabs,
    this.isScrollable = false,
    this.padding,
    this.labelColor,
    this.unselectedLabelColor,
    this.labelStyle,
    this.unselectedLabelStyle,
    this.labelPadding,
    this.onTap,
    this.enableBreathing = true,
    this.breathingDuration = 3000,
  });

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  State<D1VTabBar> createState() => _D1VTabBarState();
}

class _D1VTabBarState extends State<D1VTabBar> {
  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // Plain Material 3 tab bar: primary underline indicator, no glow.
    return TabBar(
      controller: widget.controller,
      tabs: widget.tabs,
      isScrollable: widget.isScrollable,
      tabAlignment: widget.isScrollable ? TabAlignment.start : null,
      padding: widget.padding,
      labelColor: widget.labelColor ?? colorScheme.primary,
      unselectedLabelColor:
          widget.unselectedLabelColor ?? colorScheme.onSurfaceVariant,
      labelStyle: widget.labelStyle,
      unselectedLabelStyle: widget.unselectedLabelStyle,
      labelPadding: widget.labelPadding,
      onTap: (index) {
        if (widget.controller?.index == index) {
          HapticFeedback.lightImpact();
        }
        widget.onTap?.call(index);
      },
    );
  }
}

/// D1V Tab 项（带微妙缩放效果）
class D1VTab extends StatefulWidget {
  final String text;
  final IconData? icon;
  final Widget? child;

  const D1VTab({super.key, this.text = '', this.icon, this.child});

  @override
  State<D1VTab> createState() => _D1VTabState();
}

class _D1VTabState extends State<D1VTab> {
  @override
  Widget build(BuildContext context) {
    Widget content;

    if (widget.child != null) {
      content = widget.child!;
    } else {
      content = widget.icon != null
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(widget.icon, size: 20),
                if (widget.text.isNotEmpty) const SizedBox(width: 8),
                if (widget.text.isNotEmpty) Text(widget.text),
              ],
            )
          : Text(widget.text);
    }

    // 直接使用 Tab，不包装 GestureDetector
    // TabBar 自己会处理点击事件
    return Tab(child: content);
  }
}
