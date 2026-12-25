import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
import 'theme.dart';
import 'zhixin_glass.dart';
import 'zhixin_icon_button.dart';
import '../shared/workspace_widgets.dart';

/// 一项菜单：文字、选中状态、图标、危险标识、分组分隔与禁用说明。
class ZhixinMenuItem {
  const ZhixinMenuItem({
    required this.label,
    this.onSelected,
    this.enabled = true,
    this.selected = false,
    this.subtitle,
    this.icon,
    this.destructive = false,
    this.dividerBefore = false,
  });

  final String label;
  final VoidCallback? onSelected;
  final bool enabled;
  final bool selected;
  final String? subtitle;
  final IconData? icon;
  final bool destructive;
  final bool dividerBefore;
}

/// 用 FPopoverMenu 承担原 PopupMenuButton 的菜单：触发器由调用方给，菜单项按顺序排。
class ZhixinMenu extends StatelessWidget {
  const ZhixinMenu({
    required this.semanticsLabel,
    this.items = const [],
    this.itemsBuilder,
    required this.triggerBuilder,
    this.control = const forui.FPopoverControl.managed(),
    super.key,
  });

  final String semanticsLabel;
  final List<ZhixinMenuItem> items;
  final List<ZhixinMenuItem> Function()? itemsBuilder;
  final Widget Function(
    BuildContext context,
    forui.FPopoverController controller,
  )
  triggerBuilder;

  /// 菜单显示与否的控制方式；默认自己管，点开与关掉都交给浮层控制器。
  final forui.FPopoverControl control;

  static List<List<ZhixinMenuItem>> _groupItems(List<ZhixinMenuItem> items) {
    final groups = <List<ZhixinMenuItem>>[];
    var current = <ZhixinMenuItem>[];
    for (final item in items) {
      if (item.dividerBefore && current.isNotEmpty) {
        groups.add(current);
        current = <ZhixinMenuItem>[];
      }
      current.add(item);
    }
    if (current.isNotEmpty) groups.add(current);
    return groups;
  }

  @override
  Widget build(BuildContext context) {
    final resolved = itemsBuilder?.call() ?? items;
    final groups = _groupItems(resolved);
    final hasIcons = resolved.any((item) => item.icon != null);
    final grouped = groups.length > 1;
    final theme = context.zhixin;
    final colors = theme.colors;
    final fColors = forui.FTheme.of(context).colors;
    return forui.FPopoverMenu.tiles(
      control: control,
      style: ZhixinGlass.popoverMenuStyle(
        context,
        maxWidth: hasIcons ? 248 : null,
      ),
      semanticsLabel: semanticsLabel,
      barrierSemanticsLabel: '关闭$semanticsLabel',
      menuAnchor: AlignmentDirectional.topEnd,
      childAnchor: AlignmentDirectional.bottomEnd,
      builder: (context, controller, _) => triggerBuilder(context, controller),
      menuBuilder: (context, controller, _) => [
        for (final group in groups)
          forui.FTileGroup(
            divider: grouped
                ? forui.FItemDivider.none
                : forui.FItemDivider.indented,
            children: [
              for (final item in group)
                GroupMenuRow(
                  leading: item.icon == null
                      ? null
                      : Icon(
                          item.icon,
                          size: 18,
                          color: !item.enabled
                              ? fColors.disable(colors.onSurfaceVariant)
                              : item.destructive
                              ? colors.error
                              : colors.onSurfaceVariant,
                        ),
                  title: item.label,
                  titleStyle: item.destructive
                      ? theme.text.bodyLarge.copyWith(color: colors.error)
                      : null,
                  subtitle: item.subtitle,
                  enabled: item.enabled,
                  selected: item.selected,
                  onPress: item.enabled
                      ? () {
                          ZhixinHaptics.selection();
                          controller.hide();
                          item.onSelected?.call();
                        }
                      : null,
                ),
            ],
          ),
      ],
    );
  }
}

/// 三横点触发的菜单，多数列表项的“更多”入口用这一种。
///
/// 菜单要等到点开时才挂出来。一个 [ZhixinMenu] 带一套浮层控制器、焦点域与
/// 弹出层，记录列表一屏就有七八行，快速滑过时每帧都要新建几行；改成点开才
/// 挂之后，没点开的行只有一个普通图标按钮，滑过去不再付这份建树开销。
Widget moreMenu({
  List<ZhixinMenuItem> items = const [],
  List<ZhixinMenuItem> Function()? itemsBuilder,
  String label = '更多',
  IconData icon = FLucideIcons.ellipsis,
}) => _LazyMoreMenu(
  items: items,
  itemsBuilder: itemsBuilder,
  label: label,
  icon: icon,
);

class _LazyMoreMenu extends StatefulWidget {
  const _LazyMoreMenu({
    required this.items,
    required this.itemsBuilder,
    required this.label,
    required this.icon,
  });

  final List<ZhixinMenuItem> items;
  final List<ZhixinMenuItem> Function()? itemsBuilder;
  final String label;
  final IconData icon;

  @override
  State<_LazyMoreMenu> createState() => _LazyMoreMenuState();
}

class _LazyMoreMenuState extends State<_LazyMoreMenu> {
  /// 点开过一次就保持挂载；关掉之后再次点击由同一个浮层控制器打开，
  /// 这样反复开关不必重建菜单，也没有第二次建树。
  bool _opened = false;

  @override
  Widget build(BuildContext context) {
    if (!_opened) {
      return ZhixinIconButton(
        tooltip: widget.label,
        icon: widget.icon,
        onPressed: () {
          ZhixinHaptics.selection();
          setState(() => _opened = true);
        },
      );
    }
    return ZhixinMenu(
      semanticsLabel: widget.label,
      items: widget.items,
      itemsBuilder: widget.itemsBuilder,
      // 点开发生在上一帧，这一次建树直接把菜单显示出来，用户只点一下。
      control: const forui.FPopoverControl.managed(initial: true),
      triggerBuilder: (context, controller) => ZhixinIconButton(
        tooltip: widget.label,
        icon: widget.icon,
        onPressed: () {
          ZhixinHaptics.selection();
          controller.toggle();
        },
      ),
    );
  }
}
