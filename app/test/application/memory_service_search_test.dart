// 记忆页的查找条件、相似提醒与写入幂等。
//
// 记忆页沿用一份查找条件（正文关键词、仅置顶常驻、仅已删除，ADR-0153），
// 三个条件各自决定读哪一批行与留下哪几条；相似提醒只在已有有效条目里按二元组
// 重合度排序，超过条数上限只给最接近的几条；手工新增与修改在内容没变时按跳过
// 处理，不产生回执，也不改更新时间。

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/memory_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/link_repository.dart' show putLink;
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/trash_repository.dart';
import 'package:zhixin/domain/models/zhixin_link.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

MemoryService _service(TestRig rig) => MemoryService(
  MemoryRepository(rig.db),
  transactions: rig.transactions,
  runtime: testRuntime(
    policy: () => TimePolicy(clock: () => DateTime.utc(2026, 12, 22, 9)),
  ),
);

void main() {
  test('记忆按关联核对作答，只打开已提交的那次，原题删除后不展示旧标题', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    final questions = QuestionRepository(rig.db);
    final attempts = AttemptRepository(rig.db);
    final question = await questions.create(stem: '求伴随矩阵');
    final first = await attempts.ensureOpen(question);
    await attempts.submit(first.id, answerText: '从代数余子式开始。');
    final draft = await attempts.ensureOpen(question, draftText: '未提交的内容');
    final memory = await service.repository.create(
      content: '复习余子式。',
      link: ZhixinLink(kind: ZhixinLinkKind.attempt, id: first.id),
    );
    await rig.transactions.run(
      (txn) => putLink(txn, 'origin', 'memory', memory, 'attempt', draft.id),
    );

    final origins = (await service.origins({memory}))[memory]!;
    expect(origins, hasLength(2));
    final submitted = origins.singleWhere((item) => item.target != null);
    expect(submitted.attemptId, first.id);
    expect(submitted.target?.id, question);
    expect(submitted.label, contains('求伴随矩阵'));
    final pending = origins.singleWhere((item) => item.target == null);
    expect(pending.label, '这次作答尚未提交');
    expect(pending.attemptId, isNull);

    await questions.delete(question);
    final removed = (await service.origins({memory}))[memory]!;
    expect(removed, hasLength(2));
    expect(
      removed.every((item) => item.target == null && item.label == '来源已删除'),
      isTrue,
    );
    expect((await service.list()).single.content, '复习余子式。');
  });

  test('查找按正文关键词、仅置顶与仅已删除筛选，并给出总数与下一页起点', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final service = _service(rig);
    final pinned = await memories.create(
      content: '条件概率的核心是样本空间',
      isPinned: true,
    );
    final plain = await memories.create(content: '条件概率不等于独立性');
    final deleted = await memories.create(content: '以后不再用的记忆');
    await memories.delete(deleted);

    final all = await service.search(const MemorySearchQuery());
    expect(all.items.map((memory) => memory.id).toList(), [pinned, plain]);
    expect(all.total, 2);
    expect(all.hasMore, isFalse);
    expect(const MemorySearchQuery().isDefault, isTrue);

    final byText = await service.search(const MemorySearchQuery(text: '样本空间'));
    expect(byText.items.map((memory) => memory.id).toList(), [pinned]);
    expect(byText.total, 1);

    final onlyPinned = await service.search(
      const MemorySearchQuery(onlyPinned: true),
    );
    expect(onlyPinned.items.map((memory) => memory.id).toList(), [pinned]);

    final deletedOnly = await service.search(
      const MemorySearchQuery(onlyDeleted: true),
    );
    expect(deletedOnly.items.map((memory) => memory.id).toList(), [deleted]);
    expect(deletedOnly.total, 1, reason: '仅看已删除时不把有效条目算进总数');

    final firstPage = await service.search(
      const MemorySearchQuery(text: '条件概率'),
      pageSize: 1,
    );
    expect(firstPage.items, hasLength(1));
    expect(firstPage.hasMore, isTrue);
    expect(firstPage.nextOffset, 1);
    expect(firstPage.total, 2);
    final secondPage = await service.search(
      const MemorySearchQuery(text: '条件概率'),
      offset: firstPage.nextOffset,
      pageSize: 1,
    );
    expect(secondPage.items.single.id, plain);
    expect(secondPage.hasMore, isFalse);
    expect(secondPage.nextOffset, 2);
  });

  test('正文关键词按小写比对，空白与置顶条件都算作非默认查找', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final service = _service(rig);
    final formula = await memories.create(content: 'P(A|B) 是条件概率公式');
    await memories.create(content: '晚上学习一小时');

    final matched = await service.search(
      const MemorySearchQuery(text: '  p(a|b)  '),
    );
    expect(matched.items.map((memory) => memory.id).toList(), [formula]);

    expect(const MemorySearchQuery(text: '   ').isDefault, isTrue);
    expect(const MemorySearchQuery(onlyPinned: true).isDefault, isFalse);
    expect(const MemorySearchQuery(onlyDeleted: true).isDefault, isFalse);

    const same = MemorySearchQuery(text: '条件', onlyPinned: true);
    expect(same, const MemorySearchQuery(text: '条件', onlyPinned: true));
    expect(
      same.hashCode,
      const MemorySearchQuery(text: '条件', onlyPinned: true).hashCode,
    );
    expect(same, isNot(const MemorySearchQuery(text: '条件')));
    expect(same == Object(), isFalse);
  });

  test('相似提醒只列有效条目，按二元组重合度排序并受条数限制', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final service = _service(rig);
    final exact = await memories.create(content: '条件概率不等于独立性');
    final near = await memories.create(content: '条件概率需要样本空间');
    // 已过有效期的条目不再提示重复，已经删除的同文条目也不提示。
    await memories.create(
      content: '条件概率不等于独立性',
      validUntil: DateTime.utc(2026, 12, 1),
    );
    final gone = await memories.create(content: '条件概率不等于独立性');
    await memories.delete(gone);

    final similar = await service.similar('条件概率不等于独立性');
    expect(similar.map((memory) => memory.id).toList(), [exact, near]);
    expect(
      (await service.similar('条件概率不等于独立性', limit: 1)).single.id,
      exact,
      reason: '重合度最高的一条排在最前',
    );
    expect(await service.similar('条'), isEmpty, reason: '不足两个字不做比较');
    expect(await service.similar('条件概率', limit: 0), isEmpty);
    expect(await service.similar('，，'), isEmpty, reason: '没有词可选时不列候选');
    expect(await service.similar('线代作业交了吗'), isEmpty);
  });

  test('内容没变时按跳过处理，空内容与已删除的条目都不能改', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final service = _service(rig);
    final id = await memories.create(content: '晚上学习一小时');
    final memory = (await memories.byId(id))!;

    // 空内容在进入事务之前就拒绝，这里按同步抛出来核对。
    expect(
      () => service.save(memory, content: '   '),
      throwsA(isA<UserFailure>()),
    );
    expect(() => service.add(content: '  '), throwsA(isA<UserFailure>()));

    final unchanged = await service.save(memory, content: '晚上学习一小时');
    expect(unchanged.changed, isFalse);
    expect(unchanged.skippedReason, '这条记忆没有变化');
    expect(unchanged.receiptId, isNull);

    final expired = await service.save(
      memory,
      content: '晚上学习一小时',
      validUntil: DateTime.utc(2026, 12, 31),
    );
    expect(expired.changed, isTrue, reason: '只改有效期也是一次实际修改');
    expect((await memories.byId(id))!.validUntil, DateTime.utc(2026, 12, 31));

    // 同一个有效期再存一次：按格式化之后的时间比对，算作没有变化。
    final sameValidity = await service.save(
      (await memories.byId(id))!,
      content: '晚上学习一小时',
      validUntil: DateTime.utc(2026, 12, 31),
    );
    expect(sameValidity.changed, isFalse);
    expect(sameValidity.skippedReason, '这条记忆没有变化');

    await memories.delete(id);
    await expectLater(
      service.save(memory, content: '改一条已经删除的记忆'),
      throwsA(
        isA<UserFailure>().having(
          (error) => error.message,
          'message',
          '这条记忆已不存在',
        ),
      ),
    );
  });

  test('回收站清理后的记忆不再列出，旧页面也不能还原空白记忆', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    final memories = MemoryRepository(rig.db);
    final id = await memories.create(content: '清理前的记忆');
    await service.delete((await memories.byId(id))!);
    const deleted = MemorySearchQuery(onlyDeleted: true);
    final stale = (await service.search(deleted)).items.single;
    final cleared = await rig.transactions.run(
      (txn) =>
          TrashRepository(rig.db).clear(txn, 'memory', id, syncActive: false),
    );
    expect(cleared, isTrue);
    expect((await service.search(deleted)).total, 0);
    expect((await service.restore(stale.id)).changed, isFalse);
    expect(await memories.byId(id), isNull);
    expect(await service.list(includeDeleted: true), isEmpty);
  });

  test('删除之后不能重复删除，恢复让条目回到有效列表', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final memories = MemoryRepository(rig.db);
    final service = _service(rig);
    final id = await memories.create(content: '第 8 题独立完成');

    final memory = (await memories.byId(id))!;
    final deleted = await service.delete(memory);
    expect(deleted.changed, isTrue);
    expect(await service.list(), isEmpty);
    expect((await service.list(includeDeleted: true)).single.deleted, isTrue);

    final again = await service.delete(memory);
    expect(again.changed, isFalse);
    expect(again.skippedReason, '这条记忆已不存在');

    final restored = await service.restore(id);
    expect(restored.changed, isTrue);
    expect((await service.list()).single.deleted, isFalse);
    expect((await service.restore(id)).changed, isFalse, reason: '重复还原不触发同步写入');

    expect(
      (await service.restore('missing-memory')).changed,
      isFalse,
      reason: '没有这一行时不产生写入结果',
    );
  });
}
