import 'package:d1vai_app/models/balance.dart';
import 'package:d1vai_app/models/organization.dart';
import 'package:d1vai_app/models/package_info.dart';
import 'package:d1vai_app/models/payment.dart';
import 'package:d1vai_app/models/project.dart';
import 'package:d1vai_app/models/user.dart';
import 'package:d1vai_app/providers/auth_provider.dart';
import 'package:d1vai_app/providers/project_provider.dart';
import 'package:d1vai_app/services/organization_service.dart';
import 'package:d1vai_app/services/wallet_service.dart';

User fakeUser({String email = 'maker@example.com'}) {
  return User(
    id: 42,
    slug: 'maker',
    isAgent: false,
    picture: '',
    isOnboarded: true,
    isAdmin: false,
    isSuperAdmin: false,
    isCompany: false,
    companyName: '',
    companyWebsite: '',
    industry: '',
    inviteCode: 'MAKER1',
    referralCode: '',
    solWallet: '',
    suiWallet: '',
    evmWallet: '',
    sub: 'maker',
    email: email,
  );
}

/// Auth provider that reports a fixed user without touching the network.
class FakeAuthProvider extends AuthProvider {
  FakeAuthProvider([this._fakeUser]);

  final User? _fakeUser;

  @override
  User? get user => _fakeUser;

  @override
  bool get isAuthenticated => _fakeUser != null;

  @override
  bool get isLoading => false;
}

/// Project provider backed by an in-memory list.
class FakeProjectProvider extends ProjectProvider {
  FakeProjectProvider([
    List<UserProject> projects = const [],
    this.initialLoading = false,
  ]) : _fakeProjects = List<UserProject>.of(projects);

  final List<UserProject> _fakeProjects;
  final bool initialLoading;

  @override
  List<UserProject> get projects => _fakeProjects;

  @override
  List<UserProject> get filteredProjects {
    final q = searchQuery.trim().toLowerCase();
    if (q.isEmpty) return _fakeProjects;
    return _fakeProjects
        .where(
          (p) =>
              p.projectName.toLowerCase().contains(q) ||
              p.projectDescription.toLowerCase().contains(q),
        )
        .toList();
  }

  @override
  List<UserProject> get visibleProjects => filteredProjects;

  @override
  UserProject? getProjectById(String id) {
    for (final project in _fakeProjects) {
      if (project.id == id) return project;
    }
    return null;
  }

  @override
  bool get hasMore => false;

  @override
  bool get isLoading => false;

  @override
  bool get isInitialLoading => initialLoading;

  @override
  String? get error => null;

  @override
  int get totalProjects => _fakeProjects.length;

  @override
  Future<void> loadProjects({bool forceRefresh = false}) async {}

  @override
  Future<void> refresh() async {}

  @override
  Future<void> setOrganization(int? organizationId, {bool load = true}) async {}
}

class FakeOrganizationService extends OrganizationService {
  @override
  Future<OrganizationContextData> getContext() async {
    return const OrganizationContextData(
      personal: PersonalWorkspaceSummary(
        id: 42,
        slug: 'maker',
        name: 'Personal',
        picture: '',
        projectCount: 4,
      ),
      organizations: [],
    );
  }
}

List<UserProject> fakeProjects({bool emoji = true, bool preview = true}) {
  final withEmoji = emoji;
  UserProject project(
    String id,
    String name,
    String description, {
    String? emoji,
    List<String> tags = const [],
    String? prod,
    String updatedAt = '2026-12-08T09:30:00Z',
  }) {
    return UserProject(
      id: id,
      projectName: name,
      projectDescription: description,
      createdAt: '2026-11-01T08:00:00Z',
      updatedAt: updatedAt,
      userId: 42,
      projectPort: 3000,
      emoji: withEmoji ? emoji : null,
      tags: tags,
      latestPreviewUrl: preview ? 'https://$id.preview.example.com' : null,
      vercelProdDomain: prod,
      latestProdDeploymentUrl: prod == null ? null : 'https://$prod',
    );
  }

  return [
    project(
      'shop',
      'Ceramics Shop',
      'Online store with Stripe checkout and order emails.',
      emoji: '🏺',
      tags: const ['store', 'stripe'],
      prod: 'ceramics.example.com',
    ),
    project(
      'crm',
      'Studio CRM',
      'Client pipeline, invoices and a weekly digest.',
      emoji: '📇',
      tags: const ['internal'],
      updatedAt: '2026-12-06T17:10:00Z',
    ),
    project(
      'blog',
      'Travel Journal',
      'Markdown blog with photo galleries.',
      emoji: '🧭',
      prod: 'journal.example.com',
      updatedAt: '2026-12-02T11:00:00Z',
    ),
    project(
      'bot',
      'Support Bot',
      'Answers product questions from the docs.',
      emoji: '🤖',
      tags: const ['ai'],
      updatedAt: '2026-11-21T14:45:00Z',
    ),
  ];
}

PackageInfo _package(
  int id,
  String name,
  String group,
  String interval,
  int price,
  int credit, {
  String? tag,
}) {
  return PackageInfo(
    id: id,
    name: name,
    description: '',
    quota: 0,
    duration: interval == 'year' ? 365 : 30,
    price: price,
    interval: interval,
    intervalCount: 1,
    stripeCurrency: 'usd',
    creditCents: credit,
    catalogGroup: group,
    marketingTag: tag,
  );
}

/// Wallet API stub with the public plan catalog.
class FakeWalletService extends WalletService {
  FakeWalletService({
    this.balanceUsd = 23.5,
    this.subscription = SubscriptionState.none,
    this.orders = const [],
    this.packagesAvailable = true,
  });

  /// False simulates the package list failing to load.
  final bool packagesAvailable;

  final double balanceUsd;
  final SubscriptionState subscription;
  final List<PaymentTransaction> orders;
  int cancelCalls = 0;
  int resumeCalls = 0;

  @override
  Future<BalanceResponse> getBalance() async {
    return BalanceResponse(
      balanceExpiringUsd: 0,
      balanceNonExpiringUsd: balanceUsd,
      totalBalanceUsd: balanceUsd,
    );
  }

  @override
  Future<List<PackageInfo>> getPackages({bool publicOnly = false}) async {
    if (!packagesAvailable) throw Exception('packages unavailable');
    // credit_cents is granted once per billing period.
    return [
      _package(1, 'build-monthly', 'build', 'month', 1900, 1900),
      _package(2, 'build-yearly', 'build', 'year', 19000, 22800, tag: 'save'),
      _package(
        3,
        'launch-monthly',
        'launch',
        'month',
        4900,
        4900,
        tag: 'popular',
      ),
      _package(4, 'launch-yearly', 'launch', 'year', 49000, 58800, tag: 'save'),
    ];
  }

  @override
  Future<SubscriptionState> getSubscriptionState() async => subscription;

  @override
  Future<List<PaymentTransaction>> getTransactions({int limit = 50}) async {
    return orders;
  }

  @override
  Future<Map<String, dynamic>> cancelPlan() async {
    cancelCalls++;
    return const {};
  }

  @override
  Future<dynamic> resumePlan() async {
    resumeCalls++;
    return const {};
  }
}

List<PaymentTransaction> fakeOrders() {
  return [
    PaymentTransaction(
      id: 'ord_1002',
      productName: 'Build · Monthly',
      amount: 19,
      currency: 'usd',
      status: 'completed',
      createdAt: '2026-12-01T08:00:00Z',
    ),
    PaymentTransaction(
      id: 'ord_1001',
      productName: 'Wallet top-up',
      amount: 10,
      currency: 'usd',
      status: 'completed',
      createdAt: '2026-11-18T12:30:00Z',
    ),
  ];
}
