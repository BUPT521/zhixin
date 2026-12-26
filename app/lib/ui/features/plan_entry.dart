import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../domain/models/study.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_toast.dart';
import '../shared/failure_feedback.dart';
import '../shared/workspace_widgets.dart' show GroupCard, GroupRow;
import 'navigation.dart';
import 'plan_actions.dart';
import 'question_capture_button.dart';

String _targetLabel(PlanTarget target) {
  if (target.isQuestion) return '题目';
  if (target.pageNo == null) return '材料';
  final unit = target.isFragment ? '个片段' : '页';
  return '材料 · 第 ${target.pageNo} $unit';
}

/// 一条待办只关联一项内容时直接打开，关联多项时保留用户选择的原题或材料页。
Future<void> openPlanItem(BuildContext context, PlanItem item) async {
  final scope = AppScope.maybeOf(context);
  scope?.recordTelemetryFeature('todo');
  if (item.targets.isEmpty) {
    showToast(
      context,
      item.hasUnavailableTargets ? '关联内容暂时无法打开' : '这条待办还没有关联题目',
    );
    return;
  }
  final epoch = scope?.study.continueLast.dataEpoch;
  final target =
      item.targets.singleOrNull ??
      await showZhixinSheet<PlanTarget>(
        context: context,
        title: item.title,
        builder: (sheet) => ZhixinSheetList(
          children: [
            GroupCard(
              children: [
                for (final (index, entry) in item.targets.indexed)
                  GroupRow(
                    title: entry.title.trim().isEmpty
                        ? '第 ${index + 1} 项'
                        : entry.title,
                    subtitle: _targetLabel(entry),
                    onPress: () => Navigator.pop(sheet, entry),
                  ),
              ],
            ),
          ],
        ),
      );
  if (target == null ||
      !context.mounted ||
      epoch != scope?.study.continueLast.dataEpoch) {
    return;
  }
  if (item.targets.length > 1 && scope != null) {
    // 面板展开期间可能有同步或删除，不能按变化后的顺序打开另一项。
    final PlanItem? current;
    try {
      current = await scope.study.plan.itemById(item.id);
    } catch (error, stack) {
      if (context.mounted) {
        showFailureToast(
          context,
          error,
          stack,
          action: '核对待办关联',
          kind: 'plan_item_detail_read',
        );
      }
      return;
    }
    if (!context.mounted || epoch != scope.study.continueLast.dataEpoch) return;
    if (current == null ||
        !current.targets.any(
          (entry) =>
              entry.isQuestion == target.isQuestion &&
              entry.id == target.id &&
              entry.pageNo == target.pageNo,
        )) {
      showToast(context, '关联内容已变化，请重新选择');
      return;
    }
  }
  if (target.isQuestion) {
    await openLearning(context, target.id, planItemId: item.id);
  } else {
    await openMaterial(
      context,
      target.id,
      pageNo: target.pageNo,
      planItemId: item.id,
    );
  }
}

/// 按编号读取一条待办并直接打开它的操作面板，不再先推入薄壳详情页（ADR-0153）。
Future<void> openPlanDetail(BuildContext context, String itemId) async {
  final scope = AppScope.of(context);
  scope.recordTelemetryFeature('todo');
  final plan = scope.study.plan;
  final PlanItem? item;
  try {
    item = await plan.itemById(itemId);
  } catch (error, stack) {
    if (!context.mounted) return;
    showFailureToast(
      context,
      error,
      stack,
      action: '读取待办详情',
      kind: 'plan_item_detail_read',
    );
    return;
  }
  if (!context.mounted) return;
  if (item == null) {
    showToast(context, '未找到该待办，可能已被删除。');
    return;
  }
  await PlanActions(
    context: context,
    openStudy: openPlanItem,
    redo: (context, item) {
      final questionId = item.questionId;
      if (questionId == null) return Future.value();
      return openFreshAttempt(context, questionId, planItemId: item.id);
    },
    captureForItem: (context, item) => captureQuestion(
      context,
      planItemId: item.id,
      onOpenLearning: (id) => openLearning(context, id, planItemId: item.id),
    ),
  ).openItem(item);
}
