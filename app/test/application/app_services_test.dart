import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/trash_service.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/domain/models/action_receipt.dart';
import 'package:zhixin/domain/models/restore_inspection.dart';

import '../support/test_db.dart';

void main() {
  /// 43 起回执只写“前后像”（清单 B14），目标行记在 `changes` 里。
  String undoPayload(String table, String id, {Map<String, Object?>? after}) =>
      jsonEncode({
        'version': 2,
        'changes': [
          {
            'table': table,
            'id': id,
            'before': null,
            'after': after ?? {'id': id},
            'references': <String>[],
          },
        ],
      });

  test('DataServices 按对象查询回执只返回载荷确实指向该对象的有效记录', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final now = DateTime.utc(2026, 12, 1, 9);
    final receipts = ActionReceiptRepository(rig.db, clock: () => now);
    const pageId = 'page-a';
    final matching = await receipts.create(
      actionKind: 'correct_material_page',
      summary: '更正材料第 1 页',
      undoPayloadJson: undoPayload(
        'material_page',
        pageId,
        after: {'id': pageId, 'content': '旧内容'},
      ),
    );
    final otherKind = await receipts.create(
      actionKind: 'other_action',
      summary: '同一对象的其他操作',
      undoPayloadJson: undoPayload('material_page', pageId),
    );
    await receipts.create(
      actionKind: 'correct_material_page',
      summary: '另一页的更正记录',
      undoPayloadJson: undoPayload(
        'material_page',
        'page-a-2',
        after: {'id': 'page-a-2', 'content': pageId},
      ),
    );
    await receipts.create(
      actionKind: 'correct_material_page',
      summary: '别的表上的记录',
      undoPayloadJson: undoPayload('material', pageId),
    );
    await receipts.create(
      actionKind: 'correct_material_page',
      summary: '已经过期的记录',
      undoPayloadJson: undoPayload('material_page', pageId),
      expiresAt: now.subtract(const Duration(hours: 1)),
    );
    await receipts.create(
      actionKind: 'correct_material_page',
      summary: '损坏的载荷',
      undoPayloadJson: '{"version":2,"changes":[',
    );
    final reverted = await receipts.create(
      actionKind: 'correct_material_page',
      summary: '已经撤销的记录',
      undoPayloadJson: undoPayload('material_page', pageId),
    );
    await receipts.markReverted(reverted);
    final data = _dataServices(rig: rig, receipts: receipts);

    final List<ActionReceipt> corrections = await data.activeReceiptsFor(
      table: 'material_page',
      rowId: pageId,
      actionKind: 'correct_material_page',
    );
    expect(corrections.map((receipt) => receipt.id), [matching]);

    // 不给操作类型时，同一对象上仍然有效的其他操作也一并返回。
    final allActive = await data.activeReceiptsFor(
      table: 'material_page',
      rowId: pageId,
    );
    expect(
      allActive.map((receipt) => receipt.id),
      unorderedEquals([matching, otherKind]),
    );
  });

  test('DataServices 恢复预检转发给包服务并原样返回预检产物', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final inspection = RestoreInspection(
      schemaVersion: 37,
      appVersion: '0.6.0',
      exportedAt: '2026-12-01T00:00:00.000Z',
      stagingDirectory: '',
      databasePath: 'staged.db',
      databaseByteLength: 3,
      databaseSha256: 'unused',
      expectedRows: const {'material': 2, 'material_page': 5},
    );
    final packages = _RecordingPackages(inspection);
    final data = _dataServices(
      rig: rig,
      receipts: receipts,
      packages: packages,
    );
    final bytes = Uint8List.fromList([9, 8, 7]);

    final actual = await data.inspectRestorePackage(bytes);

    expect(identical(actual, inspection), isTrue);
    expect(actual.rowCount, 7);
    expect(packages.received, orderedEquals(bytes));
  });
}

DataServices _dataServices({
  required TestRig rig,
  required ActionReceiptRepository receipts,
  DataPackageService? packages,
}) {
  return DataServices(
    packages:
        packages ??
        DataPackageService(
          filesDir: '.',
          dbPath: '.',
          appVersion: 'test',
          schemaVersion: 1,
        ),
    receipts: receipts,
    undo: UndoService(receipts: receipts, transactions: rig.transactions),
    trash: TrashService(
      rig.db,
      rig.transactions,
      receipts,
      rig.assets,
      () async => false,
    ),
    restorePackage: (_) async {},
  );
}

/// 记录预检请求的包服务替身；构造参数只是占位，方法由用例覆盖。
class _RecordingPackages extends DataPackageService {
  _RecordingPackages(this.inspection)
    : super(filesDir: '.', dbPath: '.', appVersion: 'test', schemaVersion: 1);

  final RestoreInspection inspection;
  Uint8List? received;

  @override
  Future<RestoreInspection> inspectPackage(Uint8List bytes) async {
    received = bytes;
    return inspection;
  }
}
