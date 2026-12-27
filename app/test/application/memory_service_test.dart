import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/memory_service.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/domain/models/memory.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

MemoryService _service(TestRig rig, {ActionReceiptRepository? receipts}) =>
    MemoryService(
      MemoryRepository(rig.db),
      transactions: rig.transactions,
      runtime: testRuntime(live: rig.db.live),
      receipts: receipts,
    );

void main() {
  test('从旧列表延长有效期时保留新内容与固定状态，撤销只还原有效期', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final memories = MemoryRepository(rig.db);
    final service = _service(rig, receipts: receipts);
    final expired = DateTime.utc(2025);
    final id = await memories.create(content: '旧内容', validUntil: expired);
    final old = (await memories.byId(id))!;
    await memories.updateContent(
      id,
      content: '新内容',
      isPinned: true,
      validUntil: expired,
    );
    final result = await service.save(
      old,
      content: old.content,
      validUntil: DateTime.utc(2030),
    );
    final saved = (await memories.byId(id))!;
    expect(saved.content, '新内容');
    expect(saved.isPinned, isTrue);
    expect(saved.validUntil!.toUtc(), DateTime.utc(2030));
    await UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    ).undoReceipt(result.receiptId!);
    final restored = (await memories.byId(id))!;
    expect(restored.content, '新内容');
    expect(restored.isPinned, isTrue);
    expect(restored.validUntil!.toUtc(), expired);
  });

  test('同一字段出现不同修改时不覆盖新内容或有效期，不产生回执', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final memories = MemoryRepository(rig.db);
    final service = _service(rig, receipts: receipts);
    final id = await memories.create(content: '原文');
    final old = (await memories.byId(id))!;
    await memories.updateContent(
      id,
      content: '新内容',
      validUntil: DateTime.utc(2030),
    );
    await expectLater(
      service.save(old, content: '另一份修改'),
      throwsA(
        isA<MemoryEditConflict>().having(
          (e) => e.current.content,
          '当前内容',
          '新内容',
        ),
      ),
    );
    await expectLater(
      service.save(old, content: old.content, validUntil: DateTime.utc(2031)),
      throwsA(
        isA<MemoryEditConflict>().having(
          (e) => e.current.validUntil,
          '当前有效期',
          DateTime.utc(2030),
        ),
      ),
    );
    final current = (await memories.byId(id))!;
    expect(current.content, '新内容');
    expect(current.validUntil!.toUtc(), DateTime.utc(2030));
    expect(await receipts.active(), isEmpty);
  });

  test('修改记忆原地改写：固定标记跟库一致，撤销后回到旧内容', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final memories = MemoryRepository(rig.db);
    final service = _service(rig, receipts: receipts);
    final id = await memories.create(content: '以为条件概率和独立性等价');
    final memory = (await memories.byId(id))!;
    expect(memory.isPinned, isFalse);

    final result = await service.save(
      memory,
      content: '条件概率不等于独立性，需要单独判断',
      isPinned: true,
    );
    expect(result.receiptId, isNotNull);
    final saved = (await memories.byId(id))!;
    expect(saved.content, '条件概率不等于独立性，需要单独判断');
    expect(saved.isPinned, isTrue);

    await UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    ).undoReceipt(result.receiptId!);
    final restored = (await memories.byId(id))!;
    expect(restored.content, '以为条件概率和独立性等价');
    expect(restored.isPinned, isFalse);
    expect(await memories.list(), hasLength(1), reason: '修改不新增行');
  });

  test('新增的手写记忆没有站内来源', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final memories = MemoryRepository(rig.db);
    final service = _service(rig, receipts: receipts);

    final result = await service.add(content: '每次先问我要推哪一步', isPinned: true);
    expect(result.receiptId, isNotNull);
    final saved = (await memories.list()).single;
    expect(saved.content, '每次先问我要推哪一步');
    expect(saved.isPinned, isTrue);
    expect(saved.link, isNull);
    expect(saved.sourceLabel, '手动整理');
  });

  test('删除记忆返回撤销回执，撤销后恢复为未删除', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final memories = MemoryRepository(rig.db);
    final service = _service(rig, receipts: receipts);
    final id = await memories.create(content: '第 8 题独立完成');

    final result = await service.delete((await memories.byId(id))!);
    expect(result.receiptId, isNotNull);
    expect(await memories.byId(id), isNull);

    await UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    ).undoReceipt(result.receiptId!);
    expect((await memories.byId(id))!.deleted, isFalse);
  });

  test('订阅中的记忆页在删除之后重读一次', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    await MemoryRepository(rig.db).create(content: '晚上学习');
    final views = <List<Memory>>[];
    final subscription = service.watchMemories().listen(views.add);
    addTearDown(subscription.cancel);

    await _settle(rig);
    expect(views, hasLength(1), reason: '订阅之后先读一次');
    expect(views.single.single.content, '晚上学习');

    await service.delete(views.last.single);
    await _settle(rig);
    expect(views, hasLength(2), reason: '删除之后重读一次');
    expect(views.last, isEmpty);
  });

  test('两字完全重复的记忆也能命中相似提醒', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    await MemoryRepository(rig.db).create(content: '刷题');

    final matched = await service.similar('刷题');
    expect(matched.map((memory) => memory.content), ['刷题']);
  });
}

Future<void> _settle(TestRig rig) async {
  final gate = rig.db.gate;
  var seen = -1;
  while (seen != gate.accessCount) {
    seen = gate.accessCount;
    await Future<void>.delayed(Duration.zero);
    await gate.whenIdle();
    await Future<void>.delayed(Duration.zero);
  }
}
