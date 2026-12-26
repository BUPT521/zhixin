import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/todo_merge.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';

PlanItem item(
  String id, {
  String? questionId,
  String title = '整理例题',
  PlanItemStatus status = PlanItemStatus.todo,
  DateTime? startAt,
}) => PlanItem(
  id: id,
  targets: [if (questionId != null) PlanTarget.question(questionId, '题目')],
  title: title,
  status: status,
  startAt: startAt,
);

Question question(String id, {String stem = '一道题', DateTime? dueAt}) =>
    Question(id: id, stem: stem, nextReviewAt: dueAt);

/// 对话首屏待办区块的判定：人工待办与到期复习题按 `question_id` 去重。
void main() {
  test('任一标签在三天内截止时优先复习，过期和第四天的标签不提前', () {
    final today = DateTime(2026, 12, 30);
    Question tagged(String id, int hour, List<String> dates) => Question(
      id: id,
      nextReviewAt: DateTime(2026, 12, 29, hour),
      tags: [
        for (final date in dates) Tag(id: date, title: date, targetDate: date),
      ],
    );
    final rows = mergeTodoRows(
      items: [],
      today: today,
      dueQuestions: [
        tagged('one', 1, ['2027-01-03']),
        tagged('two', 2, ['2026-12-29']),
        tagged('three', 3, ['2027-01-10', '2027-01-02']),
        tagged('four', 4, ['2026-12-30']),
      ],
    );
    expect(rows.map((r) => r.questionId), ['three', 'four', 'one', 'two']);
  });
  test('同一道题既有人工待办又到期时只出一行，保留持久化待办', () {
    final due = DateTime.utc(2026, 12, 20, 9);
    final rows = mergeTodoRows(
      items: [item('item-1', questionId: 'q-1', title: '复习条件概率')],
      dueQuestions: [question('q-1', stem: '条件概率题干', dueAt: due)],
    );

    expect(rows, hasLength(1));
    expect(rows.single.persistent, isTrue);
    expect(rows.single.item!.id, 'item-1');
    expect(rows.single.title, '复习条件概率');
    // 仍可核对原建议时间，待办保留自己的开始时间。
    expect(rows.single.dueAt, due);
    expect(rows.single.temporaryDue, isFalse);
  });

  test('一条待办关联多道题和材料时保留原安排，所有关联题都不另列建议', () {
    final rows = mergeTodoRows(
      items: const [
        PlanItem(
          id: 'linked',
          title: '看完两道例题',
          targets: [
            PlanTarget.question('q1', '例一'),
            PlanTarget.question('q2', '例二'),
            PlanTarget.material('m1', '讲义', pageNo: 2),
          ],
        ),
      ],
      dueQuestions: [question('q1'), question('q2'), question('q3')],
    );
    expect(rows.map((row) => row.title), ['看完两道例题', '一道题']);
    expect(rows.first.questionId, isNull);
    expect(rows.last.questionId, 'q3');
  });

  test('同一道题的两条人工待办独立可见，不再重复生成临时行', () {
    final rows = mergeTodoRows(
      items: [
        item('item-late', questionId: 'q-1', startAt: DateTime(2026, 12, 25)),
        item('item-early', questionId: 'q-1', startAt: DateTime(2026, 12, 21)),
      ],
      dueQuestions: [question('q-1')],
    );

    expect(rows.map((row) => row.item!.id), ['item-early', 'item-late']);
  });

  test('没有人工待办的到期题生成临时行，排在人工待办之后', () {
    final rows = mergeTodoRows(
      items: [item('item-1', title: '人工待办', startAt: DateTime(2026, 12, 22))],
      dueQuestions: [
        question('q-late', dueAt: DateTime.utc(2026, 12, 20, 10)),
        question('q-early', dueAt: DateTime.utc(2026, 12, 19, 10)),
      ],
    );

    expect(rows.map((row) => row.title), ['人工待办', '一道题', '一道题']);
    expect(rows.map((row) => row.questionId), [null, 'q-early', 'q-late']);
    expect(rows[1].temporaryDue, isTrue);
    expect(rows[1].persistent, isFalse);
    expect(rows[1].startAt, isNull);
  });

  test('未开始的待办排在后面，同一时刻按编号倒序', () {
    final rows = mergeTodoRows(
      items: [
        PlanItem(
          id: 'item-done',
          title: '已完成',
          status: PlanItemStatus.done,
          startAt: DateTime(2026, 12, 1),
        ),
        item('item-none', title: '没开始日期'),
        item('item-a', title: 'A', startAt: DateTime(2026, 12, 21)),
        item('item-b', title: 'B', startAt: DateTime(2026, 12, 21)),
      ],
      dueQuestions: const [],
    );

    expect(rows.map((row) => row.title), ['B', 'A', '没开始日期']);
  });

  test('已删除与已完成的待办不进入首屏', () {
    final rows = mergeTodoRows(
      items: [
        PlanItem(id: 'item-1', title: '已完成', status: PlanItemStatus.done),
        PlanItem(
          id: 'item-2',
          title: '已删除',
          status: PlanItemStatus.todo,
          deletedAt: DateTime(2026, 12, 18),
        ),
      ],
      dueQuestions: const [],
    );

    expect(rows, isEmpty);
  });

  test('读不到的状态按待办列出，但不带完成含义（A2）', () {
    final rows = mergeTodoRows(
      items: [
        item('item-unknown', title: '新版状态的待办', status: PlanItemStatus.unknown),
        PlanItem(
          id: 'gone',
          title: '已删除的未知状态',
          status: PlanItemStatus.unknown,
          deletedAt: DateTime(2026, 12, 18),
        ),
        PlanItem(id: 'item-done', title: '已完成', status: PlanItemStatus.done),
      ],
      dueQuestions: const [],
    );

    expect(rows.map((row) => row.title), ['新版状态的待办']);
    expect(rows.single.item!.open, isFalse, reason: '读不到的状态不能勾选完成');
  });

  test('limit 截断按合并后的顺序取前几行', () {
    final rows = mergeTodoRows(
      items: [item('item-1', title: '人工待办')],
      dueQuestions: [
        question('q-1', stem: '第一道'),
        question('q-2', stem: '第二道'),
      ],
      limit: 2,
    );

    expect(rows.map((row) => row.title), ['人工待办', '第一道']);
    expect(
      mergeTodoRows(items: [item('item-1')], dueQuestions: const [], limit: 0),
      isEmpty,
    );
  });

  test('到期题按到期时间升序排，同一时刻按编号', () {
    final rows = mergeTodoRows(
      items: const [],
      dueQuestions: [
        question('q-b', dueAt: DateTime.utc(2026, 12, 20, 10)),
        question('q-a', dueAt: DateTime.utc(2026, 12, 20, 10)),
        question('q-c', dueAt: DateTime.utc(2026, 12, 19, 10)),
      ],
    );

    expect(rows.map((row) => row.questionId), ['q-c', 'q-a', 'q-b']);
  });
}
