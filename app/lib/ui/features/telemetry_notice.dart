import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../application/active_report_service.dart';
import '../shared/copy.dart';
import '../design/zhixin_dialog.dart';

/// 首次启动时的隐私上报说明，只出现一次。
///
/// 匿名使用统计与崩溃与诊断上报共用一个开关（ADR-0154 决定 4）：说明看过之前
/// [ActiveReportService] 不上报；用户在这里选择开启时，设置页的开关同步打开。
/// 默认关闭，内测包与公开包同一口径，取代 ADR-0130 的内测包默认开启。
Future<void> showReportingNoticeIfNeeded(
  BuildContext context,
  ActiveReportService report,
) async {
  if (await report.noticeSeen()) return;
  if (!context.mounted) return;

  final keep = await showZhixinAlert<bool>(
    context: context,
    title: '关于使用统计与诊断',
    content: const Text(
      '默认关闭。开启后每天最多上报一次$telemetryCollected和崩溃报告（仅含错误类型与代码位置）。\n\n'
      '详情见《隐私政策》，可随时在“设置 → 隐私与更新”中打开或关闭。',
    ),
    actions: [
      forui.FButton(
        variant: forui.FButtonVariant.ghost,
        mainAxisSize: MainAxisSize.min,
        onPress: () => Navigator.of(context).pop(false),
        child: const Text('保持关闭'),
      ),
      forui.FButton(
        mainAxisSize: MainAxisSize.min,
        onPress: () => Navigator.of(context).pop(true),
        child: const Text('开启上报'),
      ),
    ],
  );
  // 关闭弹窗（返回空）按默认关闭处理：用户已经看过说明，之后仍可在设置里打开。
  await report.completeNotice(enabled: keep ?? false);
}
