import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../domain/models/study.dart';
import '../design/zhixin_toast.dart';
import '../shared/failure_feedback.dart';
import 'navigation.dart';
import 'plan_actions.dart';
import 'question_capture_button.dart';

/// 从待办直接进入关联的题目（ADR-0121：废除 `study_plan` 入口）。
///
/// schema 42 起 `plan_item` 只关联题目，不再关联讨论或材料页。
Future<void> openPlanItem(BuildContext context, PlanItem item) async {
  AppScope.maybeOf(context)?.recordTelemetryFeature('review_plan');
  if (item.questionId case final questionId?) {
    await openLearning(context, questionId, reviewMode: true);
    return;
  }
  if (context.mounted) {
    showToast(context, '这条待办还没有关联题目');
  }
}

/// 按编号读取一条待办并直接打开它的操作面板，不再先推入薄壳详情页（ADR-0153）。
Future<void> openPlanDetail(BuildContext context, String itemId) async {
  final scope = AppScope.of(context);
  scope.recordTelemetryFeature('review_plan');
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
      kept: '待办与学习记录没有改动',
    );
    return;
  }
  if (!context.mounted) return;
  if (item == null) {
    showToast(context, '没有找到这条待办，它可能已经被删除。');
    return;
  }
  await PlanActions(
    context: context,
    openStudy: openPlanItem,
    redo: (context, item) {
      final questionId = item.questionId;
      if (questionId == null) return Future.value();
      return openLearning(
        context,
        questionId,
        planItemId: item.id,
        reviewMode: true,
        startRedo: true,
      );
    },
    captureForItem: (context, item) => captureQuestion(
      context,
      planItemId: item.id,
      onOpenLearning: (id) => openLearning(context, id, planItemId: item.id),
    ),
  ).openItem(item);
}
