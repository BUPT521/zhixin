import 'package:material_ui/material_ui.dart' hide Material;

import '../../domain/models/evidence.dart';
import '../../domain/models/material.dart';
import '../../domain/models/study.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';

/// 记录查找的筛选面板：查找范围按“本机全部记录、一个目标、一份材料”三组列出。
///
/// 与记录列表的筛选面板（`records_filter_sheet.dart`）分开：列表页筛的是作答
/// 状态与目标归属，查找页筛的是这一次查找的范围，选项来源与作用都不同。选中
/// 一项就生效并收起面板；已经筛过时标题右侧给出“清除”。范围只影响这一次查找，
/// 回答时使用的范围由当前讨论决定，这一句写在面板副标题里，不随选项滚动。
Future<void> showRecordsSearchFilterSheet(
  BuildContext context, {
  required List<LearningGoal> goals,
  required List<Material> materials,
  required EvidenceScope scope,
  required ValueChanged<EvidenceScope> onSelected,
}) async {
  final scoped = scope.kind != EvidenceScopeKind.all;
  await showZhixinSheet<void>(
    context: context,
    title: '筛选记录',
    subtitle: '只影响这一次查找；回答时使用的范围由当前讨论决定。',
    trailing: scoped
        ? ZhixinSheetClearButton(
            key: const ValueKey('records-search-filter-clear'),
            onCleared: () => onSelected(const EvidenceScope.userAll()),
          )
        : null,
    detents: const [0.78, 0.92],
    builder: (sheetContext) {
      void close() => Navigator.of(sheetContext).pop();
      void choose(EvidenceScope next) {
        close();
        onSelected(next);
      }

      return ZhixinSheetList(
        children: [
          const ZhixinSheetSection(first: true, title: '查找范围'),
          GroupCard(
            children: [
              ZhixinSheetOption(
                key: const ValueKey('records-search-filter-scope-all'),
                title: '本机全部记录',
                selected: !scoped,
                onPress: () => choose(const EvidenceScope.userAll()),
              ),
            ],
          ),
          if (goals.isNotEmpty) ...[
            const ZhixinSheetSection(title: '目标'),
            GroupCard(
              children: [
                for (final goal in goals)
                  ZhixinSheetOption(
                    key: ValueKey('records-search-filter-goal-${goal.id}'),
                    title: goal.title,
                    selected:
                        scope.kind == EvidenceScopeKind.goal &&
                        scope.goalId == goal.id,
                    onPress: () => choose(EvidenceScope.userGoal(goal.id)),
                  ),
              ],
            ),
          ],
          if (materials.isNotEmpty) ...[
            const ZhixinSheetSection(
              title: '材料',
              description: '按材料筛选时只返回这份材料的页。',
            ),
            GroupCard(
              children: [
                for (final material in materials)
                  ZhixinSheetOption(
                    key: ValueKey(
                      'records-search-filter-material-${material.id}',
                    ),
                    title: material.title,
                    selected:
                        scope.kind == EvidenceScopeKind.material &&
                        scope.materialId == material.id,
                    onPress: () =>
                        choose(EvidenceScope.userMaterial(material.id)),
                  ),
              ],
            ),
          ],
        ],
      );
    },
  );
}
