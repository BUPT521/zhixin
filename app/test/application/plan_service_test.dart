import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/plan_search.dart';
import 'package:zhixin/application/plan_service.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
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
      await tasks.setItemStatus(id, PlanItemStatus.done, completedAt: now);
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

  test('已暂缓的事项留在安排页，排在未完成事项之后，可以恢复待办', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime.utc(2026, 11, 10, 10)),
    );

    final keep = await tasks.createItem(title: '继续做的一项');
    final deferred = await tasks.createItem(
      title: '暂时放下的一项',
      dueAt: DateTime.utc(2026, 11, 9),
    );
    await service.setStatus(deferred, PlanItemStatus.deferred);

    final week = await service.loadOverview();
    expect(week.items.map((item) => item.id), [keep, deferred]);
    expect(week.items.last.status, PlanItemStatus.deferred);
    expect(week.doneItemCount, 0, reason: '暂缓不是完成，不进入已完成计数');
    expect((await tasks.nextDue())?.id, keep);

    await service.setStatus(deferred, PlanItemStatus.todo);
    expect(
      (await service.loadOverview()).items.last.status,
      PlanItemStatus.todo,
    );
  });

  test('目标状态没有变化时跳过写入', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime.utc(2026, 11, 10, 10)),
    );
    await service.addGoal(title: '一个目标');
    final goalId = (await tasks.goals()).single.id;

    expect((await service.pauseGoal(goalId)).changed, isTrue);
    final pausedAgain = await service.pauseGoal(goalId);
    expect(pausedAgain.changed, isFalse);
    expect(pausedAgain.skippedReason, '目标已经是这个状态');

    expect((await service.resumeGoal(goalId)).changed, isTrue);
    expect((await service.resumeGoal(goalId)).changed, isFalse);
    expect((await service.closeGoal(goalId)).changed, isTrue);
    expect((await service.closeGoal(goalId)).changed, isFalse);
  });

  test('事项可以改标题、归属、说明、截止与预计用时', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final policy = TimePolicy(clock: () => DateTime.utc(2026, 11, 10, 10));
    final service = _service(rig, policy: policy);

    await service.addGoal(title: '线性代数期末');
    final goalId = (await tasks.goals()).single.id;
    final item = await tasks.createItem(
      title: '旧标题',
      note: '旧说明',
      dueAt: DateTime.utc(2026, 11, 12),
      estimatedMinutes: 30,
    );

    final edited = await service.updateItem(
      id: item,
      title: '新标题',
      goalId: goalId,
      note: '合上笔记重做第 8 题',
      dueAt: DateTime.utc(2026, 11, 20),
      estimatedMinutes: 45,
    );
    expect(edited.changed, isTrue);
    final saved = (await tasks.byId(item))!;
    expect(saved.title, '新标题');
    expect(saved.goalId, goalId);
    expect(saved.note, '合上笔记重做第 8 题');
    expect(saved.dueAt, DateTime.utc(2026, 11, 20));
    expect(saved.estimatedMinutes, 45);
  });

  test('预计用时超出 5–240 分钟时写入前就给出说明', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime.utc(2026, 11, 10, 10)),
    );
    final item = await tasks.createItem(title: '估时超范围');

    await expectLater(
      service.updateItem(id: item, title: '估时超范围', estimatedMinutes: 3),
      throwsA(
        isA<UserFailure>().having(
          (error) => error.message,
          'message',
          contains('5 到 240'),
        ),
      ),
    );
    expect((await tasks.byId(item))!.estimatedMinutes, isNull);
  });

  test('安排页的筛选按状态、目标与截止日期收窄列表，已完成计数跟着算', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final today = DateTime.utc(2026, 11, 10, 12);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime.utc(2026, 11, 10, 9)),
    );

    final goalA = await tasks.createGoal(title: '概率论');
    final goalB = await tasks.createGoal(title: '线性代数');
    final mine = await tasks.createItem(
      title: '概率论的一道练习',
      goalId: goalA,
      dueAt: today,
    );
    final other = await tasks.createItem(title: '线性代数的一项', goalId: goalB);
    final loose = await tasks.createItem(title: '没有归属的一项');
    final done = await tasks.createItem(title: '已经做完的一项', goalId: goalB);
    await service.setStatus(done, PlanItemStatus.done);

    final byGoal = await service.loadOverview(
      filter: PlanFilter(goalId: goalA),
    );
    expect(byGoal.items.map((item) => item.id), [mine]);
    expect(byGoal.doneItemCount, 0);

    final unassigned = await service.loadOverview(
      filter: const PlanFilter(unassignedOnly: true),
    );
    expect(unassigned.items.map((item) => item.id), [loose]);
    expect(unassigned.doneItemCount, 0);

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
    expect(
      todoOnly.items.map((item) => item.id),
      containsAll([mine, other, loose]),
    );
    expect(todoOnly.doneItemCount, 0);
    expect(
      await service.doneItems(
        filter: const PlanFilter(status: PlanItemStatus.todo),
      ),
      isEmpty,
    );

    final byDay = await service.loadOverview(filter: PlanFilter(day: today));
    expect(byDay.items.map((item) => item.id), [mine]);
    final tomorrow = DateTime.utc(2026, 11, 11, 12);
    final nextDay = await service.loadOverview(
      filter: PlanFilter(day: tomorrow),
    );
    expect(nextDay.items, isEmpty);
    expect(nextDay.doneItemCount, 0);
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

  test('安排列表与“接下来”先按优先顺序、再按截止日期排', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime.utc(2026, 11, 10, 10)),
    );
    final near = await tasks.createItem(
      title: '截止最近的普通项',
      dueAt: DateTime.utc(2026, 11, 11, 9),
    );
    final far = await tasks.createItem(
      title: '截止较晚的普通项',
      dueAt: DateTime.utc(2026, 11, 20, 9),
    );
    final top = await tasks.createItem(
      title: '最高优先但截止较晚',
      dueAt: DateTime.utc(2026, 11, 25, 9),
    );
    await service.setPriority(top, 2);
    await service.setPriority(near, 1);

    final overview = await service.loadOverview();
    expect(overview.items.map((item) => item.title).toList(), [
      '最高优先但截止较晚',
      '截止最近的普通项',
      '截止较晚的普通项',
    ]);
    expect((await tasks.nextDue())!.title, '最高优先但截止较晚');
    expect({for (final item in overview.items) item.id}, {top, near, far});
  });

  test('目标可以改名、改说明与目标日期，删除后事项保留并变为无归属，撤销后目标恢复', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);
    final policy = TimePolicy(clock: () => DateTime.utc(2026, 11, 10, 10));
    final service = _service(rig, policy: policy, receipts: receipts);
    await service.addGoal(title: '旧目标', description: '旧范围');
    final goalId = (await tasks.goals()).single.id;
    final item = await tasks.createItem(title: '目标下的事项', goalId: goalId);

    final edited = await service.updateGoal(
      id: goalId,
      title: '新目标',
      description: '教材第 8 章',
      targetDate: '2026-12-01',
    );
    expect(edited.changed, isTrue);
    final goal = (await tasks.goals()).single;
    expect(goal.title, '新目标');
    expect(goal.description, '教材第 8 章');
    expect(goal.targetDate, '2026-12-01');

    final deleted = await service.deleteGoal(goalId);
    expect(deleted.changed, isTrue);
    expect(await tasks.goals(), isEmpty);
    expect((await tasks.byId(item))?.id, item, reason: '删除目标时事项保留');

    await UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    ).undoReceipt(deleted.receiptId!);
    expect((await tasks.goals()).single.id, goalId);
    expect((await tasks.byId(item))?.goalId, goalId);
  });
}
