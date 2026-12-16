import 'dart:async' show unawaited;

import 'package:forui/forui.dart' as forui;
import 'package:flutter/services.dart' show SystemNavigator;
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import 'copy.dart';
import 'legal_links.dart';
import 'navigation.dart';
import 'onboarding_controller.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_dialog.dart';
import 'zhixin_switch.dart';

/// 弹出用户须知与隐私政策的同意对话框。
///
/// [update] 为真时标题写成“用户须知有更新”，用在已经用过应用的设备上；[telemetryEnabled]
/// 是匿名使用统计开关的初始值。两份文件的入口放在正文里，以《用户须知》与《隐私政策》
/// 两条文字链出现，点开从服务端读取正文；回来之后对话框还在，已经勾选的状态不丢。
///
/// 对话框不能点外面或按返回键关掉，只有“同意并继续”与“暂时退出”两个出口：
/// 后者结束应用，不写同意也不写拒绝，下次启动重新询问。返回值是这次的选择，
/// 结束应用时为空；对话框只有同意一个出口，所以非空即表示已经同意，并带上
/// 匿名使用统计的开关取值。
Future<({bool telemetryEnabled})?> showOnboardingConsent(
  BuildContext context, {
  required bool update,
  required bool telemetryEnabled,
}) => showZhixinDialog<({bool telemetryEnabled})>(
  context: context,
  barrierDismissible: false,
  builder: (context) =>
      _ConsentDialog(update: update, telemetryEnabled: telemetryEnabled),
);

/// 引导里要联网之前先取得同意：已经同意过当前版本就直接放行，否则弹对话框并
/// 记下这次的选择。返回值是这次能不能继续联网。
///
/// [report] 为真时同意之后当场尝试一次匿名上报，用在首页上的补同意；引导里
/// 第一次同意用假，等走完引导进入首页再发第一次上报（ADR-0077）。[finish]
/// 为真时把引导完成标记随同意状态一起写入，首页补同意只需写一次文件。
///
/// 用户在对话框里选“暂时退出”就结束应用，这里返回假，调用方不必再安排别的
/// 去向。
Future<bool> ensureOnboardingConsent(
  BuildContext context, {
  required OnboardingController controller,
  bool report = false,
  bool finish = false,
}) async {
  if (controller.record.consentCurrent) return true;
  final scope = AppScope.of(context);
  final choice = await showOnboardingConsent(
    context,
    update: controller.record.completed,
    telemetryEnabled: controller.telemetryEnabled,
  );
  if (choice == null) return false;
  // 服务已就绪时先把匿名统计的说明状态写盘并挂起，再写同意文件，两份写入并行
  // 完成，且首页收到联网恢复后读 `noticeSeen` 会等这次写入落地，不重复弹窗。
  Future<void>? noticeWrite;
  if (scope.dataReady) {
    noticeWrite = scope.accountServices.activeReport.completeNotice(
      enabled: choice.telemetryEnabled,
      report: false,
    );
  }
  await controller.acceptTerms(finish: finish);
  try {
    if (noticeWrite != null) {
      await noticeWrite;
    } else {
      await scope.ready;
      await scope.accountServices.activeReport.completeNotice(
        enabled: choice.telemetryEnabled,
        report: false,
      );
    }
    if (report && choice.telemetryEnabled) {
      unawaited(scope.accountServices.activeReport.reportIfDue());
    }
  } catch (_) {
    // 引导本身不依赖数据库；这里失败不影响继续。
  }
  return true;
}

class _ConsentDialog extends StatefulWidget {
  const _ConsentDialog({required this.update, required this.telemetryEnabled});

  final bool update;
  final bool telemetryEnabled;

  @override
  State<_ConsentDialog> createState() => _ConsentDialogState();
}

class _ConsentDialogState extends State<_ConsentDialog> {
  bool _checked = false;
  late bool _telemetry = widget.telemetryEnabled;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    // 返回键也不关：同意对话框只有“同意并继续”与“暂时退出”两个出口。
    return PopScope(
      canPop: false,
      child: ZhixinDialogLayout(
        title: Text(widget.update ? '用户须知与隐私政策已更新' : '用户须知与隐私政策'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.update
                  ? '这两份文件已有更新。同意之后才能继续使用知新；点“暂时退出”'
                        '结束应用，这次不写任何记录，下次启动重新询问。'
                  : '使用知新之前，需要阅读并同意这两份文件；同意之后才能登录、'
                        '云同步、调用模型与自动检查更新。点“暂时退出”结束应用，'
                        '这次不写任何记录，下次启动重新询问。',
              style: theme.text.bodyMedium.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
            SizedBox(height: theme.space.md),
            // 两份文件不做成卡片，放在正文里以书名号出现：读起来是同意说明的
            // 一部分，而不是另一层需要先点开的入口。
            LegalInlineLinks(
              prefix: '查看',
              textAlign: TextAlign.start,
              onOpenTerms: () => openUserTerms(context, allowAgree: false),
              onOpenPrivacy: () => openPrivacyPolicy(context),
            ),
            SizedBox(height: theme.space.md),
            ZhixinSwitch(
              label: const Text('本人已阅读并同意《用户须知》与《隐私政策》'),
              value: _checked,
              onChange: (value) => setState(() => _checked = value),
            ),
            const CardDivider(),
            ZhixinSwitch(
              label: const Text('匿名使用统计'),
              description: const Text(
                '每天最多上报一次匿名活跃：一个$telemetryCollected；'
                '采集范围、用途与保存期限见《隐私政策》第二部分，可在设置中随时关闭。',
              ),
              value: _telemetry,
              onChange: (value) => setState(() => _telemetry = value),
            ),
          ],
        ),
        actions: [
          forui.FButton(
            variant: forui.FButtonVariant.ghost,
            mainAxisSize: MainAxisSize.min,
            // 这次不写同意也不写拒绝，下次启动重新询问。
            onPress: () => SystemNavigator.pop(),
            child: const Text('暂时退出'),
          ),
          forui.FButton(
            mainAxisSize: MainAxisSize.min,
            onPress: _checked
                ? () =>
                      Navigator.of(context).pop((telemetryEnabled: _telemetry))
                : null,
            child: const Text('同意并继续'),
          ),
        ],
      ),
    );
  }
}
