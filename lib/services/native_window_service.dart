/// Window configuration hook for the workspace screen.
///
/// The Flutter app now ships for Android only; the desktop and iOS clients
/// are the native SwiftUI project under `apple/`. The former macOS
/// implementation depended on `nativeapi-flutter`, whose pinned native
/// sources are no longer available upstream, so this is a no-op kept to
/// preserve the call site.
class NativeWindowService {
  NativeWindowService._();

  static final NativeWindowService instance = NativeWindowService._();

  Future<void> configureCurrentWorkspaceWindow({
    required String title,
    bool ensureComfortableSize = true,
  }) async {}
}
