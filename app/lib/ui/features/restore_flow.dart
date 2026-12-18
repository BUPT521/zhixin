import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app_scope.dart';
import '../../domain/models/backup_error.dart';
import '../../domain/models/restore_inspection.dart';
import '../../domain/rules/package_budget.dart';
import '../shared/failure_feedback.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_form.dart';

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

/// 从 `.zhixin.zip` 数据包、`ZHIXIN-ENC-1` 加密包或云端整库备份恢复：预检、
/// 确认、覆盖当前空间与重基线。
///
/// 检测到加密包时先问口令，口令不对可以重新输入或重新选择，解密成功之后走同一
/// 套预检与确认；普通 zip 保持原来的路径，不弹口令输入。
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
      final encrypted = await scope.data.isEncryptedPackageFile(packagePath);
      if (!context.mounted) return null;
      final attempt = encrypted
          ? await _inspectEncryptedPackage(
              context,
              packagePath,
              allowReselect: allowReselect,
              onStatus: onStatus,
            )
          : await _inspectPlainPackage(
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
      final confirmed = await showRestoreConfirmDialog(
        context,
        prompt: RestorePrompt(
          title: '确认整库恢复？',
          sourceLines: [
            '来源：$sourceLabel',
            '版本：v${inspection.appVersion}（Schema ${inspection.schemaVersion}）',
            '导出时间：${inspection.exportedAt}',
            if (encrypted) '加密包：ZHIXIN-ENC-1，口令验证通过',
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

/// 普通 zip 的预检：失败仍按原来的方式提示，可以重选时交回调用方重新选择。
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
      next: allowReselect ? '请选择有效的 .zhixin.zip 备份包' : retryNext,
    );
    final retry = await _showRejectedPackage(
      context,
      message,
      allowReselect: allowReselect,
    );
    return (inspection: null, reselect: allowReselect && retry);
  }
}

/// 加密包的预检：先问口令再解密，口令不对时留在同一流程里重试或重新选择。
Future<_InspectionAttempt> _inspectEncryptedPackage(
  BuildContext context,
  String path, {
  required bool allowReselect,
  void Function(String message)? onStatus,
}) async {
  final data = AppScope.of(context).data;
  var retry = false;
  while (true) {
    if (!context.mounted) return (inspection: null, reselect: false);
    final password = await _showPackagePassword(context, retry: retry);
    if (password == null) return (inspection: null, reselect: false);
    onStatus?.call('正在解密并校验数据包…');
    try {
      final inspection = await data.inspectEncryptedPackageFile(
        path,
        password: password,
      );
      return (inspection: inspection, reselect: false);
    } catch (error, stack) {
      if (!context.mounted) return (inspection: null, reselect: false);
      retry = true;
      final message = describeFailure(
        context,
        error,
        stack,
        action: '解密备份包',
        kind: 'backup_decrypt',
        kept: '本机当前学习数据未改动',
        next: '请确认导出时设置的口令',
      );
      final choice = await _showEncryptedRejected(
        context,
        message,
        allowReselect: allowReselect,
      );
      if (choice == _EncryptedRetry.retryPassword) continue;
      if (choice == _EncryptedRetry.reselect) {
        return (inspection: null, reselect: true);
      }
      return (inspection: null, reselect: false);
    }
  }
}

/// 加密包解不开时用户的选择。
enum _EncryptedRetry { retryPassword, reselect, cancel }

Future<_EncryptedRetry> _showEncryptedRejected(
  BuildContext context,
  String message, {
  required bool allowReselect,
}) async {
  final choice = await showZhixinAlert<int>(
    context: context,
    title: '无法解开加密备份包',
    content: Text(message),
    cancelLabel: '取消',
    actions: [
      forui.FButton(
        mainAxisSize: MainAxisSize.min,
        onPress: () => Navigator.of(context).pop(1),
        child: const Text('重新输入口令'),
      ),
      if (allowReselect)
        forui.FButton(
          variant: forui.FButtonVariant.outline,
          mainAxisSize: MainAxisSize.min,
          onPress: () => Navigator.of(context).pop(2),
          child: const Text('重新选择'),
        ),
    ],
  );
  return switch (choice) {
    1 => _EncryptedRetry.retryPassword,
    2 => _EncryptedRetry.reselect,
    _ => _EncryptedRetry.cancel,
  };
}

/// 加密包的口令输入；[retry] 为真时说明上一次的口令没有解开这个包。
Future<String?> _showPackagePassword(
  BuildContext context, {
  required bool retry,
}) {
  return showZhixinDialog<String>(
    context: context,
    builder: (context) => _PackagePasswordDialog(retry: retry),
  );
}

class _PackagePasswordDialog extends StatefulWidget {
  const _PackagePasswordDialog({required this.retry});

  final bool retry;

  @override
  State<_PackagePasswordDialog> createState() => _PackagePasswordDialogState();
}

class _PackagePasswordDialogState extends State<_PackagePasswordDialog> {
  final _password = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _password.text;
    if (value.isEmpty) {
      setState(() => _error = '填写口令后再继续');
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: Text(widget.retry ? '口令不正确' : '输入备份包口令'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.retry
                ? '这个口令没有解开备份包。可以再输入一次，或者重新选择文件；'
                      '应用不保存口令，无法找回，只能从导出这个包时记录的口令重试。'
                : '这个备份包使用认证加密（ZHIXIN-ENC-1），'
                      '输入导出时设置的口令才能校验包内数据。',
          ),
          SizedBox(height: theme.space.gap),
          ZhixinPasswordField(
            controller: _password,
            label: '口令',
            error: _error,
            autofocus: true,
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '解密', onPress: _submit),
      ],
    );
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
