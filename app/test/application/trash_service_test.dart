// 回收站（01 第 8.2 节、02 第 3.9 节）：本机正文的列出与还原、附件缺失
// 拦截、提前清理与到期清理的同步确认。用可控时钟跨过保留期，核对数据库行与
// 待推队列的实际状态。

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/trash_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/knowledge_tag_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';

import '../support/test_db.dart';

TrashService _service(
  TestRig rig,
  MutableTestClock clock, {
  bool syncActive = true,
}) => TrashService(
  rig.db,
  rig.transactions,
  ActionReceiptRepository(rig.db, clock: clock.call),
  rig.assets,
  () async => syncActive,
  clock: clock.call,
  tasks: TaskRepository(rig.db, clock: clock.call),
  materials: MaterialRepository(rig.db, clock: clock.call, assets: rig.assets),
  questions: QuestionRepository(
    rig.db,
    tags: KnowledgeTagRepository(rig.db, clock: clock.call),
    clock: clock.call,
  ),
  memories: MemoryRepository(rig.db, clock: clock.call),
  conversations: ConversationRepository(rig.db, clock: clock.call),
);

Future<Map<String, Object?>?> _row(TestRig rig, String table, String id) async {
  final rows = await selectRows(
    rig.db,
    table,
    where: 'id = ?',
    whereArgs: [id],
  );
  return rows.isEmpty ? null : rows.single;
}

void main() {
  test('删除的目标、材料、题目、待办与记忆按类型列出，还原后回到原处', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db, clock: clock.call);
    final materials = MaterialRepository(
      rig.db,
      clock: clock.call,
      assets: rig.assets,
    );
    final questions = QuestionRepository(
      rig.db,
      tags: KnowledgeTagRepository(rig.db, clock: clock.call),
      clock: clock.call,
    );
    final memories = MemoryRepository(rig.db, clock: clock.call);
    final trash = _service(rig, clock);

    final goalId = await tasks.createGoal(title: '期末复习');
    final itemId = await tasks.createItem(title: '整理错题', goalId: goalId);
    final memoryId = await memories.create(content: '喜欢先看例子再看定义');
    final questionId = await questions.create(stem: '求极限');
    final materialId = await materials.createWithPages(
      title: '讲义第一章',
      pages: const [
        (
          pageNo: 1,
          content: '第一页',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
        (
          pageNo: 2,
          content: '第二页',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
    );

    await tasks.deleteGoal(goalId);
    await tasks.deleteItem(itemId);
    await memories.delete(memoryId);
    await questions.delete(questionId);
    await materials.delete(materialId);

    final entries = await trash.entries();
    expect(entries.map((entry) => entry.kind).toSet(), {
      TrashKind.goal,
      TrashKind.planItem,
      TrashKind.memory,
      TrashKind.question,
      TrashKind.material,
    });
    final material = entries.singleWhere(
      (entry) => entry.kind == TrashKind.material,
    );
    expect(material.detail, '2 页');
    expect(entries.every((entry) => entry.missingAttachments.isEmpty), isTrue);
    expect(
      (await selectRows(
        rig.db,
        'material_page',
        where: 'material_id = ? AND deleted_at IS NULL',
        whereArgs: [materialId],
      )),
      isEmpty,
    );

    for (final entry in entries) {
      await trash.restore(entry);
    }

    for (final (table, id) in [
      ('learning_goal', goalId),
      ('plan_item', itemId),
      ('memory', memoryId),
      ('question', questionId),
      ('material', materialId),
    ]) {
      expect(
        (await _row(rig, table, id))!['deleted_at'],
        isNull,
        reason: table,
      );
    }
    expect(
      await selectRows(
        rig.db,
        'material_page',
        where: 'material_id = ? AND deleted_at IS NULL',
        whereArgs: [materialId],
      ),
      hasLength(2),
      reason: '材料还原同时还原这次连带隐藏的页',
    );
    expect(await trash.entries(), isEmpty);
  });

  test('题图不在本机时列出缺失附件并拒绝还原', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final questions = QuestionRepository(
      rig.db,
      tags: KnowledgeTagRepository(rig.db, clock: clock.call),
      clock: clock.call,
    );
    final trash = _service(rig, clock);
    const missingHash =
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    final questionId = await questions.create(
      stem: '看图求解',
      imageHashes: const [missingHash],
    );
    await questions.delete(questionId);

    final entry = (await trash.entries()).single;
    expect(entry.missingAttachments, [missingHash]);
    await expectLater(trash.restore(entry), throwsA(isA<UserFailure>()));
    expect((await _row(rig, 'question', questionId))!['deleted_at'], isNotNull);
  });

  test('待推删除未确认时提前清理先不动，未启用同步时直接清理', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db, clock: clock.call);
    final goalId = await tasks.createGoal(title: '要清理的目标');
    await tasks.deleteGoal(goalId);
    final entry = (await _service(rig, clock).entries()).single;
    expect(
      await selectRows(
        rig.db,
        'sync_outbox',
        where: 'table_name = ? AND row_id = ?',
        whereArgs: ['learning_goal', goalId],
      ),
      isNotEmpty,
      reason: '软删除本身会登记待推',
    );

    expect(await _service(rig, clock).purge(entry), TrashPurgeResult.deferred);
    expect(await _row(rig, 'learning_goal', goalId), isNotNull);

    expect(
      await _service(rig, clock, syncActive: false).purge(entry),
      TrashPurgeResult.purged,
    );
    expect(await _row(rig, 'learning_goal', goalId), isNull);
    expect(
      await selectRows(
        rig.db,
        'sync_outbox',
        where: 'table_name = ? AND row_id = ?',
        whereArgs: ['learning_goal', goalId],
      ),
      isEmpty,
    );
  });

  test('跨过保留期后清理正文，并把撤销回执一起删掉', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db, clock: clock.call);
    final receipts = ActionReceiptRepository(rig.db, clock: clock.call);
    final itemId = await tasks.createItem(title: '过期事项');
    await tasks.deleteItem(itemId);
    await receipts.create(
      actionKind: 'delete_plan_item',
      summary: '删除待办',
      undoPayloadJson:
          '{"op":"soft_delete","table":"plan_item","row_id":"$itemId"}',
    );
    await deleteRows(
      rig.db,
      'sync_outbox',
      where: 'table_name = ? AND row_id = ?',
      whereArgs: ['plan_item', itemId],
    );

    final trash = _service(rig, clock);
    expect(await trash.purgeExpired(), 0, reason: '保留期内不动');
    clock.advance(const Duration(days: 31));
    expect(await trash.purgeExpired(), 1);
    expect(await _row(rig, 'plan_item', itemId), isNull);
    expect(await trash.entries(), isEmpty);
    expect(
      (await selectRows(
        rig.db,
        'action_receipt',
      )).where((row) => (row['undo_payload_json'] as String).contains(itemId)),
      isEmpty,
    );
  });

  test('讨论删除后进回收站，还原时带回这次隐藏的消息', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final conversations = ConversationRepository(rig.db, clock: clock.call);
    final trash = _service(rig, clock);
    final conversationId = await conversations.create(title: '积分练习');
    await conversations.append(
      conversationId,
      role: MessageRole.user,
      content: '先问一题',
    );
    await conversations.append(
      conversationId,
      role: MessageRole.assistant,
      content: '先看定义',
    );

    await conversations.delete(conversationId);
    final entry = (await trash.entries()).single;
    expect(entry.kind, TrashKind.conversation);
    expect(entry.detail, '2 条消息');
    expect(entry.missingAttachments, isEmpty);

    await trash.restore(entry);
    expect(await conversations.byId(conversationId), isNotNull);
    expect(await conversations.messages(conversationId), hasLength(2));
    expect(await trash.entries(), isEmpty);
  });

  test('删除后同步回写等价的本地时间文本仍列出并还原讨论', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final conversations = ConversationRepository(rig.db, clock: clock.call);
    final trash = _service(rig, clock);
    final conversationId = await conversations.create(title: '积分练习');
    await conversations.append(
      conversationId,
      role: MessageRole.user,
      content: '先问一题',
    );
    await conversations.append(
      conversationId,
      role: MessageRole.assistant,
      content: '先看定义',
    );
    await conversations.delete(conversationId);

    // 服务端回写的删除时间使用本机时区文本，本机删除清单保留写入时的 UTC。
    const normalized = '2026-12-01T17:00:00.000+08:00';
    await updateRow(
      rig.db,
      'conversation',
      {'deleted_at': normalized, 'updated_at': normalized},
      where: 'id = ?',
      whereArgs: [conversationId],
    );
    await updateRow(
      rig.db,
      'message',
      {'deleted_at': normalized, 'updated_at': normalized},
      where: 'conversation_id = ?',
      whereArgs: [conversationId],
    );

    final entry = (await trash.entries()).single;
    expect(entry.kind, TrashKind.conversation);
    expect(entry.detail, '2 条消息');
    await trash.restore(entry);
    expect(await conversations.byId(conversationId), isNotNull);
    expect(await conversations.messages(conversationId), hasLength(2));
    expect(await trash.entries(), isEmpty);
  });
}
