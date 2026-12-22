// The chat surfaces and the project detail tabs must not leak English into a
// Chinese session: every label asserted here used to be a hard-coded literal.
import 'package:d1vai_app/models/membership.dart';
import 'package:d1vai_app/models/message.dart';
import 'package:d1vai_app/screens/project_detail_screen.dart';
import 'package:d1vai_app/widgets/chat/chat_bottom_sheet.dart';
import 'package:d1vai_app/widgets/chat/tool_call_group.dart';
import 'package:d1vai_app/widgets/plan/plan_limit_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes/app_fakes.dart';
import 'fakes/app_harness.dart';
import 'fakes/demo_backend.dart';
import 'fakes/fake_chat_socket.dart';
import 'fakes/fake_webview_platform.dart';

const _phone = Size(412, 915);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  Locale locale = const Locale('zh'),
}) async {
  await pumpHarness(
    tester,
    child: child,
    membership: Membership.demo(plan: PlanId.build),
    projects: fakeProjects(emoji: false),
    locale: locale,
    size: _phone,
    platform: TargetPlatform.android,
    preferences: const {'auth_token': 'fake-session-token'},
    pushed: true,
  );
  await tester.pump(const Duration(seconds: 1));
}

Widget _sheet({bool compactChrome = false}) {
  return Scaffold(
    body: ChatBottomSheet(
      compactChrome: compactChrome,
      messages: const <ChatMessage>[],
      onSendMessage: (_) {},
      onRefreshHistory: () {},
      onOpenFullScreen: () {},
      onClose: () {},
    ),
  );
}

ChatMessage _toolMessage(String id, String file) {
  return ChatMessage(
    id: id,
    role: 'assistant',
    createdAt: DateTime.utc(2026, 12, 1, 9),
    contents: [
      ToolMessageContent(
        id: 'tool-$id',
        name: 'Read',
        input: {'file_path': file},
        status: 'done',
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(FakeInAppWebViewPlatform.install);
  setUp(debugResetPlanLimitSheetState);
  tearDown(FakeChatSocket.uninstall);

  testWidgets('chat sheet header, empty state and prompts are Chinese', (
    tester,
  ) async {
    await _pump(tester, _sheet());

    expect(find.byTooltip('全屏'), findsOneWidget);
    expect(find.byTooltip('关闭'), findsOneWidget);
    expect(find.text('对话'), findsOneWidget);
    expect(find.text('提问'), findsOneWidget);
    expect(find.text('帮我调试'), findsOneWidget);
    expect(find.text('解释代码'), findsOneWidget);

    for (final english in const ['Full screen', 'Close']) {
      expect(find.byTooltip(english), findsNothing, reason: english);
    }
    for (final english in const [
      'Chat',
      'Ask',
      'Help me debug',
      'Explain code',
      'Optimize',
      'Best practices',
      'Ask about this project…',
    ]) {
      expect(find.text(english), findsNothing, reason: english);
    }
    await disposeHarness(tester);
  });

  // The refresh button only exists in the compact header of the desktop
  // history pane.
  testWidgets('compact chat sheet header is Chinese', (tester) async {
    await _pump(tester, _sheet(compactChrome: true));

    expect(find.byTooltip('刷新聊天记录'), findsOneWidget);
    expect(find.byTooltip('Refresh History'), findsNothing);
    expect(find.text('对话'), findsOneWidget);
    expect(find.text('开始一次运行'), findsOneWidget);
    expect(find.text('Start a run'), findsNothing);
    await disposeHarness(tester);
  });

  testWidgets('chat sheet keeps its English copy in an English session', (
    tester,
  ) async {
    await _pump(tester, _sheet(), locale: const Locale('en'));

    expect(find.byTooltip('Full screen'), findsOneWidget);
    expect(find.byTooltip('Close'), findsOneWidget);
    expect(find.text('Explain code'), findsOneWidget);
    await disposeHarness(tester);
  });

  testWidgets('tool call summary counts in Chinese', (tester) async {
    await _pump(
      tester,
      Scaffold(
        body: ToolCallGroup(
          messages: [
            _toolMessage('a', 'lib/main.dart'),
            _toolMessage('b', 'lib/app.dart'),
          ],
        ),
      ),
    );

    expect(find.text('已完成 2 个工具调用'), findsOneWidget);
    expect(find.text('Completed 2 tools'), findsNothing);
    await disposeHarness(tester);
  });

  testWidgets('tool call summary uses the singular form for one tool', (
    tester,
  ) async {
    await _pump(
      tester,
      Scaffold(
        body: ToolCallGroup(messages: [_toolMessage('a', 'lib/main.dart')]),
      ),
      locale: const Locale('en'),
    );

    expect(find.text('Completed 1 tool'), findsOneWidget);
    await disposeHarness(tester);
  });

  const tabHeadings = <String, List<String>>{
    'storage': ['存储用量', 'Storage usage'],
    'payment': ['支付', 'Payments'],
    'deploy': ['发布流程', 'Release workflow'],
  };

  for (final entry in tabHeadings.entries) {
    testWidgets('project detail ${entry.key} tab heading is Chinese', (
      tester,
    ) async {
      await demoBackend(zh: true).run(() async {
        await _pump(
          tester,
          ProjectDetailScreen(projectId: kDemoProjectId, initialTab: entry.key),
        );
        await tester.pump(const Duration(seconds: 2));

        expect(find.text(entry.value[0]), findsWidgets);
        expect(find.text(entry.value[1]), findsNothing);
        await disposeHarness(tester);
      });
    });
  }
}
