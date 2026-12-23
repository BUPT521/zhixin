import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/agent_tools.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/application/buddy_actions.dart';
import 'package:zhixin/application/memory_view.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/domain/models/zhixin_link.dart';

import '../support/test_db.dart';

/// 直接写一行记忆；要先有一条现成的记忆时用它，写入路径本身走仓库。
Future<String> _seedMemory(
  TestRig rig, {
  required String id,
  required String content,
  bool isPinned = false,
  String? validUntil,
  String updatedAt = '2026-11-10T09:00:00',
}) async {
  await insertRow(rig.db, 'memory', {
    'id': id,
    'content': content,
    'is_pinned': isPinned ? 1 : 0,
    'valid_until': validUntil,
    'created_at': '2026-11-10T09:00:00',
    'updated_at': updatedAt,
  });
  return id;
}

LlmToolCall _toolCall(String name, Object? arguments) =>
    LlmToolCall(id: '', name: name, arguments: jsonEncode(arguments));

Future<AgentToolResult> _execTool(
  BuddyTurnTools tools,
  LlmToolCall toolCall,
) async {
  final budget = LlmRequestBudget(timeout: const Duration(seconds: 1));
  final prepared = tools.registry.prepare([toolCall], budget);
  final batch = await tools.registry.execute(
    prepared,
    budget,
    extraResultTokens: 0,
  );
  return batch.outcomes.single.result;
}

void main() {
  test('把模型给的记忆写进库：保留置顶标记与来源，可用回执撤销', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);
    final undo = UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    );

    final link = ZhixinLink.of(ZhixinLinkKind.conversation, 'conv-1');
    final applied = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: const [
        MemoryDraft(content: '第 8 题在放缩处卡住'),
        MemoryDraft(isPinned: true, content: '本周晚上只有半小时'),
        MemoryDraft(isPinned: true, content: '先给例子再给定义'),
      ],
      link: link,
    );
    expect(applied.changes, hasLength(3));
    expect(applied.changes.first.memoryId, isNotNull);

    final stored = {
      for (final memory in await memories.list()) memory.content: memory,
    };
    expect(stored['第 8 题在放缩处卡住']!.isPinned, isFalse);
    expect(stored['本周晚上只有半小时']!.isPinned, isTrue);
    expect(stored['先给例子再给定义']!.isPinned, isTrue);
    expect(stored['第 8 题在放缩处卡住']!.link, link);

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
    var now = DateTime(2026, 11, 10, 9);
    final rig = await openTestRig(clock: () => now);
    addTearDown(rig.close);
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
      clock: () => now,
    );
    now = (await receipts.byId(second.changes.single.receiptId))!.expiresAt;
    await expectLater(
      () => undo.undoReceipt(second.changes.single.receiptId),
      throwsA(isA<UserFailure>()),
    );
  });

  test('记忆去重按正文与范围逐字比较，过期记录不参与', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);
    final now = DateTime(2026, 11, 12, 10);
    await _seedMemory(
      rig,
      id: 'memory-1',
      content: '同一内容',
      validUntil: now.subtract(const Duration(days: 1)).toIso8601String(),
    );

    final first = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: const [MemoryDraft(content: '同一内容')],
      clock: () => now,
    );
    expect(first.changes, hasLength(1), reason: '过期的记录不阻止再次写入');

    final again = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: const [MemoryDraft(content: '同一内容')],
      clock: () => now,
    );
    expect(again.changes, isEmpty);
  });

  test('记忆扁平存储后不按目标隔离，置顶条目排在前面', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    await _seedMemory(rig, id: 'memory-normal', content: '放缩方向不确定');
    await _seedMemory(
      rig,
      id: 'memory-pinned',
      content: '喜欢先看例子',
      isPinned: true,
    );
    final active = await memories.activeForContext(now: DateTime.now());
    expect(active.map((memory) => memory.content).toList(), [
      '喜欢先看例子',
      '放缩方向不确定',
    ]);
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
    );
    final snapshot = MemoryDraftSnapshot.of((await memories.byId(id))!);
    final update = MemoryDraft(
      action: MemoryCardAction.update,
      previous: snapshot,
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
        previous: snapshot,
        previousContent: '原文',
        content: '原文',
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
          previous: MemoryDraftSnapshot.of((await memories.byId(id))!),
          isPinned: true,
          content: '改后的一条',
        ),
      ],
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
          previous: MemoryDraftSnapshot.of((await memories.byId(id))!),
          content: '原来的一条',
        ),
      ],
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
        previous: MemoryDraftSnapshot.of((await memories.byId(id))!),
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
        previous: MemoryDraftSnapshot.of((await memories.byId(id))!),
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
    );
    expect(missing.changes, isEmpty);
    expect(missing.skipped.single.reason, MemorySkipReason.missingTarget);
    expect(missing.skipped.single.keepsCard, isFalse);

    for (final action in [MemoryCardAction.update, MemoryCardAction.delete]) {
      final invalid = await applyMemoryDrafts(
        transactions: rig.transactions,
        memories: memories,
        receipts: receipts,
        drafts: [
          MemoryDraft(
            action: action,
            targetId: id,
            previousContent: '原来的一条',
            content: '改后的一条',
          ),
        ],
      );
      expect(invalid.changes, isEmpty);
      expect(invalid.skipped.single.reason, MemorySkipReason.missingTarget);
    }
    expect((await memories.byId(id))!.content, '原来的一条');
    final unchanged = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: [
        MemoryDraft(
          action: MemoryCardAction.update,
          targetId: id,
          previous: MemoryDraftSnapshot.of((await memories.byId(id))!),
          isPinned: true,
          content: '原来的一条',
        ),
      ],
    );
    expect(unchanged.changes, isEmpty);
    expect(unchanged.skipped.single.reason, MemorySkipReason.noChange);
  });

  test('修改草稿按最终状态写入并可撤销', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);
    final id = await _seedMemory(
      rig,
      id: 'memory-1',
      content: '原来的一条',
      isPinned: true,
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
    );
    expect(applied.changes, hasLength(1));
    final saved = (await memories.byId(id))!;
    expect(saved.isPinned, isFalse);
    expect(saved.validUntil, isNull);

    await UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    ).undoReceipt(applied.changes.single.receiptId);
    final restored = (await memories.byId(id))!;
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
    );
    expect(applied.changes, isEmpty);
    expect(applied.skipped.single.reason, MemorySkipReason.missingTarget);
    expect(applied.skipped.single.message, contains('改过'));
    expect((await memories.byId(id))!.content, '原来的一条');
    expect(await selectRows(rig.db, 'action_receipt'), isEmpty);
  });

  test('提示、工具与本轮写库共用同一份可见记忆编号', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final receipts = ActionReceiptRepository(rig.db);

    // 甲 + 乙 占 3999 个码位，丙 恰好补满 4000，丁 超出一个码位。
    final first = '甲' * 1999;
    final second = '乙' * 2000;
    const exact = '丙';
    const overflow = '丁';
    await _seedMemory(
      rig,
      id: 'memory-a',
      content: first,
      updatedAt: '2026-11-10T09:05:00',
    );
    await _seedMemory(
      rig,
      id: 'memory-blank',
      content: '   ',
      updatedAt: '2026-11-10T09:04:00',
    );
    await _seedMemory(
      rig,
      id: 'memory-b',
      content: second,
      updatedAt: '2026-11-10T09:03:00',
    );
    await _seedMemory(
      rig,
      id: 'memory-c',
      content: exact,
      updatedAt: '2026-11-10T09:02:00',
    );
    await _seedMemory(
      rig,
      id: 'memory-d',
      content: overflow,
      updatedAt: '2026-11-10T09:01:00',
    );

    final context = BuddyContext(
      now: DateTime(2026, 11, 10, 10),
      memories: await memories.list(),
    );
    final prompt = buildBuddySystemPrompt(context);
    expect(prompt, contains('- [m1]（普通）$first'), reason: '甲是第一条');
    expect(prompt, contains('- [m2]（普通）$second'), reason: '空白条目不占编号，乙紧随甲之后');
    expect(
      prompt,
      contains('- [m3]（普通）$exact'),
      reason: '恰好达到 4000 码位预算的条目仍然展示',
    );
    expect(prompt, isNot(contains('- [m4]')));
    expect(prompt, isNot(contains(overflow)), reason: '超出一个码位的条目不展示');

    final tools = BuddyTurnTools(context);
    final staged = await _execTool(
      tools,
      _toolCall(updateMemoryTool, {
        'op': 'edit',
        'id': 'm2',
        'content': '改后的乙',
      }),
    );
    expect(staged.errorCode, isNull);
    final unseen = await _execTool(
      tools,
      _toolCall(updateMemoryTool, {'op': 'remove', 'id': 'm4'}),
    );
    expect(unseen.errorCode, 'memory_not_seen', reason: '本轮没有展示的编号不能改删');

    final reply = tools.finish('好。');
    expect(reply.memories.single.targetId, 'memory-b');
    final applied = await applyMemoryDrafts(
      transactions: rig.transactions,
      memories: memories,
      receipts: receipts,
      drafts: reply.memories,
    );
    expect(applied.changes.single.memoryId, 'memory-b');
    expect((await memories.byId('memory-b'))!.content, '改后的乙');
    expect((await memories.byId('memory-a'))!.content, first);
    expect((await memories.byId('memory-c'))!.content, exact);
    expect((await memories.byId('memory-d'))!.content, overflow);
    expect(await selectRows(rig.db, 'action_receipt'), hasLength(1));
  });
}
