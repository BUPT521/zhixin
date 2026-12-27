import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../domain/models/user_format_exception.dart';
import '../../application/account_service.dart';
import '../shared/format.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_form.dart';
import '../design/zhixin_switch.dart';

/// 返回是否同时删除当前账号的本机数据，取消时返回 null。
Future<bool?> askLogout(
  BuildContext context, {
  required bool hasOtherAccounts,
}) {
  var deleteSpace = false;
  return showZhixinDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final theme = context.zhixin;
        final space = theme.space;
        final cancel = forui.FButton(
          variant: forui.FButtonVariant.secondary,
          onPress: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        );
        final confirm = forui.FButton(
          variant: deleteSpace
              ? forui.FButtonVariant.destructive
              : forui.FButtonVariant.primary,
          onPress: () => Navigator.of(context).pop(deleteSpace),
          child: Text(deleteSpace ? '退出并删除' : '确认退出'),
        );
        return ZhixinDialogLayout(
          title: const Text('退出登录'),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                hasOtherAccounts
                    ? '退出后将回到本机空间。其他账号仍可免密切换，交还设备前请一并移除。'
                    : '退出后将回到本机空间。',
              ),
              SizedBox(height: space.lg),
              ZhixinSwitch(
                value: deleteSpace,
                onChange: (value) => setState(() => deleteSpace = value),
                label: const Text('同时删除本机数据'),
                description: Text(
                  deleteSpace ? '未同步的记录将永久丢失。' : '默认保留当前账号的本机记录。',
                  style: deleteSpace
                      ? TextStyle(color: theme.colors.error)
                      : null,
                ),
              ),
            ],
          ),
          actions: [
            LayoutBuilder(
              builder: (context, constraints) {
                // 两种确认文案共用一档宽度，切换选项时按钮保持原位。
                final font = MediaQuery.textScalerOf(context)
                    .scale(theme.text.labelLarge.fontSize!);
                if (constraints.maxWidth < 2 * (5 * font + 32) + space.md) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      cancel,
                      SizedBox(height: space.sm),
                      confirm,
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: cancel),
                    SizedBox(width: space.md),
                    Expanded(child: confirm),
                  ],
                );
              },
            ),
          ],
        );
      },
    ),
  );
}

Future<bool?> editZhixinServerAddress(
  BuildContext context, {
  required String serverBaseUrl,
  required Future<void> Function(String address) onSave,
}) => showZhixinDialog<bool>(
  context: context,
  builder: (_) =>
      _ServerAddressDialog(serverBaseUrl: serverBaseUrl, onSave: onSave),
);

class _ServerAddressDialog extends StatefulWidget {
  const _ServerAddressDialog({
    required this.serverBaseUrl,
    required this.onSave,
  });

  final String serverBaseUrl;
  final Future<void> Function(String address) onSave;

  @override
  State<_ServerAddressDialog> createState() => _ServerAddressDialogState();
}

class _ServerAddressDialogState extends State<_ServerAddressDialog> {
  late final _address = TextEditingController(text: widget.serverBaseUrl);
  bool _saving = false;

  /// 地址校验与服务核对共用地址下方的说明位。
  String? _addressError;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_address.text.trim().isEmpty) {
      setState(() => _addressError = '请输入知新服务地址');
      return;
    }
    setState(() {
      _saving = true;
      _addressError = null;
    });
    try {
      await widget.onSave(_address.text);
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _addressError = switch (error) {
          AccountConfigException() => error.message,
          UserFormatException() => error.message,
          _ => '无法连接兼容的知新服务，请核对地址和服务状态',
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: ZhixinDialogLayout(
      title: const Text('知新服务地址'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          forui.FTextField(
            control: .managed(
              controller: _address,
              onChange: (_) => setState(() => _addressError = null),
            ),
            label: const Text('实例地址'),
            keyboardType: TextInputType.url,
            enabled: !_saving,
            description: FormMessage(
              error: _addressError,
              helper: '填写 HTTPS 地址。切换实例会移除本机已登录账号，保留本机记录。',
            ),
            error: fieldErrorMarker(_addressError),
            onSubmit: (_) => _save(),
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context, enabled: !_saving),
        forui.FButton(
          mainAxisSize: MainAxisSize.min,
          onPress: _saving ? null : _save,
          child: Text(_saving ? '正在核对' : '保存地址'),
        ),
      ],
    ),
  );
}

/// 删除账号前的重新认证：先读一遍删除范围，再输入当前密码。
///
/// 服务端要求删除账号时重新提交密码，因此账号页不再只做一次“确定/取消”。
/// 返回输入的密码；取消返回 null。密码留空时留在对话框里提示，不关闭。
///
/// [remainingPoints] 是删除之前读到的积分余额；即刻收一侧按账号标识记账，删号
/// 之后这份余额无人可用，所以有余额时在删除范围之后单独提示一句。余额未知时
/// 传 null，不显示这一句。
Future<String?> askDeleteAccountPassword(
  BuildContext context, {
  int? remainingPoints,
}) {
  final points = remainingPoints ?? 0;
  final message = '将永久删除该账号的云端备份、同步记录、附件和本机空间，无法恢复。如需保留记录，请先导出本地备份。';
  final pointsNotice = points > 0
      ? '账号内剩余 ${groupDigits(points)} 积分，删除后无法使用或退款。'
      : '';
  return askDestructiveActionPassword(
    context,
    title: '删除账号',
    message: pointsNotice.isEmpty ? message : '$message\n\n$pointsNotice',
    confirmLabel: '删除账号',
  );
}

Future<String?> askDestructiveActionPassword(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
}) {
  return showZhixinDialog<String>(
    context: context,
    builder: (context) => _PasswordConfirmationDialog(
      title: title,
      message: message,
      confirmLabel: confirmLabel,
    ),
  );
}

class _PasswordConfirmationDialog extends StatefulWidget {
  const _PasswordConfirmationDialog({
    required this.title,
    required this.message,
    required this.confirmLabel,
  });

  final String title;
  final String message;
  final String confirmLabel;

  @override
  State<_PasswordConfirmationDialog> createState() =>
      _PasswordConfirmationDialogState();
}

class _PasswordConfirmationDialogState
    extends State<_PasswordConfirmationDialog> {
  final _password = TextEditingController();
  String? _passwordError;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _password.text;
    if (value.isEmpty) {
      setState(() => _passwordError = '请输入当前密码');
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: Text(widget.title),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.message),
          SizedBox(height: theme.space.gap),
          ZhixinPasswordField(
            controller: _password,
            label: '当前密码',
            error: _passwordError,
            autofocus: true,
            onChanged: (_) => setState(() => _passwordError = null),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(
          context,
          label: widget.confirmLabel,
          destructive: true,
          onPress: _submit,
        ),
      ],
    );
  }
}
