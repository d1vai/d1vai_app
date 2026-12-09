import 'package:flutter/widgets.dart';

import '../l10n/app_localizations.dart';
import '../models/analytics.dart';
import '../models/deployment.dart';
import '../models/env_var.dart';
import '../models/payment.dart';

/// Localized labels for values the models only describe in English.
///
/// The models have no [BuildContext], so the project detail tabs translate
/// the raw value here and fall back to the model's own label for anything
/// the backend adds later.

String localizedDeploymentEnvironment(
  BuildContext context,
  DeploymentHistory deployment,
) {
  switch (deployment.environment.toLowerCase()) {
    case 'dev':
    case 'preview':
      return context.tr('project_deploy_filter_preview', 'Preview');
    case 'prod':
    case 'production':
      return context.tr('project_deploy_filter_production', 'Production');
    default:
      if (deployment.environment.trim().isEmpty) {
        return context.tr('deployment_env_generic', 'Deployment');
      }
      return deployment.environmentLabel;
  }
}

String localizedDeploymentStatus(
  BuildContext context,
  DeploymentHistory deployment,
) {
  switch (deployment.status) {
    case 'success':
      return context.tr('deployment_status_success', 'Success');
    case 'pending':
      return context.tr('deployment_status_pending', 'Pending');
    case 'building':
      return context.tr('deployment_status_building', 'Building');
    case 'deploying':
      return context.tr('deployment_status_deploying', 'Deploying');
    case 'failed':
      return context.tr('deployment_status_failed', 'Failed');
    case 'cancelled':
      return context.tr('deployment_status_cancelled', 'Cancelled');
    default:
      return deployment.statusLabel;
  }
}

String localizedEnvVarEnvironment(BuildContext context, EnvVar envVar) {
  switch (envVar.environment) {
    case 'production':
      return context.tr('project_deploy_filter_production', 'Production');
    case 'preview':
      return context.tr('project_deploy_filter_preview', 'Preview');
    case 'development':
      return context.tr('project_database_env_development', 'Development');
    default:
      return context.tr('project_deploy_filter_all', 'All');
  }
}

String localizedTransactionStatus(BuildContext context, PaymentTransaction tx) {
  switch (tx.status.toLowerCase()) {
    case 'success':
    case 'succeeded':
    case 'paid':
      return context.tr('project_payment_tx_status_completed', 'Completed');
    case 'pending':
    case 'processing':
      return context.tr('project_payment_tx_status_pending', 'Pending');
    case 'failed':
    case 'cancelled':
    case 'refunded':
      return context.tr('project_payment_tx_status_failed', 'Failed');
    default:
      return tx.statusLabel;
  }
}

String localizedTimeRange(BuildContext context, TimeRange range) {
  return switch (range) {
    TimeRange.lastHour => context.tr(
      'project_analytics_last_hour',
      'Last Hour',
    ),
    TimeRange.last6Hours => context.tr(
      'project_analytics_last_6_hours',
      'Last 6 Hours',
    ),
    TimeRange.last24Hours => context.tr(
      'project_analytics_last_24_hours',
      'Last 24 Hours',
    ),
    TimeRange.last7Days => context.tr(
      'project_analytics_last_7_days',
      'Last 7 Days',
    ),
    TimeRange.last30Days => context.tr(
      'project_analytics_last_30_days',
      'Last 30 Days',
    ),
    TimeRange.last90Days => context.tr(
      'project_analytics_last_90_days',
      'Last 90 Days',
    ),
  };
}
