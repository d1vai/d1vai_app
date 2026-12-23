// A response that arrives after the user has moved to another project must not
// touch that project's chat: no notice, no socket, no session to continue.
import 'dart:async';
import 'dart:convert';

import 'package:d1vai_app/screens/chat_screen.dart';
import 'package:d1vai_app/services/storage_service.dart';
import 'package:d1vai_app/widgets/chat/floating_chat_button.dart';
import 'package:d1vai_app/widgets/project_chat/project_chat_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/app_harness.dart';
import 'fakes/demo_backend.dart';
import 'fakes/fake_chat_socket.dart';
import 'fakes/fake_webview_platform.dart';

const _other = 'other';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(FakeInAppWebViewPlatform.install);
  tearDown(FakeChatSocket.uninstall);

  for (final (name, build) in <(String, Widget Function(String))>[
    ('chat screen', (id) => ChatScreen(projectId: id)),
    (
      'project chat tab',
      (id) => Scaffold(body: ProjectChatTab(projectId: id, previewUrl: null)),
    ),
  ]) {
    testWidgets('$name: a late response from the previous project is dropped', (
      tester,
    ) async {
      final sockets = FakeChatSocket.install();
      final project = ValueNotifier<String>(kDemoProjectId);
      final held = Completer<Object?>();
      final otherBodies = <Map<String, dynamic>>[];
      var sent = 0;
      final backend = demoBackend()
        ..post('/api/projects/$kDemoProjectId/sessions/execute', (_) {
          sent += 1;
          return held.future;
        })
        ..post('/api/projects/$_other/sessions/execute', (request) {
          otherBodies.add(jsonDecode(request.body) as Map<String, dynamic>);
          return Completer<Object?>().future;
        })
        ..get('/api/projects/$_other/history', (_) => <Object?>[])
        ..get('/api/projects/$_other/sessions/active', (_) => null);

      Future<void> settle() async {
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      Future<void> openSheet() async {
        final button = find.byType(FloatingChatButton);
        if (button.evaluate().isEmpty) return;
        await tester.tap(button);
        await settle();
      }

      Future<void> send(String text) async {
        await tester.enterText(find.byType(TextField).last, text);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byKey(const ValueKey('chat-send-button')));
        await settle();
      }

      await backend.run(() async {
        SharedPreferences.setMockInitialValues({});
        await StorageService().init();
        await pumpHarness(
          tester,
          child: ValueListenableBuilder<String>(
            valueListenable: project,
            builder: (_, id, _) => build(id),
          ),
          preferences: {'auth_token': 'test-token'},
        );
        await tester.pump(const Duration(seconds: 1));
        await openSheet();
        await send('for the first project');
        expect(sent, 1);

        // The tab's chat sheet covers the page; close it like a user would
        // before moving to another project.
        final tab = find.byType(ProjectChatTab);
        if (tab.evaluate().isNotEmpty) {
          Navigator.of(tester.element(find.byType(TextField).last)).pop();
          await settle();
        }
        project.value = _other;
        await settle();
        final socketsBefore = sockets.length;

        held.complete({
          'session_id': 'sess_late',
          'websocket_url': '/api/projects/ws/session/sess_late',
          'session': {
            'session_id': 'sess_late',
            'project_id': kDemoProjectId,
            'opcode_project_id': 'op_demo',
            'opcode_project_path': '/workspace/demo',
          },
          'context_handoff': {'reason': 'engine_changed', 'mode': 'trimmed'},
        });
        await settle();

        expect(sockets.length, socketsBefore);
        expect(find.textContaining('carried over'), findsNothing);
        await openSheet();
        await send('for the other project');
        expect(otherBodies, hasLength(1));
        expect(otherBodies.single['session_type'], isNot('continue'));
        expect(otherBodies.single.containsKey('session_id'), isFalse);
        await disposeHarness(tester);
      });
    });
  }
}
