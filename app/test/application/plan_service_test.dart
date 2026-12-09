import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/plan_search.dart';
import 'package:zhixin/application/plan_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/data/repository/study_plan_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/rules/time_policy.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/models/study_plan.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

PlanService _service(TestRig rig, {required TimePolicy policy, Clock? clock}) {
  return PlanService(
    tasks: TaskRepository(rig.db),
    runtime: testRuntime(policy: () => policy),
    studyPlans: StudyPlanRepository(rig.db, clock: clock ?? systemClock),
    transactions: WriteTransactions(rig.db, revisions: rig.engine),
  );
}

void main() {
  test('安排页默认只读未完成事项，已完成按页读取', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final studyPlans = StudyPlanRepository(rig.db);
    final now = DateTime(2026, 11, 9, 12);
    final policy = TimePolicy(clock: () => now);
    final service = _service(rig, policy: policy);

    final open = await tasks.createItem(title: '未完成的一项');
    final done = <String>[];
    for (var index = 0; index < 3; index++) {
      final id = await tasks.createItem(title: '已完成 $index');
      await studyPlans.setItemStatus(id, PlanItemStatus.done);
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
    // 游标按最后一页的最后一条之前继续；再往后没有更多。
    expect(await service.doneItems(limit: 2, after: secondPage.last), isEmpty);
  });

  test('已暂缓的事项留在安排页，排在未完成事项之后，可以恢复待办', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime(2026, 11, 10, 10)),
    );

    final keep = await tasks.createItem(title: '继续做的一项');
    final deferred = await tasks.createItem(
      title: '暂时放下的一项',
      dueAt: DateTime(2026, 11, 9),
    );
    await service.setStatus(deferred, PlanItemStatus.deferred);

    final week = await service.loadOverview();
    expect(week.items.map((item) => item.id), [keep, deferred]);
    expect(week.items.last.status, PlanItemStatus.deferred);
    expect(week.doneItemCount, 0, reason: '暂缓不是完成，不进入已完成计数');
    // 首页“接下来”不把已暂缓的事项当成下一件要做的事。
    expect((await tasks.nextDue())?.id, keep);

    await service.setStatus(deferred, PlanItemStatus.todo);
    expect(
      (await service.loadOverview()).items.last.status,
      PlanItemStatus.todo,
    );
  });

  test('目标状态没有变化时不写空提交', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime(2026, 11, 10, 10)),
    );
    await service.addGoal(title: '一个目标');
    final goalId = (await tasks.goals()).single.id;

    expect((await service.pauseGoal(goalId)).changed, isTrue);
    final pausedHead = await rig.engine.headId(rig.raw);
    final pausedAgain = await service.pauseGoal(goalId);
    expect(pausedAgain.changed, isFalse);
    expect(pausedAgain.skippedReason, '目标已经是这个状态');
    expect(await rig.engine.headId(rig.raw), pausedHead);

    expect((await service.resumeGoal(goalId)).changed, isTrue);
    expect((await service.resumeGoal(goalId)).changed, isFalse);
    expect((await service.closeGoal(goalId)).changed, isTrue);
    expect((await service.closeGoal(goalId)).changed, isFalse);
  });

  test('同参数的动作各起一个身份：新建目标两次是两条，重复状态按现值跳过', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final policy = TimePolicy(clock: () => DateTime(2026, 11, 10, 10));
    final service = _service(rig, policy: policy);

    final first = await service.addGoal(title: '两次都写', scopeText: '整章');
    final head = await rig.engine.headId(rig.raw);
    // 参数完全相同的第二次是另一个动作：界面各起一个 uid，各自形成一条提交，
    // 不再有“同参数两分钟内算重试”的口径（ADR-0053 决定第 3 条）。
    final second = await service.addGoal(title: '两次都写', scopeText: '整章');
    expect(second.commitId, isNot(first.commitId));
    expect(await rig.engine.headId(rig.raw), greaterThan(head));
    expect(
      (await tasks.goals()).where((goal) => goal.title == '两次都写'),
      hasLength(2),
    );

    // 状态迁移不按 uid 去重：第二次改成同一状态没有净变化，按跳过返回。
    final item = await tasks.createItem(title: '改状态的一项');
    final done = await service.setStatus(item, PlanItemStatus.done);
    expect(done.changed, isTrue);
    final doneHead = await rig.engine.headId(rig.raw);
    final doneRetry = await service.setStatus(item, PlanItemStatus.done);
    expect(doneRetry.changed, isFalse);
    expect(await rig.engine.headId(rig.raw), doneHead);
  });

  test('事项可以改标题、归属、说明、截止与预计用时，撤销后整份回到原样', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final policy = TimePolicy(clock: () => DateTime(2026, 11, 10, 10));
    final service = _service(rig, policy: policy);

    await service.addGoal(title: '线性代数期末');
    final goalId = (await tasks.goals()).single.id;
    final item = await tasks.createItem(
      title: '旧标题',
      note: '旧说明',
      dueAt: DateTime(2026, 11, 12),
      estMinutes: 30,
    );

    final edited = await service.updateItem(
      id: item,
      title: '新标题',
      goalId: goalId,
      note: '合上笔记重做第 8 题',
      dueAt: DateTime(2026, 11, 20),
      estMinutes: 45,
    );
    expect(edited.changed, isTrue);
    final saved = (await tasks.byId(item))!;
    expect(saved.title, '新标题');
    expect(saved.goalId, goalId);
    expect(saved.note, '合上笔记重做第 8 题');
    expect(saved.dueAt, DateTime(2026, 11, 20));
    expect(saved.estMinutes, 45);

    final undone = await rig.revisions.undoCommit(edited.commitId!);
    expect(undone.applied, isTrue);
    final restored = (await tasks.byId(item))!;
    expect(restored.title, '旧标题');
    expect(restored.goalId, isNull);
    expect(restored.note, '旧说明');
    expect(restored.dueAt, DateTime(2026, 11, 12));
    expect(restored.estMinutes, 30);
  });

  test('预计用时超出 5–240 分钟时写入前就给出说明', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime(2026, 11, 10, 10)),
    );
    final item = await tasks.createItem(title: '估时超范围');
    final head = await rig.engine.headId(rig.raw);

    await expectLater(
      service.updateItem(id: item, title: '估时超范围', estMinutes: 3),
      throwsA(
        isA<UserFailure>().having(
          (error) => error.message,
          'message',
          contains('5 到 240'),
        ),
      ),
    );
    expect(await rig.engine.headId(rig.raw), head, reason: '没有形成提交');
    expect((await tasks.byId(item))!.estMinutes, isNull);
  });

  test('安排页的筛选按状态、目标与截止日期收窄列表，已完成计数跟着算', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final today = DateTime(2026, 11, 10, 12);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime(2026, 11, 10, 9)),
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

    // 目标归属：未完成与已完成都按这一份条件算。
    final byGoal = await service.loadOverview(
      filter: PlanFilter(goalId: goalA),
    );
    expect(byGoal.items.map((item) => item.id), [mine]);
    expect(byGoal.doneItemCount, 0);

    // 无归属：只留没有目标的事项。
    final unassigned = await service.loadOverview(
      filter: const PlanFilter(unassignedOnly: true),
    );
    expect(unassigned.items.map((item) => item.id), [loose]);
    expect(unassigned.doneItemCount, 0);

    // 状态筛到已完成：未完成列表为空，已完成按页读，计数只算这一组。
    final doneOnly = await service.loadOverview(
      filter: const PlanFilter(status: PlanItemStatus.done),
    );
    expect(doneOnly.items, isEmpty);
    expect(doneOnly.doneItemCount, 1);
    final donePage = await service.doneItems(
      filter: const PlanFilter(status: PlanItemStatus.done),
    );
    expect(donePage.map((item) => item.id), [done]);

    // 状态筛到待办：已完成不参与这一组，也不为它多读一页。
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

    // 截止日期按自然日：今天只剩今天截止的那一条，明天一条都没有。
    final byDay = await service.loadOverview(filter: PlanFilter(day: today));
    expect(byDay.items.map((item) => item.id), [mine]);
    final tomorrow = DateTime(2026, 11, 11, 12);
    final nextDay = await service.loadOverview(
      filter: PlanFilter(day: tomorrow),
    );
    expect(nextDay.items, isEmpty);
    expect(nextDay.doneItemCount, 0);
  });

  test('删除事项后从安排里消失，撤销删除把它放回来', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime(2026, 11, 10, 10)),
    );
    final item = await tasks.createItem(title: '写错的名称');

    final deleted = await service.deleteItem(item);
    expect(deleted.changed, isTrue);
    expect(await tasks.byId(item), isNull);
    expect((await service.loadOverview()).items, isEmpty);

    final undone = await rig.revisions.undoCommit(deleted.commitId!);
    expect(undone.applied, isTrue);
    expect((await tasks.byId(item))?.title, '写错的名称');
  });

  test('删除事项时已开始的学习场次保留，场次里的事项归属置空', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime(2026, 11, 10, 10)),
    );
    final item = await tasks.createItem(title: '已经开始的一项');
    await insertRow(rig.raw, 'study_session', {
      'id': 'session-1',
      'plan_item_id': item,
      'started_at': '2026-11-10T09:00:00',
      'created_at': '2026-11-10T09:00:00',
      'updated_at': '2026-11-10T09:00:00',
    });

    await service.deleteItem(item);

    final sessions = await selectRows(rig.raw, 'study_session');
    expect(sessions, hasLength(1));
    expect(sessions.single['plan_item_id'], isNull);
  });

  test('安排列表与“接下来”先按优先顺序、再按截止日期排', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime(2026, 11, 10, 10)),
    );
    final near = await tasks.createItem(
      title: '截止最近的普通项',
      dueAt: DateTime(2026, 11, 11, 9),
    );
    final far = await tasks.createItem(
      title: '截止较晚的普通项',
      dueAt: DateTime(2026, 11, 20, 9),
    );
    final top = await tasks.createItem(
      title: '最高优先但截止较晚',
      dueAt: DateTime(2026, 11, 25, 9),
    );
    await service.setPriority(top, 2);
    await service.setPriority(near, 1);

    final overview = await service.loadOverview();
    expect(overview.items.map((item) => item.title).toList(), [
      '最高优先但截止较晚',
      '截止最近的普通项',
      '截止较晚的普通项',
    ]);
    // “接下来”先挑优先顺序最高的，再看截止最近的。
    expect((await tasks.nextDue())!.title, '最高优先但截止较晚');
    expect({for (final item in overview.items) item.id}, {top, near, far});
  });

  test('系统学习步骤不能在安排页改或删，并说明原因', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(
      rig,
      policy: TimePolicy(clock: () => DateTime(2026, 11, 10, 10)),
    );
    final planId = await StudyPlanRepository(rig.db).createWithDrafts(
      title: '按页学习',
      drafts: const [
        StudyStepDraft(title: '第一步', pageFrom: 1, pageTo: 1),
        StudyStepDraft(title: '第二步', pageFrom: 2, pageTo: 2),
      ],
    );
    final step = (await StudyPlanRepository(rig.db).steps(planId)).first;

    await expectLater(
      service.updateItem(id: step.id, title: '改名'),
      throwsA(isA<UserFailure>()),
    );
    await expectLater(service.deleteItem(step.id), throwsA(isA<UserFailure>()));
    expect((await tasks.byId(step.id))?.title, '第一步');
  });

  test('目标可以改名、改范围与截止，删除后事项保留并变为无归属，撤销后归属恢复', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final policy = TimePolicy(clock: () => DateTime(2026, 11, 10, 10));
    final service = _service(rig, policy: policy);
    await service.addGoal(title: '旧目标', scopeText: '旧范围');
    final goalId = (await tasks.goals()).single.id;
    final item = await tasks.createItem(title: '目标下的事项', goalId: goalId);

    final edited = await service.updateGoal(
      id: goalId,
      title: '新目标',
      scopeText: '教材第 8 章',
      dueDate: DateTime(2026, 12, 1),
    );
    expect(edited.changed, isTrue);
    final goal = (await tasks.goals()).single;
    expect(goal.title, '新目标');
    expect(goal.scopeText, '教材第 8 章');
    expect(goal.dueDate, '2026-12-01');

    final deleted = await service.deleteGoal(goalId);
    expect(deleted.changed, isTrue);
    expect(await tasks.goals(), isEmpty);
    expect((await tasks.byId(item))?.goalId, isNull, reason: '事项保留并变为无归属');

    final undone = await rig.revisions.undoCommit(deleted.commitId!);
    expect(undone.applied, isTrue);
    expect((await tasks.goals()).single.id, goalId);
    expect((await tasks.byId(item))?.goalId, goalId, reason: '撤销删除恢复归属');
  });
}
