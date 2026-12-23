import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app_scope.dart';
import '../../domain/models/backup_error.dart';
import '../../domain/models/restore_inspection.dart';
import '../../domain/rules/package_budget.dart';
import '../../domain/rules/time_format.dart' show backupTimeText;
import '../shared/failure_feedback.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';

/// 恢复确认说明：展示备份包来源、主要内容行数与整库替换说明。
class RestorePrompt {
  const RestorePrompt({
    required this.title,
    required this.sourceLines,
    required this.impactLines,
    required this.rollbackLine,
    this.reportLines = const [],
  });

  final String title;
  final List<String> sourceLines;
  final List<String> impactLines;

  /// 引用检查报告：导出时的结果与包内重查的结果（清单 B23）。
  final List<String> reportLines;
  final String rollbackLine;
}

Future<bool> showRestoreConfirmDialog(
  BuildContext context, {
  required RestorePrompt prompt,
}) async {
  final theme = context.zhixin;
  return confirmZhixin(
    context: context,
    title: prompt.title,
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final line in prompt.sourceLines)
          Padding(
            padding: EdgeInsets.only(bottom: theme.space.tight),
            child: Text(line),
          ),
        SizedBox(height: theme.space.xs),
        for (final line in prompt.impactLines)
          Padding(
            padding: EdgeInsets.only(bottom: theme.space.xs),
            child: Text(line),
          ),
        for (final line in prompt.reportLines)
          Padding(
            padding: EdgeInsets.only(bottom: theme.space.xs),
            child: Text(line, style: theme.text.bodySmall),
          ),
        SizedBox(height: theme.space.gap),
        Text(prompt.rollbackLine, style: theme.text.bodySmall),
      ],
    ),
    confirmLabel: '恢复',
    destructive: true,
  );
}

/// 从 `.zhixin.zip` 数据包或云端整库备份恢复：预检、确认、覆盖当前空间。
///
/// 备份包不加密，导出与恢复界面在同一处说明；恢复只接受这一种包格式。恢复后
/// 同步停在与云端不一致的状态，重建云端基线由用户在同步提示里另行确认，本入口
/// 不发起重基线。
Future<String?> runPackageRestore(
  BuildContext context, {
  String? presetPath,
  String? origin,
  void Function(String message)? onStatus,
}) async {
  final scope = AppScope.of(context);
  var packagePath = presetPath;
  var sourceLabel = origin ?? '本地备份包';

  while (true) {
    Directory? copiedDirectory;
    RestoreInspection? inspection;
    try {
      if (packagePath == null) {
        if (!context.mounted) return null;
        final picked = await FilePicker.pickFile(dialogTitle: '选择数据包');
        if (picked == null) return null;
        sourceLabel = picked.name;
        onStatus?.call('正在读取数据包…');
        final localPath = picked.path;
        if (localPath != null) {
          packagePath = localPath;
        } else {
          // 选择器没有给出本地路径时按流复制到私有临时文件，不把整包读进内存。
          copiedDirectory = await Directory.systemTemp.createTemp(
            'zhixin_restore_pick_',
          );
          final copy = File(p.join(copiedDirectory.path, 'package.zip'));
          try {
            await _copyPickedPackage(
              picked,
              copy,
              maxBytes: scope.data.packages.budget.maxPackageBytes,
            );
          } catch (error, stack) {
            if (!context.mounted) return null;
            final message = describeFailure(
              context,
              error,
              stack,
              action: '读取备份包',
              kind: 'backup_pick',
              kept: '本机当前学习数据未改动',
              next: '请选择有效的 .zhixin.zip 备份包',
            );
            final retry = await _showRejectedPackage(
              context,
              message,
              allowReselect: true,
            );
            if (!retry) return null;
            packagePath = null;
            continue;
          }
          packagePath = copy.path;
        }
      }
      if (!context.mounted) return null;
      final allowReselect = presetPath == null;
      final attempt = await _inspectPlainPackage(
        context,
        packagePath,
        allowReselect: allowReselect,
        onStatus: onStatus,
      );
      inspection = attempt.inspection;
      if (inspection == null) {
        if (!attempt.reselect) return null;
        packagePath = null;
        continue;
      }

      if (!context.mounted) return null;
      final reportLines = _referenceReportLines(inspection);
      final confirmed = await showRestoreConfirmDialog(
        context,
        prompt: RestorePrompt(
          title: '确认整库恢复？',
          sourceLines: [
            '来源：$sourceLabel',
            '版本：v${inspection.appVersion}（数据格式 ${inspection.schemaVersion}）',
            '导出时间：${backupTimeText(DateTime.tryParse(inspection.exportedAt))}',
          ],
          impactLines: [
            '共包含 ${inspection.rowCount} 条记录与 ${inspection.assets.length} 个附件。',
            '备份将替换本机当前空间的全部数据。尚未同步的改动和撤销记录不会保留。',
          ],
          reportLines: reportLines,
          rollbackLine: '若已登录，恢复后会暂停同步。只有另行确认后，本机数据才会替换云端记录。',
        ),
      );
      if (!confirmed) return null;

      onStatus?.call('正在恢复到本机…');
      try {
        await scope.data.restorePackage(inspection);
        return '已恢复：${inspection.rowCount} 条记录，${inspection.assets.length} 个附件'
            '${_referenceReportTail(inspection)}';
      } catch (error, stack) {
        if (!context.mounted) return null;
        return describeFailure(
          context,
          error,
          stack,
          action: '恢复备份包',
          kind: 'backup_restore',
          kept: '已自动保留或退回原来的数据',
          next: retryNext,
        );
      }
    } finally {
      await inspection?.dispose();
      if (copiedDirectory != null) {
        try {
          await copiedDirectory.delete(recursive: true);
        } catch (_) {
          // 选择器复制出的临时包删不掉不影响本次结果，系统会回收临时目录。
        }
      }
    }
  }
}

/// 恢复确认框里的引用检查报告：导出时的结果与包内重查的结果分别写一行。
///
/// 两部分都干净时说明一句；有问题时列出最近一份报告的前两处明细（清单 B23）。
List<String> _referenceReportLines(RestoreInspection inspection) {
  final manifest = inspection.manifestReferenceReport;
  final staged = inspection.referenceReport;
  if (manifest.isEmpty && staged.isEmpty) {
    return const ['引用检查：外键与关联两端都没有发现问题。'];
  }
  return [
    if (!manifest.isEmpty) '导出时引用检查：${manifest.summary}',
    if (!staged.isEmpty) '包内引用检查：${staged.summary}',
    for (final line in staged.briefLines(limit: 2)) '· $line',
  ];
}

/// 恢复结果里的一句话：引用问题只说明，不影响恢复本身。
String _referenceReportTail(RestoreInspection inspection) {
  final staged = inspection.referenceReport;
  final manifest = inspection.manifestReferenceReport;
  if (!staged.isEmpty) {
    return '；引用检查发现 ${staged.count} 处问题，恢复后的数据保持原样';
  }
  if (!manifest.isEmpty) {
    return '；导出时引用检查发现 ${manifest.count} 处问题，数据保持原样';
  }
  return '；引用检查未发现问题';
}

/// 把没有本地路径的选择结果按块写到临时包，超过接收上限就停止并删除半成品。
Future<void> _copyPickedPackage(
  PlatformFile picked,
  File target, {
  required int maxBytes,
}) async {
  try {
    final sink = target.openWrite();
    var total = 0;
    try {
      await for (final chunk in picked.readAsByteStream()) {
        total += chunk.length;
        if (total > maxBytes) {
          throw BackupException(dataPackageTooLargeMessage(total));
        }
        sink.add(chunk);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
  } catch (_) {
    try {
      if (await target.exists()) await target.delete();
    } catch (_) {
      // 半成品留待临时目录整体清理。
    }
    rethrow;
  }
}

/// 一次预检的结果：成功时给 [inspection]，用户要求重新选择时 [reselect] 为真。
typedef _InspectionAttempt = ({RestoreInspection? inspection, bool reselect});

/// 数据包的预检：失败按统一的失败说明提示，可以重选时交回调用方重新选择。
Future<_InspectionAttempt> _inspectPlainPackage(
  BuildContext context,
  String path, {
  required bool allowReselect,
  void Function(String message)? onStatus,
}) async {
  onStatus?.call('正在校验数据包…');
  try {
    final inspection = await AppScope.of(context).data
        .inspectRestorePackageFile(path);
    return (inspection: inspection, reselect: false);
  } catch (error, stack) {
    if (!context.mounted) return (inspection: null, reselect: false);
    final message = describeFailure(
      context,
      error,
      stack,
      action: '校验备份包',
      kind: 'backup_inspect',
      kept: '本机当前学习数据未改动',
      next: allowReselect ? '请选择有效的 .zhixin.zip 备份包' : '请重新下载或选择另一份备份',
    );
    final retry = await _showRejectedPackage(
      context,
      message,
      allowReselect: allowReselect,
    );
    return (inspection: null, reselect: allowReselect && retry);
  }
}

Future<bool> _showRejectedPackage(
  BuildContext context,
  String message, {
  required bool allowReselect,
}) async {
  if (!allowReselect) {
    await showZhixinAlert<void>(
      context: context,
      title: '数据包不能恢复',
      content: Text(message),
      actions: [
        forui.FButton(
          variant: forui.FButtonVariant.ghost,
          mainAxisSize: MainAxisSize.min,
          onPress: () => Navigator.of(context).pop(),
          child: const Text('知道了'),
        ),
      ],
    );
    return false;
  }
  final reselect = await showZhixinAlert<bool>(
    context: context,
    title: '数据包不能恢复',
    content: Text(message),
    cancelLabel: '取消',
    actions: [
      forui.FButton(
        mainAxisSize: MainAxisSize.min,
        onPress: () => Navigator.of(context).pop(true),
        child: const Text('重新选择'),
      ),
    ],
  );
  return reselect ?? false;
}
