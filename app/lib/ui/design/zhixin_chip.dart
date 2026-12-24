import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// 筛选胶囊：学习库的标签条、题目筛选、查找范围与各范围的筛选共用这一种写法。
///
/// 选中或已经筛过时用主色浅底配主色文字，其余用控件面配次要文字；点开面板的
/// 胶囊传 [menu]，在行尾画下拉箭头，并用选中的条件作标签。胶囊看得见的部分高
/// 36，可点区域上下撑到 [ZhixinSpace.controlHeight]，左右各多出 [_sideInset]，
/// 相邻两枚的可点区域因此正好相接，中间没有点不到的空隙。
class ZhixinChip extends StatelessWidget {
  const ZhixinChip({
    super.key,
    required this.label,
    required this.onPressed,
    this.onLongPress,
    this.selected = false,
    this.icon,
    this.menu = false,
    this.exclusive = false,
    this.dense = false,
    this.semanticsLabel,
  });

  final String label;
  final VoidCallback onPressed;
  final VoidCallback? onLongPress;
  final bool selected;
  final IconData? icon;

  /// 点开后出现选项面板。
  final bool menu;

  /// 属于一组互斥选项，读屏按单选朗读。
  final bool exclusive;

  /// 矮窗口里可点高度降到 44，给列表多留几行像素；外观不变。
  final bool dense;

  /// 读屏文字；为空时读 [label]。
  final String? semanticsLabel;

  static const double _height = 36;
  static const double _denseHitHeight = 44;
  static const double _sideInset = 4;

  /// 标签名与材料名可能很长，超出后截断，不让一枚胶囊占满整行。
  static const double _maxLabelWidth = 220;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final foreground = selected ? colors.primary : colors.onSurfaceVariant;
    return forui.FTappable.static(
      selected: selected,
      semanticsInMutuallyExclusiveGroup: exclusive ? true : null,
      semanticsLabel: semanticsLabel ?? (menu ? '$label，点开筛选' : label),
      excludeSemantics: true,
      behavior: HitTestBehavior.opaque,
      onPress: onPressed,
      onLongPress: onLongPress,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: dense ? _denseHitHeight : ZhixinSpace.controlHeight,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: _sideInset),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: PressFeedback.scale(
              child: AnimatedContainer(
                duration: context.motionOf(theme.motion.fast),
                constraints: const BoxConstraints(minHeight: _height),
                padding: EdgeInsets.only(
                  left: icon == null ? 14 : 12,
                  right: menu ? 10 : 14,
                ),
                decoration: ShapeDecoration(
                  color: selected
                      ? colors.primarySoft
                      : colors.surfaceContainerHigh,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: theme.radius.pill,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (icon != null) ...[
                      Icon(icon, size: 16, color: foreground),
                      const SizedBox(width: 4),
                    ],
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: _maxLabelWidth,
                      ),
                      // 选中与否同一个字重，切换时胶囊宽度不变，后面的不会挪动。
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.text.labelLarge.copyWith(
                          color: foreground,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    if (menu) ...[
                      const SizedBox(width: 4),
                      Icon(
                        FLucideIcons.chevronDown,
                        size: 14,
                        color: foreground,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 一行可以横向滑动的 [ZhixinChip]，首尾两枚与页边对齐。
class ZhixinChipBar extends StatelessWidget {
  const ZhixinChipBar({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.symmetric(
        horizontal: context.zhixin.space.page - ZhixinChip._sideInset,
      ),
      child: Row(children: children),
    ),
  );
}
