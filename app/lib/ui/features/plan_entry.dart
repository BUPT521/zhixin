import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../domain/models/study.dart';
import 'navigation.dart';
import '../design/zhixin_toast.dart';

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
