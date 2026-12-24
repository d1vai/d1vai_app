import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:d1vai_app/services/chat_service.dart';

/// In-memory session socket: tests push the events a running agent would
/// send with [emit].
class FakeChatSocket extends Stream<dynamic> implements WebSocket {
  // Without an onCancel future of its own, cancel() hands back a root-zone
  // future that never completes under the test's fake clock.
  final StreamController<dynamic> _events = StreamController<dynamic>(
    onCancel: () async {},
  );
  bool _closed = false;

  /// Routes every chat WebSocket connection to a new [FakeChatSocket] and
  /// returns the list they are appended to. Call [uninstall] when done.
  static List<FakeChatSocket> install() {
    final sockets = <FakeChatSocket>[];
    debugChatSocketConnector = (url) async {
      final socket = FakeChatSocket();
      sockets.add(socket);
      return socket;
    };
    return sockets;
  }

  static void uninstall() {
    debugChatSocketConnector = null;
  }

  void emit(Map<String, dynamic> payload) {
    if (!_closed) _events.add(jsonEncode(payload));
  }

  /// One streamed text fragment of the assistant's answer.
  void emitDelta(String text) {
    emit({
      'type': 'content_block_delta',
      'delta': {'type': 'text_delta', 'text': text},
    });
  }

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return _events.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  int get readyState => _closed ? WebSocket.closed : WebSocket.open;

  @override
  Future<dynamic> close([int? code, String? reason]) async {
    if (_closed) return;
    _closed = true;
    // Not awaited: a cancelled subscription never completes the close future.
    unawaited(_events.close());
  }

  @override
  void add(dynamic data) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
