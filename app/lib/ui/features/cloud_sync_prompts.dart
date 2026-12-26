import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../application/sync_service.dart';
import '../../platform/data_package_export.dart';
import '../design/haptics.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';

Future<SyncResult?> runCloudSync(BuildContext context, SyncService sync) async {
  final epoch = sync.account.identityEpoch;
  final info = await sync.status();
  if (!context.mounted) return null;
  void checkAccount() {
    if (epoch != sync.account.identityEpoch) throw const SyncIdentityChanged();
  }

  checkAccount();
  if (info.restoreNeedsConfirmation) {
    final confirmation = await sync.prepareRebaseline();
    if (!context.mounted) return null;
    checkAccount();
    final confirmed = await confirmZhixin(
      context: context,
      title: '以恢复后的数据重建云端',
      content: const Text('将以本机数据替换云端记录，其他设备会暂停同步。'),
      confirmLabel: '替换云端记录',
    );
    if (!confirmed) return null;
    checkAccount();
    return sync.confirmRestore(confirmation);
  }

  Future<SyncResult?> receiveCloud(RebaselineConfirmation confirmation) async {
    checkAccount();
    if (!context.mounted) return null;
    final receive = sync.receiveCloud;
    if (receive == null) throw const SyncGenerationChanged();
    final confirmed = await confirmZhixin(
      context: context,
      title: '备份本机并接收云端记录',
      content: const Text('先备份本机数据，再以云端记录替换本机。未上传记录不会合并，撤销记录会清除；取消则暂停自动同步。'),
      confirmLabel: '备份并接收',
    );
    if (!confirmed) return null;
    checkAccount();
    final result = await receive(
      confirmation,
      (packagePath) async =>
          await saveExistingDataPackage(
            path: packagePath,
            fileName: 'zhixin-before-sync.zhixin.zip',
          ) !=
          null,
    );
    checkAccount();
    if (result != null && info.autoSync) {
      await sync.account.setAutoSync(true);
      unawaited(sync.schedule(delay: const Duration(seconds: 1)));
    }
    return result;
  }

  // 普通同步由服务一次核对云端位置并记录失败。只有它已暂停自动同步，
  // 且重新核对后确实发现云端重建，才允许用户选择备份并接收。
  if (!info.baselineNeedsConfirmation) {
    try {
      return await sync.syncNow();
    } on SyncGenerationChanged catch (error) {
      if (error.cause != SyncGenerationCause.generationMismatch &&
          error.cause != SyncGenerationCause.resetRequired) {
        rethrow;
      }
      checkAccount();
      if (!context.mounted) return null;
      final cursor = await sync.repo.cursor();
      checkAccount();
      final confirmation = await sync.prepareRebaseline();
      if (cursor.generation == 0 ||
          confirmation.state.generation <= cursor.generation) {
        rethrow;
      }
      return receiveCloud(confirmation);
    }
  }

  final confirmation = await sync.prepareRebaseline();
  if (!context.mounted) return null;
  if (epoch != confirmation.epoch) throw const SyncIdentityChanged();
  final state = confirmation.state;
  // 首推回执丢失时云端也会有行：只有这些行确实来自本机待推快照时才算
  // “上次首推没有完成”，否则与云端已有另一台设备的整库同样处理。
  final needsBackup =
      state.head > 0 &&
      (!info.firstPushInterrupted || !await sync.firstPushMatchesCloud(state));
  checkAccount();
  if (needsBackup) {
    await sync.account.setAutoSync(false);
    return receiveCloud(confirmation);
  }
  if (!context.mounted) return null;
  final String content;
  if (info.firstPushInterrupted) {
    content = '上次首次同步未完成，是否继续上传全部记录？冲突以较晚修改为准。取消则暂停自动同步。';
  } else if (info.pendingCommits > 0) {
    content = '本机有 ${info.pendingCommits} 条待上传记录，是否上传并同步？冲突以较晚修改为准。取消则暂停自动同步。';
  } else {
    content = '云端为空，是否上传本机全部记录？冲突以较晚修改为准。取消则暂停自动同步。';
  }
  final confirmed = await confirmZhixin(
    context: context,
    title: info.firstPushInterrupted ? '继续首次同步' : '首次同步',
    content: Text(content),
    confirmLabel: '上传并同步',
  );
  checkAccount();
  if (!confirmed) {
    await sync.account.setAutoSync(false);
    return null;
  }
  return sync.syncNow(confirmBaseline: true);
}

/// 用户主动同步时才读取剩余工作，自动同步不额外查询本机队列。
Future<String> runCloudSyncNotice(
  BuildContext context,
  SyncService sync,
) async {
  final result = await runCloudSync(context, sync);
  if (result == null) return syncResultNotice(null);
  final SyncStatus status;
  try {
    status = await sync.status();
  } catch (error, stack) {
    sync.recordFailure(error, stack, kind: 'sync_status');
    return '本轮同步已结束，暂时无法核对剩余记录。';
  }
  final pending = [
    if (status.pendingCommits > 0) '${status.pendingCommits} 条记录待上传',
    if (status.pendingAssets > 0) '${status.pendingAssets} 个附件待下载',
    if (status.conflictCount > 0) '${status.conflictCount} 条同步冲突待处理',
  ];
  if (pending.isNotEmpty) return '还有 ${pending.join('，')}。';
  if (context.mounted) ZhixinHaptics.medium();
  return syncResultNotice(result);
}

String syncResultNotice(SyncResult? result) {
  if (result == null) return '已取消同步';
  if (!result.changed) return '没有需要同步的更改。';
  return '同步完成：拉取 ${result.pulledCommits} 条、推送 ${result.pushedCommits} 条，上传附件 ${result.uploadedAssets} 个、下载 ${result.downloadedAssets} 个。';
}

Future<bool> confirmEnableAutoSync(
  BuildContext context, {
  required String accountLabel,
}) {
  return confirmZhixin(
    context: context,
    title: '开启自动同步',
    content: Text(
      '开启后将自动向${accountLabel.isEmpty ? '当前账号' : ' $accountLabel '}同步改动；若本机已有记录，首次会先请你确认。',
    ),
    confirmLabel: '开启',
  );
}

/// 整库恢复之后的重新对齐：说明云端会改成恢复后的内容。
///
/// 返回 true 表示用户同意把恢复后的内容同步到云端；取消或关闭都返回 false，
/// 调用方据此不同步，恢复后的内容仍留在本机，下一次点“立即同步”会再问。
Future<String?> promptDeviceAlias(
  BuildContext context, {
  String currentAlias = '',
}) => showZhixinDialog<String>(
  context: context,
  builder: (context) => _DeviceAliasDialog(currentAlias: currentAlias),
);

class _DeviceAliasDialog extends StatefulWidget {
  const _DeviceAliasDialog({required this.currentAlias});

  final String currentAlias;

  @override
  State<_DeviceAliasDialog> createState() => _DeviceAliasDialogState();
}

class _DeviceAliasDialogState extends State<_DeviceAliasDialog> {
  late final TextEditingController _alias = TextEditingController(
    text: widget.currentAlias,
  );

  @override
  void dispose() {
    _alias.dispose();
    super.dispose();
  }

  void _submit() => Navigator.of(context).pop(_alias.text);

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: const Text('设备改名'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('用于在设备列表中区分本机，不修改已同步记录。'),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(controller: _alias),
            autofocus: true,
            maxLength: 64,
            label: const Text('设备名'),
            description: const Text('最多 64 个字符，留空即清除。'),
            onSubmit: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '保存', onPress: _submit),
      ],
    );
  }
}
