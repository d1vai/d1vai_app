import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Answer of a [FakeBackend] route: the `data` of a `{code, msg, data}`
/// envelope, a [FakeFailure] or a [FakeRaw] body. A future that never
/// completes keeps the request (and the screen's loading state) pending.
typedef FakeHandler = FutureOr<Object?> Function(http.Request request);

/// A business error (`code != 0`), e.g. 40302 for used-up workspace hours.
class FakeFailure {
  const FakeFailure(this.code, this.message, {this.status = 200});

  final int code;
  final String message;
  final int status;
}

/// A payload returned as-is, without the `{code, msg, data}` envelope.
class FakeRaw {
  const FakeRaw(this.body);

  final Object? body;
}

/// In-memory stand-in for api.d1v.ai.
///
/// Every `http.Client()` created inside [run] talks to this object, so real
/// screens and their services work unchanged. Routes are matched against
/// `METHOD /path`; the most recently registered matching route wins.
/// Unknown endpoints answer `data: null`.
class FakeBackend {
  FakeBackend();

  final List<_Route> _routes = [];

  /// `METHOD /path` of every request, in order.
  final List<String> requests = [];

  /// Requests that no route matched.
  final Set<String> unhandled = {};

  void on(String method, Pattern path, FakeHandler handler) {
    _routes.removeWhere((r) => r.method == method && r.path == path);
    _routes.add(_Route(method, path, handler));
  }

  void get(Pattern path, FakeHandler handler) => on('GET', path, handler);

  void post(Pattern path, FakeHandler handler) => on('POST', path, handler);

  /// Runs [body] with every new `http.Client` bound to this backend.
  Future<T> run<T>(Future<T> Function() body) {
    return http.runWithClient(body, () => MockClient(_handle));
  }

  Future<http.Response> _handle(http.Request request) async {
    final path = request.url.path;
    final signature = '${request.method} $path';
    requests.add(signature);
    Object? data;
    var matched = false;
    for (final route in _routes.reversed) {
      if (route.method != request.method) continue;
      final pattern = route.path;
      final hit = pattern is String
          ? pattern == path
          : pattern.allMatches(path).isNotEmpty;
      if (!hit) continue;
      data = await route.handler(request);
      matched = true;
      break;
    }
    if (!matched) unhandled.add(signature);
    const headers = {'content-type': 'application/json; charset=utf-8'};
    if (data is FakeFailure) {
      return http.Response(
        jsonEncode({'code': data.code, 'msg': data.message, 'data': null}),
        data.status,
        headers: headers,
      );
    }
    if (data is FakeRaw) {
      return http.Response(jsonEncode(data.body), 200, headers: headers);
    }
    return http.Response(
      jsonEncode({'code': 0, 'msg': 'success', 'data': data}),
      200,
      headers: headers,
    );
  }
}

class _Route {
  _Route(this.method, this.path, this.handler);

  final String method;
  final Pattern path;
  final FakeHandler handler;
}
