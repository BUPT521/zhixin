import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../domain/models/restore_inspection.dart';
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
  });

  final String title;
  final List<String> sourceLines;
  final List<String> impactLines;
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
        SizedBox(height: theme.space.gap),
        Text(prompt.rollbackLine, style: theme.text.bodySmall),
      ],
    ),
    confirmLabel: '恢复',
    destructive: true,
  );
}

/// 从 `.zhixin.zip` 数据包或云端整库备份恢复：预检、确认、覆盖当前空间与重基线。
Future<String?> runPackageRestore(
  BuildContext context, {
  Uint8List? preset,
  String? origin,
  void Function(String message)? onStatus,
}) async {
  final scope = AppScope.of(context);
  var candidateBytes = preset;
  var sourceLabel = origin ?? '本地备份包';

  while (true) {
    if (candidateBytes == null) {
      if (!context.mounted) return null;
      final picked = await FilePicker.pickFile(dialogTitle: '选择数据包');
      if (picked == null) return null;
      sourceLabel = picked.name;
      onStatus?.call('正在读取数据包…');
      candidateBytes = await picked.readAsBytes();
    }

    onStatus?.call('正在校验数据包…');
    final RestoreInspection inspection;
    try {
      inspection = await scope.data.inspectRestorePackage(candidateBytes);
    } catch (error, stack) {
      final allowReselect = preset == null;
      if (!context.mounted) return null;
      final message = describeFailure(
        context,
        error,
        stack,
        action: '校验备份包',
        kind: 'backup_inspect',
        kept: '本机当前学习数据未改动',
        next: allowReselect ? '请选择有效的 .zhixin.zip 备份包' : retryNext,
      );
      final retry = await _showRejectedPackage(
        context,
        message,
        allowReselect: allowReselect,
      );
      if (allowReselect && retry) {
        candidateBytes = null;
        continue;
      }
      return null;
    }

    if (!context.mounted) return null;
    final confirmed = await showRestoreConfirmDialog(
      context,
      prompt: RestorePrompt(
        title: '确认整库恢复？',
        sourceLines: [
          '来源：$sourceLabel',
          '版本：v${inspection.appVersion}（Schema ${inspection.schemaVersion}）',
          '导出时间：${inspection.exportedAt}',
        ],
        impactLines: [
          '共包含 ${inspection.rowCount} 条记录与 ${inspection.assets.length} 个附件。',
          '恢复将整库替换本机当前空间，并清空尚未推送的撤销队列。',
        ],
        rollbackLine: '若已登录账号，恢复完成后将自动重建云端基线。',
      ),
    );
    if (!confirmed) return null;

    onStatus?.call('正在恢复到本机…');
    try {
      await scope.data.restorePackage(inspection);
      return '已恢复：${inspection.rowCount} 条记录，${inspection.assets.length} 个附件';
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
