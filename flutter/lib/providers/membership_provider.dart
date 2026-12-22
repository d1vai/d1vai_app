import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/api_client.dart';
import '../core/plan_limit_bus.dart';
import '../models/membership.dart';

typedef MembershipFetcher = Future<Membership> Function();

/// Holds the signed-in user's plan, limits and usage.
///
/// * Shows the cached value immediately (per user) and revalidates.
/// * Loads after sign-in, clears on sign-out (see [bindUser]).
/// * Refreshes when a plan limit is hit anywhere ([PlanLimitBus]) and when
///   callers report a usage change ([refresh]) — e.g. after creating a
///   project or completing a purchase.
class MembershipProvider extends ChangeNotifier {
  MembershipProvider({MembershipFetcher? fetcher, ApiClient? apiClient})
    : _apiClient = apiClient,
      _fetcher = fetcher {
    _limitSub = PlanLimitBus.stream.listen((_) => _onPlanLimit());
  }

  static const String _cachePrefix = 'membership_cache_v1_';
  static const Duration _staleAfter = Duration(seconds: 60);

  /// Polling endpoints can answer 40302 every few seconds once the hours are
  /// used up; one usage refresh per burst is enough.
  static const Duration _limitRefreshInterval = Duration(seconds: 15);

  ApiClient? _apiClient;
  final MembershipFetcher? _fetcher;
  StreamSubscription<PlanLimitKind>? _limitSub;

  Membership? _membership;
  bool _isLoading = false;
  Object? _error;
  String? _userKey;
  DateTime? _fetchedAt;
  DateTime? _lastLimitRefreshAt;
  Future<void>? _inFlight;
  int _generation = 0;
  bool _disposed = false;

  Membership? get membership => _membership;
  bool get hasData => _membership != null;
  bool get isLoading => _isLoading;
  Object? get error => _error;

  /// True once a request finished (or cached data is available).
  bool get resolved => _membership != null || _error != null;

  PlanId get plan => _membership?.plan ?? PlanId.free;

  /// Fail open: unknown means "allowed"; the backend enforces for real.
  bool get canCreateProject => _membership?.canCreateProject ?? true;
  bool get canUseCloudWorkspace => _membership?.canUseCloudWorkspace ?? true;

  /// Called whenever the authenticated user changes. `null` signs out.
  void bindUser(String? userKey) {
    final next = (userKey ?? '').trim().isEmpty ? null : userKey!.trim();
    if (next == _userKey) return;
    _userKey = next;
    _generation++;
    _inFlight = null;
    _membership = null;
    _error = null;
    _fetchedAt = null;
    _lastLimitRefreshAt = null;
    _isLoading = false;
    // bindUser runs during a provider update; defer the notification.
    scheduleMicrotask(_safeNotify);
    if (next == null) return;
    unawaited(_restoreCacheThenLoad(next));
  }

  Future<void> _restoreCacheThenLoad(String userKey) async {
    final generation = _generation;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_cachePrefix$userKey');
      if (raw != null && raw.isNotEmpty && generation == _generation) {
        final decoded = jsonDecode(raw);
        if (decoded is Map && _membership == null) {
          _membership = Membership.fromJson(decoded.cast<String, dynamic>());
          _safeNotify();
        }
      }
    } catch (e) {
      debugPrint('Membership cache restore failed: $e');
    }
    if (generation != _generation) return;
    await refresh();
  }

  void _onPlanLimit() {
    final now = DateTime.now();
    final last = _lastLimitRefreshAt;
    if (last != null && now.difference(last) < _limitRefreshInterval) return;
    _lastLimitRefreshAt = now;
    unawaited(refresh());
  }

  /// Loads unless fresh data is already there.
  Future<void> ensureLoaded() async {
    if (_userKey == null) return;
    final fetchedAt = _fetchedAt;
    if (fetchedAt != null &&
        DateTime.now().difference(fetchedAt) < _staleAfter) {
      return;
    }
    await refresh();
  }

  /// Always re-fetches (de-duplicated while a request is in flight).
  Future<void> refresh() {
    if (_userKey == null) return Future<void>.value();
    final existing = _inFlight;
    if (existing != null) return existing;
    final future = _load();
    _inFlight = future;
    return future.whenComplete(() {
      if (identical(_inFlight, future)) _inFlight = null;
    });
  }

  Future<Membership> _fetch() {
    final fetcher = _fetcher;
    if (fetcher != null) return fetcher();
    final client = _apiClient ??= ApiClient();
    return client.get<Membership>(
      '/api/user/membership',
      fromJsonT: (json) =>
          Membership.fromJson((json as Map).cast<String, dynamic>()),
    );
  }

  Future<void> _load() async {
    final generation = _generation;
    final userKey = _userKey;
    _isLoading = true;
    _safeNotify();
    try {
      final next = await _fetch();
      if (generation != _generation) return;
      _membership = next;
      _error = null;
      _fetchedAt = DateTime.now();
      if (userKey != null) unawaited(_persist(userKey, next));
    } catch (e) {
      if (generation != _generation) return;
      // Keep showing the last known value; limits are enforced server-side.
      _error = e;
      debugPrint('Membership load failed: $e');
    } finally {
      if (generation == _generation) {
        _isLoading = false;
        _safeNotify();
      }
    }
  }

  Future<void> _persist(String userKey, Membership value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        '$_cachePrefix$userKey',
        jsonEncode(value.toJson()),
      );
    } catch (e) {
      debugPrint('Membership cache write failed: $e');
    }
  }

  /// Debug / test hook: inject a value without touching the network.
  @visibleForTesting
  void debugSetMembership(Membership? value) {
    _membership = value;
    _error = null;
    _fetchedAt = DateTime.now();
    _safeNotify();
  }

  void _safeNotify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _limitSub?.cancel();
    super.dispose();
  }
}
