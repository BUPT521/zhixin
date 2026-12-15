import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/test_db.dart';

/// 依次给出时刻的时钟：写入时间与修改时间由用例决定。
Clock _clockAt(Iterable<DateTime> times) {
  final list = times.toList(growable: false);
  var index = 0;
  return () => list[index < list.length - 1 ? index++ : list.length - 1];
}

Future<Map<String, Object?>> _row(TestRig rig, String id) async =>
    (await selectRows(
      rig.db,
      'memory',
      where: 'id = ?',
      whereArgs: [id],
    )).single;

void main() {
  test('扁平记忆建库、固定标记与来源往返保留', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final repo = MemoryRepository(rig.db);

    final pinnedId = await repo.create(
      content: '先给提示，再看完整解法',
      isPinned: true,
      sourceKind: MemorySourceKind.user,
    );
    final aiId = await repo.create(
      content: '放缩边界总是漏掉等号',
      sourceKind: MemorySourceKind.conversation,
      sourceId: 'conv-1',
    );

    final stored = await repo.list();
    expect(stored, hasLength(2));
    final pinned = stored.singleWhere((m) => m.id == pinnedId);
    expect(pinned.isPinned, isTrue);
    expect(pinned.sourceKind, MemorySourceKind.user);
    expect(pinned.deletedAt, isNull);

    final ai = stored.singleWhere((m) => m.id == aiId);
    expect(ai.isPinned, isFalse);
    expect(ai.sourceKind, MemorySourceKind.conversation);
    expect(ai.sourceId, 'conv-1');
  });

  test('记忆正文长度上限是 2000 字，超出时仓库拒绝写入', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final repo = MemoryRepository(rig.db);

    final id = await repo.create(content: '长' * 2000);
    expect((await _row(rig, id))['content'], '长' * 2000);

    await expectLater(repo.create(content: '长' * 2001), throwsArgumentError);
  });

  test('过期与软删除的记忆不进入上下文', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final repo = MemoryRepository(rig.db);
    final now = DateTime.utc(2026, 11, 15, 10);

    await repo.create(content: '本周只有半小时', validUntil: DateTime.utc(2020));
    await repo.create(content: '晚上学习');
    final future = await repo.create(
      content: '放缩方向不确定',
      validUntil: now.add(const Duration(days: 7)),
    );

    final context = await repo.activeForContext(now: now);
    expect(context.map((memory) => memory.content), contains('晚上学习'));
    expect(context.map((memory) => memory.content), contains('放缩方向不确定'));
    expect(context.map((memory) => memory.content), isNot(contains('本周只有半小时')));

    await repo.delete(future);
    final after = await repo.activeForContext(now: now);
    expect(after.map((memory) => memory.content), isNot(contains('放缩方向不确定')));

    // 软删除写 deleted_at，行仍然保留，恢复后重新进入上下文。
    final all = await repo.list(includeDeleted: true);
    expect(all, hasLength(3));
    expect(all.where((memory) => memory.deletedAt != null).single.id, future);
    expect(all.where((memory) => memory.deletedAt == null), hasLength(2));

    await repo.restore(future);
    expect(
      (await repo.activeForContext(now: now)).map((m) => m.content),
      contains('放缩方向不确定'),
    );
  });

  test('固定常驻记忆排在普通记忆之前，并按上限截断', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final repo = MemoryRepository(rig.db);
    final now = DateTime.utc(2026, 11, 15, 10);

    await repo.create(content: '这周晚上只有半小时', isPinned: true);
    await repo.create(content: '先写条件再算', isPinned: true);
    for (var index = 0; index < 45; index++) {
      await repo.create(content: '进展 $index');
    }

    final context = await repo.activeForContext(now: now);
    expect(context, hasLength(40));
    expect(
      context.take(2).map((memory) => memory.content),
      containsAll(['这周晚上只有半小时', '先写条件再算']),
    );
    expect(
      context.skip(2).map((memory) => memory.content),
      everyElement(startsWith('进展 ')),
    );
  });

  test('带目标与材料归属的记忆只在同一范围内进入上下文，全局与固定条目始终生效', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final repo = MemoryRepository(rig.db);
    final now = DateTime.utc(2026, 11, 15, 10);

    await insertRow(rig.db, 'learning_goal', {
      'id': 'goal-1',
      'title': '概率论',
      'status': 'active',
      'created_at': '2026-11-10T09:00:00.000Z',
      'updated_at': '2026-11-10T09:00:00.000Z',
    });
    await insertRow(rig.db, 'learning_goal', {
      'id': 'goal-2',
      'title': '线代',
      'status': 'active',
      'created_at': '2026-11-10T09:00:00.000Z',
      'updated_at': '2026-11-10T09:00:00.000Z',
    });

    await repo.create(content: '晚上学习');
    await repo.create(content: '放缩方向不确定', goalId: 'goal-1');
    await repo.create(content: '能独立做矩阵题', goalId: 'goal-2');

    final second = await repo.activeForContext(now: now, goalId: 'goal-2');
    expect(second.map((memory) => memory.content), contains('晚上学习'));
    expect(second.map((memory) => memory.content), contains('能独立做矩阵题'));
    expect(second.map((memory) => memory.content), isNot(contains('放缩方向不确定')));

    final global = await repo.activeForContext(now: now);
    expect(global.map((memory) => memory.content), ['晚上学习']);
  });

  test('修改是原地改写：同一行更新内容与固定标记，更新时间前进', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final repo = MemoryRepository(
      rig.db,
      clock: _clockAt([
        DateTime.utc(2026, 11, 10, 9),
        DateTime.utc(2026, 11, 11, 9),
      ]),
    );
    final id = await repo.create(content: '旧说法');
    final before = await _row(rig, id);

    await repo.updateContent(id, content: '新的说法', isPinned: true);
    final after = await _row(rig, id);
    expect(after['id'], id, reason: '修改不新增行');
    expect(after['content'], '新的说法');
    expect(after['is_pinned'], 1);
    expect(after['created_at'], before['created_at']);
    expect(
      DateTime.parse(after['updated_at']! as String)
          .isAfter(DateTime.parse(before['updated_at']! as String)),
      isTrue,
    );
    expect(await selectRows(rig.db, 'memory'), hasLength(1));
  });

  test('使用次数在本机统计表按 recall 与 search 累计', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final repo = MemoryRepository(
      rig.db,
      clock: () => DateTime.utc(2026, 11, 12, 10),
    );
    final id = await repo.create(content: '晚上学习');
    expect(await repo.usageOf(id), isNull);

    await repo.recordRecall(id);
    await repo.recordRecall(id);
    await repo.recordSearch(id);

    final usage = (await repo.usageOf(id))!;
    expect(usage.recallCount, 2);
    expect(usage.searchCount, 1);
    expect(usage.lastUsedAt, DateTime.utc(2026, 11, 12, 10));
    expect((await repo.allUsages()).single.memoryId, id);
  });
}
