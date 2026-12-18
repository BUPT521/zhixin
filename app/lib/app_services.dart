import 'dart:typed_data';

import '../ai/ai_chat_service.dart';
import '../application/account_service.dart';
import '../application/active_report_service.dart';
import '../application/cloud_backup_service.dart';
import '../application/continue_service.dart';
import '../application/context_service.dart';
import '../application/discussion_service.dart';
import '../application/embedding_settings.dart';
import '../application/feedback_service.dart';
import '../application/focus_timer.dart';
import '../application/learning_service.dart';
import '../application/material_service.dart';
import '../application/memory_service.dart';
import '../application/persona_catalog.dart';
import '../application/plan_service.dart';
import '../application/search_index_service.dart';
import '../application/search_service.dart';
import '../application/settings_service.dart';
import '../application/study_log_service.dart';
import '../application/sync_service.dart';
import '../application/trash_service.dart';
import '../application/undo_service.dart';
import '../application/update_check_service.dart';
import '../data/backup/data_package_service.dart';
import '../data/repository/action_receipt_repository.dart';
import '../domain/models/action_receipt.dart';
import '../domain/models/restore_inspection.dart';

/// 应用根持有的全部服务，按职责精简收口（ADR-0124 决定第 4、5 条）。
class AppServices {
  const AppServices({
    required this.chat,
    required this.study,
    required this.library,
    required this.memory,
    required this.settings,
    required this.data,
    required this.account,
  });

  final ChatServices chat;
  final StudyServices study;
  final LibraryServices library;
  final MemoryServices memory;
  final SettingsServices settings;
  final DataServices data;
  final AccountServices account;
}

/// 讨论、练习与上下文：单流对话工作区、题目复习与上下文组装。
class ChatServices {
  const ChatServices({
    required this.discussion,
    required this.learning,
    required this.context,
  });

  final DiscussionService discussion;
  final LearningService learning;
  final ContextService context;
}

/// 安排、学习时长与首页继续入口。
class StudyServices {
  const StudyServices({
    required this.plan,
    required this.studyLogs,
    required this.focus,
    required this.continueLast,
  });

  final PlanService plan;
  final StudyLogService studyLogs;

  /// 专注计时的跨页读数；工作区与材料页的顶栏共用同一份状态。
  final FocusTimer focus;
  final ContinueService continueLast;
}

/// 材料、云端 PDF 解析与统一检索（ADR-0124）。
class LibraryServices {
  const LibraryServices({
    required this.material,
    required this.search,
    required this.searchIndexFactory,
  });

  final MaterialService material;
  final SearchService search;
  final SearchIndexService Function() searchIndexFactory;

  SearchIndexService get searchIndex => searchIndexFactory();
}

/// 扁平自由文本长期记忆。
class MemoryServices {
  const MemoryServices({required this.edit});

  final MemoryService edit;
}

/// 设置、模型、嵌入与原生对话人格。
class SettingsServices {
  const SettingsServices({
    required this.edit,
    required this.embedding,
    required this.personas,
    required this.aiFactory,
  });

  final SettingsService edit;
  final EmbeddingSettingsService embedding;
  final PersonaCatalog personas;
  final BuddyAi Function() aiFactory;

  BuddyAi get ai => aiFactory();
}

/// `.zhixin.zip` 单一备份、轻量操作回执与一键撤销。
class DataServices {
  const DataServices({
    required this.packages,
    required this.receipts,
    required this.undo,
    required this.restorePackage,
    required this.trash,
  });

  final DataPackageService packages;
  final ActionReceiptRepository receipts;
  final UndoService undo;
  final TrashService trash;
  final Future<void> Function(RestoreInspection inspection) restorePackage;

  Future<Uint8List> exportPackage() => packages.exportPackage();

  /// 按路径导出整包：本机保存与云端备份共用，调用方只拿文件，不拿整包字节。
  Future<void> exportPackageTo(String path) => packages.exportPackageTo(path);

  /// 仍然可以撤销、且撤销载荷指向 [table] 中 [rowId] 那一行的回执。
  ///
  /// [actionKind] 给出时只返回这一种操作；回执载荷由服务解析核对，界面不再
  /// 自己匹配原始 JSON。
  Future<List<ActionReceipt>> activeReceiptsFor({
    required String table,
    required String rowId,
    String? actionKind,
  }) => receipts.activeForTarget(
    table: table,
    rowId: rowId,
    actionKind: actionKind,
  );

  /// 恢复整库前的预检：按文件路径解包并核对版本与结构，不改动当前数据。
  ///
  /// 返回的预检产物只指向隔离暂存目录。确认、取消或恢复结束之后调用它的
  /// `dispose` 清理暂存文件。
  Future<RestoreInspection> inspectRestorePackageFile(String path) =>
      packages.inspectPackageFile(path);

  /// 兼容已经持有包字节的预检入口；生产恢复走 [inspectRestorePackageFile]。
  Future<RestoreInspection> inspectRestorePackage(Uint8List bytes) =>
      packages.inspectPackage(bytes);

  /// 是否为 `ZHIXIN-ENC-1` 认证加密包；恢复入口据此先问口令。
  bool isEncryptedPackage(Uint8List bytes) =>
      DataPackageService.isEncryptedPackage(bytes);

  /// 只读文件头判断选中的文件是否为认证加密包，不把整包读进内存。
  Future<bool> isEncryptedPackageFile(String path) =>
      DataPackageService.isEncryptedPackageFile(path);

  /// 导出认证加密包：界面只拿文件，不拿整包字节。
  Future<void> exportEncryptedPackageTo(
    String path, {
    required String password,
  }) => packages.exportEncryptedPackageTo(path, password: password);

  /// 整包字节的加密导出入口；界面导出走 [exportEncryptedPackageTo]。
  Future<Uint8List> exportEncryptedPackage({required String password}) =>
      packages.exportEncryptedPackage(password: password);

  /// 解密加密包并预检；口令不对或包损坏时抛备份异常。
  Future<RestoreInspection> inspectEncryptedPackage(
    Uint8List bytes, {
    required String password,
  }) => packages.inspectEncryptedPackage(bytes, password: password);

  /// 按文件路径解密加密包并预检；口令不对或包损坏时抛备份异常。
  Future<RestoreInspection> inspectEncryptedPackageFile(
    String path, {
    required String password,
  }) => packages.inspectEncryptedPackageFile(path, password: password);
}

/// 账号、云端备份与行级游标同步 v2。
class AccountServices {
  const AccountServices({
    required this.account,
    required this.backups,
    required this.sync,
    required this.activeReport,
    required this.updates,
    required this.feedback,
  });

  final AccountService account;
  final CloudBackupService backups;
  final SyncService sync;
  final ActiveReportService activeReport;
  final UpdateCheckService updates;
  final FeedbackService feedback;
}
