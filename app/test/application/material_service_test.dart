import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

MaterialService _service(
  TestRig rig, {
  Clock? clock,
  bool live = false,
  ActionReceiptRepository? receipts,
}) => MaterialService(
  materials: MaterialRepository(rig.db, clock: clock ?? systemClock),
  transactions: rig.transactions,
  runtime: testRuntime(live: live ? rig.db.live : null),
  receipts: receipts,
);

/// 等订阅的重读跑完。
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

void main() {
  test('材料和全部页码在同一事务内导入', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);

    await expectLater(
      service.importMaterial(
        title: '概率论讲义',
        kind: MaterialSourceKind.pdf,
        pages: const [
          (
            pageNo: 1,
            content: '第一页',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
          (
            pageNo: 0,
            content: '无效页码',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
        ],
      ),
      throwsArgumentError,
    );
    expect(await selectRows(rig.db, 'material'), isEmpty);
    expect(await selectRows(rig.db, 'material_page'), isEmpty);
  });

  test('同一批导入出现重复页码时整批拒绝，不覆盖前一页', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);

    await expectLater(
      service.importMaterial(
        title: '概率论讲义',
        pages: const [
          (
            pageNo: 3,
            content: '先导入的原文',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
          (
            pageNo: 3,
            content: '后导入的原文',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
        ],
      ),
      throwsArgumentError,
    );
    expect(await selectRows(rig.db, 'material'), isEmpty);
    expect(await selectRows(rig.db, 'material_page'), isEmpty);
  });

  test('添加一页遇到已有页码时拒绝写入，原正文保持不变', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    final materialId = await service.importMaterial(
      title: '概率论讲义',
      pages: const [
        (
          pageNo: 3,
          content: '已经校对过的原文',
          label: '条件概率',
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
    );

    await expectLater(
      service.addPage(
        materialId: materialId,
        pageNo: 3,
        content: '新粘贴的原文',
        label: null,
      ),
      throwsA(isA<PageNumberTaken>()),
    );
    final pages = await service.pages(materialId);
    expect(pages, hasLength(1));
    expect(pages.single.content, '已经校对过的原文');
    expect(pages.single.label, '条件概率');
  });

  test('按页码范围读取只返回范围内的页', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    final materialId = await service.importMaterial(
      title: '概率论讲义',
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
        (
          pageNo: 3,
          content: '第三页',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
    );

    final pages = await MaterialRepository(rig.db)
        .pagesBetween(materialId, pageFrom: 2, pageTo: 3);

    expect(pages.map((page) => page.pageNo), [2, 3]);
    expect((await service.page(materialId, 2))?.content, '第二页');
    expect(await service.page(materialId, 9), isNull);
  });

  test('更正一页返回撤销回执，撤销后原文恢复、材料时间前进', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    var tick = 0;
    DateTime clock() => DateTime.utc(2026, 11, 10, 12, 0, tick++);
    final receipts = ActionReceiptRepository(rig.db, clock: clock);
    final service = _service(rig, clock: clock, receipts: receipts);
    final materialId = await service.importMaterial(
      title: '概率论讲义',
      pages: const [
        (
          pageNo: 3,
          content: '旧原文 P(A|B)',
          label: '条件概率',
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
    );
    final page = (await service.pages(materialId)).single;
    final materialBefore = await service.byId(materialId);

    final correctResult = await service.correctPage(
      page: page,
      corrected: '新原文 P(A∩B)',
    );

    expect(correctResult.changed, isTrue);
    expect(correctResult.receiptId, isNotNull);
    expect((await service.pages(materialId)).single.content, '新原文 P(A∩B)');

    final undo = UndoService(
      receipts: receipts,
      transactions: rig.transactions,
      clock: clock,
    );
    final result = await undo.undoReceipt(correctResult.receiptId!);
    expect(result.receiptId, correctResult.receiptId);
    final restored = (await service.pages(materialId)).single;
    expect(restored.content, '旧原文 P(A|B)');
    expect(restored.label, '条件概率');
    final updatedBefore = materialBefore?.updatedAt;
    final updatedAfter = (await service.byId(materialId))?.updatedAt;
    expect(updatedAfter, isNot(updatedBefore));
    expect(updatedAfter!.isAfter(updatedBefore!), isTrue);
  });

  test('更正后同步到另一版正文，旧回执提示页码并保留新内容', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final service = _service(rig, receipts: receipts);
    final id = await service.create(title: '概率论讲义');
    await service.addPage(materialId: id, pageNo: 3, content: '旧原文');
    final page = (await service.pages(id)).single;
    final receipt = await service.correctPage(page: page, corrected: '本机更正');
    await updateRow(
      rig.raw,
      'material_page',
      {'content': '另一端的新版本'},
      where: 'id = ?',
      whereArgs: [page.id],
    );

    final undo = UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    );
    await expectLater(
      undo.undoReceipt(receipt.receiptId!),
      throwsA(
        isA<UserFailure>().having(
          (error) => error.message,
          '撤销提示',
          '材料第 3 页已更改或有新的引用，无法撤销',
        ),
      ),
    );
    expect((await service.pages(id)).single.content, '另一端的新版本');
    expect((await receipts.byId(receipt.receiptId!))!.reverted, isFalse);
  });

  test('内容没有变化时不写入也不留下撤销回执', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final service = _service(rig, receipts: receipts);
    final materialId = await service.importMaterial(
      title: '概率论讲义',
      pages: const [
        (
          pageNo: 3,
          content: '旧原文',
          label: '条件概率',
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
    );
    final page = (await service.pages(materialId)).single;

    final result = await service.correctPage(page: page, corrected: '旧原文');

    expect(result.changed, isFalse);
    expect(result.receiptId, isNull);
    expect(result.skippedReason, isNotNull);
  });

  test('更正不存在的一页时拒绝写入', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    final materialId = await service.create(title: '概率论讲义');

    await expectLater(
      service.correctPage(
        page: MaterialPage(
          id: 'page-999',
          materialId: materialId,
          pageNo: 1,
          content: '旧原文',
        ),
        corrected: '新原文',
      ),
      throwsA(isA<UserFailure>()),
    );
    expect(await selectRows(rig.db, 'material_page'), isEmpty);
  });

  test('材料列表、材料行与页码的订阅在写入之后重读', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig, live: true);
    final materialId = await service.importMaterial(
      title: '概率论讲义',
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

    final lists = <List<Material>>[];
    final rows = <Material?>[];
    final pages = <List<MaterialPage>>[];
    final subscriptions = [
      service.watchList().listen(lists.add),
      service.watchMaterial(materialId).listen(rows.add),
      service.watchPages(materialId).listen(pages.add),
    ];
    addTearDown(() async {
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    });
    await _settle(rig);
    expect(lists.single.single.pageCount, 2);
    expect(rows.single?.title, '概率论讲义');
    expect(pages.single.map((page) => page.pageNo), [1, 2]);
    expect(pages.single.singleWhere((page) => page.pageNo == 2).content, '第二页');

    // 补一页之后整份页码跟着重读。
    await service.addPage(materialId: materialId, pageNo: 3, content: '补充的第三页');
    await _settle(rig);
    expect(pages.last.map((page) => page.pageNo), [1, 2, 3]);
    expect(lists.last.single.pageCount, 3);

    // 改第 2 页之后，单页读法读到更正后的原文。
    await service.correctPage(
      page: pages.last.singleWhere((page) => page.pageNo == 2),
      corrected: '更正后的第二页',
    );
    await _settle(rig);
    expect(
      pages.last.singleWhere((page) => page.pageNo == 2).content,
      '更正后的第二页',
    );
  });

  test('带入预期数据代次导入材料时，代次变化会拒绝写入', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    var epoch = 1;
    final runtime = testRuntime(dataEpoch: () => epoch);
    final service = MaterialService(
      materials: MaterialRepository(rig.db),
      transactions: rig.transactions,
      runtime: runtime,
    );
    final oldEpoch = service.dataEpoch;
    epoch++;

    await expectLater(
      service.importMaterial(
        title: '过期批次导入',
        pages: const [
          (
            pageNo: 1,
            content: '正文',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
        ],
        expectedEpoch: oldEpoch,
      ),
      throwsA(isA<UserFailure>()),
    );
    expect(await selectRows(rig.db, 'material'), isEmpty);
  });
}
