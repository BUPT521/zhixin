// 回收站（01 第 8.2 节、02 第 3.9 节）：本机正文的列出与还原、附件缺失
// 拦截、提前清理与到期清理的同步确认。用可控时钟跨过 14 天保留期，核对数据库
// 行、待推队列与轻量墓碑的实际状态。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/trash_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/sync_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';

import '../support/counting_database.dart';
import '../support/test_db.dart';

class _CountingAssets extends AssetStore {
  _CountingAssets({required super.filesDir});

  int checks = 0;

  @override
  Future<File> fileFor(RawExecutor executor, String hash) {
    checks++;
    return super.fileFor(executor, hash);
  }
}

TrashService _service(
  TestRig rig,
  MutableTestClock clock, {
  bool syncActive = true,
  AssetStore? assets,
}) => TrashService(
  rig.db,
  rig.transactions,
  ActionReceiptRepository(rig.db, clock: clock.call),
  assets ?? rig.assets,
  () async => syncActive,
  clock: clock.call,
  tasks: TaskRepository(rig.db, clock: clock.call),
  materials: MaterialRepository(rig.db, clock: clock.call, assets: rig.assets),
  questions: QuestionRepository(rig.db, clock: clock.call),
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

Future<List<Map<String, Object?>>> _outbox(
  TestRig rig,
  String table,
  String id,
) => selectRows(
  rig.db,
  'sync_outbox',
  where: 'table_name = ? AND row_id = ?',
  whereArgs: [table, id],
);

/// 模拟这一行的删除事实已经推送并确认，让清理不再因为待推而推迟。
Future<void> _confirmDelete(TestRig rig, String table, String id) => deleteRows(
  rig.db,
  'sync_outbox',
  where: 'table_name = ? AND row_id = ?',
  whereArgs: [table, id],
);

/// 模拟这些子行的删除事实已经推送并确认；父行确认、子行还没确认就是分批推送
/// 只完成前一批的状态。
Future<void> _confirmChildDeletes(
  TestRig rig,
  String table,
  String where,
  List<Object?> whereArgs,
) => deleteRows(
  rig.db,
  'sync_outbox',
  where:
      'table_name = ? AND row_id IN '
      '(SELECT id FROM ${quoteSqlName(table)} WHERE $where)',
  whereArgs: [table, ...whereArgs],
);

/// 待推队列里指向不存在行的条目：它们既推不出去，也会让待推数永远不归零；
/// 拉取命中同一行时还会因为队列里还有待推记录而整页失败。
Future<List<Map<String, Object?>>> _orphanOutbox(TestRig rig) async {
  final queued = await selectRows(
    rig.db,
    'sync_outbox',
    columns: ['table_name', 'row_id'],
  );
  final orphans = <Map<String, Object?>>[];
  for (final row in queued) {
    final table = row['table_name'] as String;
    final exists = await selectRows(
      rig.db,
      table,
      columns: ['id'],
      where: 'id = ?',
      whereArgs: [row['row_id']],
    );
    if (exists.isEmpty) orphans.add(row);
  }
  return orphans;
}

void main() {
  test('题目标题按码位截取首行，保留边界处的数学符号', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final questions = QuestionRepository(rig.db, clock: clock.call);
    final prefix = '题' * 39;
    final id = await questions.create(stem: '$prefix𝑥\r\n第二行');
    await questions.delete(id);
    final entry = (await _service(rig, clock).entries()).single;
    expect(entry.title, '$prefix𝑥');
  });

  test('旧条目不能清理已还原的题目，也不能还原或清理第二次删除的题目', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final trash = _service(rig, clock, syncActive: false);
    final questions = QuestionRepository(rig.db, clock: clock.call);
    final attempts = AttemptRepository(rig.db, clock: clock.call);
    final id = await questions.create(stem: '原题');
    final attempt = await attempts.ensureOpen(id, draftText: '保留草稿');
    await questions.delete(id);
    final old = (await trash.entries()).single;
    await trash.restore(old);
    expect(await trash.purge(old), TrashPurgeResult.stale);
    expect((await questions.byId(id))!.stem, '原题');
    expect((await attempts.openFor(id))!.id, attempt.id);

    clock.advance(const Duration(minutes: 1));
    await questions.delete(id);
    final current = (await trash.entries()).single;
    await expectLater(trash.restore(old), throwsA(isA<UserFailure>()));
    expect(await trash.purge(old), TrashPurgeResult.stale);
    expect((await _row(rig, 'question', id))!['stem'], '原题');
    expect(await _row(rig, 'attempt', attempt.id), isNotNull);
    expect(await trash.purge(current), TrashPurgeResult.purged);
    expect(await trash.purge(current), TrashPurgeResult.stale);
    await expectLater(trash.restore(current), throwsA(isA<UserFailure>()));
  });

  test('材料和讨论增加时回收站列表仍只读六类主体和两批子行', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final counted = CountingDatabase(rig.db);
    final trash = TrashService(
      counted,
      rig.transactions,
      ActionReceiptRepository(rig.db),
      rig.assets,
      () async => false,
    );
    final materials = MaterialRepository(rig.db);
    final conversations = ConversationRepository(rig.db);
    for (var i = 1; i <= 8; i++) {
      final material = await materials.createWithPages(
        title: '材料 $i',
        pages: const [
          (
            pageNo: 1,
            content: '正文',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
        ],
      );
      await materials.delete(material);
      final conversation = await conversations.create(title: '讨论 $i');
      await conversations.append(
        conversation,
        role: MessageRole.user,
        content: '消息',
      );
      await conversations.delete(conversation);
      if (i != 1 && i != 8) continue;
      counted.selects = 0;
      counted.rawReads = 0;
      final entries = await trash.entries();
      expect(entries.where((e) => e.detail == '1 页'), hasLength(i));
      expect(entries.where((e) => e.detail == '1 条消息'), hasLength(i));
      expect(counted.selects, 8);
      expect(counted.rawReads, 0);
    }
  });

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
    final questions = QuestionRepository(rig.db, clock: clock.call);
    final memories = MemoryRepository(rig.db, clock: clock.call);
    final trash = _service(rig, clock);

    final goalId = await tasks.createGoal(title: '期末复习');
    final itemId = await tasks.createItem(title: '整理错题');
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
      ('tag', goalId),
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

  test('到期清理不检查附件文件，回收站列表仍显示缺失题图', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final questions = QuestionRepository(rig.db, clock: clock.call);
    final assets = _CountingAssets(filesDir: rig.assets.filesDir);
    final trash = _service(rig, clock, syncActive: false, assets: assets);
    final hash = AssetStore.hashBytes(Uint8List(1));
    final id = await questions.create(stem: '看图求解', imageHashes: [hash]);
    await questions.delete(id);

    expect(await trash.purgeExpired(), 0);
    expect(assets.checks, 0);
    expect((await trash.entries()).single.missingAttachments, [hash]);
    expect(assets.checks, 1);
    clock.advance(const Duration(days: 15));
    expect(await trash.purgeExpired(), 1);
    expect(assets.checks, 1);
    expect(await trash.entries(), isEmpty);
  });

  test('还原题目只核对同次级联删除的作答和求助图片，补齐后可还原', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final questions = QuestionRepository(rig.db, clock: clock.call);
    final attempts = AttemptRepository(rig.db, clock: clock.call);
    final conversations = ConversationRepository(rig.db, clock: clock.call);
    final trash = _service(rig, clock);
    final answer = Uint8List.fromList([1]);
    final help = Uint8List.fromList([2]);
    final a = AssetStore.hashBytes(answer);
    final b = AssetStore.hashBytes(help);
    final id = await questions.create(stem: '求导');
    final attempt = await attempts.ensureOpen(id);
    await attempts.saveDraft(attempt.id, draftText: '求导过程', imageHashes: [a]);
    final thread = await conversations.create(
      title: '求助',
      attemptId: attempt.id,
    );
    final old = await conversations.append(
      thread,
      role: MessageRole.user,
      content: '旧图',
      imageHashes: [
        AssetStore.hashBytes(Uint8List.fromList([3])),
      ],
    );
    await conversations.deleteMessage(old.id);
    clock.advance(const Duration(seconds: 1));
    await conversations.append(
      thread,
      role: MessageRole.user,
      content: '看图',
      imageHashes: [a, b],
    );
    await questions.delete(id);

    final entry = (await trash.entries()).single;
    expect(entry.missingAttachments, unorderedEquals([a, b]));
    await expectLater(trash.restore(entry), throwsA(isA<UserFailure>()));
    await rig.assets.putBytes(rig.db, a, answer);
    await rig.assets.putBytes(rig.db, b, help);
    await trash.restore((await trash.entries()).single);
    expect((await conversations.messages(thread)).single.content, '看图');
  });

  test('题图不在本机时列出缺失附件并拒绝还原', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final questions = QuestionRepository(rig.db, clock: clock.call);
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

  test('待推删除未确认时提前清理先不动，确认后清理留墓碑并重新登记待推', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db, clock: clock.call);
    final goalId = await tasks.createGoal(title: '要清理的目标');
    await tasks.deleteGoal(goalId);
    final entry = (await _service(rig, clock).entries()).single;
    final deletedAt = (await _row(rig, 'tag', goalId))!['deleted_at'];
    expect(await _outbox(rig, 'tag', goalId), isNotEmpty, reason: '软删除本身会登记待推');

    expect(await _service(rig, clock).purge(entry), TrashPurgeResult.deferred);
    expect(
      (await _row(rig, 'tag', goalId))!['deleted_at'],
      deletedAt,
      reason: '删除事实还没推送确认时正文先保留',
    );

    // 这一行的删除事实推送并确认之后，清理不再推迟。
    await _confirmDelete(rig, 'tag', goalId);
    expect(await _outbox(rig, 'tag', goalId), isEmpty);
    clock.advance(const Duration(days: 14, seconds: 1));
    expect(await _service(rig, clock).purge(entry), TrashPurgeResult.purged);
    final tombstone = (await _row(rig, 'tag', goalId))!;
    expect(tombstone['id'], goalId);
    expect(tombstone['deleted_at'], deletedAt, reason: '删除时间随墓碑保留');
    expect(tombstone['name'], '');
    expect(
      await _outbox(rig, 'tag', goalId),
      isNotEmpty,
      reason: '墓碑按软删除的写法重新登记待推',
    );
    expect(await _service(rig, clock).entries(), isEmpty);
  });

  test('回收站保留 14 天，到期清理留下轻量墓碑并删掉撤销回执', () async {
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
      // 回执统一成 B14 的前后像：删除只记受影响列与更新时间，前像为删除前的行。
      undoPayloadJson: jsonEncode({
        'version': 2,
        'changes': [
          {
            'table': 'plan_item',
            'id': itemId,
            'before': {
              'id': itemId,
              'updated_at': '2026-12-01T09:00:00.000Z',
              'deleted_at': null,
            },
            'after': {
              'id': itemId,
              'updated_at': '2026-12-01T09:00:00.000Z',
              'deleted_at': '2026-12-01T09:00:00.000Z',
            },
            'references': <String>[],
          },
        ],
      }),
    );
    await _confirmDelete(rig, 'plan_item', itemId);
    final deletedAt = (await _row(rig, 'plan_item', itemId))!['deleted_at'];

    final trash = _service(rig, clock);
    clock.now = DateTime.parse(deletedAt as String);
    clock.advance(const Duration(days: 13, hours: 23));
    expect(await trash.purgeExpired(), 0, reason: '差一小时不满 14 天');
    clock.advance(const Duration(hours: 1));
    expect(await trash.purgeExpired(), 1, reason: '满 14 天到期清理');

    final tombstone = (await _row(rig, 'plan_item', itemId))!;
    expect(tombstone['id'], itemId);
    expect(tombstone['deleted_at'], deletedAt, reason: '删除时间随墓碑保留');
    expect(tombstone['title'], '');
    expect(tombstone['start_at'], isNull);
    expect(await trash.entries(), isEmpty, reason: '墓碑没有正文，回收站不再列出');
    expect(
      (await selectRows(
        rig.db,
        'action_receipt',
      )).where((row) => (row['undo_payload_json'] as String).contains(itemId)),
      isEmpty,
    );
    expect(await _outbox(rig, 'plan_item', itemId), isNotEmpty);
  });

  test('回收站只列还有正文的删除，已清理的墓碑不再出现', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db, clock: clock.call);
    final keptId = await tasks.createGoal(title: '还要还原的目标');
    final purgedId = await tasks.createGoal(title: '已经清理的目标');
    await tasks.deleteGoal(keptId);
    await tasks.deleteGoal(purgedId);
    await _confirmDelete(rig, 'tag', purgedId);
    final trash = _service(rig, clock);
    final entry = (await trash.entries()).singleWhere(
      (item) => item.id == purgedId,
    );

    expect(await trash.purge(entry), TrashPurgeResult.purged);
    final entries = await trash.entries();
    expect(entries.map((item) => item.id), [keptId]);
  });

  test('回收站打开后原件丢失或等长损坏，讨论与消息都不还原', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final conversations = ConversationRepository(rig.db, clock: clock.call);
    final trash = _service(rig, clock);
    final bytes = Uint8List.fromList([1, 2, 3]);
    final hash = AssetStore.hashBytes(bytes);
    await rig.assets.putBytes(rig.db, hash, bytes);
    final id = await conversations.create(title: '图片讨论');
    final message = await conversations.append(
      id,
      role: MessageRole.user,
      imageHashes: [hash],
    );
    await conversations.delete(id);
    final entry = (await trash.entries()).single;
    expect(entry.missingAttachments, isEmpty);
    final original = await rig.assets.fileFor(rig.db, hash);
    await original.delete();
    for (final corrupt in [false, true]) {
      if (corrupt) await original.writeAsBytes([1, 2, 0], flush: true);
      await expectLater(trash.restore(entry), throwsA(isA<UserFailure>()));
      expect(await conversations.byId(id), isNull);
      expect(await conversations.messageById(message.id), isNull);
    }
    await rig.assets.putBytes(rig.db, hash, bytes);
    await trash.restore(entry);
    expect((await conversations.messages(id)).single.id, message.id);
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
    final deleted =
        (await rig.db.rawQuery(
              'SELECT deleted_at FROM conversation WHERE id = ?',
              [conversationId],
            )).single['deleted_at']
            as String;
    final normalized = DateTime.parse(deleted)
        .add(const Duration(hours: 8))
        .toIso8601String()
        .replaceFirst('Z', '+08:00');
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

  test('材料到期清理只留墓碑，页码硬删除且推送的墓碑不带正文', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final materials = MaterialRepository(
      rig.db,
      clock: clock.call,
      assets: rig.assets,
    );
    final sourceBytes = Uint8List.fromList([1, 2, 3, 4]);
    final materialId = await materials.createWithPages(
      title: '讲义第一章',
      sourceFile: (
        name: '讲义.pdf',
        hash: AssetStore.hashBytes(sourceBytes),
        bytes: sourceBytes,
      ),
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
    await materials.delete(materialId);
    await _confirmDelete(rig, 'material', materialId);
    await _confirmChildDeletes(rig, 'material_page', 'material_id = ?', [
      materialId,
    ]);
    final deletedAt = (await _row(rig, 'material', materialId))!['deleted_at'];

    clock.advance(const Duration(days: 14, seconds: 1));
    final trash = _service(rig, clock);
    expect(await trash.purgeExpired(), 1);

    final tombstone = (await _row(rig, 'material', materialId))!;
    expect(tombstone['id'], materialId);
    expect(tombstone['deleted_at'], deletedAt, reason: '删除时间随墓碑保留');
    expect(tombstone['title'], '');
    expect(tombstone['source_file_hash'], isNull);
    expect(tombstone['source_file_name'], isNull);
    expect(
      await selectRows(
        rig.db,
        'material_page',
        where: 'material_id = ?',
        whereArgs: [materialId],
      ),
      isEmpty,
      reason: '子表继续硬删除',
    );
    expect(
      await selectRows(
        rig.db,
        'app_meta',
        where: 'key = ?',
        whereArgs: ['material_delete:$materialId'],
      ),
      isEmpty,
      reason: '墓碑无法还原，删除清单随之清掉',
    );
    expect(await trash.entries(), isEmpty);

    final queued = await SyncRepository(rig.db, clock: clock.call).snapshot();
    final push = queued.singleWhere((row) => row.tableName == 'material');
    expect(push.rowId, materialId);
    expect(push.deletedAt, isNotNull);
    expect(push.payload, isNull, reason: '推送墓碑只带删除事实，与云端 Sync v2 的永久轻量墓碑一致');
  });

  test('题目到期清理先补作答墓碑，确认后只留墓碑并硬删除作答', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final questions = QuestionRepository(rig.db, clock: clock.call);
    final attempts = AttemptRepository(rig.db, clock: clock.call);
    const imageHash =
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    final questionId = await questions.create(
      stem: '求极限',
      imageHashes: const [imageHash],
      referenceSolution: '用洛必达法则',
      tags: const ['微积分'],
    );
    final attempt = await attempts.ensureOpen(questionId, draftText: '先通分');
    await questions.delete(questionId);
    await _confirmDelete(rig, 'question', questionId);
    final deletedAt = (await _row(rig, 'question', questionId))!['deleted_at'];

    clock.advance(const Duration(days: 14, seconds: 1));
    final trash = _service(rig, clock);
    expect(await trash.purgeExpired(), 0, reason: '先补作答墓碑，确认之后才物理删除');
    final tombstonedAttempt = (await _row(rig, 'attempt', attempt.id))!;
    expect(tombstonedAttempt['deleted_at'], isNotNull);
    expect(await _outbox(rig, 'attempt', attempt.id), isNotEmpty);
    expect(await _orphanOutbox(rig), isEmpty);

    // 作答墓碑推送确认之后，清理才硬删作答并留下题目的轻量墓碑。
    await _confirmDelete(rig, 'attempt', attempt.id);
    expect(await trash.purgeExpired(), 1);

    final tombstone = (await _row(rig, 'question', questionId))!;
    expect(tombstone['id'], questionId);
    expect(tombstone['deleted_at'], deletedAt, reason: '删除时间随墓碑保留');
    expect(tombstone['stem'], '');
    expect(tombstone['image_hashes_json'], '[]');
    expect(tombstone['reference_solution'], '');
    expect(
      await selectRows(
        rig.db,
        'attempt',
        where: 'question_id = ?',
        whereArgs: [questionId],
      ),
      isEmpty,
      reason: '作答墓碑确认之后物理删除',
    );
    expect(await trash.entries(), isEmpty);
    expect(await _outbox(rig, 'question', questionId), isNotEmpty);
    expect(await _outbox(rig, 'attempt', attempt.id), isEmpty);
    expect(await _orphanOutbox(rig), isEmpty);
  });

  test('讨论到期清理只留墓碑，消息与删除清单硬删除', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final conversations = ConversationRepository(rig.db, clock: clock.call);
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
    await _confirmDelete(rig, 'conversation', conversationId);
    await _confirmChildDeletes(rig, 'message', 'conversation_id = ?', [
      conversationId,
    ]);
    final deletedAt = (await _row(
      rig,
      'conversation',
      conversationId,
    ))!['deleted_at'];

    clock.advance(const Duration(days: 14, seconds: 1));
    final trash = _service(rig, clock);
    expect(await trash.purgeExpired(), 1);

    final tombstone = (await _row(rig, 'conversation', conversationId))!;
    expect(tombstone['id'], conversationId);
    expect(tombstone['deleted_at'], deletedAt, reason: '删除时间随墓碑保留');
    expect(tombstone['title'], '');
    expect(
      await selectRows(
        rig.db,
        'message',
        where: 'conversation_id = ?',
        whereArgs: [conversationId],
      ),
      isEmpty,
      reason: '子表继续硬删除',
    );
    expect(
      await selectRows(
        rig.db,
        'app_meta',
        where: 'key = ?',
        whereArgs: ['conversation_delete:$conversationId'],
      ),
      isEmpty,
    );
    expect(await trash.entries(), isEmpty);
    expect(await _outbox(rig, 'conversation', conversationId), isNotEmpty);
  });

  test('目标与记忆到期清理清空正文，子行可空外键不被静默置空', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db, clock: clock.call);
    final memories = MemoryRepository(rig.db, clock: clock.call);
    final questions = QuestionRepository(rig.db, clock: clock.call);
    final goalId = await tasks.createGoal(title: '期末复习');
    final itemId = await questions.create(stem: '整理错题', goalId: goalId);
    final memoryId = await memories.create(content: '喜欢先看例子再看定义');
    final itemBefore = (await _row(rig, 'question', itemId))!;
    await tasks.deleteGoal(goalId);
    await memories.delete(memoryId);
    await _confirmDelete(rig, 'tag', goalId);
    await _confirmDelete(rig, 'memory', memoryId);

    clock.advance(const Duration(days: 14, seconds: 1));
    final trash = _service(rig, clock);
    expect(await trash.purgeExpired(), 2);

    final goal = (await _row(rig, 'tag', goalId))!;
    expect(goal['name'], '');
    expect(goal['deleted_at'], isNotNull);
    final memory = (await _row(rig, 'memory', memoryId))!;
    expect(memory['content'], '');
    expect(memory['deleted_at'], isNotNull);

    // 父行保留之后外键级联不会触发，子行的归属与审计时间保持原样。
    final itemAfter = (await _row(rig, 'question', itemId))!;
    final goalLink = await selectRows(
      rig.db,
      'link',
      where:
          "source_table = 'question' AND source_id = ? AND kind = 'tag' "
          'AND deleted_at IS NULL',
      whereArgs: [itemId],
    );
    expect(goalLink, isEmpty, reason: '标签清理时指向它的关联一起软删，题目的归属栏按空处理');
    expect(itemAfter['updated_at'], itemBefore['updated_at']);
    expect(await trash.entries(), isEmpty);
    expect(await _outbox(rig, 'tag', goalId), isNotEmpty);
    expect(await _outbox(rig, 'memory', memoryId), isNotEmpty);
  });

  test('题目清理确认作答墓碑后一并删除求助线程，不留下孤立的自由讨论', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final questions = QuestionRepository(rig.db, clock: clock.call);
    final attempts = AttemptRepository(rig.db, clock: clock.call);
    final conversations = ConversationRepository(rig.db, clock: clock.call);
    final questionId = await questions.create(stem: '求极限');
    final attempt = await attempts.ensureOpen(questionId, draftText: '先通分');
    final conversationId = await conversations.create(
      title: '求助',
      attemptId: attempt.id,
    );
    // 作答与线程的创建事实先同步确认，清理只受删除事实影响。
    await _confirmDelete(rig, 'attempt', attempt.id);
    await _confirmDelete(rig, 'conversation', conversationId);
    await questions.delete(questionId);
    await _confirmDelete(rig, 'question', questionId);
    clock.advance(const Duration(days: 14, seconds: 1));
    final trash = _service(rig, clock);
    expect(await trash.purgeExpired(), 0, reason: '先补作答墓碑，确认之后才物理删除');
    expect(
      (await _row(rig, 'conversation', conversationId))!['attempt_id'],
      attempt.id,
      reason: '作答还在本机，线程归属先保留',
    );
    expect(await _orphanOutbox(rig), isEmpty);

    // 作答墓碑确认之后才物理删除；随题目一起软删的求助线程与消息一并删除。
    await _confirmDelete(rig, 'attempt', attempt.id);
    await _confirmDelete(rig, 'conversation', conversationId);
    await _confirmChildDeletes(rig, 'message', 'conversation_id = ?', [
      conversationId,
    ]);
    expect(await trash.purgeExpired(), 1);
    expect(await _row(rig, 'attempt', attempt.id), isNull);
    expect(
      await selectRows(
        rig.db,
        'conversation',
        where: 'id = ?',
        whereArgs: [conversationId],
      ),
      isEmpty,
      reason: '求助线程随题目一起物理删除',
    );
    expect(
      await selectRows(
        rig.db,
        'message',
        where: 'conversation_id = ?',
        whereArgs: [conversationId],
      ),
      isEmpty,
    );
    expect(await _outbox(rig, 'conversation', conversationId), isEmpty);
    expect(await _outbox(rig, 'attempt', attempt.id), isEmpty);
    expect(await _orphanOutbox(rig), isEmpty);

    // 队列里的删除事实确认之后归零：拉取不会再命中指向不存在行的待推记录。
    await _confirmDelete(rig, 'question', questionId);
    expect(await SyncRepository(rig.db, clock: clock.call).pendingCount(), 0);
  });

  test('分批推送只确认到父行时清理推迟，确认子行后队列不留孤儿', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final materials = MaterialRepository(
      rig.db,
      clock: clock.call,
      assets: rig.assets,
    );
    final materialId = await materials.createWithPages(
      title: '讲义第二章',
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
    await materials.delete(materialId);
    // 模拟分批推送只确认到父行，页码的墓碑还在队列里。
    await _confirmDelete(rig, 'material', materialId);

    clock.advance(const Duration(days: 14, seconds: 1));
    final trash = _service(rig, clock);
    expect(await trash.purgeExpired(), 0, reason: '子行墓碑还没确认，先不硬删');
    expect(
      await selectRows(
        rig.db,
        'material_page',
        where: 'material_id = ?',
        whereArgs: [materialId],
      ),
      hasLength(2),
      reason: '推迟期间页码与正文都保留',
    );
    expect(await _orphanOutbox(rig), isEmpty);

    await _confirmChildDeletes(rig, 'material_page', 'material_id = ?', [
      materialId,
    ]);
    expect(await trash.purgeExpired(), 1);
    expect(
      await selectRows(
        rig.db,
        'material_page',
        where: 'material_id = ?',
        whereArgs: [materialId],
      ),
      isEmpty,
    );
    final queued = await SyncRepository(rig.db, clock: clock.call).snapshot();
    expect(queued.map((row) => row.tableName), [
      'material',
    ], reason: '只剩父行墓碑待推');
    expect(await _orphanOutbox(rig), isEmpty);

    await _confirmDelete(rig, 'material', materialId);
    expect(await SyncRepository(rig.db, clock: clock.call).pendingCount(), 0);
  });

  test('未启用同步的空间直接清理并清掉子行的待推孤儿', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final materials = MaterialRepository(
      rig.db,
      clock: clock.call,
      assets: rig.assets,
    );
    final materialId = await materials.createWithPages(
      title: '讲义第三章',
      pages: const [
        (
          pageNo: 1,
          content: '第一页',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
    );
    await materials.delete(materialId);
    await _confirmDelete(rig, 'material', materialId);

    clock.advance(const Duration(days: 14, seconds: 1));
    final trash = _service(rig, clock, syncActive: false);
    expect(await trash.purgeExpired(), 1);
    expect(
      await selectRows(
        rig.db,
        'material_page',
        where: 'material_id = ?',
        whereArgs: [materialId],
      ),
      isEmpty,
    );
    expect(
      await selectRows(
        rig.db,
        'sync_outbox',
        where: 'table_name = ?',
        whereArgs: ['material_page'],
      ),
      isEmpty,
      reason: '子行已经物理删除，队列里的页码条目一并清掉',
    );
    expect(await _orphanOutbox(rig), isEmpty);

    await _confirmDelete(rig, 'material', materialId);
    expect(await SyncRepository(rig.db, clock: clock.call).pendingCount(), 0);
  });
}
