import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// Stands in for the platform web view, which a widget test cannot host.
///
/// Every `InAppWebView` renders as a labelled placeholder of the same size,
/// so the surrounding layout (toolbars, docks, tab bars) is the real one.
class FakeInAppWebViewPlatform extends InAppWebViewPlatform {
  static void install() {
    InAppWebViewPlatform.instance = FakeInAppWebViewPlatform();
  }

  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(
    PlatformInAppWebViewWidgetCreationParams params,
  ) {
    return _FakeWebViewWidget(params);
  }
}

class _FakeWebViewWidget extends PlatformInAppWebViewWidget {
  _FakeWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final url = params.initialUrlRequest?.url?.toString() ?? '';
    return ColoredBox(
      key: const ValueKey('fake-webview'),
      color: scheme.surfaceContainerLow,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            'WebView\n$url',
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
          ),
        ),
      ),
    );
  }

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) {
    throw UnimplementedError('The fake web view has no controller.');
  }

  @override
  void dispose() {}
}
