// 安排页的标签与待办写入：同名标签去重、常用开关、关联目标与缺失记录的说明。
//
// 标签选择器既可能新建标签，也可能选中已有标签：新建按规范化名称判重，已有的
// 直接返回原主键并说明“已有同名标签”；随手建的细标签默认不挤进筛选条。待办与
// 题目的关联、状态改写与删除在记录已经被别处删掉时各有自己的说明，界面据此
// 提示而不是按成功处理。

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/plan_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/link_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

/// 与生产装配一样注入撤销回执：写入结果要给出回执标识，页面据此提供撤销。
PlanService _service(TestRig rig) => PlanService(
  tasks: TaskRepository(rig.db),
  runtime: testRuntime(
    policy: () => TimePolicy(clock: () => DateTime.utc(2026, 12, 22, 9)),
  ),
  transactions: rig.transactions,
  receipts: ActionReceiptRepository(rig.db),
);

void main() {
  test('新建标签按规范化名称去重，同名时返回原主键并说明已经有这一条', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(rig);

    final created = await service.createTag(title: '  概率论期末 ');
    expect(created.result.changed, isTrue);
    expect(created.result.receiptId, isNotNull);
    final first = (await tasks.goalById(created.id))!;
    expect(first.title, '概率论期末');
    expect(first.isPinned, isFalse, reason: '选择器随手建的细标签不进筛选条');

    final duplicate = await service.createTag(title: '概率论期末');
    expect(duplicate.id, created.id);
    expect(duplicate.result.changed, isFalse);
    expect(duplicate.result.skippedReason, '已有同名标签');
    expect(await tasks.allTags(), hasLength(1));

    final english = await service.createTag(title: 'Linear Algebra');
    final sameName = await service.createTag(title: 'linear algebra');
    expect(sameName.id, english.id, reason: '名称比对时字母统一成小写');
    expect(await tasks.allTags(), hasLength(2));
  });

  test('常用开关只改标签行，重复设置与不存在的标签都按跳过处理', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(rig);
    final tag = (await service.createTag(title: '线代作业')).id;

    final pinned = await service.setGoalPinned(tag, true);
    expect(pinned.changed, isTrue);
    expect((await tasks.goalById(tag))!.isPinned, isTrue);

    final again = await service.setGoalPinned(tag, true);
    expect(again.changed, isFalse);
    expect(again.skippedReason, '标签的常用状态没有变化');

    final missing = await service.setGoalPinned('missing-tag', true);
    expect(missing.changed, isFalse);
    expect(missing.skippedReason, '这个标签已不存在');
  });

  test('全部标签常用在前，打了关联的标签不再算未使用', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final questions = QuestionRepository(rig.db);
    final service = _service(rig);
    await service.addGoal(title: '概率论期末');
    final goal = (await service.allTags()).firstWhere(
      (tag) => tag.title == '概率论期末',
    );
    final fine = (await service.createTag(title: '贝叶斯公式')).id;
    expect((await service.allTags()).map((tag) => tag.title).toList(), [
      '概率论期末',
      '贝叶斯公式',
    ], reason: '常用标签排在非常用之前');
    expect(await service.unusedTagIds(), {goal.id, fine});
    expect(await service.unusedTagIds(), {goal.id, fine}, reason: '两个标签都还没有关联');

    final questionId = await questions.create(stem: '用贝叶斯公式求后验概率');
    await rig.transactions.run((txn) async {
      await addTagLink(
        txn,
        'question',
        questionId,
        Tag(id: fine, title: '贝叶斯公式'),
      );
      return txn.result();
    });

    expect(
      await service.unusedTagIds(),
      isNot(contains(fine)),
      reason: '已经关联到题目的标签不再列为未使用',
    );
  });

  test('关联学习事项写入回执，重复关联同一题时按跳过处理', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final questions = QuestionRepository(rig.db);
    final service = _service(rig);
    final item = await tasks.createItem(title: '重做第 8 题');
    final questionId = await questions.create(stem: '求矩阵的秩');

    final linked = await service.linkTarget(item, questionId: questionId);
    expect(linked.changed, isTrue);
    expect(linked.receiptId, isNotNull);
    expect((await tasks.byId(item))!.questionId, questionId);

    final repeated = await service.linkTarget(item, questionId: questionId);
    expect(repeated.changed, isFalse);
    expect(repeated.skippedReason, '已经关联过这一条内容');

    final unchanged = await service.linkTarget(item);
    expect(unchanged.changed, isFalse, reason: '不给新目标时仍是原来那一题');

    await expectLater(
      service.linkTarget('missing-item', questionId: questionId),
      throwsA(
        isA<UserFailure>().having(
          (error) => error.message,
          'message',
          '这条待办已不存在',
        ),
      ),
    );
  });

  test('录题期间待办已完成或关联已经变化，保存新题不能改写原关联', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    final tasks = TaskRepository(rig.db);
    final questions = QuestionRepository(rig.db);
    final question = await questions.create(stem: '新题');
    final linked = await tasks.createItem(title: '查阅');
    await rig.transactions.run((txn) async {
      await putLink(
        txn,
        'about',
        'plan_item',
        linked,
        'material',
        'unavailable',
      );
    });
    await expectLater(
      service.linkTarget(linked, questionId: question),
      throwsA(
        isA<UserFailure>().having(
          (e) => e.message,
          'message',
          contains('已有其他关联'),
        ),
      ),
    );
    final retained = (await tasks.byId(linked))!;
    expect(retained.hasUnavailableTargets, isTrue);
    expect(retained.targets, isEmpty);

    final done = await tasks.createItem(
      title: '已完成',
      status: PlanItemStatus.done,
    );
    await expectLater(
      service.linkTarget(done, questionId: question),
      throwsA(
        isA<UserFailure>().having(
          (e) => e.message,
          'message',
          contains('状态已变化'),
        ),
      ),
    );
    expect((await tasks.byId(done))!.hasLinks, isFalse);
  });

  test('编辑时合并不同字段，同一字段有新值则保留两个版本供用户核对', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    final tasks = TaskRepository(rig.db);
    final first = DateTime(2026, 12, 21);
    final second = DateTime.utc(2026, 12, 26, 4, 31, 59, 999);
    final id = await tasks.createItem(title: '原待办', startAt: first);
    final original = (await tasks.byId(id))!;
    await tasks.updateItem(id, title: original.title, startAt: second);
    await service.updateItem(
      id: id,
      initial: original,
      title: '新标题',
      startAt: first,
    );
    final merged = (await tasks.byId(id))!;
    expect(merged.startAt, second);
    expect(merged.title, '新标题');
    await expectLater(
      service.updateItem(
        id: id,
        initial: original,
        title: original.title,
        startAt: null,
      ),
      throwsA(
        isA<PlanItemConflict>().having(
          (e) => e.current.startAt,
          'current',
          second,
        ),
      ),
    );
    expect((await tasks.byId(id))!.startAt, second);
    await tasks.updateItem(id, title: '来自别处的标题', startAt: second);
    await service.updateItem(
      id: id,
      initial: merged,
      title: merged.title,
      startAt: null,
    );
    final cleared = (await tasks.byId(id))!;
    expect(cleared.startAt, isNull);
    expect(cleared.title, '来自别处的标题');
    await tasks.deleteItem(id);
    await expectLater(
      service.updateItem(id: id, initial: cleared, title: '再次修改'),
      throwsA(isA<UserFailure>()),
    );
  });

  test('事项状态、标题与删除在记录不存在时都只给一句说明', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(rig);
    final item = await tasks.createItem(title: '写错的名称');

    final sameStatus = await service.setStatus(item, PlanItemStatus.todo);
    expect(sameStatus.changed, isFalse);
    expect(sameStatus.skippedReason, '待办已经是这个状态');

    final missingStatus = await service.setStatus(
      'missing-item',
      PlanItemStatus.done,
    );
    expect(missingStatus.skippedReason, '这条待办已不存在');

    final missingItem = await service.updateItem(
      id: 'missing-item',
      title: '新标题',
    );
    expect(missingItem.skippedReason, '这条待办已不存在');

    final missingDelete = await service.deleteItem('missing-item');
    expect(missingDelete.skippedReason, '这条待办已不存在');

    await expectLater(
      service.updateGoal(id: 'missing-tag', title: '新标签'),
      throwsA(
        isA<UserFailure>().having(
          (error) => error.message,
          'message',
          '未找到这个标签',
        ),
      ),
    );
    final missingGoal = await service.deleteGoal('missing-tag');
    expect(missingGoal.changed, isFalse);
    expect(missingGoal.skippedReason, '这个标签已不存在');
  });

  test('待办条数上限为 0 时既不读列表也不下发条目', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(rig);
    await tasks.createItem(title: '写一条待办');

    expect(await service.todoItems(limit: 0), isEmpty);
    expect(await service.todoItems(limit: -1), isEmpty);
    expect(await service.todoItems(), hasLength(1));

    final first = await service.watchTodo(limit: 0).first;
    expect(first, isEmpty);
  });

  test('标签列表与单条事项的读取入口各自只返回该给的内容', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final service = _service(rig);
    await service.addGoal(title: '概率论期末');
    await service.createTag(title: '贝叶斯公式');
    final item = await tasks.createItem(title: '重做第 8 题');

    expect((await service.goals()).map((tag) => tag.title).toList(), [
      '概率论期末',
    ], reason: '常用标签才进课程列表，细标签只在全部标签里');
    expect((await service.activeGoals()).map((tag) => tag.title).toList(), [
      '概率论期末',
    ]);
    expect((await service.itemById(item))!.title, '重做第 8 题');
    expect(await service.itemById('missing-item'), isNull);
  });
}
