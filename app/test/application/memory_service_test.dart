import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/memory_service.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/memory.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

MemoryService _service(TestRig rig, {ActionReceiptRepository? receipts}) =>
    MemoryService(
      MemoryRepository(rig.db),
      tasks: TaskRepository(rig.db),
      materials: MaterialRepository(rig.db),
      transactions: rig.transactions,
      runtime: testRuntime(live: rig.db.live),
      receipts: receipts,
    );

void main() {
  test('修改记忆原地改写：固定标记跟库一致，撤销后回到旧内容', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final memories = MemoryRepository(rig.db);
    final service = _service(rig, receipts: receipts);
    final id = await memories.create(
      content: '以为条件概率和独立性等价',
      sourceKind: MemorySourceKind.conversation,
    );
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
    expect(saved.goalId, isNull);

    await UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    ).undoReceipt(result.receiptId!);
    final restored = (await memories.byId(id))!;
    expect(restored.content, '以为条件概率和独立性等价');
    expect(restored.isPinned, isFalse);
    expect(await memories.list(), hasLength(1), reason: '修改不新增行');
  });

  test('新增的手写记忆按用户来源写库', () async {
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
    expect(saved.sourceKind, MemorySourceKind.user);
  });

  test('删除记忆返回撤销回执，撤销后恢复为未删除', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final memories = MemoryRepository(rig.db);
    final service = _service(rig, receipts: receipts);
    final id = await memories.create(content: '第 8 题独立完成');

    final result = await service.delete(id);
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
    final views = <MemoryPageView>[];
    final subscription = service.watchMemories().listen(views.add);
    addTearDown(subscription.cancel);

    await _settle(rig);
    expect(views, hasLength(1), reason: '订阅之后先读一次');
    expect(views.single.memories.single.content, '晚上学习');

    await service.delete(views.last.memories.single.id);
    await _settle(rig);
    expect(views, hasLength(2), reason: '删除之后重读一次');
    expect(views.last.memories, isEmpty);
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
