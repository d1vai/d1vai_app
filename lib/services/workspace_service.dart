import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/api_client.dart';
import 'model_config_service.dart';

class WorkspaceStateInfo {
  final String? status;
  final String? ip;
  final int? port;

  const WorkspaceStateInfo({this.status, this.ip, this.port});

  factory WorkspaceStateInfo.fromJson(Map<String, dynamic> json) {
    final ip = json['ip'];
    final port = json['port'];
    return WorkspaceStateInfo(
      status: json['status']?.toString(),
      ip: ip is String ? ip : null,
      port: port is int
          ? port
          : port is num
          ? port.toInt()
          : null,
    );
  }

  bool get isReady =>
      (ip != null && ip!.isNotEmpty) && (port != null && port! > 0);
}

class WorkspaceConnection {
  final String ip;
  final int port;
  final String? rawStatus;

  const WorkspaceConnection({
    required this.ip,
    required this.port,
    this.rawStatus,
  });
}

enum WorkspacePhase {
  unknown,
  starting,
  ready,
  syncing,
  standby,
  archived,
  error,
}

abstract interface class WorkspaceReadinessService {
  void setScope({int? organizationId, String? projectId});
  Future<WorkspaceConnection> ensureWorkspaceReady({Duration? timeout});
}

WorkspacePhase normalizeWorkspacePhase(WorkspaceStateInfo? input) {
  if (input == null) return WorkspacePhase.unknown;
  if (input.isReady) return WorkspacePhase.ready;

  final raw = (input.status ?? '').trim();
  if (raw.isEmpty) return WorkspacePhase.unknown;
  final u = raw.toUpperCase();

  if (u == 'ACTIVE' || u == 'READY' || u == 'RUNNING') {
    return WorkspacePhase.ready;
  }
  if (u == 'SYNCING') return WorkspacePhase.syncing;
  if (u == 'STANDBY') return WorkspacePhase.standby;
  if (u == 'ARCHIVED') return WorkspacePhase.archived;
  if (u.contains('PENDING') || u.contains('START') || u.contains('CREAT')) {
    return WorkspacePhase.starting;
  }
  if (u.contains('FAIL') || u.contains('ERROR')) return WorkspacePhase.error;
  return WorkspacePhase.unknown;
}

class WorkspaceService implements WorkspaceReadinessService {
  final ApiClient _apiClient;
  int? _organizationId;
  String? _projectId;

  WorkspaceService({
    ApiClient? apiClient,
    int? organizationId,
    String? projectId,
  }) : _apiClient = apiClient ?? ApiClient(),
       _organizationId = organizationId,
       _projectId = _normalizeProjectId(projectId);

  static const _statusCacheMaxAge = Duration(milliseconds: 1500);
  static const _statusInflightDedupe = Duration(milliseconds: 800);
  static const _readyCacheMaxAge = Duration(seconds: 10);
  static const _defaultEnsureTimeout = Duration(minutes: 3);
  static const _modelSyncDedupe = Duration(seconds: 10);
  static const _discoverInflightDedupe = Duration(seconds: 8);

  Future<WorkspaceStateInfo>? _statusInFlight;
  DateTime? _statusInFlightAt;
  WorkspaceStateInfo? _lastStatus;
  DateTime? _lastStatusAt;
  Future<WorkspaceStateInfo>? _discoverInFlight;
  DateTime? _discoverInFlightAt;

  Future<WorkspaceConnection>? _ensureInFlight;
  WorkspaceConnection? _lastReady;
  DateTime? _lastReadyAt;
  String _lastModelSyncTarget = '';
  String _lastModelSyncModel = '';
  DateTime? _lastModelSyncAt;

  void setOrganization(int? organizationId) {
    setScope(organizationId: organizationId, projectId: _projectId);
  }

  void setProject(String? projectId) {
    setScope(organizationId: _organizationId, projectId: projectId);
  }

  @override
  void setScope({int? organizationId, String? projectId}) {
    final normalizedProjectId = _normalizeProjectId(projectId);
    if (_organizationId == organizationId &&
        _projectId == normalizedProjectId) {
      return;
    }
    _organizationId = organizationId;
    _projectId = normalizedProjectId;
    _statusInFlight = null;
    _lastStatus = null;
    _lastStatusAt = null;
    _discoverInFlight = null;
    _lastReady = null;
    _lastReadyAt = null;
  }

  Map<String, String> get _scopeQuery => <String, String>{
    if (_organizationId != null) 'organization_id': _organizationId.toString(),
    'project_id': ?_projectId,
  };

  Future<WorkspaceStateInfo> getWorkspaceStatus({
    bool bypassCache = false,
  }) async {
    final now = DateTime.now();
    if (!bypassCache && _lastStatus != null && _lastStatusAt != null) {
      if (now.difference(_lastStatusAt!) < _statusCacheMaxAge) {
        return _lastStatus!;
      }
    }

    if (_statusInFlight != null && _statusInFlightAt != null) {
      if (now.difference(_statusInFlightAt!) < _statusInflightDedupe) {
        return _statusInFlight!;
      }
    }

    _statusInFlightAt = now;
    _statusInFlight = () async {
      try {
        final data = await _apiClient.get<Map<String, dynamic>>(
          '/api/workspace/status',
          queryParams: {'keepalive': '1', ..._scopeQuery},
        );
        final st = WorkspaceStateInfo.fromJson(data);
        _lastStatus = st;
        _lastStatusAt = DateTime.now();
        return st;
      } finally {
        _statusInFlight = null;
      }
    }();

    return _statusInFlight!;
  }

  Future<WorkspaceStateInfo> discoverWorkspace() async {
    final now = DateTime.now();
    if (_discoverInFlight != null && _discoverInFlightAt != null) {
      if (now.difference(_discoverInFlightAt!) < _discoverInflightDedupe) {
        return _discoverInFlight!;
      }
    }

    _discoverInFlightAt = now;
    _discoverInFlight = () async {
      try {
        final data = await _apiClient.postWithQuery<Map<String, dynamic>>(
          '/api/workspace/discover',
          _scopeQuery,
          const <String, dynamic>{},
        );
        final st = WorkspaceStateInfo.fromJson(data);
        _lastStatus = st;
        _lastStatusAt = DateTime.now();
        return st;
      } finally {
        _discoverInFlight = null;
      }
    }();

    return _discoverInFlight!;
  }

  bool _isTransientError(Object err) {
    final s = err.toString();
    return s.contains('HTTP Error: 503') || s.contains('HTTP Error: 504');
  }

  Future<void> _syncCachedModelIfNeeded(WorkspaceConnection conn) async {
    String? cachedModel;
    try {
      final prefs = await SharedPreferences.getInstance();
      cachedModel = prefs.getString(ModelConfigService.cacheKey)?.trim();
    } catch (_) {
      return;
    }

    if (cachedModel == null || cachedModel.isEmpty) return;

    final target = '${conn.ip}:${conn.port}';
    final now = DateTime.now();
    final sameTarget = target == _lastModelSyncTarget;
    final sameModel = cachedModel == _lastModelSyncModel;
    final recentlySynced =
        _lastModelSyncAt != null &&
        now.difference(_lastModelSyncAt!) < _modelSyncDedupe;
    if (sameTarget && sameModel && recentlySynced) return;

    try {
      await _apiClient.put<Map<String, dynamic>>('/api/model-config', {
        'model': cachedModel,
      }, retries: 0);
      _lastModelSyncTarget = target;
      _lastModelSyncModel = cachedModel;
      _lastModelSyncAt = now;
    } catch (e) {
      debugPrint(
        '[workspace] failed to sync cached model after workspace ready: $e',
      );
    }
  }

  @override
  Future<WorkspaceConnection> ensureWorkspaceReady({Duration? timeout}) async {
    final now = DateTime.now();
    if (_lastReady != null && _lastReadyAt != null) {
      if (now.difference(_lastReadyAt!) < _readyCacheMaxAge) return _lastReady!;
    }
    if (_ensureInFlight != null) return _ensureInFlight!;

    _ensureInFlight = () async {
      final startedAt = DateTime.now();
      final timeoutDuration = timeout ?? _defaultEnsureTimeout;

      WorkspaceConnection? readyFrom(WorkspaceStateInfo st) {
        // Cloud workspaces behind the backend proxy (access_mode
        // "server_proxy") never report an ip/port, only a status such as
        // "ACTIVE". Requiring an address kept this loop polling until the
        // timeout even though the workspace was already running.
        if (normalizeWorkspacePhase(st) != WorkspacePhase.ready) return null;
        return WorkspaceConnection(
          ip: st.ip ?? '',
          port: st.port ?? 0,
          rawStatus: st.status,
        );
      }

      final first = await getWorkspaceStatus(bypassCache: true);
      final firstReady = readyFrom(first);
      if (firstReady != null) {
        _lastReady = firstReady;
        _lastReadyAt = DateTime.now();
        await _syncCachedModelIfNeeded(firstReady);
        return firstReady;
      }

      var discoverAttempted = false;
      while (true) {
        final elapsed = DateTime.now().difference(startedAt);
        if (elapsed > timeoutDuration) {
          throw Exception('Workspace warmup timed out');
        }

        if (!discoverAttempted) {
          discoverAttempted = true;
          try {
            final info = await discoverWorkspace();
            final r = readyFrom(info);
            if (r != null) {
              _lastReady = r;
              _lastReadyAt = DateTime.now();
              await _syncCachedModelIfNeeded(r);
              return r;
            }
          } catch (e) {
            if (!_isTransientError(e)) rethrow;
          }
        }

        final state = await getWorkspaceStatus(bypassCache: true);
        final r = readyFrom(state);
        if (r != null) {
          _lastReady = r;
          _lastReadyAt = DateTime.now();
          await _syncCachedModelIfNeeded(r);
          return r;
        }

        final delay = elapsed < const Duration(seconds: 30)
            ? const Duration(seconds: 3)
            : const Duration(seconds: 5);
        await Future<void>.delayed(delay);
      }
    }();

    try {
      return await _ensureInFlight!;
    } finally {
      _ensureInFlight = null;
    }
  }
}

String? _normalizeProjectId(String? value) {
  final normalized = value?.trim() ?? '';
  return normalized.isEmpty ? null : normalized;
}
