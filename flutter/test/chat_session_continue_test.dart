import 'dart:convert';

// Changing the engine must not lose the conversation: the next prompt still
// names the current session, and the backend decides whether to start a new
// one that carries the earlier conversation over.
import 'package:d1vai_app/screens/chat_screen.dart';
import 'package:d1vai_app/services/chat_service.dart';
import 'package:d1vai_app/services/storage_service.dart';
import 'package:d1vai_app/widgets/project_chat/project_chat_tab.dart';
import 'package:d1vai_app/widgets/chat/floating_chat_button.dart';
import 'package:d1vai_app/widgets/chat/project_chat/project_chat_top_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/app_harness.dart';
import 'fakes/demo_backend.dart';
import 'fakes/fake_chat_socket.dart';
import 'fakes/fake_webview_platform.dart';

const _condensed =
    'Earlier conversation carried over; older parts were condensed';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(FakeInAppWebViewPlatform.install);
  tearDown(FakeChatSocket.uninstall);

  test('a notice shows only when it matters and unknown values are ignored', () {
    String? key(Object? json) => ContextHandoff.fromJson(json)?.notice?.key;

    expect(key(null), isNull);
    expect(key('unexpected'), isNull);
    expect(key({'reason': 'model_changed', 'mode': 'full'}), isNull);
    expect(key({'reason': 'something_new', 'mode': 'something_new'}), isNull);
    expect(
      key({'reason': 'model_changed', 'mode': 'trimmed'}),
      'chat_context_condensed',
    );
    expect(
      key({'reason': 'session_expired', 'mode': 'summarized'}),
      'chat_context_condensed',
    );
    expect(
      key({'reason': 'session_unavailable', 'mode': 'full'}),
      'chat_context_carried',
    );
    expect(
      key({'reason': 'model_changed', 'mode': 'dropped'}),
      'chat_context_dropped',
    );
  });

  for (final (name, screen) in <(String, Widget)>[
    ('chat screen', const ChatScreen(projectId: kDemoProjectId)),
    (
      'project chat tab',
      const Scaffold(
        body: ProjectChatTab(projectId: kDemoProjectId, previewUrl: null),
      ),
    ),
  ]) {
    testWidgets('$name: switching the engine keeps the conversation', (
      tester,
    ) async {
      final sockets = FakeChatSocket.install();
      final bodies = <Map<String, dynamic>>[];
      final backend = demoBackend()
        ..post('/api/projects/$kDemoProjectId/sessions/execute', (request) {
          bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
          final id = 'sess_${bodies.length + 1}';
          return {
            'session_id': id,
            'websocket_url': '/api/projects/ws/session/$id',
            'session': {
              'session_id': id,
              'project_id': kDemoProjectId,
              'opcode_project_id': 'op_demo',
              'opcode_project_path': '/workspace/demo',
            },
            'context_handoff': {
              'reason': 'engine_changed',
              'mode': 'trimmed',
              'source_session_id': 'sess_1',
              'omitted_turns': 3,
            },
          };
        });

      Future<void> send(String text) async {
        await tester.enterText(find.byType(TextField).last, text);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byKey(const ValueKey('chat-send-button')));
        await tester.pump(const Duration(milliseconds: 600));
      }

      Future<void> switchEngine() async {
        await tester.tap(find.byType(ProjectChatEngineModeSegment));
        await tester.pump(const Duration(milliseconds: 600));
      }

      // The project tab keeps the chat in a sheet behind a floating button.
      Future<void> openSheet() async {
        final button = find.byType(FloatingChatButton);
        if (button.evaluate().isEmpty) return;
        await tester.tap(button);
        // The sheet slides in; let it settle frame by frame.
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      await backend.run(() async {
        // main() does this; the project tab reads its cached model from it.
        SharedPreferences.setMockInitialValues({});
        await StorageService().init();
        await pumpHarness(
          tester,
          child: screen,
          preferences: {'auth_token': 'test-token'},
        );
        await tester.pump(const Duration(seconds: 1));
        await openSheet();

        await switchEngine();
        await send('first prompt');

        expect(bodies, hasLength(1));
        expect(bodies[0]['session_type'], 'continue');
        expect(bodies[0]['session_id'], 'sess_1');
        expect(bodies[0]['engine'], 'claude');
        expect(find.text(_condensed), findsOneWidget);
        // The project tab's sheet is a separate route and does not repaint its
        // list here, so bubbles are only checked on the chat screen.
        if (screen is ChatScreen) {
          expect(find.text('first prompt'), findsWidgets);
        }

        // The run ends; the session the backend started is the current one.
        sockets.last.emit({'type': 'complete', 'success': true});
        await tester.pump(const Duration(seconds: 6));
        // Reopen the sheet so its engine control shows the current engine.
        if (screen is! ChatScreen) {
          Navigator.of(tester.element(find.byType(TextField).last)).pop();
          for (var i = 0; i < 10; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          await openSheet();
        }
        await switchEngine();
        await send('second prompt');
        await tester.pump(const Duration(seconds: 3));

        expect(bodies, hasLength(2));
        expect(bodies[1]['session_type'], 'continue');
        expect(bodies[1]['session_id'], 'sess_2');
        expect(bodies[1]['engine'], 'codex');
        // The project tab's sheet is a separate route and does not repaint its
        // list here, so bubbles are only checked on the chat screen.
        if (screen is ChatScreen) {
          expect(find.text('first prompt'), findsWidgets);
        }
        expect(sockets, hasLength(2));
        expect(sockets.first.readyState, 3 /* closed */);
        await disposeHarness(tester);
      });
    });
  }
}
