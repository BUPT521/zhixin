/// 标签与待办事项（01 第 4 章）。
library;

import '../rules/coded_enum.dart';

/// 标签（01 `tag`，清单 B5）。
///
/// 材料、讨论与题目都可以带多个标签；[title] 是显示名，[isPinned] 表示常用，
/// 常用的标签出现在学习库筛选条上，并决定取证范围与模型上下文里的“当前标签”。
class Tag {
  const Tag({
    required this.id,
    required this.title,
    this.targetDate,
    this.isPinned = false,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
  });

  final String id;

  /// 标签显示名；新建时已经按规范化名称去空白与转小写。
  final String title;

  /// 可选的截止日期（`YYYY-MM-DD`），进入模型上下文。
  final String? targetDate;

  /// 是否常用；学习库筛选条只列常用标签（清单 B5）。
  final bool isPinned;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  /// 字段名统一为 `name` 的读取入口；存储列与旧字段名仍是 `title`。
  String get name => title;

  bool get active => deletedAt == null;
  bool get deleted => deletedAt != null;

  Tag copyWith({
    String? title,
    String? targetDate,
    bool clearTargetDate = false,
    bool? isPinned,
  }) => Tag(
    id: id,
    title: title ?? this.title,
    targetDate: clearTargetDate ? null : (targetDate ?? this.targetDate),
    isPinned: isPinned ?? this.isPinned,
    createdAt: createdAt,
    updatedAt: updatedAt,
    deletedAt: deletedAt,
  );
}

/// 旧的领域名保留为别名，调用方逐步改用 [Tag]。
typedef LearningGoal = Tag;

/// 稳定的标签展示顺序：常用在前，同一组内按名称升序。
///
/// 关联表的行序取决于建立时间与主键，同一批关联在同一时刻写入时顺序不稳定；
/// 界面与提示词都按这一份顺序读出。
List<Tag> orderedTags(Iterable<Tag> tags) {
  final list = [...tags];
  list.sort((left, right) {
    if (left.isPinned != right.isPinned) return left.isPinned ? -1 : 1;
    final byName = left.title.compareTo(right.title);
    return byName != 0 ? byName : left.id.compareTo(right.id);
  });
  return list;
}

/// 待办的两态状态。
///
/// 新版写入本版本不认识的状态时按 [unknown] 读回，界面显示为“待办”，但
/// [open] 只认 [todo]，读不到的状态不能被勾选完成（清单 A2）。
enum PlanItemStatus implements CodedEnum {
  todo('todo', '待办'),
  done('done', '已完成'),
  unknown('', '待办');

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
