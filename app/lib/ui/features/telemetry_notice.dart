import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../application/active_report_service.dart';
import '../shared/copy.dart';
import '../design/zhixin_dialog.dart';

/// 首次启动时说明匿名使用统计（ADR-0019），只出现一次。
///
/// 说明看过之前 [ActiveReportService] 不上报；用户在这里选择关闭时，设置页的
/// 开关同步关闭。默认保持开启，与 ADR-0019 的“默认开启、可以关闭”一致。
Future<void> showTelemetryNoticeIfNeeded(
  BuildContext context,
  ActiveReportService report,
) async {
  if (await report.noticeSeen()) return;
  if (!context.mounted) return;

  final keep = await showZhixinAlert<bool>(
    context: context,
    title: '关于使用统计',
    content: const Text(
      '知新在不登录时每天最多向服务端上报一次匿名活跃：一个$telemetryCollected；'
      '$telemetrySignedIn。当天首次使用新功能时只补报尚未发送的功能名称，'
      '不写匿名活跃。\n\n'
      '采集范围、用途与保存期限见《隐私政策》第二部分；可以随时在“设置 → 诊断与隐私”里关闭，'
      '关闭之后不再上报，已经上报的记录保留。',
    ),
    actions: [
      forui.FButton(
        variant: forui.FButtonVariant.ghost,
        mainAxisSize: MainAxisSize.min,
        onPress: () => Navigator.of(context).pop(false),
        child: const Text('关闭上报'),
      ),
      forui.FButton(
        mainAxisSize: MainAxisSize.min,
        onPress: () => Navigator.of(context).pop(true),
        child: const Text('保持开启'),
      ),
    ],
  );
  // 关闭弹窗（返回空）按默认开启处理：用户已经看过说明，之后仍可在设置里关闭。
  await report.completeNotice(enabled: keep ?? true);
}
