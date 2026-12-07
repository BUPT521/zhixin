import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
import 'theme.dart';
import 'zhixin_glass.dart';

import 'workspace_widgets.dart';

/// 筛选菜单里的一个选项：业务值加上界面上的名称。
class ZhixinFilterOption<T> {
  const ZhixinFilterOption({required this.value, required this.label});

  final T value;
  final String label;
}

/// 筛选菜单里的一组选项；组标题与说明只在菜单里出现一次。
///
/// 选项多的时候按“范围、目标、材料”分组，组标题下面那一句说明这组选项的
/// 作用，选中的一项在右侧画对勾；只有一组时不写标题，菜单里直接列选项。
class ZhixinFilterSection<T> {
  const ZhixinFilterSection({
    this.title,
    this.description,
    required this.options,
  });

  final String? title;
  final String? description;
  final List<ZhixinFilterOption<T>> options;
}

/// 筛选菜单底部的额外动作，例如日期筛选里的“选择日期…”。
class ZhixinFilterAction {
  const ZhixinFilterAction({required this.label, required this.onSelected});

  final String label;
  final VoidCallback onSelected;
}

/// 记录、安排、记忆与材料筛选共用的一枚筛选按钮：点开是分组选项菜单。
///
/// 触发器的写法只在这里定义一次：outline 小按钮，左边是这一项筛选的图标，
/// 文字是“标签：当前值”，宽度最多 180，右边一个下箭头。当前值不是默认的
/// “全部”时改用次色底，用户一眼能看出哪几项筛选项生效了。菜单里的选项按
/// [sections] 分组，选中的一项画对勾；[actions] 排在最后，用于打开日期选择
/// 这类不在列表里的入口。
class ZhixinFilterMenu<T> extends StatefulWidget {
  const ZhixinFilterMenu({
    super.key,
    required this.semanticsLabel,
    required this.label,
    required this.valueLabel,
    required this.icon,
    required this.sections,
    required this.isSelected,
    required this.onSelected,
    this.actions = const [],
    this.active = false,
    this.menuMaxWidth = 320,
    this.control,
    this.onOpenChanged,
  });

  /// 读屏读出的这一项筛选的名称，例如“按目标筛选”。
  final String semanticsLabel;

  /// 触发器上的标签，例如“目标”。
  final String label;

  /// 当前选中的值，例如“全部”或某个目标的名称。
  final String valueLabel;

  /// 触发器左侧的图标，与菜单里这一项筛选的含义对应。
  final IconData icon;

  final List<ZhixinFilterSection<T>> sections;
  final bool Function(T value) isSelected;
  final ValueChanged<T> onSelected;

  /// 菜单底部的额外动作；为空时菜单只列选项。
  final List<ZhixinFilterAction> actions;

  /// 当前值不是默认值时由调用方传入真，触发器改用次色底。
  final bool active;

  /// 菜单的最大宽度。
  final double menuMaxWidth;

  /// 菜单显示与否的控制方式；默认自己管，打开与收起时回调 [onOpenChanged]。
  ///
  /// 页面需要在返回键时先收起菜单、或者打开菜单前收起键盘时，传入
  /// `FPopoverControl.lifted` 自己控制，并把打开与收起的状态变化写进
  /// 这个控制器的 `onChange`。
  final forui.FPopoverControl? control;

  /// 菜单打开或收起时回调；传了 [control] 时由控制器自己回调，这里不再调用。
  final ValueChanged<bool>? onOpenChanged;

  @override
  State<ZhixinFilterMenu<T>> createState() => _ZhixinFilterMenuState<T>();
}

class _ZhixinFilterMenuState<T> extends State<ZhixinFilterMenu<T>> {
  /// 调用方没有给控制器时自己管一个；给了就每次都用调用方的，支持它每帧换新值
  /// （`FPopoverControl.lifted` 常见这种写法，缓存第一份会让后续的 shown 不生效）。
  late final forui.FPopoverControl _owned = forui.FPopoverControl.managed(
    onChange: widget.onOpenChanged,
  );

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return forui.FPopoverMenu.tiles(
      control: widget.control ?? _owned,
      semanticsLabel: widget.semanticsLabel,
      barrierSemanticsLabel: '关闭${widget.semanticsLabel}',
      menuAnchor: AlignmentDirectional.topStart,
      childAnchor: AlignmentDirectional.bottomStart,
      style: ZhixinGlass.popoverMenuStyle(
        context,
        maxWidth: widget.menuMaxWidth,
      ),
      builder: (context, controller, _) => forui.FButton(
        variant: widget.active
            ? forui.FButtonVariant.secondary
            : forui.FButtonVariant.outline,
        size: forui.FButtonSizeVariant.sm,
        mainAxisSize: MainAxisSize.min,
        onPress: () {
          ZhixinHaptics.selection();
          controller.toggle();
        },
        prefix: Icon(widget.icon, size: 16),
        suffix: const Icon(FLucideIcons.chevronDown, size: 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 180),
          child: Text(
            '${widget.label}：${widget.valueLabel}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
      menuBuilder: (context, controller, _) => [
        for (final section in widget.sections) ...[
          if (section.title case final title?)
            forui.FTileGroup(
              children: [
                GroupMenuRow(
                  title: title,
                  subtitle: section.description,
                  enabled: false,
                  titleStyle: theme.text.labelLarge.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                  subtitleStyle: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          forui.FTileGroup(
            children: [
              for (final option in section.options)
                GroupMenuRow(
                  title: option.label,
                  selected: widget.isSelected(option.value),
                  onPress: () {
                    ZhixinHaptics.selection();
                    controller.hide();
                    widget.onSelected(option.value);
                  },
                ),
            ],
          ),
        ],
        if (widget.actions.isNotEmpty)
          forui.FTileGroup(
            children: [
              for (final action in widget.actions)
                GroupMenuRow(
                  title: action.label,
                  onPress: () {
                    ZhixinHaptics.selection();
                    controller.hide();
                    action.onSelected();
                  },
                ),
            ],
          ),
      ],
    );
  }
}
