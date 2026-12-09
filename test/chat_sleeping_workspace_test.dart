// Regression: with the workspace asleep the chat composer stayed disabled on
// "Model is loading…" forever. Models were only fetched once the workspace
// reported ready, and readiness required an ip/port that cloud workspaces
// behind the backend proxy never return.
import 'dart:convert';

import 'package:d1vai_app/core/api_client.dart';
import 'package:d1vai_app/models/message.dart';
import 'package:d1vai_app/services/workspace_service.dart';
import 'package:d1vai_app/widgets/chat/chat_bottom_sheet.dart';
import 'package:d1vai_app/widgets/chat/message_input.dart';
import 'package:d1vai_app/widgets/chat/project_chat/chat_model_load_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('resolveChatModelLoadState', () {
    test('is ready once models are loaded, whatever the workspace does', () {
      expect(
        resolveChatModelLoadState(
          isLoadingModels: false,
          isSwitchingModel: false,
          hasLoadedModelConfig: true,
          modelConfigError: null,
        ),
        ChatModelLoadState.ready,
      );
    });

    test('reports a failure instead of loading forever', () {
      expect(
        resolveChatModelLoadState(
          isLoadingModels: false,
          isSwitchingModel: false,
          hasLoadedModelConfig: false,
          modelConfigError: 'HTTP Error: 500',
        ),
        ChatModelLoadState.failed,
      );
    });

    test('is loading while a fetch or switch is in flight', () {
      expect(
        resolveChatModelLoadState(
          isLoadingModels: true,
          isSwitchingModel: false,
          hasLoadedModelConfig: false,
          modelConfigError: 'stale error',
        ),
        ChatModelLoadState.loading,
      );
      expect(
        resolveChatModelLoadState(
          isLoadingModels: false,
          isSwitchingModel: true,
          hasLoadedModelConfig: true,
          modelConfigError: null,
        ),
        ChatModelLoadState.loading,
      );
    });
  });

  test(
    'ensureWorkspaceReady accepts a proxied ACTIVE workspace without ip/port',
    () async {
      SharedPreferences.setMockInitialValues({'auth_token': 'test-token'});
      var statusCalls = 0;
      final client = MockClient((request) async {
        if (request.url.path == '/api/workspace/status') statusCalls += 1;
        return http.Response(
          jsonEncode({
            'code': 0,
            'msg': 'success',
            'data': {
              'status': 'ACTIVE',
              'ip': null,
              'port': null,
              'access_mode': 'server_proxy',
              'workspace_ready': true,
            },
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final service = WorkspaceService(apiClient: ApiClient(client: client));

      final conn = await service
          .ensureWorkspaceReady(timeout: const Duration(seconds: 5))
          .timeout(const Duration(seconds: 2));

      expect(conn.rawStatus, 'ACTIVE');
      expect(statusCalls, 1);
    },
  );

  Widget sheet({
    required bool isModelLoading,
    bool modelLoadFailed = false,
    VoidCallback? onRetry,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: ChatBottomSheet(
          messages: const <ChatMessage>[],
          onSendMessage: (_) {},
          isModelReady: !isModelLoading && !modelLoadFailed,
          isModelLoading: isModelLoading,
          modelLoadFailed: modelLoadFailed,
          onRetryModelLoad: onRetry,
          selectedModelId: isModelLoading || modelLoadFailed ? '' : 'gpt',
          // A sleeping workspace only shows up in the banner now.
          bannerTitle: 'Workspace',
          bannerMessage: 'Sleeping until needed.',
        ),
      ),
    );
  }

  testWidgets('composer is enabled while the workspace sleeps', (tester) async {
    await tester.pumpWidget(sheet(isModelLoading: false));
    await tester.pump();

    expect(
      tester.widget<MessageInput>(find.byType(MessageInput)).isEnabled,
      isTrue,
    );
    expect(find.text('Model is loading…'), findsNothing);
  });

  testWidgets('a failed model load offers a retry', (tester) async {
    var retries = 0;
    await tester.pumpWidget(
      sheet(
        isModelLoading: false,
        modelLoadFailed: true,
        onRetry: () => retries += 1,
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('chat_model_load_error')), findsOneWidget);
    await tester.tap(find.text('Retry'));
    expect(retries, 1);
  });
}
