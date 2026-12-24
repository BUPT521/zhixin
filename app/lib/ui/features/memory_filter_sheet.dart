import 'package:material_ui/material_ui.dart';

import '../shared/workspace_widgets.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';

/// 记忆查找的一次筛选选择：置顶常驻与删除状态两组。
typedef MemoryFilterChoice = ({bool onlyPinned, bool onlyDeleted});

/// 记忆查找的筛选面板：是否置顶与删除状态两组，选中一项就生效并收起。
Future<void> showMemoryFilterSheet(
  BuildContext context, {
  required bool onlyPinned,
  required bool onlyDeleted,
  required ValueChanged<MemoryFilterChoice> onSelected,
}) async {
  final active = onlyPinned || onlyDeleted;
  await showZhixinSheet<void>(
    context: context,
    title: '筛选记忆',
    subtitle: '按正文、置顶与状态筛选；查找只在本机完成，不调用模型。',
    trailing: active
        ? ZhixinSheetClearButton(
            key: const ValueKey('memory-filter-clear'),
            onCleared: () =>
                onSelected((onlyPinned: false, onlyDeleted: false)),
          )
        : null,
    detents: standardSheetDetents,
    builder: (sheetContext) {
      void close() => Navigator.of(sheetContext).pop();
      void choose(MemoryFilterChoice next) {
        close();
        onSelected(next);
      }

      return ZhixinSheetList(
        children: [
          const ZhixinSheetSection(first: true, title: '常驻筛选'),
          GroupCard(
            children: [
              ZhixinSheetOption(
                key: const ValueKey('memory-filter-pinned-all'),
                title: '全部记忆',
                selected: !onlyPinned,
                onPress: () =>
                    choose((onlyPinned: false, onlyDeleted: onlyDeleted)),
              ),
              ZhixinSheetOption(
                key: const ValueKey('memory-filter-pinned-only'),
                title: '仅置顶常驻',
                selected: onlyPinned,
                onPress: () =>
                    choose((onlyPinned: true, onlyDeleted: onlyDeleted)),
              ),
            ],
          ),
          const ZhixinSheetSection(
            title: '状态',
            description: '默认只列有效与已过期的记忆；也可切换查看并恢复已删除的记忆。',
          ),
          GroupCard(
            children: [
              ZhixinSheetOption(
                key: const ValueKey('memory-filter-status-active'),
                title: '有效与已过期',
                selected: !onlyDeleted,
                onPress: () =>
                    choose((onlyPinned: onlyPinned, onlyDeleted: false)),
              ),
              ZhixinSheetOption(
                key: const ValueKey('memory-filter-status-deleted'),
                title: '已删除',
                selected: onlyDeleted,
                onPress: () =>
                    choose((onlyPinned: onlyPinned, onlyDeleted: true)),
              ),
            ],
          ),
        ],
      );
    },
  );
}
