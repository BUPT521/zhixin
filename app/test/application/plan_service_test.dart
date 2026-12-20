import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/plan_search.dart';
import 'package:zhixin/application/plan_service.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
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
  test('安排页默认只读未完成事项，已完成按页读取', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final now = DateTime.utc(2026, 11, 9, 12);
    final policy = TimePolicy(clock: () => now);
    final service = _service(rig, policy: policy);

    final open = await tasks.createItem(title: '未完成的一项');
    final done = <String>[];
    for (var index = 0; index < 3; index++) {
      final id = await tasks.createItem(title: '已完成 $index');
      await tasks.setItemStatus(id, PlanItemStatus.done);
      done.add(id);
    }

    final week = await service.loadOverview();
    expect(week.items.map((item) => item.id), [open]);
    expect(week.doneItemCount, 3);

    final firstPage = await service.doneItems(limit: 2);
    final secondPage = await service.doneItems(limit: 2, after: firstPage.last);
    expect(firstPage, hasLength(2));
    expect(secondPage, hasLength(1));
    expect(
      {...firstPage, ...secondPage}.map((item) => item.id).toSet(),
      done.toSet(),
    );
    expect(await service.doneItems(limit: 2, after: secondPage.last), isEmpty);
  });

  test('完成的事项离开安排页，恢复待办后回到列表', () async {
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

    final week = await service.loadOverview();
    expect(week.items.map((item) => item.id), [keep]);
    expect(week.doneItemCount, 1);
    expect((await tasks.nextDue())?.id, keep);

    await service.setStatus(done, PlanItemStatus.todo);
    expect(
      (await service.loadOverview()).items.map((item) => item.id),
      containsAll([keep, done]),
    );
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
    final service = _service(rig, policy: policy);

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
  });

  test('安排页的筛选按状态收窄列表，已完成计数跟着算', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final today = DateTime.utc(2026, 11, 10, 12);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime.utc(2026, 11, 10, 9)),
    );

    final mine = await tasks.createItem(title: '概率论的一道练习', startAt: today);
    final other = await tasks.createItem(title: '线性代数的一项');
    final done = await tasks.createItem(title: '已经做完的一项');
    await service.setStatus(done, PlanItemStatus.done);

    final doneOnly = await service.loadOverview(
      filter: const PlanFilter(status: PlanItemStatus.done),
    );
    expect(doneOnly.items, isEmpty);
    expect(doneOnly.doneItemCount, 1);
    final donePage = await service.doneItems(
      filter: const PlanFilter(status: PlanItemStatus.done),
    );
    expect(donePage.map((item) => item.id), [done]);

    final todoOnly = await service.loadOverview(
      filter: const PlanFilter(status: PlanItemStatus.todo),
    );
    expect(todoOnly.items.map((item) => item.id), containsAll([mine, other]));
    expect(todoOnly.doneItemCount, 0);
    expect(
      await service.doneItems(
        filter: const PlanFilter(status: PlanItemStatus.todo),
      ),
      isEmpty,
    );
  });

  test('待办查找按状态与标题关键词命中，按开始日期从晚到早分页', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime.utc(2026, 11, 10, 9)),
    );

    final early = await tasks.createItem(
      title: '第 8 题预习',
      startAt: DateTime.utc(2026, 11, 10),
    );
    final late = await tasks.createItem(
      title: '第 8 题复习',
      startAt: DateTime.utc(2026, 11, 20),
    );
    final done = await tasks.createItem(
      title: '第 8 题完成',
      startAt: DateTime.utc(2026, 11, 25),
    );
    final noStart = await tasks.createItem(title: '第 9 题');
    await service.setStatus(done, PlanItemStatus.done);

    final firstPage = await service.searchPage(
      const PlanSearchQuery(keyword: '第 8'),
      pageSize: 2,
    );
    expect(firstPage.items.map((hit) => hit.id), [done, late]);
    expect(firstPage.hasMore, isTrue);
    expect(firstPage.nextOffset, 2);

    final secondPage = await service.searchPage(
      const PlanSearchQuery(keyword: '第 8'),
      offset: firstPage.nextOffset,
      pageSize: 2,
    );
    expect(secondPage.items.map((hit) => hit.id), [early]);
    expect(secondPage.hasMore, isFalse);

    final todoOnly = await service.searchPage(
      const PlanSearchQuery(keyword: '第', status: PlanItemStatus.todo),
    );
    expect(todoOnly.items.map((hit) => hit.id), [late, early, noStart]);
    expect(todoOnly.items.last.at, isNull, reason: '没有开始日期的事项排在最后');

    expect(
      await service.searchPage(const PlanSearchQuery()),
      isEmpty,
      reason: '没有关键词与状态时页面只显示入口提示，不发起查询',
    );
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
    expect((await service.loadOverview()).items, isEmpty);

    await UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    ).undoReceipt(deleted.receiptId!);
    expect((await tasks.byId(item))?.title, '写错的名称');
  });

  test('安排列表按开始日期升序排，没有开始日期的排在最后', () async {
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

    final overview = await service.loadOverview();
    expect(overview.items.map((item) => item.title).toList(), [
      '开始最近的事项',
      '开始较晚的事项',
      '开始最晚的事项',
      '没定开始日期的事项',
    ]);
    expect((await tasks.nextDue())!.id, near);
    expect(
      {for (final item in overview.items) item.id},
      {latest, near, far, noStart},
    );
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
