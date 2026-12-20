/// 近期目标、待办事项与学习目标（01 第 4 章）。
library;

import '../rules/coded_enum.dart';

/// 学习目标（01 `learning_goal`）。
///
/// 只承载名称与可选截止日期，用于学习库分组筛选与按课程统计。
class LearningGoal {
  const LearningGoal({
    required this.id,
    required this.title,
    this.targetDate,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
  });

  final String id;
  final String title;
  final String? targetDate;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  bool get active => deletedAt == null;
  bool get deleted => deletedAt != null;
}

enum PlanItemStatus implements CodedEnum {
  todo('todo', '待办'),
  done('done', '已完成'),
  unknown('', '状态未知');

  const PlanItemStatus(this.value, this.label);

  @override
  final String value;

  @override
  final String label;

  bool get open => this == todo;

  static PlanItemStatus fromValue(String? value) =>
      codedValueOr(PlanItemStatus.values, value, unknown: unknown);
}

/// 极简待办与复习入口（01 `plan_item`，ADR-0154 决定 3）。
///
/// 只保留题目关联、标题、两态状态与可选开始日期；首屏待办区块把人工待办与
/// 依据 `question.next_review_at` 到期的复习题目合并展示，到期复习按题目去重。
class PlanItem {
  const PlanItem({
    required this.id,
    this.questionId,
    required this.title,
    this.status = PlanItemStatus.todo,
    this.startAt,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
  });

  final String id;
  final String? questionId;
  final String title;
  final PlanItemStatus status;

  /// 可选的开始日期（`YYYY-MM-DD`）或时刻（UTC ISO-8601）。
  final DateTime? startAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  bool get open => deletedAt == null && status.open;
  bool get done => status == PlanItemStatus.done;
  bool get deleted => deletedAt != null;
  bool get isReview => questionId != null;
}
