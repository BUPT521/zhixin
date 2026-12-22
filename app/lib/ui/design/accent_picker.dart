import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import '../shared/workspace_widgets.dart';
import 'zhixin_form.dart';
import 'zhixin_segmented.dart';

/// 六个主题色的色块：设置页“外观”与首次启动引导的外观这一步共用。
///
/// 一行六个圆形色块，选中的带对勾与描边，点一下立即换色；主题色只换按钮、
/// 链接、选中态与强调卡片的颜色，页面与卡片底色不变。
class AccentPicker extends StatelessWidget {
  const AccentPicker({
    super.key,
    required this.selected,
    required this.onSelected,
    this.showLabel = true,
  });

  final ZhixinAccent selected;
  final ValueChanged<ZhixinAccent> onSelected;

  /// 是否显示“主题色”标题与一行说明；引导外观这一步的页面标题已经说明这件事，
  /// 不再重复。
  final bool showLabel;

  static const _swatchSize = 32.0;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showLabel) ...[
          Text(
            '主题色',
            style: theme.text.labelLarge.copyWith(
              color: theme.colors.onSurface,
            ),
          ),
          SizedBox(height: theme.space.xs),
          Text(
            '只换按钮、链接、选中态与强调卡片的颜色，页面与卡片保持中性色，不带主题色相。',
            style: theme.text.bodySmall.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
          SizedBox(height: theme.space.md),
        ],
        Row(
          children: [
            for (final accent in ZhixinAccent.values)
              Expanded(
                child: _AccentSwatch(
                  accent: accent,
                  selected: accent == selected,
                  onPressed: () => onSelected(accent),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// “深浅色 + 主题色”的外观块：设置页“外观”一节与引导的外观这一步共用。
///
/// 上方是深浅色三档，中间一条卡片分隔线，下面接 [AccentPicker]。深浅色与主题色
/// 的选中态都由调用方传入，点选之后的写盘与动效也留在页面里；[title] 是深浅色
/// 这一组的字段标题，[showLabel] 透传给 [AccentPicker] 决定要不要再写“主题色”
/// 标题——引导页的页面标题已经说明这一步在选外观，不再重复。
class AppearanceEditor extends StatelessWidget {
  const AppearanceEditor({
    super.key,
    required this.mode,
    required this.onModeChanged,
    required this.accent,
    required this.onAccentChanged,
    this.title,
    this.showLabel = true,
  });

  final ThemeMode mode;
  final ValueChanged<ThemeMode> onModeChanged;
  final ZhixinAccent accent;
  final ValueChanged<ZhixinAccent> onAccentChanged;

  /// 深浅色这一组的字段标题；为空时不加标题。
  final String? title;

  /// 是否显示 [AccentPicker] 的“主题色”标题与说明。
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    final segments = ZhixinSegmented<ThemeMode>(
      selected: mode,
      onChanged: onModeChanged,
      segments: const [
        ZhixinSegment(value: ThemeMode.system, label: '跟随系统'),
        ZhixinSegment(value: ThemeMode.light, label: '浅色'),
        ZhixinSegment(value: ThemeMode.dark, label: '深色'),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title case final title?)
          ZhixinFormField(label: title, child: segments)
        else
          segments,
        const CardDivider(),
        AccentPicker(
          selected: accent,
          onSelected: onAccentChanged,
          showLabel: showLabel,
        ),
      ],
    );
  }
}

class _AccentSwatch extends StatelessWidget {
  const _AccentSwatch({
    required this.accent,
    required this.selected,
    required this.onPressed,
  });

  final ZhixinAccent accent;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final duration = context.motionOf(theme.motion.fast);
    final curve = theme.motion.move;
    return Semantics(
      button: true,
      selected: selected,
      label: '${accent.label}主题色',
      excludeSemantics: true,
      onTap: onPressed,
      // 色块只有 32 见方，按下时的收缩比按钮再深一档，点一下才看得出反应。
      child: PressFeedback.scale(
        small: true,
        child: GestureDetector(
          onTap: onPressed,
          behavior: HitTestBehavior.opaque,
          child: SizedBox(
            height: 44,
            child: Center(
              child: AnimatedContainer(
                duration: duration,
                curve: curve,
                width: AccentPicker._swatchSize,
                height: AccentPicker._swatchSize,
                decoration: BoxDecoration(
                  color: accent.light,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected ? colors.onSurface : colors.outlineVariant,
                    width: 2,
                  ),
                ),
                // 对勾压在主色上：主色偏暗时用白，偏亮（深色的石墨）时用正文色。
                child: AnimatedOpacity(
                  opacity: selected ? 1 : 0,
                  duration: duration,
                  curve: curve,
                  child: Icon(
                    Icons.check,
                    size: 18,
                    color: accent.light.computeLuminance() > 0.4
                        ? colors.onSurface
                        : const Color(0xFFFFFFFF),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
