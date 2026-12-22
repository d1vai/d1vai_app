import 'dart:async';

import 'api_client.dart' show PlanLimitKind;

/// Broadcasts plan-limit hits (40301 / 40302) seen by [ApiClient].
///
/// The membership provider listens to refresh usage; the app shell listens to
/// show the upgrade prompt for requests that nobody handled explicitly.
class PlanLimitBus {
  PlanLimitBus._();

  static final StreamController<PlanLimitKind> _controller =
      StreamController<PlanLimitKind>.broadcast();

  static Stream<PlanLimitKind> get stream => _controller.stream;

  static void trigger(PlanLimitKind kind) {
    _controller.add(kind);
  }
}
