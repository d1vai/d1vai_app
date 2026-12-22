import '../core/api_client.dart';
import '../models/balance.dart';
import '../models/package_info.dart';
import '../models/payment.dart';

class WalletService {
  final ApiClient _apiClient;

  WalletService({ApiClient? apiClient}) : _apiClient = apiClient ?? ApiClient();

  /// 获取账户余额
  Future<BalanceResponse> getBalance() async {
    return _apiClient.get<BalanceResponse>(
      '/api/wallet/balances',
      fromJsonT: (json) => BalanceResponse.fromJson(json),
    );
  }

  /// 获取信用卡记录
  Future<List<CreditIssuance>> getCreditIssuances({
    int limit = 50,
    String? direction,
  }) async {
    final queryParams = <String, String>{'limit': limit.toString()};
    if (direction != null && direction.trim().isNotEmpty) {
      queryParams['direction'] = direction.trim();
    }
    final response = _apiClient.get<List<dynamic>>(
      '/api/wallet/credit-issuances',
      queryParams: queryParams,
    );

    // 将 List<dynamic> 转换为 List<CreditIssuance>
    final List<dynamic> data = await response;
    return data.map((item) => CreditIssuance.fromJson(item)).toList();
  }

  /// 初始化充值
  Future<Map<String, dynamic>> initiateTopup({
    required double amountUsd,
    required String successUrl,
    required String cancelUrl,
  }) async {
    return _apiClient.post<Map<String, dynamic>>('/api/wallet/topup/initiate', {
      'amount_usd': amountUsd,
      'success_url': successUrl,
      'cancel_url': cancelUrl,
    });
  }

  Future<Map<String, dynamic>> initiateTopupApp({
    required double amountUsd,
  }) async {
    return _apiClient.post<Map<String, dynamic>>('/api/wallet/topup/app', {
      'amount_usd': amountUsd,
    });
  }

  /// 创建订阅链接（用于购买定价计划）
  Future<Map<String, dynamic>> createSubscribeLink({
    String? stripePriceId,
    String? packageId,
    required String successUrl,
    required String cancelUrl,
  }) async {
    final Map<String, dynamic> body = {
      'success_url': successUrl,
      'cancel_url': cancelUrl,
    };

    if (stripePriceId != null) {
      body['stripe_price_id'] = stripePriceId;
    } else if (packageId != null) {
      body['package_id'] = packageId;
    } else {
      throw Exception('Either stripe_price_id or package_id must be provided');
    }

    return _apiClient.post<Map<String, dynamic>>('/api/wallet/subscribe', body);
  }

  Future<Map<String, dynamic>> subscribePlanApp({
    required String packageId,
  }) async {
    return _apiClient.post<Map<String, dynamic>>(
      '/api/package_order/subscribe-plan-app',
      {'package_id': packageId},
    );
  }

  Future<Map<String, dynamic>> confirmApplePurchase({
    required String packageId,
    required String productId,
    required String transactionId,
    String? verificationData,
    String? serverVerificationData,
    String? status,
  }) async {
    return _apiClient.post<Map<String, dynamic>>(
      '/api/package_order/apple-iap/confirm',
      {
        'package_id': packageId,
        'product_id': productId,
        'transaction_id': transactionId,
        if (verificationData != null && verificationData.isNotEmpty)
          'verification_data': verificationData,
        if (serverVerificationData != null && serverVerificationData.isNotEmpty)
          'server_verification_data': serverVerificationData,
        if (status != null && status.isNotEmpty) 'status': status,
      },
    );
  }

  Future<List<PackageInfo>> getPackages({bool publicOnly = false}) async {
    final List<dynamic> data = await _apiClient.get<List<dynamic>>(
      '/api/package_info/package_info',
      queryParams: publicOnly ? const {'public_only': 'true'} : null,
    );
    return data.map((item) {
      final json = (item as Map).cast<String, dynamic>();
      return PackageInfo.fromJson(json);
    }).toList();
  }

  /// Cancels the active subscription (it stays active until the end of the
  /// paid period).
  Future<Map<String, dynamic>> cancelPlan() async {
    return _apiClient.post<Map<String, dynamic>>(
      '/api/package_order/cancel-plan',
      const <String, dynamic>{},
    );
  }

  /// Resumes a subscription that was cancelled but has not expired yet.
  Future<dynamic> resumePlan() async {
    return _apiClient.post<dynamic>(
      '/api/package_order/resume-plan',
      const <String, dynamic>{},
    );
  }

  /// Whether the user has a subscription that can be cancelled / resumed,
  /// derived from the order list (same rule as the web client).
  Future<SubscriptionState> getSubscriptionState() async {
    final List<dynamic> data = await _apiClient.get<List<dynamic>>(
      '/api/package_order/my-orders',
      queryParams: const {'limit': '50', 'include_topups': 'false'},
    );
    return SubscriptionState.fromOrders(data);
  }

  /// 获取交易历史（对齐 Web 端订单记录）
  Future<List<PaymentTransaction>> getTransactions({int limit = 50}) async {
    // 对齐 d1vai Web：使用 `/api/package_order/my-orders` 作为用户购买记录接口
    // 包含套餐订单 + 充值（topup）两类记录
    final queryParams = <String, String>{
      'limit': limit.toString(),
      'include_topups': 'true',
    };

    final List<dynamic> data = await _apiClient.get<List<dynamic>>(
      '/api/package_order/my-orders',
      queryParams: queryParams,
    );

    // 将套餐订单 / 充值记录映射为统一的 PaymentTransaction 结构，方便 UI 复用
    return data.map((item) {
      final map = (item as Map).cast<String, dynamic>();

      final orderType = (map['order_type'] ?? 'package').toString();
      final packageName = (map['package_name'] ?? '') as String;

      // 后端返回的价格是整型分（cents）
      final priceRaw = map['package_price'];
      final priceNum = priceRaw is num ? priceRaw.toDouble() : 0.0;
      final amount = priceNum / 100.0;

      final currencyRaw = map['package_currency'];
      final currency = (currencyRaw is String && currencyRaw.isNotEmpty)
          ? currencyRaw.toUpperCase()
          : 'USD';

      final statusRaw = map['plan_status'];
      final status = statusRaw is String && statusRaw.isNotEmpty
          ? statusRaw
          : 'paid';

      final createdAt = map['created_at']?.toString();
      final updatedAt = map['updated_at']?.toString();

      // 构造一个符合 PaymentTransaction.fromJson 预期的中间结构
      final txJson = <String, dynamic>{
        'id': map['id']?.toString() ?? '',
        'product_id': map['package_info_id']?.toString(),
        'product_name': orderType == 'topup'
            ? 'Top-up'
            : (packageName.isEmpty ? null : packageName),
        'amount': amount,
        'currency': currency,
        'status': status,
        'customer_email': null,
        'created_at': createdAt ?? updatedAt,
        'completed_at': updatedAt,
        // 后端目前未暴露支付方式，这里统一标记为 stripe，主要用于 UI 展示
        'payment_method': 'stripe',
      };

      return PaymentTransaction.fromJson(txJson);
    }).toList();
  }
}

/// Subscription status derived from `/api/package_order/my-orders`.
class SubscriptionState {
  /// A live subscription exists and can be cancelled.
  final bool canCancel;

  /// The latest subscription was cancelled (can be resumed while the paid
  /// period is still running).
  final bool canResume;
  final String? packageName;

  const SubscriptionState({
    required this.canCancel,
    required this.canResume,
    this.packageName,
  });

  static const SubscriptionState none = SubscriptionState(
    canCancel: false,
    canResume: false,
  );

  static const Set<String> _endedStatuses = {
    'cancelled',
    'canceled',
    'failed',
    'refunded',
  };

  factory SubscriptionState.fromOrders(List<dynamic> orders) {
    final subscriptions = orders
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .where((o) {
          if ((o['order_type'] ?? 'package').toString() == 'topup') {
            return false;
          }
          final subscriptionId = (o['subscription_id'] ?? '').toString();
          final interval = (o['package_interval'] ?? '').toString();
          return subscriptionId.isNotEmpty && interval.isNotEmpty;
        })
        .toList();
    if (subscriptions.isEmpty) return none;

    String statusOf(Map<String, dynamic> o) =>
        (o['plan_status'] ?? '').toString().trim().toLowerCase();

    for (final order in subscriptions) {
      if (!_endedStatuses.contains(statusOf(order))) {
        return SubscriptionState(
          canCancel: true,
          canResume: false,
          packageName: order['package_name']?.toString(),
        );
      }
    }
    final latest = subscriptions.first;
    final status = statusOf(latest);
    return SubscriptionState(
      canCancel: false,
      canResume: status == 'cancelled' || status == 'canceled',
      packageName: latest['package_name']?.toString(),
    );
  }
}
