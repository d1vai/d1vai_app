// Shared setup of the screenshot suites: configuration from the environment
// and real fonts (the test font draws every glyph as a box).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const _cjkFontCandidates = [
  '/Library/Fonts/Arial Unicode.ttf',
  '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
  '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
];

Future<void> _loadFamily(String family, List<String> paths) async {
  final loader = FontLoader(family);
  var any = false;
  for (final path in paths) {
    final file = File(path);
    if (!file.existsSync()) continue;
    final bytes = file.readAsBytesSync();
    loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    any = true;
  }
  if (any) await loader.load();
}

/// What to render, read from `D1V_SCREENSHOT_*`.
///
/// Run once per locale (en / zh): CJK text needs a different font file
/// registered under the default family, which cannot change within a process.
class ScreenshotConfig {
  ScreenshotConfig._({
    required this.outDir,
    required this.localeCode,
    required this.phone,
    required this.textScale,
  });

  factory ScreenshotConfig.fromEnvironment() {
    final env = Platform.environment;
    return ScreenshotConfig._(
      outDir: env['D1V_SCREENSHOT_DIR'] ?? '',
      localeCode: env['D1V_SCREENSHOT_LOCALE'] ?? 'en',
      phone: _parseSize(env['D1V_SCREENSHOT_SIZE'] ?? ''),
      textScale: double.tryParse(env['D1V_SCREENSHOT_TEXT_SCALE'] ?? '') ?? 1.0,
    );
  }

  final String outDir;
  final String localeCode;
  final Size phone;
  final double textScale;

  /// Screenshot suites only run when an output directory is given.
  bool get skip => outDir.isEmpty;

  bool get isChinese => localeCode == 'zh';

  Locale get locale => Locale(localeCode);

  /// The phone's width with room for [height] logical pixels of content.
  Size tall(double height) => Size(phone.width, height * textScale);

  String out(String name) =>
      '$outDir/${name}_${localeCode}_${phone.width.toInt()}_s$textScale.png';

  Future<void> loadFonts() async {
    final root = Platform.environment['FLUTTER_ROOT'] ?? '';
    final fonts = '$root/bin/cache/artifacts/material_fonts';
    if (isChinese) {
      final path = _cjkFontCandidates.firstWhere(
        (p) => File(p).existsSync(),
        orElse: () => '',
      );
      if (path.isNotEmpty) {
        await _loadFamily('Roboto', [path]);
        await _loadFamily('monospace', [path]);
      }
    } else {
      // Stand-in for the device's monospace face, which the host lacks.
      await _loadFamily('monospace', ['$fonts/Roboto-Regular.ttf']);
      await _loadFamily('Roboto', [
        '$fonts/Roboto-Regular.ttf',
        '$fonts/Roboto-Medium.ttf',
        '$fonts/Roboto-Bold.ttf',
      ]);
    }
    await _loadFamily('MaterialIcons', ['$fonts/MaterialIcons-Regular.otf']);
    await _loadFamily('SmileySans', ['assets/fonts/SmileySans-Oblique.ttf']);
  }
}

Size _parseSize(String raw) {
  final parts = raw.toLowerCase().split('x');
  if (parts.length != 2) return const Size(412, 915);
  return Size(
    double.tryParse(parts[0]) ?? 412,
    double.tryParse(parts[1]) ?? 915,
  );
}
