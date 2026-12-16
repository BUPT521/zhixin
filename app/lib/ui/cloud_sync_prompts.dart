import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../application/sync_service.dart';
import 'theme.dart';
import 'zhixin_dialog.dart';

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
  if (info.baselineNeedsConfirmation) {
    final confirmed = await confirmZhixin(
      context: context,
      title: '首次同步',
      content: Text(
        '本机有 ${info.pendingCommits} 条待上传记录。同步后，同一条记录以修改时间较晚的内容为准，其他登录此账号的设备也能看到这些记录。取消后将暂停自动同步。',
      ),
      confirmLabel: '上传并同步',
    );
    if (epoch != sync.account.identityEpoch) throw const SyncIdentityChanged();
    if (!confirmed) {
      await sync.account.setAutoSync(false);
      return null;
    }
  }
  if (epoch != sync.account.identityEpoch) throw const SyncIdentityChanged();
  return sync.syncNow(confirmBaseline: info.baselineNeedsConfirmation);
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
      '这个账号第一次同步时会先拉取云端已有的记录，只补传云端还没有的记录，届时还会再确认一次。',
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
