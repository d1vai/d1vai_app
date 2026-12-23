import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/message.dart';
import '../../models/model_config.dart';
import '../../models/outbox.dart';
import '../../l10n/app_localizations.dart';
import '../../services/app_analytics_service.dart';
import '../../services/chat_service.dart';
import '../../utils/request_guard.dart';
import '../../services/d1vai_service.dart';
import '../../services/model_config_service.dart';
import '../../services/storage_service.dart';
import '../../services/workspace_service.dart';
import '../../utils/billing_errors.dart';
import '../plan/plan_limit_sheet.dart';
import '../../utils/error_utils.dart';
import '../../utils/message_parser.dart';
import '../../utils/project_file_links.dart';
import '../../utils/preview_url.dart';
import '../chat/chat_bottom_sheet.dart';
import '../chat/floating_chat_button.dart';
import '../chat/message_list.dart';
import '../chat/quick_actions.dart';
import '../insufficient_balance_dialog.dart';
import '../chat/project_chat/no_preview_available_view.dart';
import '../chat/project_chat/chat_engine_mode.dart';
import '../chat/project_chat/chat_model_load_state.dart';
import '../chat/project_chat/project_chat_code_tab.dart';
import '../chat/project_chat/project_chat_top_bar.dart';
import '../chat/project_chat/project_chat_web_view.dart';
import '../progress_widget.dart';
import '../snackbar_helper.dart';
import '../adaptive_modal.dart';

part '../chat/project_chat/project_chat_tab_logic.dart';
part '../chat/project_chat/project_chat_tab_state_base.dart';
part '../chat/project_chat/project_chat_tab_ui.dart';

class _PendingAppendItem {
  final ChatMessage message;
  final String? wsKey;
  final int delayMs;

  const _PendingAppendItem({
    required this.message,
    this.wsKey,
    this.delayMs = 0,
  });
}

/// 项目详情页 - Chat Tab
class ProjectChatTab extends StatefulWidget {
  final String projectId;
  final int? organizationId;
  final String? previewUrl;
  final String? initialSubTab;
  final String? initialLocalEntryPath;

  const ProjectChatTab({
    super.key,
    required this.projectId,
    this.organizationId,
    required this.previewUrl,
    this.initialSubTab,
    this.initialLocalEntryPath,
  });

  @override
  ProjectChatTabState createState() => ProjectChatTabState();
}

class ProjectChatTabState extends _ProjectChatTabStateBase
    with _ProjectChatTabLogic, _ProjectChatTabUI {}
