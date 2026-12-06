import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
import 'theme.dart';

/// 勾选框：用于一张清单里同时选多项，例如可发送范围里勾选材料。
///
/// 打开与关闭给一次轻触反馈，标签文字与 [ZhixinSwitch] 用同一档正文字号；单个
/// 是/否的选择仍用 [ZhixinSwitch]，两者不混在同一张表单里。
class ZhixinCheckbox extends StatelessWidget {
  const ZhixinCheckbox({
    super.key,
    required this.value,
    required this.onChange,
    this.label,
    this.semanticsLabel,
  });

  final bool value;

  /// 为空时勾选框不可用。
  final ValueChanged<bool>? onChange;

  final Widget? label;

  /// 没有可见标签时的读屏名称。
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final onChanged = onChange == null
        ? null
        : (bool next) {
            ZhixinHaptics.selection();
            onChange!(next);
          };
    final label = this.label;
    return forui.FCheckbox(
      value: value,
      onChange: onChanged,
      semanticsLabel: semanticsLabel,
      label: label == null
          ? null
          : DefaultTextStyle.merge(
              style: theme.text.bodyMedium.copyWith(
                color: theme.colors.onSurface,
              ),
              child: label,
            ),
    );
  }
}
