import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/application/memory_recall.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/zhixin_link.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/test_db.dart';

Future<String> _create(
  MemoryRepository repo, {
  String? id,
  required String content,
  bool isPinned = false,
  DateTime? validUntil,
  ZhixinLink? link,
}) => repo.create(
  id: id,
  content: content,
  isPinned: isPinned,
  link: link,
  validUntil: validUntil,
);

void main() {
  test('置顶常驻记忆排在普通记忆之前，按更新时间倒序排列', () async {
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
    final result = await recall.recall(now: now, query: '放缩方向');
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
    final result = await MemoryRecallService(repo)
        .recall(now: now, query: '进展');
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
    expect(result.related, hasLength(1), reason: '无关条目即使预算有余也不进入相关层');
    expect(result.related.single.content, contains('条件概率与独立性'));
    expect(result.resident, isEmpty);
  });

  test('置顶条目照常进入上下文，非置顶条目必须达到最低相关性门槛', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final repo = MemoryRepository(db);
    await _create(repo, id: 'pinned', isPinned: true, content: '每周只有两晚能学习');
    await _create(repo, id: 'unrelated', content: '今天状态一般，先做简单题。');
    await _create(repo, id: 'related', content: '条件概率与独立性可以一起判断。');

    final result = await MemoryRecallService(repo)
        .recall(now: DateTime(2026, 11, 12, 10), query: '条件概率 独立性');
    expect(result.resident.map((memory) => memory.id), ['pinned']);
    expect(result.related.map((memory) => memory.id), ['related']);

    final withoutQuery = await MemoryRecallService(repo)
        .recall(now: DateTime(2026, 11, 12, 10));
    expect(withoutQuery.resident.map((memory) => memory.id), ['pinned']);
    expect(withoutQuery.related, isEmpty);
  });

  test('过期与已删除的记忆不进入召回', () async {
    final db = await openTestDb();
    addTearDown(db.close);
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

    final result = await MemoryRecallService(repo).recall(now: now);
    expect(result.all.map((memory) => memory.content), ['晚上学习']);
  });

  test('重排已有候选时按当前时间排除过期、删除和空白项，再分配名额', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final now = DateTime.utc(2026, 11, 15);
    final ranked = await MemoryRecallService(MemoryRepository(db)).rank(
      now: now,
      limit: 1,
      query: '概率题',
      candidates: [
        Memory(id: 'old', content: '概率题', isPinned: true, validUntil: now),
        const Memory(id: 'blank', content: ' ', isPinned: true),
        Memory(id: 'removed', content: '概率题', deletedAt: now),
        const Memory(id: 'current', content: '概率题先核对条件'),
      ],
    );
    expect(ranked.all.single.id, 'current');
  });

  test('带来源的条目保留站内链接，最近的排在前面', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final now = DateTime(2026, 11, 12, 10);
    final older = DateTime(2026, 11, 12, 9, 5);
    final newer = DateTime(2026, 11, 12, 9, 30);
    final repo = MemoryRepository(db, clock: _clockAt(older));
    await _create(repo, id: 'm-manual', content: '手工写下的进展');
    final laterRepo = MemoryRepository(db, clock: _clockAt(newer));
    final link = ZhixinLink.of(ZhixinLinkKind.attempt, 'attempt-7');
    await _create(
      laterRepo,
      id: 'm-attempt',
      content: '来自作答的进展：第 8 题独立完成',
      link: link,
    );

    final result = await MemoryRecallService(repo)
        .recall(now: now, query: '进展');
    expect(result.related, hasLength(2));
    expect(result.related.first.id, 'm-attempt');
    expect(result.related.first.link, link);
    expect(result.related.first.sourceLabel, '来自作答');
    expect(result.related.last.content, '手工写下的进展');
    expect(result.related.last.link, isNull);
    expect(result.related.last.sourceLabel, '手动整理');
  });

  test('主动搜索按置顶、相关性与更新时间排序，零星重合不返回', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final repo = MemoryRepository(db);
    await _create(repo, id: 'm-normal', content: '放缩上下界');
    await _create(repo, id: 'm-pinned', isPinned: true, content: '放缩时先看上下界与方向');
    await _create(repo, id: 'm-plain', content: '先给结论再推导');

    final service = MemoryRecallService(repo);
    final hits = await service.search(
      now: DateTime(2026, 11, 12, 10),
      query: '放缩上下界',
      limit: 2,
    );
    expect(hits.map((memory) => memory.id), ['m-pinned', 'm-normal']);

    final unrelated = await service.search(
      now: DateTime(2026, 11, 12, 10),
      query: '怎么安排本周时间',
      limit: 5,
    );
    expect(unrelated, isEmpty);
  });

  test('常驻超出自己的预算退回相关层，两层合计不超过总预算', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final first = DateTime(2026, 11, 12, 9);
    final second = DateTime(2026, 11, 12, 9, 10);
    await _create(
      MemoryRepository(db, clock: _clockAt(first)),
      id: 'resident-old',
      isPinned: true,
      content: '复习${'甲' * 1498}',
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
    );

    final result = await MemoryRecallService(MemoryRepository(db))
        .recall(now: DateTime(2026, 11, 12, 10), query: '复习');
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
    await write('short', '复习${'丙' * 298}', 6);
    await write('too-long', '复习${'丁' * 598}', 7);
    await write('long-old', '复习${'乙' * 1998}', 8);
    await write('long-new', '复习${'甲' * 1498}', 9);
    final result = await MemoryRecallService(MemoryRepository(db))
        .recall(now: DateTime(2026, 11, 12, 10), query: '复习');
    expect(result.related.map((memory) => memory.id), [
      'long-new',
      'long-old',
      'short',
    ]);
  });

  test('提示词展示扁平长期记忆的常驻与普通标记', () {
    const memories = [
      Memory(id: 'm-1', content: '第 8 题在放缩这一步卡住'),
      Memory(id: 'm-2', isPinned: true, content: '每周只有两晚能学习'),
      Memory(id: 'm-3', content: '讲义第 2 章先看定理'),
    ];
    final prompt = buildBuddySystemPrompt(
      BuddyContext(now: DateTime(2026, 11, 12), memories: memories),
    );
    expect(prompt, contains('长期记忆是扁平自由文本条目'));
    expect(prompt, contains('- [m1]（普通）第 8 题在放缩这一步卡住'));
    expect(prompt, contains('- [m2]（常驻）每周只有两晚能学习'));
    expect(prompt, contains('- [m3]（普通）讲义第 2 章先看定理'));
  });
}

Clock _clockAt(DateTime at) =>
    () => at;
