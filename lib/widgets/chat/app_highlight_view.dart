import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:highlight/highlight.dart' as hi;

/// Syntax-highlighted code.
///
/// Tokenizing is the expensive part, so the spans are built once per
/// text/language/style and reused across rebuilds (a chat list rebuilds its
/// visible rows on every streamed chunk).
class AppHighlightView extends StatefulWidget {
  final String text;
  final String language;
  final Map<String, TextStyle> theme;
  final TextStyle textStyle;

  const AppHighlightView({
    super.key,
    required this.text,
    required this.language,
    required this.theme,
    required this.textStyle,
  });

  @override
  State<AppHighlightView> createState() => _AppHighlightViewState();
}

class _AppHighlightViewState extends State<AppHighlightView> {
  TextSpan? _span;

  @override
  void didUpdateWidget(AppHighlightView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.language != widget.language ||
        oldWidget.textStyle != widget.textStyle ||
        !mapEquals(oldWidget.theme, widget.theme)) {
      _span = null;
    }
  }

  TextSpan _buildSpan() {
    final result = hi.highlight.parse(widget.text, language: widget.language);
    final root = widget.theme['root'] ?? widget.textStyle;
    return TextSpan(
      style: root.merge(widget.textStyle),
      children: _buildChildren(result.nodes ?? const <hi.Node>[], root),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Text.rich (not RichText) so the code follows the system font size and
    // lines up with scaled neighbours such as line-number gutters.
    return Text.rich(_span ??= _buildSpan());
  }

  List<InlineSpan> _buildChildren(List<hi.Node> nodes, TextStyle inherited) {
    return nodes
        .map((node) => _buildNode(node, inherited))
        .toList(growable: false);
  }

  InlineSpan _buildNode(hi.Node node, TextStyle inherited) {
    final style = widget.theme[node.className] ?? inherited;
    if (node.children != null && node.children!.isNotEmpty) {
      return TextSpan(
        text: node.value,
        style: style.merge(widget.textStyle),
        children: _buildChildren(node.children!, style),
      );
    }
    return TextSpan(text: node.value, style: style.merge(widget.textStyle));
  }
}
