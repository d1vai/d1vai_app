import 'dart:convert';
import 'dart:ui' show Locale;

import 'package:d1vai_app/core/api_client.dart';
import 'package:d1vai_app/core/app_log.dart';
import 'package:d1vai_app/core/locale_bus.dart';
import 'package:d1vai_app/utils/avatar_seed.dart';
import 'package:d1vai_app/utils/error_utils.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response _restoreRequired() => http.Response(
  jsonEncode({
    'code': 503,
    'msg': 'Project files are unavailable on this node.',
    'data': {
      'error_code': 'workspace_restore_required',
      'message': 'Project files are unavailable on this node.',
      'retry_after_seconds': 5,
    },
  }),
  503,
  headers: {'content-type': 'application/json'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({'auth_token': 'test-token'});
    LocaleBus.set(const Locale('en'));
  });

  group('non-transient business errors', () {
    test('workspace_restore_required is not retried', () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls += 1;
        return _restoreRequired();
      });

      Object? error;
      try {
        await ApiClient(
          client: client,
        ).get<Map<String, dynamic>>('/api/projects/storage/p1/structure');
      } catch (e) {
        error = e;
      }

      expect(calls, 1);
      expect(error, isA<ApiClientException>());
      expect(
        (error as ApiClientException).errorCode,
        'workspace_restore_required',
      );
    });

    test('a plain 503 is still retried', () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls += 1;
        return http.Response('{"code":503,"msg":"busy"}', 503);
      });

      await expectLater(
        ApiClient(client: client).get<Object?>('/api/x', retries: 1),
        throwsA(isA<ApiClientException>()),
      );
      expect(calls, 2);
    });

    test('the user sees a friendly sentence, not the HTTP error', () async {
      final client = MockClient((request) async => _restoreRequired());
      Object? error;
      try {
        await ApiClient(client: client).get<Object?>('/api/x');
      } catch (e) {
        error = e;
      }

      final text = humanizeError(error!);
      expect(text, isNot(contains('HTTP Error')));
      expect(text, isNot(contains('503')));
      expect(text, contains('restored automatically'));
    });
  });

  group('release logging gate', () {
    late List<String> lines;
    late DebugPrintCallback previous;

    setUp(() {
      lines = <String>[];
      previous = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        if (message != null) lines.add(message);
      };
    });

    tearDown(() {
      debugPrint = previous;
      AppLog.verboseOverride = null;
    });

    test('without verbose logging nothing about payloads is printed', () async {
      AppLog.verboseOverride = false;
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode({'code': 400, 'msg': 'secret-response-text'}),
          400,
          headers: {'content-type': 'application/json'},
        );
      });

      await expectLater(
        ApiClient(client: client).post<Object?>('/api/user/profile', {
          'email': 'person@example.com',
        }, retries: 0),
        throwsA(isA<ApiClientException>()),
      );

      final output = lines.join('\n');
      expect(output, isNot(contains('person@example.com')));
      expect(output, isNot(contains('secret-response-text')));
      expect(output, isNot(contains('Request Body')));
      expect(output, isNot(contains('Response Body')));
      expect(output, isNot(contains('https://')));
      expect(lines, hasLength(1));
      expect(lines.single, contains('/api/user/profile failed: HTTP 400'));
    });

    test('successful requests print nothing', () async {
      AppLog.verboseOverride = false;
      final client = MockClient(
        (request) async => http.Response(
          '{"code":0,"msg":"success","data":{"email":"person@example.com"}}',
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      await ApiClient(client: client).get<Object?>('/api/user/me');

      expect(lines, isEmpty);
    });

    test('debug builds keep the detailed trace', () async {
      AppLog.verboseOverride = true;
      final client = MockClient(
        (request) async => http.Response(
          '{"code":0,"msg":"success","data":{}}',
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      await ApiClient(client: client).post<Object?>('/api/x', {'a': 1});

      expect(lines.join('\n'), contains('Request Body'));
    });
  });

  group('privateAvatarSeed', () {
    test('never contains the email and is stable per account', () {
      final seed = privateAvatarSeed('Person@Example.com');
      expect(seed, hasLength(16));
      expect(seed, matches(RegExp(r'^[0-9a-f]{16}$')));
      expect(seed, isNot(contains('person')));
      expect(seed, isNot(contains('example')));
      expect(privateAvatarSeed(' person@example.com '), seed);
      expect(privateAvatarSeed('other@example.com'), isNot(seed));
    });
  });
}
