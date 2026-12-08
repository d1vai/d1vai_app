import 'package:flutter/material.dart';

class PackageInfo {
  final int id;
  final String name;
  final String description;
  final int quota;
  final int duration;
  final int price;
  final String? interval;
  final int? intervalCount;
  final String stripeCurrency;
  final int creditCents;
  final String? iosProductId;
  final String? androidProductId;

  /// Plan tier this package belongs to: `build` / `launch`.
  final String? catalogGroup;

  /// Marketing marker: `popular` / `save`.
  final String? marketingTag;

  const PackageInfo({
    required this.id,
    required this.name,
    required this.description,
    required this.quota,
    required this.duration,
    required this.price,
    required this.interval,
    required this.intervalCount,
    required this.stripeCurrency,
    required this.creditCents,
    this.iosProductId,
    this.androidProductId,
    this.catalogGroup,
    this.marketingTag,
  });

  factory PackageInfo.fromJson(Map<String, dynamic> json) {
    return PackageInfo(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      quota: (json['quota'] as num?)?.toInt() ?? 0,
      duration: (json['duration'] as num?)?.toInt() ?? 0,
      price: (json['price'] as num?)?.toInt() ?? 0,
      interval: json['interval']?.toString(),
      intervalCount: (json['interval_count'] as num?)?.toInt(),
      stripeCurrency: (json['stripe_currency'] ?? 'usd').toString(),
      creditCents: (json['credit_cents'] as num?)?.toInt() ?? 0,
      iosProductId: json['ios_product_id']?.toString(),
      androidProductId: json['android_product_id']?.toString(),
      catalogGroup: json['catalog_group']?.toString(),
      marketingTag: json['marketing_tag']?.toString(),
    );
  }

  /// Plan tier resolved from `catalog_group`, falling back to the package
  /// name (`build-monthly`, `launch-yearly`, …).
  String get planGroup {
    final group = (catalogGroup ?? '').trim().toLowerCase();
    if (group.isNotEmpty) return group;
    final lower = name.trim().toLowerCase();
    if (lower.startsWith('launch')) return 'launch';
    if (lower.startsWith('build')) return 'build';
    return '';
  }

  bool get isSubscription => interval != null && interval!.isNotEmpty;

  bool get isMonthly => interval == 'month' && (intervalCount ?? 1) == 1;

  bool get isYearly => interval == 'year' && (intervalCount ?? 1) == 1;

  double get priceUsd => price / 100.0;

  String? productIdForPlatform(TargetPlatform platform) {
    switch (platform) {
      case TargetPlatform.iOS:
      case TargetPlatform.macOS:
        return iosProductId;
      case TargetPlatform.android:
        return androidProductId;
      default:
        return null;
    }
  }

  String get billingLabel {
    if (isYearly) return '/year';
    if (isMonthly) return '/month';
    if (!isSubscription) return 'one-time';
    final count = intervalCount ?? 1;
    return '/$count ${interval ?? 'period'}';
  }
}
