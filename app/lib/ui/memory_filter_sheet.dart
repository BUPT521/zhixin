import 'package:material_ui/material_ui.dart';

import '../application/memory_service.dart';
import '../domain/models/memory.dart';
import 'workspace_widgets.dart';
import 'zhixin_sheet.dart';
import 'zhixin_sheet_options.dart';

/// 记忆查找的一次筛选选择：三组条件里只改一组，其余沿用打开面板时的值。
typedef MemoryFilterChoice = ({
  MemoryKind? kind,
  MemoryStatus status,
  MemoryScopeFilter scope,
});

/// 记忆查找的筛选面板：类别、状态与适用范围三组单选，每组选中一项就生效并收起。
///
/// 三个条件放在同一张面板里，用户不必先判断该去哪一枚按钮；已经筛过时标题右侧
/// 给出“清除”，一次把三组条件都改回默认。已删除的条目只提示到数据版本追溯，
/// 这一句写在状态一组的说明里。
Future<void> showMemoryFilterSheet(
  BuildContext context, {
  required MemoryKind? kind,
  required MemoryStatus status,
  required MemoryScopeFilter scope,
  required Map<MemoryScopeFilter, String> scopeOptions,
  required ValueChanged<MemoryFilterChoice> onSelected,
}) async {
  final active = kind != null || status != MemoryStatus.active || !scope.isAll;
  await showZhixinSheet<void>(
    context: context,
    title: '筛选记忆',
    subtitle: '按正文、类别、适用范围与状态筛选；查找只在本机完成，不调用模型。',
    trailing: active
        ? ZhixinSheetClearButton(
            key: const ValueKey('memory-filter-clear'),
            onCleared: () => onSelected((
              kind: null,
              status: MemoryStatus.active,
              scope: const MemoryScopeFilter.all(),
            )),
          )
        : null,
    detents: const [0.78, 0.92],
    builder: (sheetContext) {
      void close() => Navigator.of(sheetContext).pop();
      void choose(MemoryFilterChoice next) {
        close();
        onSelected(next);
      }

      String scopeKey(MemoryScopeFilter filter) => filter.scope == null
          ? (filter.onlyUnscoped ? 'unscoped' : 'all')
          : 'scoped-${filter.scope}';

      return ZhixinSheetList(
        children: [
          const ZhixinSheetSection(first: true, title: '类别'),
          GroupCard(
            children: [
              ZhixinSheetOption(
                key: const ValueKey('memory-filter-kind-all'),
                title: '全部类别',
                selected: kind == null,
                onPress: () =>
                    choose((kind: null, status: status, scope: scope)),
              ),
              for (final item in MemoryKind.values)
                if (item != MemoryKind.unknown)
                  ZhixinSheetOption(
                    key: ValueKey('memory-filter-kind-${item.value}'),
                    title: item.label,
                    selected: kind == item,
                    onPress: () =>
                        choose((kind: item, status: status, scope: scope)),
                  ),
            ],
          ),
          const ZhixinSheetSection(
            title: '状态',
            description: '默认只列有效与已过期的记忆；已删除的条目只提示去数据版本追溯。',
          ),
          GroupCard(
            children: [
              ZhixinSheetOption(
                key: const ValueKey('memory-filter-status-active'),
                title: '有效与已过期',
                selected: status == MemoryStatus.active,
                onPress: () => choose((
                  kind: kind,
                  status: MemoryStatus.active,
                  scope: scope,
                )),
              ),
              ZhixinSheetOption(
                key: const ValueKey('memory-filter-status-deleted'),
                title: '已删除',
                selected: status == MemoryStatus.deleted,
                onPress: () => choose((
                  kind: kind,
                  status: MemoryStatus.deleted,
                  scope: scope,
                )),
              ),
            ],
          ),
          const ZhixinSheetSection(
            title: '适用范围',
            description: '按记忆挂靠的目标或材料筛选；也可以只看不限定范围的学习记忆。',
          ),
          GroupCard(
            children: [
              for (final entry in scopeOptions.entries)
                ZhixinSheetOption(
                  key: ValueKey('memory-filter-scope-${scopeKey(entry.key)}'),
                  title: entry.value,
                  selected: scope == entry.key,
                  onPress: () =>
                      choose((kind: kind, status: status, scope: entry.key)),
                ),
            ],
          ),
        ],
      );
    },
  );
}
