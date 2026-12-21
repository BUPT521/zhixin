import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/application/plan_service.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/data/db/undo_changes.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/study.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

PlanService _plan(TestRig rig, ActionReceiptRepository receipts) => PlanService(
  tasks: TaskRepository(rig.db),
  runtime: testRuntime(),
  transactions: rig.transactions,
  receipts: receipts,
);

MaterialService _materials(TestRig rig, ActionReceiptRepository receipts) =>
    MaterialService(
      materials: MaterialRepository(rig.db),
      transactions: rig.transactions,
      runtime: testRuntime(),
      receipts: receipts,
    );

void main() {
  test('新建标签按规范化名称复用活跃标签，改名保留主键', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);

    final first = await tasks.createGoal(title: '  线性   代数  ');
    final second = await tasks.createGoal(title: '线性 代数');
    expect(second, first, reason: '同一个规范化名称只应有一个活跃标签');

    await tasks.updateGoal(first, title: '线性代数期末');
    final stored = await tasks.goalById(first);
    expect(stored!.title, '线性代数期末');
    expect(
      await tasks.createGoal(title: '线性代数期末'),
      first,
      reason: '改名后按新名称新建应复用同一行',
    );
  });

  test('删除标签后按同一名称新建改用新的主键，不复活旧关联', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final first = await tasks.createGoal(title: '高数');
    await tasks.deleteGoal(first);

    final second = await tasks.createGoal(title: '高数');
    expect(second, isNot(first));
    expect((await tasks.goalById(second))!.active, isTrue);
  });

  test('材料可以整体设置多个标签，撤销回执把标签恢复为修改前的一组', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final service = _materials(rig, receipts);
    final plan = _plan(rig, receipts);
    final materialId = await service.importMaterial(
      title: '概率论讲义',
      pages: const [
        (
          pageNo: 1,
          content: '条件概率',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
    );
    final created = await plan.createTag(title: '概率论期末', pinned: true);
    final pinned = Tag(id: created.id, title: '概率论期末', isPinned: true);
    final loose = await plan.createTag(title: '条件概率');

    final result = await service.setTags(materialId, [
      pinned,
      Tag(id: loose.id, title: '条件概率'),
    ]);
    expect(result.changed, isTrue);
    expect(result.receiptId, isNotNull);
    final saved = (await service.byId(materialId))!;
    expect(saved.tags.map((tag) => tag.title).toSet(), {'概率论期末', '条件概率'});
    expect(saved.tags.where((tag) => tag.isPinned).map((tag) => tag.title), [
      '概率论期末',
    ]);

    await UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    ).undoReceipt(result.receiptId!);
    expect((await service.byId(materialId))!.tags, isEmpty);
  });

  test('题目增删单个标签不动其它标签，移除的标签本身仍在', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final plan = _plan(rig, receipts);
    final questions = QuestionRepository(rig.db);
    final questionId = await questions.create(stem: '求矩阵的秩');
    final first = await plan.createTag(title: '线性代数');
    final second = await plan.createTag(title: '矩阵');

    await questions.setTagList(questionId, [
      Tag(id: first.id, title: '线性代数', isPinned: true),
      Tag(id: second.id, title: '矩阵'),
    ]);
    expect((await questions.byId(questionId))!.tagNames.toSet(), {
      '线性代数',
      '矩阵',
    });

    await questions.removeTag(questionId, first.id);
    expect((await questions.byId(questionId))!.tagNames, ['矩阵']);
    final kept = await plan.tasks.goalById(first.id);
    expect(kept?.active, isTrue, reason: '撤销或移除关联不软删标签行');

    await questions.addTag(questionId, Tag(id: '', title: '秩'));
    expect(
      (await questions.byId(questionId))!.tagNames,
      containsAll(['矩阵', '秩']),
    );
  });

  test('讨论可以整体设置多个标签，撤销回执恢复原来的组合', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final tasks = TaskRepository(rig.db);
    final conversations = ConversationRepository(rig.db);
    final plan = _plan(rig, receipts);
    final pinnedTag = await plan.createTag(title: '概率论', pinned: true);
    final looseTag = await plan.createTag(title: '条件概率');
    final conversationId = await conversations.create(
      title: '条件概率复习',
      goalId: pinnedTag.id,
    );

    final receipt = await rig.transactions.run((txn) async {
      final undo = UndoChanges(txn);
      await undo.capture('conversation', conversationId, only: {'updated_at'});
      await conversations.setTagList(conversationId, [
        Tag(id: pinnedTag.id, title: '概率论', isPinned: true),
        Tag(id: looseTag.id, title: '条件概率'),
      ], transaction: txn);
      return receipts.create(
        actionKind: 'set_conversation_tags',
        summary: '更新讨论标签',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
    });
    expect((await conversations.byId(conversationId))!.tagNames.toSet(), {
      '概率论',
      '条件概率',
    });

    await UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    ).undoReceipt(receipt);
    expect((await conversations.byId(conversationId))!.tagNames, ['概率论']);
    expect((await tasks.goalById(looseTag.id))?.active, isTrue);
  });

  test('常用标签决定筛选条与取证范围，非常用标签只在选择器里', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final plan = _plan(rig, receipts);
    final pinned = (await plan.createTag(title: '概率论期末', pinned: true)).id;
    final loose = (await plan.createTag(title: '条件概率')).id;
    final sparse = (await plan.createTag(title: '极限')).id;

    expect((await plan.goals()).map((tag) => tag.id), [pinned]);
    expect(
      (await plan.allTags()).map((tag) => tag.id),
      containsAll([pinned, loose, sparse]),
    );

    await plan.setGoalPinned(loose, true);
    expect(
      (await plan.goals()).map((tag) => tag.id),
      containsAll([pinned, loose]),
    );
    await plan.setGoalPinned(loose, false);
    expect((await plan.goals()).map((tag) => tag.id), isNot(contains(loose)));
  });

  test('删除标签之后它从常用列表与标签目录里消失，恢复后一起回来', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final plan = _plan(rig, receipts);
    final tagId = (await plan.createTag(title: '概率论期末', pinned: true)).id;

    final deleted = await plan.deleteGoal(tagId);
    expect(deleted.changed, isTrue);
    expect(await plan.activeGoals(), isEmpty);

    await UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    ).undoReceipt(deleted.receiptId!);
    expect((await plan.activeGoals()).map((tag) => tag.id), [tagId]);
  });
}
