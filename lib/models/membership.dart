/// Plan tiers and entitlements.
///
/// Source of truth for a signed-in user is `GET /api/user/membership`.
/// [PlanCatalog] only carries the static description used by the plan cards
/// (which must also render before the membership request resolves).
library;

enum PlanId { free, build, launch }

PlanId planIdFromString(String? raw) {
  switch ((raw ?? '').trim().toLowerCase()) {
    case 'build':
      return PlanId.build;
    case 'launch':
      return PlanId.launch;
    default:
      return PlanId.free;
  }
}

extension PlanIdX on PlanId {
  String get wireName => name;

  /// Brand names are not translated.
  String get displayName {
    switch (this) {
      case PlanId.free:
        return 'Free';
      case PlanId.build:
        return 'Build';
      case PlanId.launch:
        return 'Launch';
    }
  }

  int get rank => index;
}

/// Where the current plan comes from.
enum MembershipSource { free, subscription, grant }

MembershipSource membershipSourceFromString(String? raw) {
  switch ((raw ?? '').trim().toLowerCase()) {
    case 'subscription':
      return MembershipSource.subscription;
    case 'grant':
      return MembershipSource.grant;
    default:
      return MembershipSource.free;
  }
}

enum UsageLevel { ok, warn, full }

/// Usage reaches this ratio -> "almost used up" (amber).
const double kUsageWarnRatio = 0.85;

/// Business error codes returned as HTTP 200 + `{code, msg}`.
const int kProjectLimitErrorCode = 40301;
const int kWorkspaceHoursLimitErrorCode = 40302;

class UsageMeter {
  final double used;

  /// `null` means unlimited.
  final double? limit;

  const UsageMeter({required this.used, required this.limit});

  bool get unlimited => limit == null;

  double get ratio {
    final l = limit;
    if (l == null) return 0;
    if (l <= 0) return 1;
    return used / l;
  }

  /// Clamped to 0..1 for progress indicators.
  double get progress => ratio.clamp(0.0, 1.0).toDouble();

  int get percent => (progress * 100).round();

  double? get remaining {
    final l = limit;
    if (l == null) return null;
    final r = l - used;
    return r < 0 ? 0 : r;
  }

  UsageLevel get level {
    if (unlimited) return UsageLevel.ok;
    final r = ratio;
    if (r >= 1) return UsageLevel.full;
    if (r >= kUsageWarnRatio) return UsageLevel.warn;
    return UsageLevel.ok;
  }
}

class PlanCatalogEntry {
  final PlanId id;
  final int maxProjects;

  /// `null` means unlimited.
  final int? workspaceHoursPerMonth;

  /// The hour allowance is a limited-time offer and may change later.
  final bool workspaceHoursLimitedTime;
  final String workspaceProfile;
  final int workspaceStorageGib;
  final bool customDomain;
  final bool prioritySupport;

  /// Fallback prices (cents) used when the package list is unavailable.
  final int monthlyPriceCents;
  final int yearlyPriceCents;

  /// Wallet credit included every month (cents).
  final int monthlyCreditCents;

  const PlanCatalogEntry({
    required this.id,
    required this.maxProjects,
    required this.workspaceHoursPerMonth,
    required this.workspaceHoursLimitedTime,
    required this.workspaceProfile,
    required this.workspaceStorageGib,
    required this.customDomain,
    required this.prioritySupport,
    required this.monthlyPriceCents,
    required this.yearlyPriceCents,
    required this.monthlyCreditCents,
  });
}

class PlanCatalog {
  PlanCatalog._();

  static const PlanCatalogEntry free = PlanCatalogEntry(
    id: PlanId.free,
    maxProjects: 10,
    workspaceHoursPerMonth: 3,
    workspaceHoursLimitedTime: true,
    workspaceProfile: 'basic',
    workspaceStorageGib: 5,
    customDomain: false,
    prioritySupport: false,
    monthlyPriceCents: 0,
    yearlyPriceCents: 0,
    monthlyCreditCents: 0,
  );

  static const PlanCatalogEntry build = PlanCatalogEntry(
    id: PlanId.build,
    maxProjects: 200,
    workspaceHoursPerMonth: 50,
    workspaceHoursLimitedTime: true,
    workspaceProfile: 'standard',
    workspaceStorageGib: 15,
    customDomain: true,
    prioritySupport: false,
    monthlyPriceCents: 1900,
    yearlyPriceCents: 19000,
    monthlyCreditCents: 2000,
  );

  static const PlanCatalogEntry launch = PlanCatalogEntry(
    id: PlanId.launch,
    maxProjects: 2000,
    workspaceHoursPerMonth: null,
    workspaceHoursLimitedTime: false,
    workspaceProfile: 'performance',
    workspaceStorageGib: 50,
    customDomain: true,
    prioritySupport: true,
    monthlyPriceCents: 4900,
    yearlyPriceCents: 49000,
    monthlyCreditCents: 6000,
  );

  static const List<PlanCatalogEntry> all = [free, build, launch];

  static PlanCatalogEntry of(PlanId id) {
    switch (id) {
      case PlanId.free:
        return free;
      case PlanId.build:
        return build;
      case PlanId.launch:
        return launch;
    }
  }
}

class MembershipLimits {
  final int? maxProjects;

  /// `null` means unlimited.
  final int? workspaceSecondsPerMonth;
  final String workspaceProfile;
  final int? workspaceStorageGib;

  const MembershipLimits({
    required this.maxProjects,
    required this.workspaceSecondsPerMonth,
    required this.workspaceProfile,
    required this.workspaceStorageGib,
  });

  Map<String, dynamic> toJson() => {
    'max_projects': maxProjects,
    'workspace_seconds_per_month': workspaceSecondsPerMonth,
    'workspace_profile': workspaceProfile,
    'workspace_storage_gib': workspaceStorageGib,
  };
}

class MembershipUsage {
  final int projects;
  final int workspaceSeconds;
  final DateTime? periodStart;
  final DateTime? periodEnd;

  const MembershipUsage({
    required this.projects,
    required this.workspaceSeconds,
    required this.periodStart,
    required this.periodEnd,
  });

  Map<String, dynamic> toJson() => {
    'projects': projects,
    'workspace_seconds': workspaceSeconds,
    'period_start': periodStart?.toIso8601String(),
    'period_end': periodEnd?.toIso8601String(),
  };
}

class Membership {
  final bool isMember;
  final PlanId plan;
  final MembershipSource source;
  final DateTime? expiresAt;

  /// When false the backend does not enforce limits yet (usage still shown).
  final bool enforced;
  final MembershipLimits limits;
  final MembershipUsage usage;
  final bool canCreateProject;
  final bool canUseCloudWorkspace;

  const Membership({
    required this.isMember,
    required this.plan,
    required this.source,
    required this.expiresAt,
    required this.enforced,
    required this.limits,
    required this.usage,
    required this.canCreateProject,
    required this.canUseCloudWorkspace,
  });

  static int? _int(dynamic v) {
    if (v == null) return null;
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return num.tryParse(v.trim())?.toInt();
    return null;
  }

  static bool _bool(dynamic v, {required bool fallback}) {
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v is String) {
      final s = v.trim().toLowerCase();
      if (s == 'true' || s == '1') return true;
      if (s == 'false' || s == '0') return false;
    }
    return fallback;
  }

  static DateTime? _date(dynamic v) {
    if (v == null) return null;
    final s = v.toString().trim();
    if (s.isEmpty) return null;
    return DateTime.tryParse(s);
  }

  /// Tolerant parser: missing fields fall back to the static catalog and to
  /// "allowed" (fail open — the backend is the one that really enforces).
  factory Membership.fromJson(Map<String, dynamic> json) {
    final plan = planIdFromString(json['plan']?.toString());
    final catalog = PlanCatalog.of(plan);
    final limitsRaw = json['limits'];
    final limitsJson = limitsRaw is Map
        ? limitsRaw.cast<String, dynamic>()
        : const <String, dynamic>{};
    final usageRaw = json['usage'];
    final usageJson = usageRaw is Map
        ? usageRaw.cast<String, dynamic>()
        : const <String, dynamic>{};

    // `workspace_seconds_per_month: null` is meaningful (unlimited), so only
    // fall back to the catalog when the key is absent altogether.
    final int? workspaceSeconds =
        limitsJson.containsKey('workspace_seconds_per_month')
        ? _int(limitsJson['workspace_seconds_per_month'])
        : (catalog.workspaceHoursPerMonth == null
              ? null
              : catalog.workspaceHoursPerMonth! * 3600);

    final profile = (limitsJson['workspace_profile'] ?? '').toString().trim();

    return Membership(
      isMember: _bool(json['is_member'], fallback: plan != PlanId.free),
      plan: plan,
      source: membershipSourceFromString(json['source']?.toString()),
      expiresAt: _date(json['expires_at']),
      enforced: _bool(json['enforced'], fallback: false),
      limits: MembershipLimits(
        maxProjects: _int(limitsJson['max_projects']) ?? catalog.maxProjects,
        workspaceSecondsPerMonth: workspaceSeconds,
        workspaceProfile: profile.isEmpty ? catalog.workspaceProfile : profile,
        workspaceStorageGib:
            _int(limitsJson['workspace_storage_gib']) ??
            catalog.workspaceStorageGib,
      ),
      usage: MembershipUsage(
        projects: _int(usageJson['projects']) ?? 0,
        workspaceSeconds: _int(usageJson['workspace_seconds']) ?? 0,
        periodStart: _date(usageJson['period_start']),
        periodEnd: _date(usageJson['period_end']),
      ),
      canCreateProject: _bool(json['can_create_project'], fallback: true),
      canUseCloudWorkspace: _bool(
        json['can_use_cloud_workspace'],
        fallback: true,
      ),
    );
  }

  Map<String, dynamic> toJson() => {
    'is_member': isMember,
    'plan': plan.wireName,
    'source': source.name,
    'expires_at': expiresAt?.toIso8601String(),
    'enforced': enforced,
    'limits': limits.toJson(),
    'usage': usage.toJson(),
    'can_create_project': canCreateProject,
    'can_use_cloud_workspace': canUseCloudWorkspace,
  };

  PlanCatalogEntry get catalog => PlanCatalog.of(plan);

  UsageMeter get projectsMeter => UsageMeter(
    used: usage.projects.toDouble(),
    limit: limits.maxProjects?.toDouble(),
  );

  /// In hours.
  UsageMeter get workspaceMeter => UsageMeter(
    used: usage.workspaceSeconds / 3600.0,
    limit: limits.workspaceSecondsPerMonth == null
        ? null
        : limits.workspaceSecondsPerMonth! / 3600.0,
  );

  bool get workspaceUnlimited => limits.workspaceSecondsPerMonth == null;

  /// Free / Build hour allowances are limited-time offers.
  bool get workspaceHoursLimitedTime =>
      !workspaceUnlimited && catalog.workspaceHoursLimitedTime;

  bool get isGrant => source == MembershipSource.grant;
  bool get isSubscription => source == MembershipSource.subscription;

  /// Demo data for debug-only screenshots; never used in release builds.
  factory Membership.demo({
    PlanId plan = PlanId.free,
    int projects = 9,
    double workspaceHours = 2.6,
    MembershipSource? source,
    DateTime? expiresAt,
  }) {
    final catalog = PlanCatalog.of(plan);
    final limitSeconds = catalog.workspaceHoursPerMonth == null
        ? null
        : catalog.workspaceHoursPerMonth! * 3600;
    final usedSeconds = (workspaceHours * 3600).round();
    return Membership(
      isMember: plan != PlanId.free,
      plan: plan,
      source:
          source ??
          (plan == PlanId.free
              ? MembershipSource.free
              : MembershipSource.subscription),
      expiresAt: expiresAt,
      enforced: true,
      limits: MembershipLimits(
        maxProjects: catalog.maxProjects,
        workspaceSecondsPerMonth: limitSeconds,
        workspaceProfile: catalog.workspaceProfile,
        workspaceStorageGib: catalog.workspaceStorageGib,
      ),
      usage: MembershipUsage(
        projects: projects,
        workspaceSeconds: usedSeconds,
        periodStart: DateTime.utc(2026, 12, 1),
        periodEnd: DateTime.utc(2027, 1, 1),
      ),
      canCreateProject: projects < catalog.maxProjects,
      canUseCloudWorkspace: limitSeconds == null || usedSeconds < limitSeconds,
    );
  }
}
