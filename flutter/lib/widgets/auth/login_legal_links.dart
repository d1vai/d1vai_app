import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// One short consent line with tappable Terms and Privacy links.
///
/// [template] contains the `{terms}` and `{privacy}` placeholders, e.g.
/// "By continuing, you agree to our {terms} and {privacy}."
class LoginLegalLinks extends StatefulWidget {
  final String template;
  final String termsLabel;
  final String privacyLabel;
  final VoidCallback onOpenTerms;
  final VoidCallback onOpenPrivacy;

  const LoginLegalLinks({
    super.key,
    required this.template,
    required this.termsLabel,
    required this.privacyLabel,
    required this.onOpenTerms,
    required this.onOpenPrivacy,
  });

  @override
  State<LoginLegalLinks> createState() => _LoginLegalLinksState();
}

class _LoginLegalLinksState extends State<LoginLegalLinks> {
  late final TapGestureRecognizer _terms = TapGestureRecognizer()
    ..onTap = () => widget.onOpenTerms();
  late final TapGestureRecognizer _privacy = TapGestureRecognizer()
    ..onTap = () => widget.onOpenPrivacy();

  @override
  void dispose() {
    _terms.dispose();
    _privacy.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final base = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      height: 1.45,
    );
    final link = base?.copyWith(
      color: theme.colorScheme.primary,
      fontWeight: FontWeight.w600,
    );

    final spans = <InlineSpan>[];
    final pattern = RegExp(r'\{(terms|privacy)\}');
    var start = 0;
    for (final match in pattern.allMatches(widget.template)) {
      if (match.start > start) {
        spans.add(
          TextSpan(text: widget.template.substring(start, match.start)),
        );
      }
      final isTerms = match.group(1) == 'terms';
      spans.add(
        TextSpan(
          text: isTerms ? widget.termsLabel : widget.privacyLabel,
          style: link,
          recognizer: isTerms ? _terms : _privacy,
          semanticsLabel: isTerms ? widget.termsLabel : widget.privacyLabel,
        ),
      );
      start = match.end;
    }
    if (start < widget.template.length) {
      spans.add(TextSpan(text: widget.template.substring(start)));
    }

    return Text.rich(
      TextSpan(style: base, children: spans),
      textAlign: TextAlign.center,
    );
  }
}
