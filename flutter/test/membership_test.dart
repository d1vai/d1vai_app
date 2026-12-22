import 'dart:convert';

import 'package:d1vai_app/core/api_client.dart';
import 'package:d1vai_app/core/plan_limit_bus.dart';
import 'package:d1vai_app/models/membership.dart';
import 'package:d1vai_app/providers/membership_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _payload({
  String plan = 'build',
  String source = 'subscription',
  int projects = 12,
  int workspaceSeconds = 3600,
  Object? workspaceLimit = 180000,
}) {
  return {
    'is_member': plan != 'free',
    'plan': plan,
    'source': source,
    'expires_at': '2027-01-01T00:00:00Z',
    'enforced': true,
    'limits': {
      'max_projects': 200,
      'workspace_seconds_per_month': workspaceLimit,
      'workspace_profile': 'standard',
      'workspace_storage_gib': 15,
    },
    'usage': {
      'projects': projects,
      'workspace_seconds': workspaceSeconds,
      'period_start': '2026-12-01T00:00:00Z',
      'period_end': '2027-01-01T00:00:00Z',
    },
    'can_create_project': true,
    'can_use_cloud_workspace': true,
  };
}

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Membership model', () {
    test('parses the membership payload', () {
      final m = Membership.fromJson(_payload());

      expect(m.plan, PlanId.build);
      expect(m.isMember, isTrue);
      expect(m.source, MembershipSource.subscription);
      expect(m.expiresAt, DateTime.utc(2027, 1, 1));
      expect(m.limits.maxProjects, 200);
      expect(m.limits.workspaceProfile, 'standard');
      expect(m.limits.workspaceStorageGib, 15);
      expect(m.projectsMeter.used, 12);
      expect(m.projectsMeter.limit, 200);
      expect(m.workspaceMeter.used, 1);
      expect(m.workspaceMeter.limit, 50);
      expect(m.workspaceUnlimited, isFalse);
      expect(m.usage.periodEnd, DateTime.utc(2027, 1, 1));
    });

    test('null workspace limit means unlimited', () {
      final m = Membership.fromJson(
        _payload(plan: 'launch', workspaceLimit: null),
      );

      expect(m.plan, PlanId.launch);
      expect(m.workspaceUnlimited, isTrue);
      expect(m.workspaceMeter.unlimited, isTrue);
      expect(m.workspaceMeter.level, UsageLevel.ok);
    });

    test('grant source is recognised', () {
      final m = Membership.fromJson(_payload(source: 'grant'));
      expect(m.isGrant, isTrue);
      expect(m.isSubscription, isFalse);
    });

    test('tolerates missing sections', () {
      final m = Membership.fromJson(const {'plan': 'free'});

      expect(m.plan, PlanId.free);
      expect(m.isMember, isFalse);
      expect(m.limits.maxProjects, 10);
      expect(m.workspaceMeter.limit, 3);
      expect(m.canCreateProject, isTrue);
    });

    test('survives a JSON round trip', () {
      final m = Membership.fromJson(_payload());
      final again = Membership.fromJson(
        (jsonDecode(jsonEncode(m.toJson())) as Map).cast<String, dynamic>(),
      );

      expect(again.plan, m.plan);
      expect(again.source, m.source);
      expect(again.expiresAt, m.expiresAt);
      expect(again.limits.workspaceSecondsPerMonth, 180000);
      expect(again.usage.projects, 12);
    });

    test('usage levels: amber from 85%, red when full', () {
      expect(const UsageMeter(used: 8, limit: 10).level, UsageLevel.ok);
      expect(const UsageMeter(used: 8.5, limit: 10).level, UsageLevel.warn);
      expect(const UsageMeter(used: 10, limit: 10).level, UsageLevel.full);
      expect(const UsageMeter(used: 14, limit: 10).progress, 1);
      expect(const UsageMeter(used: 99, limit: null).level, UsageLevel.ok);
    });

    test('catalog matches the published tiers', () {
      expect(PlanCatalog.free.maxProjects, 10);
      expect(PlanCatalog.build.maxProjects, 200);
      expect(PlanCatalog.launch.maxProjects, 2000);
      expect(PlanCatalog.free.workspaceHoursPerMonth, 3);
      expect(PlanCatalog.build.workspaceHoursPerMonth, 50);
      expect(PlanCatalog.launch.workspaceHoursPerMonth, isNull);
      expect(PlanCatalog.build.monthlyPriceCents, 1900);
      expect(PlanCatalog.build.yearlyPriceCents, 19000);
      expect(PlanCatalog.free.workspaceProfile, 'basic');
      expect(PlanCatalog.build.workspaceProfile, 'standard');
      expect(PlanCatalog.launch.workspaceProfile, 'performance');
      expect(PlanCatalog.free.workspaceStorageGib, 5);
      expect(PlanCatalog.build.workspaceStorageGib, 15);
      expect(PlanCatalog.launch.workspaceStorageGib, 50);
      expect(PlanCatalog.launch.monthlyPriceCents, 4900);
      expect(PlanCatalog.launch.yearlyPriceCents, 49000);
    });
  });

  group('MembershipProvider', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('loads after sign-in, caches per user, clears on sign-out', () async {
      var calls = 0;
      final provider = MembershipProvider(
        fetcher: () async {
          calls++;
          return Membership.fromJson(_payload());
        },
      );
      addTearDown(provider.dispose);

      expect(provider.plan, PlanId.free);
      expect(provider.canCreateProject, isTrue);

      provider.bindUser('7');
      await pumpEventQueue();

      expect(calls, 1);
      expect(provider.plan, PlanId.build);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('membership_cache_v1_7'), contains('"build"'));

      provider.bindUser(null);
      await pumpEventQueue();

      expect(provider.membership, isNull);
      expect(provider.plan, PlanId.free);
    });

    test('shows the cached value when the request fails', () async {
      SharedPreferences.setMockInitialValues({
        'membership_cache_v1_7': jsonEncode(
          Membership.fromJson(_payload(plan: 'launch')).toJson(),
        ),
      });
      final provider = MembershipProvider(
        fetcher: () async => throw const ApiClientException('offline'),
      );
      addTearDown(provider.dispose);

      provider.bindUser('7');
      await pumpEventQueue();

      expect(provider.plan, PlanId.launch);
      expect(provider.error, isNotNull);
    });

    test('refreshes when a plan limit is hit', () async {
      var calls = 0;
      final provider = MembershipProvider(
        fetcher: () async {
          calls++;
          return Membership.fromJson(_payload(projects: 10 + calls));
        },
      );
      addTearDown(provider.dispose);

      provider.bindUser('7');
      await pumpEventQueue();
      expect(calls, 1);

      PlanLimitBus.trigger(PlanLimitKind.projects);
      await pumpEventQueue();

      expect(calls, 2);
      expect(provider.membership!.usage.projects, 12);
    });

    test('a burst of plan-limit errors refreshes usage once', () async {
      var calls = 0;
      final provider = MembershipProvider(
        fetcher: () async {
          calls++;
          return Membership.fromJson(_payload());
        },
      );
      addTearDown(provider.dispose);

      provider.bindUser('7');
      await pumpEventQueue();
      expect(calls, 1);

      // Workspace status polling keeps answering 40302 once hours run out.
      for (var i = 0; i < 5; i++) {
        PlanLimitBus.trigger(PlanLimitKind.workspace);
        await pumpEventQueue();
      }
      expect(calls, 2);

      // An explicit refresh (pull to refresh, the limit sheet) still goes out.
      await provider.refresh();
      expect(calls, 3);
    });

    test('concurrent refreshes share one request', () async {
      var calls = 0;
      final provider = MembershipProvider(
        fetcher: () async {
          calls++;
          await Future<void>.delayed(const Duration(milliseconds: 10));
          return Membership.fromJson(_payload());
        },
      );
      addTearDown(provider.dispose);

      provider.bindUser('7');
      await Future.wait([provider.refresh(), provider.refresh()]);
      await pumpEventQueue();

      expect(calls, 1);
    });
  });

  group('ApiClient plan limits', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    Future<Object?> errorFor(int code, String msg) async {
      final api = ApiClient(
        client: MockClient(
          (_) async => _json({'code': code, 'msg': msg, 'data': null}),
        ),
      );
      try {
        await api.post<dynamic>('/api/projects', const {});
      } catch (e) {
        return e;
      }
      return null;
    }

    test('40301 becomes a project PlanLimitException', () async {
      final seen = <PlanLimitKind>[];
      final sub = PlanLimitBus.stream.listen(seen.add);
      addTearDown(sub.cancel);

      final error = await errorFor(40301, 'project limit reached');
      await pumpEventQueue();

      expect(error, isA<PlanLimitException>());
      final limit = error! as PlanLimitException;
      expect(limit.kind, PlanLimitKind.projects);
      expect(limit.code, 40301);
      expect(limit.backendMessage, 'project limit reached');
      expect(limit, isA<ApiClientException>());
      expect(PlanLimitException.kindOf(error), PlanLimitKind.projects);
      expect(seen, [PlanLimitKind.projects]);
    });

    test('40302 becomes a workspace PlanLimitException', () async {
      final error = await errorFor(40302, 'workspace hours used up');

      expect(error, isA<PlanLimitException>());
      expect((error! as PlanLimitException).kind, PlanLimitKind.workspace);
    });

    test('other business errors stay plain ApiClientException', () async {
      final error = await errorFor(40001, 'bad request');

      expect(error, isA<ApiClientException>());
      expect(error, isNot(isA<PlanLimitException>()));
      expect(PlanLimitException.kindOf(error), isNull);
    });

    test('membership endpoint parses through the client', () async {
      final api = ApiClient(
        client: MockClient((request) async {
          expect(request.url.path, '/api/user/membership');
          return _json({'code': 0, 'msg': 'ok', 'data': _payload()});
        }),
      );
      final provider = MembershipProvider(apiClient: api);
      addTearDown(provider.dispose);

      provider.bindUser('7');
      await pumpEventQueue();

      expect(provider.plan, PlanId.build);
    });
  });
}
