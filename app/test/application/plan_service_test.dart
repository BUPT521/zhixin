import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/plan_service.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/continue_queries.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

PlanService _service(
  TestRig rig, {
  required TimePolicy policy,
  ActionReceiptRepository? receipts,
}) => PlanService(
  tasks: TaskRepository(rig.db),
  runtime: testRuntime(policy: () => policy),
  transactions: rig.transactions,
  receipts: receipts,
);

void main() {
  test('完成的事项离开待办列表，恢复待办后回到列表', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime.utc(2026, 11, 10, 10)),
    );

    final keep = await tasks.createItem(title: '继续做的一项');
    final done = await tasks.createItem(title: '完成的一项');
    await service.setStatus(done, PlanItemStatus.done);

    expect((await service.todoItems()).map((item) => item.id), [keep]);
    expect((await tasks.nextDue())?.id, keep);

    await service.setStatus(done, PlanItemStatus.todo);
    expect(
      (await service.todoItems()).map((item) => item.id),
      containsAll([keep, done]),
    );
  });

  test('首页按需读取已完成待办，按最近更新排序并排除已删除和已恢复的记录', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    var now = DateTime.utc(2026, 12, 27, 10);
    final tasks = TaskRepository(rig.db, clock: () => now);
    final service = _service(rig, policy: TimePolicy(clock: () => now));
    final queries = ContinueQueries(rig.db);
    await tasks.createItem(title: '正在做的事');
    expect(await queries.hasCompletedItems(), isFalse);
    final old = await tasks.createItem(
      title: '先前的安排',
      status: PlanItemStatus.done,
    );
    now = now.add(const Duration(hours: 1));
    final question = await QuestionRepository(rig.db).create(stem: '正交矩阵的逆');
    final recent = await tasks.createItem(
      title: '再读原题',
      questionId: question,
      status: PlanItemStatus.done,
    );
    final deleted = await tasks.createItem(
      title: '误记的安排',
      status: PlanItemStatus.done,
    );
    await tasks.deleteItem(deleted);
    expect(await queries.hasCompletedItems(), isTrue);
    final first = await service.watchCompleted(limit: 1).first;
    expect(first.items.single.id, recent);
    expect(first.items.single.questionId, question);
    expect(first.hasMore, isTrue);
    final both = await service.watchCompleted(limit: 2).first;
    expect(both.items.map((item) => item.id), [recent, old]);
    expect(both.hasMore, isFalse);
    await service.setStatus(recent, PlanItemStatus.todo);
    await service.deleteItem(old);
    expect(await queries.hasCompletedItems(), isFalse);
    expect((await service.watchCompleted(limit: 2).first).items, isEmpty);
  });

  test('新增事项可以带题目关联与开始日期，回执撤销后移除', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final questions = QuestionRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime.utc(2026, 11, 10, 10)),
      receipts: receipts,
    );
    final questionId = await questions.create(stem: '求矩阵的秩');
    final startAt = DateTime.utc(2026, 11, 12, 8);

    final added = await service.addItem(
      questionId: questionId,
      title: '重做第 8 题',
      startAt: startAt,
    );
    expect(added.changed, isTrue);
    final saved = (await tasks.items()).single;
    expect(saved.questionId, questionId);
    expect(saved.title, '重做第 8 题');
    expect(saved.startAt, startAt);
    expect(saved.isReview, isTrue);

    await UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    ).undoReceipt(added.receiptId!);
    expect(await tasks.items(), isEmpty);
  });

  test('事项可以改标题、题目关联与开始日期', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final questions = QuestionRepository(rig.db);
    final policy = TimePolicy(clock: () => DateTime.utc(2026, 11, 10, 10));
    final receipts = ActionReceiptRepository(rig.db);
    final service = _service(rig, policy: policy, receipts: receipts);

    final item = await tasks.createItem(
      title: '旧标题',
      startAt: DateTime.utc(2026, 11, 12),
    );
    final questionId = await questions.create(stem: '合上笔记重做第 8 题');
    final startAt = DateTime.utc(2026, 11, 20);

    final edited = await service.updateItem(
      id: item,
      title: '新标题',
      questionId: questionId,
      startAt: startAt,
    );
    expect(edited.changed, isTrue);
    final saved = (await tasks.byId(item))!;
    expect(saved.title, '新标题');
    expect(saved.questionId, questionId);
    expect(saved.startAt, startAt);
    final same = await service.updateItem(
      id: item,
      title: '新标题',
      startAt: startAt,
    );
    expect(same.changed, isFalse);
    expect(await receipts.active(), hasLength(1));
    await UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    ).undoReceipt(edited.receiptId!);
    final restored = (await tasks.byId(item))!;
    expect(restored.title, '旧标题');
    expect(restored.questionId, isNull);
    expect(restored.startAt, DateTime.utc(2026, 11, 12));
  });

  test('删除事项后从安排里消失，撤销删除把它放回来', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime.utc(2026, 11, 10, 10)),
      receipts: receipts,
    );
    final item = await tasks.createItem(title: '写错的名称');

    final deleted = await service.deleteItem(item);
    expect(deleted.changed, isTrue);
    expect(await tasks.byId(item), isNull);
    expect(await service.todoItems(), isEmpty);

    await UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    ).undoReceipt(deleted.receiptId!);
    expect((await tasks.byId(item))?.title, '写错的名称');
  });

  test('待办列表按开始日期升序排，没有开始日期的排在最后', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime.utc(2026, 11, 10, 10)),
    );
    final near = await tasks.createItem(
      title: '开始最近的事项',
      startAt: DateTime.utc(2026, 11, 11, 9),
    );
    final far = await tasks.createItem(
      title: '开始较晚的事项',
      startAt: DateTime.utc(2026, 11, 20, 9),
    );
    final latest = await tasks.createItem(
      title: '开始最晚的事项',
      startAt: DateTime.utc(2026, 11, 25, 9),
    );
    final noStart = await tasks.createItem(title: '没定开始日期的事项');

    final todo = await service.todoItems(limit: 10);
    expect(todo.map((item) => item.title).toList(), [
      '开始最近的事项',
      '开始较晚的事项',
      '开始最晚的事项',
      '没定开始日期的事项',
    ]);
    expect((await tasks.nextDue())!.id, near);
    expect({for (final item in todo) item.id}, {latest, near, far, noStart});
  });

  test('目标可以改名与目标日期，删除后撤销恢复', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);
    final policy = TimePolicy(clock: () => DateTime.utc(2026, 11, 10, 10));
    final service = _service(rig, policy: policy, receipts: receipts);
    await service.addGoal(title: '旧目标');
    final goalId = (await tasks.goals()).single.id;

    final edited = await service.updateGoal(
      id: goalId,
      title: '新目标',
      targetDate: '2026-12-01',
    );
    expect(edited.changed, isTrue);
    final goal = (await tasks.goals()).single;
    expect(goal.title, '新目标');
    expect(goal.targetDate, '2026-12-01');

    final deleted = await service.deleteGoal(goalId);
    expect(deleted.changed, isTrue);
    expect(await tasks.goals(), isEmpty);

    await UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    ).undoReceipt(deleted.receiptId!);
    expect((await tasks.goals()).single.id, goalId);
  });
}
