import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/application/memory_recall.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/test_db.dart';

/// 用仓库写一条扁平长期记忆。
Future<String> _create(
  MemoryRepository repo, {
  String? id,
  required String content,
  bool isPinned = false,
  String? goalId,
  String? materialId,
  DateTime? validUntil,
  MemorySourceKind sourceKind = MemorySourceKind.user,
  String? sourceId,
}) => repo.create(
  id: id,
  content: content,
  isPinned: isPinned,
  goalId: goalId,
  materialId: materialId,
  sourceKind: sourceKind,
  sourceId: sourceId,
  validUntil: validUntil,
);

void main() {
  test('常驻全局记忆排在普通记忆之前，按更新时间倒序排列', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final now = DateTime(2026, 11, 12, 10);
    final regularAt = DateTime(2026, 11, 12, 9);
    final pinnedFirstAt = DateTime(2026, 11, 12, 9, 10);
    final pinnedSecondAt = DateTime(2026, 11, 12, 9, 20);
    await _create(
      MemoryRepository(db, clock: _clockAt(regularAt)),
      id: 'm-regular',
      content: '放缩方向不确定',
    );
    await _create(
      MemoryRepository(db, clock: _clockAt(pinnedFirstAt)),
      id: 'm-pinned-1',
      isPinned: true,
      content: '这周晚上只有半小时',
    );
    await _create(
      MemoryRepository(db, clock: _clockAt(pinnedSecondAt)),
      id: 'm-pinned-2',
      isPinned: true,
      content: '讲解时先给一个例子',
    );

    final recall = MemoryRecallService(MemoryRepository(db));
    final result = await recall.recall(now: now);
    expect(result.resident.map((memory) => memory.content).toList(), [
      '讲解时先给一个例子',
      '这周晚上只有半小时',
    ]);
    expect(result.related.map((memory) => memory.content).toList(), [
      '放缩方向不确定',
    ]);
    expect(result.all.map((memory) => memory.content).toList(), [
      '讲解时先给一个例子',
      '这周晚上只有半小时',
      '放缩方向不确定',
    ]);
  });

  test('常驻必须满足：已置顶且不限定目标与材料', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final goalId = await TaskRepository(db).createGoal(title: '概率论');
    final repo = MemoryRepository(db);
    final now = DateTime(2026, 11, 12, 10);
    await _create(
      repo,
      id: 'm-scoped',
      isPinned: true,
      content: '这个目标下的限制',
      goalId: goalId,
    );
    await _create(repo, id: 'm-unpinned', content: '第 8 题独立完成');
    await _create(repo, id: 'm-resident', isPinned: true, content: '先给例子再给定义');

    final result = await MemoryRecallService(repo)
        .recall(now: now, goalId: goalId);
    expect(result.resident.map((memory) => memory.id), ['m-resident']);
    expect(
      result.related.map((memory) => memory.id),
      unorderedEquals(['m-scoped', 'm-unpinned']),
    );
  });

  test('候选超过 40 条时截到 40 条，常驻先占名额', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final now = DateTime(2026, 11, 12, 10);
    final repo = MemoryRepository(db);
    await _create(repo, id: 'm-long', isPinned: true, content: '讲' * 300);
    await _create(repo, id: 'm-global', isPinned: true, content: '这周晚上只有半小时');
    for (var index = 0; index < 45; index++) {
      await _create(repo, id: 'm-extra-$index', content: '进展 $index');
    }

    final candidates = await repo.activeForContext(now: now, limit: null);
    expect(candidates.take(2).map((memory) => memory.id).toSet(), {
      'm-long',
      'm-global',
    }, reason: '仓库先按常驻在前读出候选');
    final result = await MemoryRecallService(repo).recall(now: now);
    expect(result.resident.map((memory) => memory.id).toSet(), {
      'm-global',
      'm-long',
    });
    expect(result.related, hasLength(38));
    expect(result.all, hasLength(40));
    expect(
      result.all.map((memory) => memory.content),
      containsAll(['讲' * 300, '这周晚上只有半小时']),
      reason: '常驻的两条不会被 45 条普通条目挤出名额',
    );

    final memory = await MemoryRepository(db).byId('m-long');
    final prompt = buildBuddySystemPrompt(
      BuddyContext(now: now, memories: [memory!]),
    );
    expect(prompt, contains('讲' * 300));
    expect(prompt, isNot(contains('讲' * 301)));
    expect(prompt, contains('用户本轮的明确要求优先于记忆里的旧偏好'));
  });

  test('有查询时相关性先于更新时间', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final repo = MemoryRepository(db);
    await _create(repo, id: 'm-old', content: '条件概率与独立性可以一起判断：P(AB)=P(A)P(B)。');
    await _create(repo, id: 'm-new', content: '今天状态一般，先做简单题。');

    final result = await MemoryRecallService(repo)
        .recall(now: DateTime(2026, 11, 12, 10), query: '条件概率 独立性');
    expect(result.related.first.content, contains('条件概率与独立性'));
  });

  test('过期、删除与其他范围的记忆不进入召回', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final goal1 = await tasks.createGoal(title: '概率论');
    final goal2 = await tasks.createGoal(title: '高数');
    final repo = MemoryRepository(db);
    final now = DateTime(2026, 11, 12, 10);
    await _create(repo, id: 'm-global', isPinned: true, content: '晚上学习');
    await _create(
      repo,
      id: 'm-expired',
      isPinned: true,
      content: '这周先只看第一章',
      validUntil: DateTime(2026, 11, 11, 10),
    );
    await _create(repo, id: 'm-deleted', content: '暂时不再用这条');
    await repo.delete('m-deleted');
    await _create(repo, id: 'm-other', content: '另一个目标的卡点', goalId: goal2);

    final result = await MemoryRecallService(repo)
        .recall(now: now, goalId: goal1);
    expect(result.all.map((memory) => memory.content), ['晚上学习']);
  });

  test('带来源的条目保留来源，同类里最近的排在前面', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final now = DateTime(2026, 11, 12, 10);
    final older = DateTime(2026, 11, 12, 9, 5);
    final newer = DateTime(2026, 11, 12, 9, 30);
    final repo = MemoryRepository(db, clock: _clockAt(older));
    await _create(repo, id: 'm-manual', content: '手工写下的进展');
    final laterRepo = MemoryRepository(db, clock: _clockAt(newer));
    await _create(
      laterRepo,
      id: 'm-attempt',
      content: '来自作答的进展：第 8 题独立完成',
      sourceKind: MemorySourceKind.attempt,
      sourceId: 'attempt-7',
    );

    final result = await MemoryRecallService(repo).recall(now: now);
    expect(result.related, hasLength(2));
    expect(result.related.first.id, 'm-attempt');
    expect(result.related.first.sourceKind, MemorySourceKind.attempt);
    expect(result.related.first.sourceId, 'attempt-7');
    expect(result.related.last.content, '手工写下的进展');
    expect(result.related.last.sourceKind, MemorySourceKind.user);
  });

  test('主动搜索只在本次范围里按相关性与热度返回，零星重合不返回', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final goal1 = await tasks.createGoal(title: '概率论');
    final goal2 = await tasks.createGoal(title: '线性代数');
    final repo = MemoryRepository(db);
    await _create(repo, id: 'm-other', content: '放缩时先看上下界与放缩方向', goalId: goal2);
    await _create(repo, id: 'm-mine', content: '放缩时先看上下界', goalId: goal1);
    await _create(repo, id: 'm-plain', content: '先给结论再推导');

    final service = MemoryRecallService(repo);
    final hits = await service.search(
      now: DateTime(2026, 11, 12, 10),
      goalId: goal1,
      query: '放缩上下界',
      limit: 1,
    );
    expect(hits.map((memory) => memory.id), ['m-mine']);

    final unrelated = await service.search(
      now: DateTime(2026, 11, 12, 10),
      goalId: goal1,
      query: '怎么安排本周时间',
      limit: 5,
    );
    expect(unrelated, isEmpty);
  });

  test('相关性相同时按使用热度与更新时间排序', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final goalId = await TaskRepository(db).createGoal(title: '高等数学');
    final first = DateTime(2026, 11, 12, 9);
    final second = DateTime(2026, 11, 12, 9, 30);
    await _create(
      MemoryRepository(db, clock: _clockAt(first)),
      id: 'm-first',
      content: '第一条记录',
      goalId: goalId,
    );
    await _create(
      MemoryRepository(db, clock: _clockAt(second)),
      id: 'm-second',
      content: '第二条记录',
      goalId: goalId,
    );
    final repo = MemoryRepository(db);
    final base = await MemoryRecallService(
      repo,
    ).recall(now: DateTime(2026, 11, 12, 10), goalId: goalId, query: '无关的查询');
    expect(base.related.map((memory) => memory.id), ['m-second', 'm-first']);

    // 提高较早条目的使用热度，在同等不命中下应排到前面。
    await repo.recordRecall('m-first');
    await repo.recordSearch('m-first');
    final boosted = await MemoryRecallService(
      repo,
    ).recall(now: DateTime(2026, 11, 12, 10), goalId: goalId, query: '无关的查询');
    expect(boosted.related.map((memory) => memory.id), ['m-first', 'm-second']);
  });

  test('常驻超出自己的预算退回相关层，两层合计不超过总预算', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final goalId = await TaskRepository(db).createGoal(title: '数学');
    final first = DateTime(2026, 11, 12, 9);
    final second = DateTime(2026, 11, 12, 9, 10);
    await _create(
      MemoryRepository(db, clock: _clockAt(first)),
      id: 'resident-old',
      isPinned: true,
      content: '甲' * 1500,
    );
    await _create(
      MemoryRepository(db, clock: _clockAt(second)),
      id: 'resident-new',
      isPinned: true,
      content: '乙' * 1500,
    );
    await _create(
      MemoryRepository(db, clock: _clockAt(DateTime(2026, 11, 12, 8))),
      id: 'episode',
      content: '丙' * 1500,
      goalId: goalId,
    );

    final result = await MemoryRecallService(MemoryRepository(db))
        .recall(now: DateTime(2026, 11, 12, 10), goalId: goalId);
    expect(result.resident.map((memory) => memory.id), ['resident-new']);
    expect(result.related.map((memory) => memory.id), ['resident-old']);
    expect(
      result.all.fold<int>(
        0,
        (sum, memory) => sum + memory.content.runes.length,
      ),
      lessThanOrEqualTo(memoryPromptBudgetChars),
    );
  });

  test('相关层放不下的一条跳过，后面放得下的照带', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    Future<void> write(String id, String content, int hour) => MemoryRepository(
      db,
      clock: _clockAt(DateTime(2026, 11, 12, hour)),
    ).create(id: id, content: content).then((_) {});
    await write('long-new', '甲' * 1500, 9);
    await write('long-old', '乙' * 2000, 8);
    await write('too-long', '丁' * 600, 7);
    await write('short', '丙' * 300, 6);
    final result = await MemoryRecallService(MemoryRepository(db))
        .recall(now: DateTime(2026, 11, 12, 10));
    expect(result.related.map((memory) => memory.id), [
      'long-new',
      'long-old',
      'short',
    ]);
  });

  test('提示词展示扁平长期记忆的范围与常驻标记', () {
    const memories = [
      Memory(id: 'm-1', goalId: 'g-1', content: '第 8 题在放缩这一步卡住'),
      Memory(id: 'm-2', isPinned: true, content: '每周只有两晚能学习'),
      Memory(id: 'm-3', materialId: 'mat-1', content: '讲义第 2 章先看定理'),
    ];
    final prompt = buildBuddySystemPrompt(
      BuddyContext(now: DateTime(2026, 11, 12), memories: memories),
    );
    expect(prompt, contains('长期记忆是扁平自由文本条目'));
    expect(prompt, contains('- [m1]（限定目标）第 8 题在放缩这一步卡住'));
    expect(prompt, contains('- [m2]（常驻·全局）每周只有两晚能学习'));
    expect(prompt, contains('- [m3]（限定材料）讲义第 2 章先看定理'));
  });
}

/// 固定时钟，供需要显式时刻的用例使用。
Clock _clockAt(DateTime at) =>
    () => at;
