import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../l10n/app_localizations.dart';
import 'code_highlight_block.dart';
import '../../utils/project_file_links.dart';

List<String> _splitTableRow(String row) {
  final normalized = row
      .trim()
      .replaceFirst(RegExp(r'^\|'), '')
      .replaceFirst(RegExp(r'\|$'), '');
  final cells = <String>[];
  final current = StringBuffer();
  var escaped = false;

  for (final rune in normalized.runes) {
    final ch = String.fromCharCode(rune);
    if (escaped) {
      current.write(ch);
      escaped = false;
      continue;
    }
    if (ch == r'\') {
      escaped = true;
      continue;
    }
    if (ch == '|') {
      cells.add(current.toString().trim());
      current.clear();
      continue;
    }
    current.write(ch);
  }

  cells.add(current.toString().trim());
  return cells;
}

List<TextAlign>? _parseTableAlignments(String row) {
  final cells = _splitTableRow(row);
  if (cells.isEmpty) return null;

  final aligns = <TextAlign>[];
  for (final cell in cells) {
    final trimmed = cell.trim();
    if (!RegExp(r'^:?-{3,}:?$').hasMatch(trimmed)) {
      return null;
    }
    final left = trimmed.startsWith(':');
    final right = trimmed.endsWith(':');
    if (left && right) {
      aligns.add(TextAlign.center);
    } else if (right) {
      aligns.add(TextAlign.right);
    } else {
      aligns.add(TextAlign.left);
    }
  }
  return aligns;
}

/// Lightweight Markdown renderer optimized for chat.
///
/// Supports:
/// - Paragraphs + line breaks
/// - Headings (#..######)
/// - Block quotes (>)
/// - Unordered/ordered lists (-, *, +, 1.)
/// - Fenced code blocks (```lang)
/// - Inline styles: **bold**, *italic*, `code`, [text](url)
///
/// Designed to be compact (high information density) and borderless.
class MarkdownText extends StatefulWidget {
  final String text;
  final TextStyle? style;
  final int? maxLines;
  final bool selectable;
  final ValueChanged<ProjectFileLinkTarget>? onProjectFileTap;

  const MarkdownText({
    super.key,
    required this.text,
    this.style,
    this.maxLines,
    this.selectable = false,
    this.onProjectFileTap,
  });

  @override
  State<MarkdownText> createState() => _MarkdownTextState();
}

class _MarkdownTextState extends State<MarkdownText> {
  final List<TapGestureRecognizer> _linkRecognizers = [];

  // Parsing (regular expressions over every line and inline span) is cached:
  // a chat list rebuilds its visible rows for every streamed chunk, and only
  // the row whose text changed needs to be parsed again.
  Widget? _cached;
  String? _cachedText;
  TextStyle? _cachedStyle;
  ThemeData? _cachedTheme;
  Locale? _cachedLocale;
  int? _cachedMaxLines;
  bool _cachedSelectable = false;

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final r in _linkRecognizers) {
      r.dispose();
    }
    _linkRecognizers.clear();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    final baseStyle =
        widget.style ??
        theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurface,
          fontSize: 13,
          height: 1.25,
        ) ??
        TextStyle(
          color: theme.colorScheme.onSurface,
          fontSize: 13,
          height: 1.25,
        );

    final cached = _cached;
    if (cached != null &&
        _cachedText == widget.text &&
        _cachedStyle == baseStyle &&
        identical(_cachedTheme, theme) &&
        _cachedLocale == locale &&
        _cachedMaxLines == widget.maxLines &&
        _cachedSelectable == widget.selectable) {
      return cached;
    }

    // The previous spans (and their tap recognizers) are being replaced.
    _disposeRecognizers();
    _cachedText = widget.text;
    _cachedStyle = baseStyle;
    _cachedTheme = theme;
    _cachedLocale = locale;
    _cachedMaxLines = widget.maxLines;
    _cachedSelectable = widget.selectable;
    return _cached = _buildContent(context, baseStyle);
  }

  Widget _buildContent(BuildContext context, TextStyle baseStyle) {
    // If maxLines is used, fall back to compact inline renderer for predictable truncation.
    if (widget.maxLines != null && widget.maxLines! > 0) {
      return _buildInlineLines(
        context,
        widget.text,
        baseStyle,
        maxLines: widget.maxLines!,
        selectable: widget.selectable,
      );
    }

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: _buildBlocks(context, widget.text, baseStyle),
    );
    return widget.selectable ? SelectionArea(child: content) : content;
  }

  List<Widget> _buildBlocks(
    BuildContext context,
    String text,
    TextStyle baseStyle,
  ) {
    final theme = Theme.of(context);
    final lines = text.replaceAll('\r\n', '\n').split('\n');
    final blocks = <_Block>[];

    bool isBlockStart(String line) {
      final s = line.trimLeft();
      if (s.startsWith('```')) return true;
      if (RegExp(r'^#{1,6}\s+').hasMatch(s)) return true;
      if (s.startsWith('>')) return true;
      if (RegExp(r'^([-*+])\s+').hasMatch(s)) return true;
      if (RegExp(r'^\d+\.\s+').hasMatch(s)) return true;
      if (s.contains('|')) return true;
      return false;
    }

    int i = 0;
    while (i < lines.length) {
      final raw = lines[i];
      final line = raw.trimRight();
      final trimmedLeft = line.trimLeft();

      if (trimmedLeft.isEmpty) {
        i += 1;
        continue;
      }

      // Fenced code block
      if (trimmedLeft.startsWith('```')) {
        final lang = trimmedLeft.substring(3).trim();
        i += 1;
        final buf = <String>[];
        while (i < lines.length) {
          final l = lines[i];
          if (l.trimLeft().startsWith('```')) {
            i += 1;
            break;
          }
          buf.add(l);
          i += 1;
        }
        blocks.add(_Block.code(lang: lang, code: buf.join('\n').trimRight()));
        continue;
      }

      // Heading
      final headingMatch = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(trimmedLeft);
      if (headingMatch != null) {
        final level = headingMatch.group(1)!.length;
        final content = headingMatch.group(2) ?? '';
        blocks.add(_Block.heading(level: level, text: content));
        i += 1;
        continue;
      }

      // Blockquote
      if (trimmedLeft.startsWith('>')) {
        final buf = <String>[];
        while (i < lines.length) {
          final l = lines[i].trimRight();
          final s = l.trimLeft();
          if (!s.startsWith('>')) break;
          final after = s.substring(1);
          buf.add(after.startsWith(' ') ? after.substring(1) : after);
          i += 1;
        }
        blocks.add(_Block.quote(text: buf.join('\n').trimRight()));
        continue;
      }

      // List (unordered/ordered)
      final isUnordered = RegExp(r'^([-*+])\s+').hasMatch(trimmedLeft);
      final isOrdered = RegExp(r'^\d+\.\s+').hasMatch(trimmedLeft);
      if (isUnordered || isOrdered) {
        final items = <String>[];
        while (i < lines.length) {
          final l = lines[i].trimRight();
          final s = l.trimLeft();
          if (s.isEmpty) {
            i += 1;
            break;
          }
          if (!(RegExp(r'^([-*+])\s+').hasMatch(s) ||
              RegExp(r'^\d+\.\s+').hasMatch(s))) {
            break;
          }
          final stripped = s.replaceFirst(RegExp(r'^([-*+])\s+'), '');
          final stripped2 = stripped.replaceFirst(RegExp(r'^\d+\.\s+'), '');
          items.add(stripped2);
          i += 1;
        }
        blocks.add(_Block.list(ordered: isOrdered, items: items));
        continue;
      }

      if (trimmedLeft.contains('|') && i + 1 < lines.length) {
        final aligns = _parseTableAlignments(lines[i + 1].trimRight());
        if (aligns != null) {
          final headers = _splitTableRow(line);
          if (headers.length == aligns.length) {
            i += 2;
            final rows = <List<String>>[];
            while (i < lines.length) {
              final rowLine = lines[i].trimRight();
              if (rowLine.trim().isEmpty || !rowLine.contains('|')) break;
              final row = _splitTableRow(rowLine);
              if (row.length != headers.length) break;
              rows.add(row);
              i += 1;
            }
            blocks.add(
              _Block.table(headers: headers, aligns: aligns, rows: rows),
            );
            continue;
          }
        }
      }

      // Paragraph: collect until blank or new block
      final buf = <String>[];
      while (i < lines.length) {
        final l = lines[i].trimRight();
        if (l.trim().isEmpty) break;
        if (buf.isNotEmpty && isBlockStart(l)) break;
        buf.add(l);
        i += 1;
      }
      blocks.add(_Block.paragraph(text: buf.join('\n').trimRight()));
    }

    final widgets = <Widget>[];
    for (final b in blocks) {
      switch (b.kind) {
        case _BlockKind.heading:
          {
            final scale = switch (b.headingLevel) {
              1 => 1.16,
              2 => 1.10,
              3 => 1.06,
              _ => 1.01,
            };
            widgets.add(
              Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 2),
                child: Text(
                  b.text,
                  style: baseStyle.copyWith(
                    fontSize: (baseStyle.fontSize ?? 14) * scale,
                    fontWeight: FontWeight.w800,
                    height: 1.15,
                  ),
                ),
              ),
            );
            break;
          }
        case _BlockKind.paragraph:
          {
            widgets.add(
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: _buildInlineText(
                  context,
                  b.text,
                  baseStyle,
                  selectable: widget.selectable,
                ),
              ),
            );
            break;
          }
        case _BlockKind.list:
          {
            final bulletStyle = baseStyle.copyWith(
              color:
                  baseStyle.color?.withValues(alpha: 0.9) ??
                  theme.colorScheme.onSurface.withValues(alpha: 0.9),
              fontWeight: FontWeight.w700,
            );
            for (var idx = 0; idx < b.items.length; idx++) {
              final marker = b.ordered ? '${idx + 1}.' : '•';
              widgets.add(
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: b.ordered ? 22 : 14,
                        child: Text(marker, style: bulletStyle),
                      ),
                      Expanded(
                        child: _buildInlineText(
                          context,
                          b.items[idx],
                          baseStyle,
                          selectable: widget.selectable,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }
            widgets.add(const SizedBox(height: 1));
            break;
          }
        case _BlockKind.quote:
          {
            final quoteBg = theme.colorScheme.surfaceContainerHighest
                .withValues(
                  alpha: theme.brightness == Brightness.dark ? 0.22 : 0.30,
                );
            widgets.add(
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                decoration: BoxDecoration(
                  color: quoteBg,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 3,
                      height: 16,
                      margin: const EdgeInsets.only(top: 2),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary.withValues(
                          alpha: 0.55,
                        ),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: _buildBlocks(
                          context,
                          b.text,
                          baseStyle.copyWith(
                            color: theme.colorScheme.onSurfaceVariant
                                .withValues(alpha: 0.9),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
            break;
          }
        case _BlockKind.code:
          {
            final lang = b.lang.trim();
            widgets.add(
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(left: 2),
                      child: Row(
                        children: [
                          if (lang.isNotEmpty)
                            Text(
                              lang,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant
                                    .withValues(alpha: 0.85),
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.2,
                              ),
                            ),
                          const Spacer(),
                          IconButton(
                            tooltip: context.tr('copy', 'Copy'),
                            iconSize: 16,
                            color: theme.colorScheme.onSurfaceVariant,
                            icon: const Icon(Icons.copy),
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(text: b.code),
                              );
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      context.tr('copied', 'Copied'),
                                    ),
                                    duration: const Duration(seconds: 2),
                                  ),
                                );
                              }
                            },
                          ),
                        ],
                      ),
                    ),
                    CodeHighlightBlock(
                      text: b.code,
                      language: lang.isNotEmpty ? lang : null,
                      maxVisibleLines: 18,
                    ),
                  ],
                ),
              ),
            );
            break;
          }
        case _BlockKind.table:
          {
            widgets.add(
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Table(
                      defaultVerticalAlignment:
                          TableCellVerticalAlignment.middle,
                      columnWidths: {
                        for (var i = 0; i < b.headers.length; i++)
                          i: const IntrinsicColumnWidth(),
                      },
                      children: [
                        TableRow(
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerHighest,
                          ),
                          children: [
                            for (var i = 0; i < b.headers.length; i++)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  border: Border(
                                    bottom: BorderSide(
                                      color: theme.colorScheme.outlineVariant,
                                    ),
                                  ),
                                ),
                                child: _buildInlineText(
                                  context,
                                  b.headers[i],
                                  baseStyle.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                  selectable: widget.selectable,
                                  textAlign: b.aligns[i],
                                ),
                              ),
                          ],
                        ),
                        for (final row in b.rows)
                          TableRow(
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surface,
                            ),
                            children: [
                              for (var i = 0; i < row.length; i++)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    border: Border(
                                      top: BorderSide(
                                        color: theme.colorScheme.outlineVariant
                                            .withValues(alpha: 0.7),
                                      ),
                                    ),
                                  ),
                                  child: _buildInlineText(
                                    context,
                                    row[i],
                                    baseStyle,
                                    selectable: widget.selectable,
                                    textAlign: b.aligns[i],
                                  ),
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            );
            break;
          }
      }
    }
    return widgets;
  }

  Widget _buildInlineLines(
    BuildContext context,
    String text,
    TextStyle baseStyle, {
    required int maxLines,
    required bool selectable,
  }) {
    // Keep behavior close to previous implementation for truncation.
    final lines = text.split('\n');
    final limited = lines.take(maxLines).join('\n');
    return _buildInlineText(
      context,
      limited,
      baseStyle,
      selectable: selectable,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
    );
  }

  Widget _buildInlineText(
    BuildContext context,
    String text,
    TextStyle baseStyle, {
    required bool selectable,
    int? maxLines,
    TextAlign textAlign = TextAlign.start,
    TextOverflow overflow = TextOverflow.clip,
  }) {
    final span = TextSpan(
      style: baseStyle,
      children: _parseInline(context, text, baseStyle),
    );
    if (selectable) {
      return SelectableText.rich(
        span,
        maxLines: maxLines,
        textAlign: textAlign,
      );
    }
    // Text.rich (not RichText): it applies the app font and the system
    // text scale, which a bare RichText ignores.
    return Text.rich(
      span,
      maxLines: maxLines,
      textAlign: textAlign,
      overflow: overflow,
    );
  }

  List<TextSpan> _parseInline(
    BuildContext context,
    String input,
    TextStyle baseStyle,
  ) {
    final theme = Theme.of(context);
    final spans = <TextSpan>[];

    // Tokenizer for inline segments:
    // - code: `...`
    // - link: [text](url)
    // - bold: **...** or __...__
    // - italic: *...* or _..._
    final patterns = [
      RegExp(r'`([^`]+)`'),
      RegExp(r'\[([^\]]+)\]\(([^)]+)\)'),
      RegExp(r'\*\*([^*]+)\*\*'),
      RegExp(r'__([^_]+)__'),
      RegExp(r'\*([^*]+)\*'),
      RegExp(r'_([^_]+)_'),
    ];

    final matches = <RegExpMatch>[];
    for (final p in patterns) {
      matches.addAll(p.allMatches(input));
    }
    matches.sort((a, b) => a.start.compareTo(b.start));

    int cursor = 0;
    for (final m in matches) {
      if (m.start < cursor) continue;
      if (m.start > cursor) {
        spans.add(TextSpan(text: input.substring(cursor, m.start)));
      }

      final raw = m.group(0) ?? '';
      if (raw.startsWith('`')) {
        final code = m.group(1) ?? '';
        spans.add(
          TextSpan(
            text: code,
            style: baseStyle.copyWith(
              fontFamily: 'monospace',
              backgroundColor: theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: 0.7),
            ),
          ),
        );
      } else if (raw.startsWith('[')) {
        final label = m.group(1) ?? '';
        final url = (m.group(2) ?? '').trim();
        final fileTarget = parseProjectFileLinkTarget(url);
        final rec = TapGestureRecognizer()
          ..onTap = () async {
            if (fileTarget != null && widget.onProjectFileTap != null) {
              widget.onProjectFileTap!(fileTarget);
              return;
            }
            final uri = Uri.tryParse(url);
            if (uri == null) return;
            final ok = await canLaunchUrl(uri);
            if (!ok) return;
            await launchUrl(uri, mode: LaunchMode.externalApplication);
          };
        _linkRecognizers.add(rec);
        spans.add(
          TextSpan(
            text: label.isNotEmpty ? label : url,
            style: baseStyle.copyWith(
              color: theme.colorScheme.primary,
              decoration: TextDecoration.underline,
              decorationColor: theme.colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
            recognizer: rec,
          ),
        );
      } else if (raw.startsWith('**') || raw.startsWith('__')) {
        spans.add(
          TextSpan(
            text: m.group(1) ?? '',
            style: baseStyle.copyWith(fontWeight: FontWeight.w800),
          ),
        );
      } else if (raw.startsWith('*') || raw.startsWith('_')) {
        spans.add(
          TextSpan(
            text: m.group(1) ?? '',
            style: baseStyle.copyWith(fontStyle: FontStyle.italic),
          ),
        );
      }

      cursor = m.end;
    }

    if (cursor < input.length) {
      spans.add(TextSpan(text: input.substring(cursor)));
    }

    return spans;
  }
}

enum _BlockKind { paragraph, heading, list, quote, code, table }

class _Block {
  final _BlockKind kind;
  final String text;
  final int headingLevel;
  final bool ordered;
  final List<String> items;
  final String lang;
  final String code;
  final List<String> headers;
  final List<TextAlign> aligns;
  final List<List<String>> rows;

  const _Block._({
    required this.kind,
    this.text = '',
    this.headingLevel = 0,
    this.ordered = false,
    this.items = const [],
    this.lang = '',
    this.code = '',
    this.headers = const [],
    this.aligns = const [],
    this.rows = const [],
  });

  factory _Block.paragraph({required String text}) =>
      _Block._(kind: _BlockKind.paragraph, text: text);

  factory _Block.heading({required int level, required String text}) =>
      _Block._(kind: _BlockKind.heading, headingLevel: level, text: text);

  factory _Block.list({required bool ordered, required List<String> items}) =>
      _Block._(kind: _BlockKind.list, ordered: ordered, items: items);

  factory _Block.quote({required String text}) =>
      _Block._(kind: _BlockKind.quote, text: text);

  factory _Block.code({required String lang, required String code}) =>
      _Block._(kind: _BlockKind.code, lang: lang, code: code);

  factory _Block.table({
    required List<String> headers,
    required List<TextAlign> aligns,
    required List<List<String>> rows,
  }) => _Block._(
    kind: _BlockKind.table,
    headers: headers,
    aligns: aligns,
    rows: rows,
  );
}
