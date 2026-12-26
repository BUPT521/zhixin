/// 对话首屏待办区块的判定：人工待办与到期复习题合并成一行一条。
///
/// 判定只写在这一个纯函数里，界面只负责排列，学习库题目页签的到期筛选也复用
/// 同一套口径（ADR-0154 决定 1、docs/02 第 2.1 与 3.6 节）。规则：
///
/// 1. 未完成的人工待办按开始日期升序排，没有开始日期的排在后面，同一时刻按
///    编号倒序；到期复习题排在人工待办之后，按下次复习时间升序。
/// 2. 同一道题只生成一条临时复习行，人工待办分别保留：人工待办已经关联这道题时，这一行保留人工待办的
///    标题与开始日期，到期题不再生成临时行；临时行没有持久化待办。
/// 3. 确认完成只改持久化的待办行；临时行随复习日期更新。
library;

import '../domain/models/question.dart';
import '../domain/models/study.dart';
import '../domain/rules/time_format.dart';

/// 首屏待办的一行：一条人工待办、一道到期复习题，或两者合成的一行。
class TodoRow {
  const TodoRow({this.item, this.question});

  /// 持久化的待办行；到期题单独成行时为空。
  final PlanItem? item;

  /// 这一行对应的题目：人工待办关联的题，或到期的题。
  ///
  /// 人工待办关联的题只在它同时到期时才有值，用来区分已有安排与临时建议；没有到期
  /// 的待办这一项为空，界面按标题展示。
  final Question? question;

  /// 这一行有没有持久化的待办可以勾选完成。
  bool get persistent => item != null;

  /// 只是按到期时间临时列出的一行。
  bool get temporaryDue => item == null && question != null;

  /// 这一行对应的题目编号；人工待办没有关联题目或临时行没有题时为空。
  String? get questionId => item?.questionId ?? question?.id;

  /// 行标题：人工待办用待办标题，临时行用题干摘要。
  String get title => item?.title ?? question?.displayTitle ?? '';

  /// 人工待办的开始时间；临时行为空。
  DateTime? get startAt => item?.startAt;

  /// 到期复习题的到期时间；人工待办没有到期题时为空。
  DateTime? get dueAt => question?.nextReviewAt;
}

/// 把未完成的人工待办与到期复习题合并成首屏待办的行，按题去重。
///
/// [items] 是 `tasks.items(includeDone: false)` 的结果，[dueQuestions] 是
/// `questions.due(now)` 的结果（`question.isDueAt` 的判定已经在查询里做过）。
/// [limit] 为空表示不截断；界面按需要传入显示条数。
List<TodoRow> mergeTodoRows({
  required List<PlanItem> items,
  required List<Question> dueQuestions,
  int? limit,
  DateTime? today,
}) {
  if (limit != null && limit <= 0) return const [];
  final dueById = <String, Question>{};
  for (final question in dueQuestions) {
    dueById[question.id] = question;
  }
  final rows = <TodoRow>[];
  final covered = <String>{};
  for (final item in orderedTodoItems(items)) {
    final questionId = item.questionId;
    for (final target in item.targets) {
      if (target.isQuestion) covered.add(target.id);
    }
    rows.add(TodoRow(item: item, question: dueById[questionId]));
    if (limit != null && rows.length >= limit) return rows;
  }
  final pending = [
    for (final question in dueById.values)
      if (!covered.contains(question.id)) question,
  ];
  _sortDue(pending, today);
  for (final question in pending) {
    rows.add(TodoRow(question: question));
    if (limit != null && rows.length >= limit) return rows;
  }
  return rows;
}

/// 待办区块列出的行与首屏一致：本版本读不到的状态按“待办”展示（清单 A2），
/// 但不带完成勾；顺序按开始日期升序，没有开始日期的排在后面。
List<PlanItem> orderedTodoItems(List<PlanItem> items) {
  final open = [
    for (final item in items)
      if (!item.deleted && !item.done) item,
  ];
  open.sort(_byStart);
  return open;
}

/// 到期复习题的固定顺序：下次复习时间升序，同一时刻按编号。
List<Question> orderedDueQuestions(
  List<Question> questions, {
  DateTime? today,
}) {
  final items = [...questions];
  _sortDue(items, today);
  return items;
}

void _sortDue(List<Question> questions, DateTime? today) {
  if (today == null) {
    questions.sort(_byDue);
    return;
  }
  final from = formatDate(today);
  final through = formatDate(DateTime(today.year, today.month, today.day + 3));
  final urgent = {
    for (final q in questions)
      if (q.tags.any((tag) {
        final date = tag.targetDate;
        return tag.active &&
            date != null &&
            date.compareTo(from) >= 0 &&
            date.compareTo(through) <= 0;
      }))
        q.id,
  };
  questions.sort((left, right) {
    final a = urgent.contains(left.id), b = urgent.contains(right.id);
    return a == b
        ? _byDue(left, right)
        : a
        ? -1
        : 1;
  });
}

int _byStart(PlanItem left, PlanItem right) {
  final leftAt = left.startAt;
  final rightAt = right.startAt;
  if (leftAt != null && rightAt != null) {
    final byTime = leftAt.compareTo(rightAt);
    if (byTime != 0) return byTime;
  } else if (leftAt == null && rightAt != null) {
    return 1;
  } else if (leftAt != null && rightAt == null) {
    return -1;
  }
  return right.id.compareTo(left.id);
}

int _byDue(Question left, Question right) {
  final leftAt = left.nextReviewAt;
  final rightAt = right.nextReviewAt;
  if (leftAt != null && rightAt != null) {
    final byTime = leftAt.compareTo(rightAt);
    if (byTime != 0) return byTime;
  }
  return left.id.compareTo(right.id);
}
