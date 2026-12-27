import 'dart:async' show unawaited;

import 'package:forui/forui.dart' as forui;
import 'package:flutter/services.dart' show SystemNavigator;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../shared/copy.dart';
import 'legal_links.dart';
import 'navigation.dart';
import 'onboarding_controller.dart';
import '../design/theme.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_switch.dart';

/// 弹出用户须知与隐私政策的同意对话框。
///
/// [update] 为真时标题写成“用户须知有更新”，用在已经用过应用的设备上；[reportingEnabled]
/// 是匿名使用统计与崩溃与诊断上报共用开关的初始值，默认关闭。两份文件的入口放在正文里，以《用户须知》与《隐私政策》
/// 两条文字链出现，点开从服务端读取正文；回来之后对话框还在，已经勾选的状态不丢。
///
/// 对话框不能点外面或按返回键关掉，只有“同意并继续”与“暂时退出”两个出口：
/// 后者结束应用，不写同意也不写拒绝，下次启动重新询问。返回值是这次的选择，
/// 结束应用时为空；对话框只有同意一个出口，所以非空即表示已经同意，并带上
/// 统一隐私上报开关的取值。
Future<({bool reportingEnabled})?> showOnboardingConsent(
  BuildContext context, {
  required bool update,
  required bool reportingEnabled,
}) => showZhixinDialog<({bool reportingEnabled})>(
  context: context,
  barrierDismissible: false,
  builder: (context) =>
      _ConsentDialog(update: update, reportingEnabled: reportingEnabled),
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
    update:
        controller.record.completed ||
        (controller.needsTermsAnswer && controller.record.termsVersion > 0),
    reportingEnabled: controller.reportingEnabled,
  );
  if (choice == null) return false;
  // 先写同意文件，成功之后再写上报的说明状态：同意写不进去时不能留下
  // “已看过说明”的记录，免得下次启动把没同意的人当成已经看过上报说明。
  // 首页收到联网恢复后读 `noticeSeen` 会等这次写入落地，不重复弹窗。
  await controller.acceptTerms(finish: finish);
  try {
    if (!scope.dataReady) await scope.ready;
    await scope.accountServices.activeReport.completeNotice(
      enabled: choice.reportingEnabled,
      report: false,
    );
    if (report && choice.reportingEnabled) {
      unawaited(scope.accountServices.activeReport.reportIfDue());
    }
  } catch (_) {
    // 引导本身不依赖数据库；这里失败不影响继续。
  }
  return true;
}

class _ConsentDialog extends StatefulWidget {
  const _ConsentDialog({required this.update, required this.reportingEnabled});

  final bool update;
  final bool reportingEnabled;

  @override
  State<_ConsentDialog> createState() => _ConsentDialogState();
}

class _ConsentDialogState extends State<_ConsentDialog> {
  bool _checked = false;
  bool _showReportingDetails = false;
  late bool _reporting = widget.reportingEnabled;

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
                  ? '同意后可继续使用。暂时退出会关闭应用，下次启动时再确认。'
                  : '同意后即可登录、使用在线讲解、云同步与自动检查更新。暂时退出会关闭应用。',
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
              label: const Text('匿名使用统计与崩溃报告'),
              description: const Text('可选，不含学习内容，不关联账号。'),
              value: _reporting,
              onChange: (value) => setState(() => _reporting = value),
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Semantics(
                expanded: _showReportingDetails,
                child: forui.FButton(
                  variant: forui.FButtonVariant.ghost,
                  mainAxisSize: MainAxisSize.min,
                  onPress: () => setState(
                    () => _showReportingDetails = !_showReportingDetails,
                  ),
                  child: Text(_showReportingDetails ? '收起详情' : '收集哪些信息？'),
                ),
              ),
            ),
            if (_showReportingDetails)
              Text(
                '开启后每天最多发送一次$telemetryCollected。崩溃报告只含错误类型与代码位置。'
                '可在“设置 → 隐私与更新”中随时关闭。',
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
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
                      Navigator.of(context).pop((reportingEnabled: _reporting))
                : null,
            child: const Text('同意并继续'),
          ),
        ],
      ),
    );
  }
}
