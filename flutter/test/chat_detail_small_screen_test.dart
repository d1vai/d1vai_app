import 'dart:io';

// Layout, tap-target and rebuild guards for the chat screen, the loaded
// project detail tabs and the Android login screen on a small phone
// (360x800) with large text (1.3x), in English and Chinese.
//
// The test font draws every glyph as a full square, which is wider than any
// real typeface: a layout that survives here has room to spare on a device.
import 'package:d1vai_app/models/membership.dart';
import 'package:d1vai_app/models/message.dart';
import 'package:d1vai_app/screens/chat_screen.dart';
import 'package:d1vai_app/screens/login_screen.dart';
import 'package:d1vai_app/screens/project_detail_screen.dart';
import 'package:d1vai_app/widgets/chat/message_bubble.dart';
import 'package:d1vai_app/widgets/chat/message_list.dart';
import 'package:d1vai_app/widgets/chat/project_chat/project_chat_top_bar.dart';
import 'package:d1vai_app/widgets/organization/workspace_switcher.dart';
import 'package:d1vai_app/widgets/plan/plan_limit_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes/app_fakes.dart';
import 'fakes/app_harness.dart';
import 'fakes/demo_backend.dart';
import 'fakes/fake_backend.dart';
import 'fakes/fake_chat_socket.dart';
import 'fakes/fake_webview_platform.dart';

const _phone = Size(360, 800);
const _largeText = 1.3;
const _chat = ChatScreen(projectId: kDemoProjectId);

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

/// Scrolls the tab's main vertical scrollable to its end so every lazily
/// built child is laid out at least once.
Future<void> _scrollThrough(WidgetTester tester) async {
  final vertical = find.byWidgetPredicate(
    (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
  );
  if (vertical.evaluate().isEmpty) return;
  final state = tester.state<ScrollableState>(vertical.first);
  for (var i = 0; i < 24; i++) {
    final position = state.position;
    if (position.pixels >= position.maxScrollExtent) break;
    position.jumpTo(
      (position.pixels + 600).clamp(0.0, position.maxScrollExtent),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void _expectTarget(WidgetTester tester, Finder target) {
  final size = tester.getSize(target);
  expect(size.height, greaterThanOrEqualTo(48), reason: '$target');
  expect(size.width, greaterThanOrEqualTo(48), reason: '$target');
}

ChatMessage _message(String id, String role, String text) {
  return ChatMessage(
    id: id,
    role: role,
    createdAt: DateTime.utc(2026, 12, 1, 9),
    contents: [TextMessageContent(text: text)],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(FakeInAppWebViewPlatform.install);
  setUp(debugResetPlanLimitSheetState);
  tearDown(FakeChatSocket.uninstall);

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final lang = locale.languageCode;
    final zh = lang == 'zh';

    Future<void> pump(
      WidgetTester tester,
      Widget child, {
      Membership? membership,
      bool signedIn = true,
      bool pushed = true,
    }) async {
      await pumpHarness(
        tester,
        child: child,
        membership: membership ?? Membership.demo(plan: PlanId.build),
        signedIn: signedIn,
        projects: fakeProjects(emoji: false),
        locale: locale,
        size: _phone,
        textScale: _largeText,
        platform: TargetPlatform.android,
        preferences: const {'auth_token': 'fake-session-token'},
        pushed: pushed,
      );
      await tester.pump(const Duration(seconds: 1));
    }

    group('360dp, 1.3x text, $lang', () {
      testWidgets('chat: conversation and composer', (tester) async {
        await demoBackend(zh: zh).run(() async {
          await pump(tester, _chat);

          // The model picker sits under the title, not beside it, where it
          // left the title about 40dp.
          final toolbar = tester.getRect(find.byType(NavigationToolbar).first);
          final selector = tester.getRect(
            find.byType(ProjectChatModelSelector),
          );
          expect(selector.top, greaterThanOrEqualTo(toolbar.bottom - 1));

          _expectTarget(tester, find.byKey(const ValueKey('chat-send-button')));
          _expectTarget(tester, find.byType(ProjectChatEngineModeSegment));
          for (final button in tester.widgetList<IconButton>(
            find.byType(IconButton),
          )) {
            expect(button.tooltip, isNotEmpty, reason: '${button.icon}');
          }

          await tester.enterText(
            find.byType(TextField),
            'line one\nline two\nline three\nline four\nline five\nline six',
          );
          await tester.pump(const Duration(milliseconds: 200));
          _expectTarget(
            tester,
            find.byKey(const ValueKey('clear_input_button')),
          );
          await disposeHarness(tester);
        });
      });

      testWidgets('chat: empty and loading', (tester) async {
        await demoBackend(history: const []).run(() async {
          await pump(tester, _chat);
          await disposeHarness(tester);
        });
      });

      testWidgets('chat: workspace hours used up (40302)', (tester) async {
        const failure = FakeFailure(40302, 'workspace hours limit reached');
        final backend = demoBackend(zh: zh, workspaceStatus: failure)
          ..post(
            '/api/projects/$kDemoProjectId/sessions/execute',
            (_) => failure,
          );
        await backend.run(() async {
          await pump(
            tester,
            _chat,
            membership: Membership.demo(projects: 4, workspaceHours: 3),
          );
          // The reason is on screen before the user tries to send.
          expect(
            find.byKey(const ValueKey('chat-plan-limit-banner')),
            findsOneWidget,
          );

          await tester.enterText(find.byType(TextField), 'continue');
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(find.byKey(const ValueKey('chat-send-button')));
          await tester.pump(const Duration(milliseconds: 600));
          expect(
            find.byKey(const ValueKey('plan-limit-sheet-workspace')),
            findsOneWidget,
          );

          // The message is not queued behind a workspace that cannot start,
          // and the status endpoint is not polled in a tight loop.
          final before = backend.requests
              .where((r) => r.contains('/api/workspace/status'))
              .length;
          await tester.pump(const Duration(seconds: 5));
          final after = backend.requests
              .where((r) => r.contains('/api/workspace/status'))
              .length;
          expect(after - before, lessThanOrEqualTo(2));
          expect(
            backend.requests.where((r) => r.contains('sessions/execute')),
            isEmpty,
          );
          await disposeHarness(tester);
        });
      });

      testWidgets('chat: project limit on send (40301)', (tester) async {
        final backend = demoBackend(zh: zh)
          ..post(
            '/api/projects/$kDemoProjectId/sessions/execute',
            (_) => const FakeFailure(40301, 'project limit reached'),
          );
        await backend.run(() async {
          await pump(
            tester,
            _chat,
            membership: Membership.demo(projects: 10, workspaceHours: 1),
          );
          await tester.enterText(find.byType(TextField), 'continue');
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(find.byKey(const ValueKey('chat-send-button')));
          for (var i = 0; i < 8; i++) {
            await tester.pump(const Duration(milliseconds: 300));
          }
          expect(
            find.byKey(const ValueKey('plan-limit-sheet-projects')),
            findsOneWidget,
          );
          await disposeHarness(tester);
        });
      });

      for (final tab in _detailTabs) {
        testWidgets('project detail: $tab', (tester) async {
          await demoBackend(zh: zh).run(() async {
            await pump(
              tester,
              ProjectDetailScreen(projectId: kDemoProjectId, initialTab: tab),
            );
            await tester.pump(const Duration(seconds: 2));
            await _scrollThrough(tester);
            await disposeHarness(tester);
          });
        });
      }

      testWidgets('project detail: file tools keep the tabs visible', (
        tester,
      ) async {
        await demoBackend(zh: zh).run(() async {
          await pump(
            tester,
            const ProjectDetailScreen(
              projectId: kDemoProjectId,
              initialTab: 'chat',
              initialChatTab: 'code',
            ),
          );
          await tester.pump(const Duration(seconds: 2));
          final bar = tester.getRect(find.byType(ProjectChatTopBar));
          final files = tester.getRect(find.byIcon(Icons.folder_open_outlined));
          expect(files.left, greaterThanOrEqualTo(bar.left));
          expect(files.right, lessThanOrEqualTo(bar.right));
          await disposeHarness(tester);
        });
      });

      testWidgets('login on Android', (tester) async {
        await FakeBackend().run(() async {
          await pump(
            tester,
            const LoginScreen(),
            signedIn: false,
            pushed: false,
          );
          // Every sign-in button is a full 48dp target, the Apple one
          // included (the package's own button is 44pt and clips its label).
          final apple = find.ancestor(
            of: find.byIcon(Icons.apple),
            // `OutlinedButton.icon` returns a private subclass on older Flutter
            // releases, so match by `is` rather than by exact type.
            matching: find.byWidgetPredicate((w) => w is OutlinedButton),
          );
          // The screen decides whether to offer Apple sign-in from the host OS
          // (`dart:io`), so the button only exists when the tests run on macOS.
          if (Platform.isMacOS || Platform.isIOS) {
            expect(apple, findsOneWidget);
            _expectTarget(tester, apple);
          } else {
            expect(find.byIcon(Icons.apple), findsNothing);
          }
          await disposeHarness(tester);
        });
      });
    });
  }

  testWidgets('workspace avatar button is a 48dp target', (tester) async {
    await pumpHarness(
      tester,
      child: const Scaffold(
        body: Center(child: WorkspaceSwitcher(avatarOnly: true)),
      ),
      size: _phone,
    );
    final size = tester.getSize(find.byType(InkWell).first);
    expect(size.width, greaterThanOrEqualTo(48));
    expect(size.height, greaterThanOrEqualTo(48));
    await disposeHarness(tester);
  });

  testWidgets('a streamed chunk rebuilds only the message it changes', (
    tester,
  ) async {
    final question = _message('m1', 'user', 'Add a search box');
    final first = _message('m2', 'assistant', 'Done. **Two** changes.');
    var streaming = _message('m3', 'assistant', 'I found');
    late StateSetter rebuild;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return MessageList(messages: [question, first, streaming]);
            },
          ),
        ),
      ),
    );
    await tester.pump();

    Map<String, MessageBubble> bubbles() => {
      for (final bubble in tester.widgetList<MessageBubble>(
        find.byType(MessageBubble),
      ))
        bubble.message.id: bubble,
    };

    final before = bubbles();
    expect(before.keys, containsAll(['m1', 'm2', 'm3']));

    rebuild(() {
      streaming = _message('m3', 'assistant', 'I found the client list');
    });
    await tester.pump();

    final after = bubbles();
    // Identical widgets are skipped by the framework: no markdown parsing
    // and no layout for the rows that did not change.
    expect(identical(after['m1'], before['m1']), isTrue);
    expect(identical(after['m2'], before['m2']), isTrue);
    expect(identical(after['m3'], before['m3']), isFalse);
    expect(
      find.textContaining('client list', findRichText: true),
      findsWidgets,
    );

    // Rows are keyed by message, so one keeps its element (and its state)
    // when a newer message shifts every index of the reversed list.
    final element = tester.element(find.byWidget(after['m1']!));
    rebuild(() {
      streaming = _message('m3', 'assistant', 'I found the client list.');
    });
    await tester.pump();
    final extra = _message('m4', 'user', 'Thanks');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              return MessageList(messages: [question, first, streaming, extra]);
            },
          ),
        ),
      ),
    );
    await tester.pump();
    expect(element.mounted, isTrue);
    expect(tester.element(find.byWidget(after['m1']!)), same(element));
  });
}
