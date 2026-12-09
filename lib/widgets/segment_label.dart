import 'package:flutter/material.dart';

/// Label of a [SegmentedButton] segment that stays on one line.
///
/// A plain `Text` breaks in the middle of a word ("Migrati / on") once the
/// segments get narrow: small phones, large system fonts, longer languages.
class SegmentLabel extends StatelessWidget {
  final String text;

  const SegmentLabel(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// Whether a full-width [SegmentedButton] with [segments] segments has room
/// for an icon (and the selection check mark) next to each label.
bool segmentIconsFit(BuildContext context, {required int segments}) {
  final width = MediaQuery.sizeOf(context).width;
  final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
  return width / segments >= 150 * scale;
}
