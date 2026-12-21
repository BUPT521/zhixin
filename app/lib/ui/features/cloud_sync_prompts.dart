import 'dart:async';
import 'dart:io';

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../application/sync_service.dart';
import '../../application/user_failure.dart';
import '../../platform/data_package_export.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';

Future<SyncResult?> runCloudSync(BuildContext context, SyncService sync) async {
  final epoch = sync.account.identityEpoch;
  final info = await sync.status();
  if (!context.mounted) return null;
  if (info.restoreNeedsConfirmation) {
    final confirmation = await sync.prepareRebaseline();
    if (!context.mounted) return null;
    final confirmed = await confirmZhixin(
      context: context,
      title: '以恢复后的数据重建云端',
      content: const Text('云端现有记录将被本机全部学习记录替换，其他设备将暂停同步。取消后本机记录仍会保留。'),
      confirmLabel: '替换云端记录',
    );
    if (!confirmed) return null;
    if (epoch != sync.account.identityEpoch) throw const SyncIdentityChanged();
    return sync.confirmRestore(confirmation);
  }
  if (info.legacyBaseline) return runLegacyRebaseline(context, sync);
  final cursor = await sync.repo.cursor();
  if (info.baselineNeedsConfirmation || cursor.generation > 0) {
    final confirmation = await sync.prepareRebaseline();
    if (!context.mounted) return null;
    if (epoch != confirmation.epoch) throw const SyncIdentityChanged();
    final state = confirmation.state;
    // 首推回执丢失时云端也会有行：只有这些行确实来自本机待推快照时才算
    // “上次首推没有完成”，否则与云端已有另一台设备的整库同样处理。
    final foreignFirstPush =
        info.firstPushInterrupted &&
        state.head > 0 &&
        !await sync.firstPushMatchesCloud(state);
    if ((cursor.generation == 0 &&
            state.head > 0 &&
            (!info.firstPushInterrupted || foreignFirstPush)) ||
        (cursor.generation > 0 && state.generation > cursor.generation)) {
      await sync.account.setAutoSync(false);
      if (!context.mounted) return null;
      final receive = sync.receiveCloud;
      if (receive == null) throw const SyncGenerationChanged();
      final confirmed = await confirmZhixin(
        context: context,
        title: '备份本机并接收云端记录',
        content: Text(
          '云端当前的同步序号为 ${state.head}。保存本机备份后，云端记录将替换本机学习数据。本机待上传记录不会自动合并，撤销记录将清除。取消后保留本机数据，自动同步保持暂停。',
        ),
        confirmLabel: '备份并接收',
      );
      if (!confirmed) return null;
      final result = await receive(
        confirmation,
        (packagePath) async =>
            await saveDataPackage(
              fileName: 'zhixin-before-sync.zhixin.zip',
              writePackage: (path) async {
                await File(packagePath).copy(path);
              },
            ) !=
            null,
      );
      // 接收是用户主动完成的对齐，原先开着的自动同步在成功之后恢复。
      if (result != null && info.autoSync) {
        await sync.account.setAutoSync(true);
        unawaited(sync.schedule(delay: const Duration(seconds: 1)));
      }
      return result;
    }
  }
  if (!context.mounted) return null;
  if (info.baselineNeedsConfirmation) {
    final String content;
    if (info.firstPushInterrupted) {
      content =
          '上次首次同步没有完成，本机还有记录没有上传。继续上传本机全部学习记录并'
          '对齐云端；同一条记录以修改时间较晚的内容为准，其他登录此账号的设备也能'
          '看到这些记录。取消后将暂停自动同步。';
    } else if (info.pendingCommits > 0) {
      content =
          '本机有 ${info.pendingCommits} 条待上传记录。云端为空，将上传本机全部学习'
          '记录。同步后，同一条记录以修改时间较晚的内容为准，其他登录此账号的设备'
          '也能看到这些记录。取消后将暂停自动同步。';
    } else {
      content =
          '本机已有学习记录，云端为空，将上传本机全部学习记录。同步后，同一条记录'
          '以修改时间较晚的内容为准，其他登录此账号的设备也能看到这些记录。'
          '取消后将暂停自动同步。';
    }
    final confirmed = await confirmZhixin(
      context: context,
      title: info.firstPushInterrupted ? '继续首次同步' : '首次同步',
      content: Text(content),
      confirmLabel: '上传并同步',
    );
    if (epoch != sync.account.identityEpoch) throw const SyncIdentityChanged();
    if (!confirmed) {
      await sync.account.setAutoSync(false);
      return null;
    }
  }
  if (epoch != sync.account.identityEpoch) throw const SyncIdentityChanged();
  try {
    return await sync.syncNow(confirmBaseline: info.baselineNeedsConfirmation);
  } on SyncLegacyBaseline {
    // 第一次同步之前还没有这个状态：服务端在推送或拉取时给出 409，这一次
    // 就地问要不要重建云端；用户取消时保持原样，下一次点同步会再问。
    if (!context.mounted) rethrow;
    return runLegacyRebaseline(context, sync);
  }
}

/// 升级前已有云端数据的账号：服务端在推送、拉取与重建请求上返回 409
/// `legacy_baseline`，直到用户在这台设备上确认用本机整库重建云端基线。
///
/// 只有用户明确确认才发送重建请求；取消时云端与本机都保持原样，自动同步仍
/// 保持暂停，下一次点“立即同步”或账号区块的“重建云端”会再问一次。
Future<SyncResult?> runLegacyRebaseline(
  BuildContext context,
  SyncService sync,
) async {
  final epoch = sync.account.identityEpoch;
  if (!await sync.repo.hasLocalRows()) {
    throw const UserFailure('本机没有可上传的学习记录，不能重建云端；请先恢复本机备份并核对云端内容');
  }
  final confirmation = await sync.prepareRebaseline();
  if (!context.mounted) return null;
  if (epoch != sync.account.identityEpoch) throw const SyncIdentityChanged();
  final confirmed = await confirmZhixin(
    context: context,
    title: '以本机记录重建云端',
    content: Text(
      '这个账号在升级前已经有云端数据，服务端要求先确认重建云端才能继续同步。'
      '重建会用这台设备的全部学习记录替换云端现有的 ${confirmation.state.head} 条记录，'
      '其他设备之后接收新基线。本机记录不会被删除；取消后保持现状，云端旧记录还在。',
    ),
    confirmLabel: '重建云端',
  );
  if (!confirmed || !context.mounted) return null;
  if (epoch != sync.account.identityEpoch) throw const SyncIdentityChanged();
  return sync.confirmLegacyRebaseline(confirmation);
}

String syncResultNotice(SyncResult? result) => result == null
    ? '已取消同步'
    : '同步完成，拉取 ${result.pulledCommits} 条记录，推送 ${result.pushedCommits} 条记录，上传 ${result.uploadedAssets} 个附件，下载 ${result.downloadedAssets} 个附件。';

Future<bool> confirmEnableAutoSync(
  BuildContext context, {
  required String accountLabel,
}) {
  return confirmZhixin(
    context: context,
    title: '开启自动同步',
    content: Text(
      '开启之后，本机写入会在后台推送到${accountLabel.isEmpty ? '当前账号' : ' $accountLabel 对应的账号'}；'
      '首次同步时，如果本机已有记录，会先请你确认上传或备份后接收云端记录。',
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
          const Text('别名用来在提交来源与设备列表里区分这台设备，不影响同步，也不改写已经推送的记录。'),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(controller: _alias),
            autofocus: true,
            maxLength: 64,
            label: const Text('设备名'),
            description: const Text('0–64 个字符，留空表示清除别名。'),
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
