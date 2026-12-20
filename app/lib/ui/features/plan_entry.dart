import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/plan_search.dart';
import '../../application/plan_service.dart';
import '../../domain/models/study.dart';
import '../design/zhixin_toast.dart';
import '../shared/failure_feedback.dart';
import '../shared/goal_picker.dart';
import 'navigation.dart';
import 'plan_actions.dart';
import 'question_capture_button.dart';

/// 从待办事项直接进入关联的题目、讨论或材料位置（ADR-0121：废除 `study_plan` 入口）。
Future<void> openPlanItem(BuildContext context, PlanItem item) async {
  AppScope.maybeOf(context)?.recordTelemetryFeature('review_plan');
  if (item.questionId case final questionId?) {
    await openLearning(context, questionId, reviewMode: true);
    return;
  }
  if (item.conversationId case final conversationId?) {
    await openDiscussion(context, conversationId);
    return;
  }
  if (item.materialId case final materialId?) {
    await openMaterial(context, materialId, pageNo: item.pageNo);
    return;
  }
  if (context.mounted) {
    showToast(context, '这项待办还没有绑定题目或材料');
  }
}

/// 按编号读取一条事项并直接打开它的操作面板，不再先推入薄壳详情页（ADR-0153）。
Future<void> openPlanDetail(BuildContext context, String itemId) async {
  final scope = AppScope.of(context);
  scope.recordTelemetryFeature('review_plan');
  final plan = scope.study.plan;
  final PlanOverview overview;
  final PlanItem? item;
  try {
    overview = await plan.loadOverview(filter: PlanFilter.none);
    PlanItem? found;
    for (final candidate in overview.items) {
      if (candidate.id == itemId) {
        found = candidate;
        break;
      }
    }
    item = found ?? await plan.itemById(itemId);
  } catch (error, stack) {
    if (!context.mounted) return;
    showFailureToast(
      context,
      error,
      stack,
      action: '读取事项详情',
      kind: 'plan_item_detail_read',
      kept: '事项与学习记录没有改动',
    );
    return;
  }
  if (!context.mounted) return;
  if (item == null) {
    showToast(context, '没有找到这项事项，它可能已经被删除。');
    return;
  }
  await PlanActions(
    context: context,
    week: overview,
    goalName: (goalId) => goalNameOf(overview.goals, goalId),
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
    openDiscussion: openDiscussion,
    startReview: (goal) async {
      final ids = await scope.chat.learning.activeReviewIds(goalId: goal.id);
      if (!context.mounted) return;
      if (ids.isEmpty) {
        showToast(context, '这个目标下还没有可抽查的题目。');
        return;
      }
      await openReviewRound(context, ids);
    },
  ).openItem(item);
}
