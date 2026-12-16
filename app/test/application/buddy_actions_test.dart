import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/buddy_actions.dart';
import 'package:zhixin/application/memory_view.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/memory_draft.dart';

import '../support/test_db.dart';

/// 直接写一行记忆；要先有一条现成的记忆时用它，写入路径本身走仓库。
Future<String> _seedMemory(
  TestRig rig, {
  required String id,
  required String content,
  bool isPinned = false,
  String? goalId,
  String? materialId,
  String? validUntil,
}) async {
  await insertRow(rig.db, 'memory', {
    'id': id,
    'content': content,
    'is_pinned': isPinned ? 1 : 0,
    'goal_id': goalId,
    'material_id': materialId,
    'source_kind': 'user',
    'valid_until': validUntil,
    'created_at': '2026-11-10T09:00:00',
    'updated_at': '2026-11-10T09:00:00',
  });
  return id;
}

void main() {
  test('把模型给的记忆写进库：常驻记忆保持全局，普通记忆跟本次范围，可用回执撤销', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final goalId = await TaskRepository(rig.db).createGoal(title: '概率论');
    final memories = MemoryRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);
    final undo = UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    );

    final applied = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: const [
        MemoryDraft(content: '第 8 题在放缩处卡住'),
        MemoryDraft(isPinned: true, content: '本周晚上只有半小时'),
        MemoryDraft(isPinned: true, content: '先给例子再给定义'),
      ],
      sourceKind: MemorySourceKind.conversation,
      sourceId: 'conv-1',
      goalId: goalId,
    );
    expect(applied.changes, hasLength(3));
    expect(applied.changes.first.memoryId, isNotNull);

    final stored = {
      for (final memory in await memories.list()) memory.content: memory,
    };
    expect(stored['第 8 题在放缩处卡住']!.goalId, goalId);
    expect(stored['第 8 题在放缩处卡住']!.isPinned, isFalse);
    expect(stored['本周晚上只有半小时']!.goalId, isNull);
    expect(stored['本周晚上只有半小时']!.isPinned, isTrue);
    expect(stored['先给例子再给定义']!.goalId, isNull);
    expect(stored['第 8 题在放缩处卡住']!.sourceKind, MemorySourceKind.conversation);
    expect(stored['第 8 题在放缩处卡住']!.sourceId, 'conv-1');

    for (final change in applied.changes) {
      await undo.undoReceipt(change.receiptId);
    }
    expect(await memories.list(), isEmpty);
  });

  test('同样的记忆再写一次不重复写入，超长的按上限跳过', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);

    Future<ApplyResult> apply(List<MemoryDraft> drafts) => applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: drafts,
      sourceKind: MemorySourceKind.conversation,
      sourceId: 'conv-1',
    );

    final first = await apply(const [MemoryDraft(content: '本周晚上只有半小时')]);
    expect(first.changes, hasLength(1));
    final again = await apply(const [MemoryDraft(content: '本周晚上只有半小时')]);
    expect(again.changes, isEmpty, reason: '同一范围、同一正文不再写');
    expect(await memories.list(), hasLength(1));

    final tooLong = await apply([
      MemoryDraft(content: '长' * (memoryContentLimit + 1)),
    ]);
    expect(tooLong.changes, isEmpty);
    expect(tooLong.skipped, isNotEmpty);
    expect(await memories.list(), hasLength(1));
  });

  test('已落库的记忆可以按回执撤销，重复撤销幂等、过期回执拒绝', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    var now = DateTime(2026, 11, 10, 9);
    final memories = MemoryRepository(rig.db, clock: () => now);
    final receipts = ActionReceiptRepository(rig.db, clock: () => now);
    final undo = UndoService(
      receipts: receipts,
      transactions: rig.transactions,
      clock: () => now,
    );

    final applied = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: const [MemoryDraft(isPinned: true, content: '本周晚上只有半小时')],
      sourceKind: MemorySourceKind.user,
      clock: () => now,
    );
    final receiptId = applied.changes.single.receiptId;
    expect(await memories.activeForContext(now: now), hasLength(1));

    final undone = await undo.undoReceipt(receiptId);
    expect(undone.message, contains('已撤销'));
    expect(await memories.activeForContext(now: now), isEmpty);
    expect((await receipts.byId(receiptId))!.reverted, isTrue);

    final repeated = await undo.undoReceipt(receiptId);
    expect(repeated.message, '这次操作已经撤销过了');

    final second = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: const [MemoryDraft(content: '过期测试条目')],
      sourceKind: MemorySourceKind.user,
      clock: () => now,
    );
    now = now.add(const Duration(days: 31));
    await expectLater(
      () => undo.undoReceipt(second.changes.single.receiptId),
      throwsA(isA<UserFailure>()),
    );
  });

  test('记忆去重按正文与范围逐字比较，过期记录不参与', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final goalId = await TaskRepository(rig.db).createGoal(title: '概率论');
    final memories = MemoryRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);
    final now = DateTime(2026, 11, 12, 10);
    await _seedMemory(
      rig,
      id: 'memory-1',
      content: '同一内容',
      goalId: goalId,
      validUntil: now.subtract(const Duration(days: 1)).toIso8601String(),
    );

    final first = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: const [MemoryDraft(content: '同一内容')],
      sourceKind: MemorySourceKind.conversation,
      goalId: goalId,
      clock: () => now,
    );
    expect(first.changes, hasLength(1), reason: '过期的记录不阻止再次写入');

    final again = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: const [MemoryDraft(content: '同一内容')],
      sourceKind: MemorySourceKind.conversation,
      goalId: goalId,
      clock: () => now,
    );
    expect(again.changes, isEmpty);
  });

  test('常驻记忆保持全局可见，指定目标的记忆只在对应目标下进入上下文', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final goal3 = await tasks.createGoal(title: '目标3');
    final goal4 = await tasks.createGoal(title: '目标4');
    final memories = MemoryRepository(rig.db);
    await _seedMemory(
      rig,
      id: 'memory-scoped',
      content: '放缩方向不确定',
      goalId: goal3,
    );
    await _seedMemory(
      rig,
      id: 'memory-pinned',
      content: '喜欢先看例子',
      isPinned: true,
    );
    final other = await memories.activeForContext(
      now: DateTime.now(),
      goalId: goal4,
    );
    expect(other.map((memory) => memory.content), ['喜欢先看例子']);
    final same = await memories.activeForContext(
      now: DateTime.now(),
      goalId: goal3,
    );
    expect(
      same.map((memory) => memory.content),
      containsAll(['放缩方向不确定', '喜欢先看例子']),
    );
  });

  test('超过写入上限的记忆经写入路径跳过，不落库', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);
    final applied = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: [MemoryDraft(content: '长' * (memoryContentLimit + 1))],
      sourceKind: MemorySourceKind.conversation,
      sourceId: 'conv-1',
    );
    expect(applied.changes, isEmpty, reason: '写入上限是 $memoryContentLimit 字');
    expect(applied.skipped.single.message, contains('$memoryContentLimit'));
    expect(await selectRows(rig.db, 'memory'), isEmpty);
  });

  test('记忆卡重载后能取消常驻并清除有效期，重复应用不新增回执，过时删除被拒绝', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);
    final id = await _seedMemory(
      rig,
      id: 'old',
      content: '原文',
      isPinned: true,
      validUntil: '2030-01-01T00:00:00.000Z',
    );
    Future<ApplyResult> apply(MemoryDraft draft) => applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: [MemoryDraft.fromJson(draft.toJson())!],
      sourceKind: MemorySourceKind.conversation,
      sourceId: 'conv',
    );
    final update = MemoryDraft(
      action: MemoryCardAction.update,
      targetId: id,
      previousContent: '原文',
      content: '原文',
      isPinned: false,
    );
    final changed = await apply(update);
    final saved = (await memories.byId(id))!;
    expect(saved.isPinned, isFalse);
    expect(saved.validUntil, isNull);
    expect((await apply(update)).changes, isEmpty);
    final stale = await apply(
      MemoryDraft(
        action: MemoryCardAction.delete,
        targetId: id,
        previousContent: '较早版本',
        content: '较早版本',
      ),
    );
    expect(stale.changes, isEmpty);
    expect(await selectRows(rig.db, 'action_receipt'), hasLength(1));
    await UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    ).undoReceipt(changed.changes.single.receiptId);
    final restored = (await memories.byId(id))!;
    expect(restored.isPinned, isTrue);
    expect(restored.validUntil, DateTime.utc(2030));
  });

  test('修改是原地改写并可撤销，删除只改状态、撤销后恢复', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);
    final undo = UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    );
    final id = await _seedMemory(
      rig,
      id: 'memory-1',
      isPinned: true,
      content: '原来的一条',
    );

    final edited = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: [
        MemoryDraft(
          action: MemoryCardAction.update,
          targetId: id,
          isPinned: true,
          content: '改后的一条',
        ),
      ],
      sourceKind: MemorySourceKind.conversation,
      sourceId: 'conv-2',
    );
    expect(edited.changes.single.text, contains('已修改记忆'));
    expect((await memories.byId(id))!.content, '改后的一条');
    expect(
      await selectRows(rig.db, 'memory'),
      hasLength(1),
      reason: '原地改写，不新增一行',
    );

    await undo.undoReceipt(edited.changes.single.receiptId);
    expect((await memories.byId(id))!.content, '原来的一条');

    final deleted = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: [
        MemoryDraft(
          action: MemoryCardAction.delete,
          targetId: id,
          content: '原来的一条',
        ),
      ],
      sourceKind: MemorySourceKind.conversation,
      sourceId: 'conv-3',
    );
    expect(deleted.changes.single.text, contains('已删除记忆'));
    expect(await memories.byId(id), isNull);

    await undo.undoReceipt(deleted.changes.single.receiptId);
    expect((await memories.byId(id))!.active, isTrue);
  });

  test('确认修改与删除卡片：按动作写入并记录卡片状态', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);
    final id = await _seedMemory(
      rig,
      id: 'memory-1',
      isPinned: true,
      content: '原来的一条',
    );
    final statuses = <(MemoryCardStatus, String?)>[];

    Future<AcceptedMemory> confirm(MemoryDraft draft) => rig.transactions.run(
      (txn) => confirmMemoryDraft(
        transaction: txn,
        transactions: rig.transactions,
        memories: memories,
        receipts: receipts,
        draft: draft,
        sourceKind: MemorySourceKind.conversation,
        sourceId: 'conv-1',
        clock: () => DateTime(2026, 11, 30),
        recordStatus: (status, receiptId) async {
          statuses.add((status, receiptId));
        },
      ),
    );

    final edited = await confirm(
      MemoryDraft(
        id: 'm1',
        action: MemoryCardAction.update,
        targetId: id,
        previousContent: '原来的一条',
        isPinned: true,
        content: '改后的一条',
      ),
    );
    expect(edited.applied, isTrue);
    expect((await memories.byId(id))!.content, '改后的一条');
    expect(statuses.last.$1, MemoryCardStatus.accepted);
    expect(statuses.last.$2, isNotNull);

    final removed = await confirm(
      MemoryDraft(
        id: 'm2',
        action: MemoryCardAction.delete,
        targetId: id,
        previousContent: '改后的一条',
        content: '改后的一条',
      ),
    );
    expect(removed.applied, isTrue);
    expect(await memories.byId(id), isNull);
    expect(statuses.last.$1, MemoryCardStatus.accepted);
  });

  test('修改目标不存在或没有变化时不写库', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);
    final id = await _seedMemory(
      rig,
      id: 'memory-1',
      isPinned: true,
      content: '原来的一条',
    );

    final missing = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: const [
        MemoryDraft(
          action: MemoryCardAction.update,
          targetId: 'missing',
          content: '改后的一条',
        ),
      ],
      sourceKind: MemorySourceKind.conversation,
    );
    expect(missing.changes, isEmpty);
    expect(missing.skipped.single.reason, MemorySkipReason.missingTarget);
    expect(missing.skipped.single.keepsCard, isFalse);

    final unchanged = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: [
        MemoryDraft(
          action: MemoryCardAction.update,
          targetId: id,
          isPinned: true,
          content: '原来的一条',
        ),
      ],
      sourceKind: MemorySourceKind.conversation,
    );
    expect(unchanged.changes, isEmpty);
    expect(unchanged.skipped.single.reason, MemorySkipReason.noChange);
  });

  test('修改草稿按最终状态写入，显式的 null 解除归属', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);
    final goalId = await TaskRepository(rig.db).createGoal(title: '概率论');
    await insertRow(rig.db, 'material', {
      'id': 'material-1',
      'title': '讲义',
      'source_kind': 'text',
      'created_at': '2026-11-10T09:00:00',
      'updated_at': '2026-11-10T09:00:00',
    });
    final id = await _seedMemory(
      rig,
      id: 'memory-1',
      content: '原来的一条',
      isPinned: true,
      goalId: goalId,
      materialId: 'material-1',
      validUntil: '2030-01-01T00:00:00.000Z',
    );
    final target = (await memories.byId(id))!;

    final applied = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: [
        MemoryDraft(
          action: MemoryCardAction.update,
          targetId: id,
          previous: MemoryDraftSnapshot.of(target),
          content: '改成全局的一条',
          isPinned: false,
        ),
      ],
      sourceKind: MemorySourceKind.conversation,
      sourceId: 'conv-1',
    );
    expect(applied.changes, hasLength(1));
    final saved = (await memories.byId(id))!;
    expect(saved.goalId, isNull);
    expect(saved.materialId, isNull);
    expect(saved.isPinned, isFalse);
    expect(saved.validUntil, isNull);

    await UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    ).undoReceipt(applied.changes.single.receiptId);
    final restored = (await memories.byId(id))!;
    expect(restored.goalId, goalId);
    expect(restored.materialId, 'material-1');
    expect(restored.isPinned, isTrue);
    expect(restored.validUntil, DateTime.utc(2030));
  });

  test('建议生成后目标被改过时先提示冲突，不写库也不新增回执', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);
    final id = await _seedMemory(
      rig,
      id: 'memory-1',
      content: '原来的一条',
      isPinned: false,
    );
    final snapshot = MemoryDraftSnapshot.of((await memories.byId(id))!);

    // 建议生成之后用户把它设成常驻：归属、正文都没变，但状态已经不同。
    await updateRow(
      rig.db,
      'memory',
      {'is_pinned': 1, 'updated_at': '2026-11-10T10:00:00'},
      where: 'id = ?',
      whereArgs: [id],
    );

    final applied = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: [
        MemoryDraft(
          action: MemoryCardAction.update,
          targetId: id,
          previous: snapshot,
          content: '改后的一条',
        ),
      ],
      sourceKind: MemorySourceKind.conversation,
      sourceId: 'conv-1',
    );
    expect(applied.changes, isEmpty);
    expect(applied.skipped.single.reason, MemorySkipReason.missingTarget);
    expect(applied.skipped.single.message, contains('改过'));
    expect((await memories.byId(id))!.content, '原来的一条');
    expect(await selectRows(rig.db, 'action_receipt'), isEmpty);
  });
}
