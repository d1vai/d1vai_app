// Renders the chat screen, every project detail tab and the Android login
// layout to PNG files for visual review, on top of an in-memory backend.
//
// Skipped unless D1V_SCREENSHOT_DIR is set; same variables as
// redesign_screenshots_test.dart:
//
//   D1V_SCREENSHOT_DIR=/tmp/shots D1V_SCREENSHOT_LOCALE=zh \
//     D1V_SCREENSHOT_SIZE=360x800 D1V_SCREENSHOT_TEXT_SCALE=1.3 \
//     flutter test test/screenshots/chat_detail_screenshots_test.dart
import 'dart:async';

import 'package:d1vai_app/models/membership.dart';
import 'package:d1vai_app/screens/chat_screen.dart';
import 'package:d1vai_app/screens/login_screen.dart';
import 'package:d1vai_app/screens/project_detail_screen.dart';
import 'package:d1vai_app/widgets/chat/floating_chat_button.dart';
import 'package:d1vai_app/widgets/plan/plan_limit_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../fakes/app_fakes.dart';
import '../fakes/app_harness.dart';
import '../fakes/demo_backend.dart';
import '../fakes/fake_backend.dart';
import '../fakes/fake_chat_socket.dart';
import '../fakes/fake_webview_platform.dart';
import 'screenshot_support.dart';

const _detailTabs = [
  'chat',
  'environment',
  'database',
  'payment',
  'deploy',
  'analytics',
  'storage',
  'overview',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final config = ScreenshotConfig.fromEnvironment();
  final skip = config.skip;
  final zh = config.isChinese;

  setUpAll(() async {
    if (skip) return;
    await config.loadFonts();
    FakeInAppWebViewPlatform.install();
  });
  setUp(debugResetPlanLimitSheetState);
  tearDown(FakeChatSocket.uninstall);

  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    required Brightness brightness,
    Membership? membership,
    bool signedIn = true,
    Size? size,
    bool pushed = true,
  }) async {
    await pumpHarness(
      tester,
      child: child,
      membership:
          membership ?? Membership.demo(plan: PlanId.build, projects: 4),
      signedIn: signedIn,
      projects: fakeProjects(emoji: false),
      locale: config.locale,
      realShadows: true,
      brightness: brightness,
      size: size ?? config.phone,
      pixelRatio: 2,
      textScale: config.textScale,
      platform: TargetPlatform.android,
      pushed: pushed,
      // The session socket URL carries the stored token.
      preferences: const {'auth_token': 'fake-session-token'},
    );
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> shoot(WidgetTester tester, String name) async {
    await captureHarness(tester, config.out(name));
  }

  const chat = ChatScreen(projectId: kDemoProjectId);

  for (final brightness in Brightness.values) {
    final mode = brightness.name;

    testWidgets('login (Android) $mode', skip: skip, (tester) async {
      await FakeBackend().run(() async {
        await pump(
          tester,
          const LoginScreen(),
          signedIn: false,
          brightness: brightness,
          pushed: false,
        );
        await shoot(tester, 'login_android_$mode');
        await disposeHarness(tester);
      });
    });

    testWidgets('chat: empty $mode', skip: skip, (tester) async {
      await demoBackend(history: const []).run(() async {
        await pump(tester, chat, brightness: brightness);
        await shoot(tester, 'chat_empty_$mode');
        await disposeHarness(tester);
      });
    });

    testWidgets('chat: loading history $mode', skip: skip, (tester) async {
      final backend = demoBackend()
        ..get(
          '/api/projects/$kDemoProjectId/history',
          (_) => Completer<Object?>().future,
        );
      await backend.run(() async {
        await pump(tester, chat, brightness: brightness);
        await shoot(tester, 'chat_loading_$mode');
        await disposeHarness(tester);
      });
    });

    testWidgets('chat: conversation $mode', skip: skip, (tester) async {
      await demoBackend(zh: zh).run(() async {
        await pump(tester, chat, brightness: brightness);
        await shoot(tester, 'chat_conversation_$mode');

        // Everything expanded, on a canvas tall enough to see all of it.
        await disposeHarness(tester);
        await pump(
          tester,
          chat,
          brightness: brightness,
          size: config.tall(1500),
        );
        for (var i = 0; i < 4; i++) {
          final more = find.text(zh ? '展开' : 'Show more');
          if (more.evaluate().isEmpty) break;
          await tester.tap(more.first, warnIfMissed: false);
          await tester.pump(const Duration(milliseconds: 300));
        }
        await shoot(tester, 'chat_conversation_full_$mode');
        await disposeHarness(tester);
      });
    });

    testWidgets('chat: multi-line composer $mode', skip: skip, (tester) async {
      await demoBackend(zh: zh).run(() async {
        await pump(tester, chat, brightness: brightness);
        await tester.enterText(
          find.byType(TextField),
          zh
              ? '把首页的标题改成“工作室客户管理”\n副标题用小一号的灰色字\n按钮文字改成“开始使用”\n再把页脚的版权年份更新一下\n最后重新部署预览'
              : 'Change the home page title to "Studio CRM"\n'
                    'Make the subtitle smaller and grey\n'
                    'Rename the button to "Get started"\n'
                    'Update the copyright year in the footer\n'
                    'Then redeploy the preview',
        );
        await tester.pump(const Duration(milliseconds: 400));
        await shoot(tester, 'chat_composer_$mode');
        await disposeHarness(tester);
      });
    });

    testWidgets('chat: streaming reply $mode', skip: skip, (tester) async {
      final sockets = FakeChatSocket.install();
      final now = DateTime.now().toUtc();
      final prompt = zh ? '给客户列表加一个搜索框' : 'Add a search box to the client list';
      final backend =
          demoBackend(
            history: [
              {
                'id': 1,
                'project_id': kDemoProjectId,
                'direction': 'user',
                'message_type': 'prompt',
                'message_text': prompt,
                'payload': {'prompt': prompt, 'session_id': 'sess_9'},
                'created_at': now
                    .subtract(const Duration(seconds: 20))
                    .toIso8601String(),
              },
            ],
          )..get('/api/projects/$kDemoProjectId/sessions/active', (_) {
            return {'session_id': 'sess_9', 'status': 'running'};
          });
      await backend.run(() async {
        await pump(tester, chat, brightness: brightness);
        expect(sockets, isNotEmpty, reason: 'the session socket was opened');
        final socket = sockets.last;
        socket.emit({
          'type': 'assistant',
          'uuid': 'evt_1',
          'message': {
            'id': 'msg_1',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'tool_9',
                'name': 'Bash',
                'input': {
                  'command': 'rg -n "ClientList" app --glob "*.tsx"',
                  'description': 'Find the client list component',
                },
              },
            ],
          },
        });
        await tester.pump(const Duration(milliseconds: 200));
        final answer = zh
            ? '我先找到客户列表组件，然后：\n\n1. 在表头上方加搜索框\n2. 按名称和邮箱过滤'
            : 'I found the client list component. Next I will:\n\n'
                  '1. Add a search box above the table header\n'
                  '2. Filter by name and email';
        for (var i = 0; i < answer.length; i += 6) {
          final end = i + 6 > answer.length ? answer.length : i + 6;
          socket.emitDelta(answer.substring(i, end));
          await tester.pump(const Duration(milliseconds: 30));
        }
        await tester.pump(const Duration(milliseconds: 400));
        await shoot(tester, 'chat_streaming_$mode');
        await disposeHarness(tester);
      });
    });

    testWidgets('chat: workspace hours used up (40302) $mode', skip: skip, (
      tester,
    ) async {
      const failure = FakeFailure(40302, 'workspace hours limit reached');
      final backend = demoBackend(
        zh: zh,
        workspaceStatus: failure,
      )..post('/api/projects/$kDemoProjectId/sessions/execute', (_) => failure);
      await backend.run(() async {
        await pump(
          tester,
          chat,
          brightness: brightness,
          membership: Membership.demo(projects: 4, workspaceHours: 3),
        );
        await shoot(tester, 'chat_limit_workspace_idle_$mode');
        await tester.enterText(
          find.byType(TextField),
          zh ? '继续上次的任务' : 'Continue the last task',
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byKey(const ValueKey('chat-send-button')));
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 300));
        }
        await shoot(tester, 'chat_limit_workspace_send_$mode');
        await disposeHarness(tester);
      });
    });

    testWidgets('chat: project limit (40301) $mode', skip: skip, (
      tester,
    ) async {
      final backend = demoBackend(zh: zh)
        ..post(
          '/api/projects/$kDemoProjectId/sessions/execute',
          (_) => const FakeFailure(40301, 'project limit reached'),
        );
      await backend.run(() async {
        await pump(
          tester,
          chat,
          brightness: brightness,
          membership: Membership.demo(projects: 10, workspaceHours: 1),
        );
        await tester.enterText(
          find.byType(TextField),
          zh ? '继续上次的任务' : 'Continue the last task',
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byKey(const ValueKey('chat-send-button')));
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 300));
        }
        await shoot(tester, 'chat_limit_projects_send_$mode');
        await disposeHarness(tester);
      });
    });

    for (final tab in _detailTabs) {
      testWidgets('project detail: $tab $mode', skip: skip, (tester) async {
        final backend = demoBackend(zh: zh);
        await backend.run(() async {
          final screen = ProjectDetailScreen(
            projectId: kDemoProjectId,
            initialTab: tab,
          );
          await pump(tester, screen, brightness: brightness);
          await tester.pump(const Duration(seconds: 2));
          await shoot(tester, 'detail_${tab}_$mode');

          if (tab == 'chat') {
            // The conversation lives in a sheet behind the floating button.
            await tester.tap(find.byType(FloatingChatButton));
            for (var i = 0; i < 6; i++) {
              await tester.pump(const Duration(milliseconds: 200));
            }
            await shoot(tester, 'detail_chat_sheet_$mode');
            await disposeHarness(tester);
            await pump(
              tester,
              const ProjectDetailScreen(
                projectId: kDemoProjectId,
                initialTab: 'chat',
                initialChatTab: 'code',
              ),
              brightness: brightness,
            );
            await tester.pump(const Duration(seconds: 2));
            await shoot(tester, 'detail_chat_files_$mode');
          } else {
            await disposeHarness(tester);
            await pump(
              tester,
              screen,
              brightness: brightness,
              size: config.tall(2600),
            );
            await tester.pump(const Duration(seconds: 2));
            await shoot(tester, 'detail_${tab}_full_$mode');
          }
          await disposeHarness(tester);
          if (backend.unhandled.isNotEmpty) {
            debugPrint('unhandled by the fake backend: ${backend.unhandled}');
          }
        });
      });
    }
  }
}
