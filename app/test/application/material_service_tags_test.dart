import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/study.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

MaterialService _service(TestRig rig, {ActionReceiptRepository? receipts}) =>
    MaterialService(
      materials: MaterialRepository(rig.db),
      transactions: rig.transactions,
      runtime: testRuntime(),
      receipts: receipts,
    );

Future<Map<String, Object?>> _receipt(TestRig rig, String id) async =>
    (await selectRows(
      rig.db,
      'action_receipt',
      where: 'id = ?',
      whereArgs: [id],
    )).single;

void main() {
  test('材料改归属标签写入新标签，标签已不存在时拒绝', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    final goalId = await TaskRepository(rig.db).createGoal(title: '概率论期末');
    final materialId = await service.create(title: '概率论讲义');

    final moved = await service.setGoal(materialId, goalId);
    expect(moved.changed, isTrue);
    expect((await service.byId(materialId))!.goalId, goalId);

    final cleared = await service.setGoal(materialId, null);
    expect(cleared.changed, isTrue);
    expect((await service.byId(materialId))!.goalId, isNull);

    // 归属标签必须存在；43 起没有外键兜底，悬空归属在写入前就被拒绝。
    await expectLater(
      service.setGoal(materialId, 'goal-404'),
      throwsArgumentError,
    );
    expect((await service.byId(materialId))!.goalId, isNull);
  });

  test('没有回执仓库时材料标签的整组替换、补一个与移除一个只返回事务结果', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    final materialId = await service.create(title: '概率论讲义');

    final replaced = await service.setTags(materialId, const [
      Tag(id: '', title: '代数'),
      Tag(id: '', title: '几何'),
      Tag(id: '', title: '概率'),
    ]);
    expect(replaced.changed, isTrue);
    expect(replaced.receiptId, isNull);
    expect((await service.byId(materialId))!.tagNames, hasLength(3));

    final added = await service.addTag(
      materialId,
      const Tag(id: '', title: '统计'),
    );
    expect(added.changed, isTrue);
    expect(added.receiptId, isNull);
    var tags = (await service.byId(materialId))!.tags;
    expect(tags.map((tag) => tag.title), containsAll(['代数', '几何', '概率', '统计']));

    final removed = await service.removeTag(
      materialId,
      tags.singleWhere((tag) => tag.title == '代数').id,
    );
    expect(removed.changed, isTrue);
    expect(removed.receiptId, isNull);
    tags = (await service.byId(materialId))!.tags;
    expect(tags.map((tag) => tag.title), containsAll(['几何', '概率', '统计']));
    expect(tags.map((tag) => tag.title), isNot(contains('代数')));
  });

  test('接了回执仓库时材料标签的每次增删都留下可撤销回执', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final service = _service(rig, receipts: receipts);
    final undo = UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    );
    final materialId = await service.create(title: '概率论讲义');

    final replaced = await service.setTags(materialId, const [
      Tag(id: '', title: '代数'),
      Tag(id: '', title: '几何'),
    ]);
    expect(replaced.receiptId, isNotNull);
    final replaceRow = await _receipt(rig, replaced.receiptId!);
    expect(replaceRow['action_kind'], 'set_material_tags');
    expect(replaceRow['summary'], '更新材料标签（代数、几何）');

    final added = await service.addTag(
      materialId,
      const Tag(id: '', title: '概率'),
    );
    expect(added.receiptId, isNotNull);
    final addRow = await _receipt(rig, added.receiptId!);
    expect(addRow['action_kind'], 'add_material_tag');
    expect(addRow['summary'], '给材料加标签：概率');
    expect((await service.byId(materialId))!.tagNames, hasLength(3));

    // 撤销“补一个标签”之后回到整体替换后的组合，标签行本身仍在。
    await undo.undoReceipt(added.receiptId!);
    expect((await service.byId(materialId))!.tagNames, hasLength(2));

    final algebra = (await service.byId(materialId))!.tags
        .singleWhere((tag) => tag.title == '代数');
    final removed = await service.removeTag(materialId, algebra.id);
    expect(removed.receiptId, isNotNull);
    final removeRow = await _receipt(rig, removed.receiptId!);
    expect(removeRow['action_kind'], 'remove_material_tag');
    expect((await service.byId(materialId))!.tagNames, ['几何']);
    expect(
      await selectRows(rig.db, 'tag', where: 'name = ?', whereArgs: ['代数']),
      hasLength(1),
    );

    final cleared = await service.setTags(materialId, const []);
    expect(cleared.receiptId, isNotNull);
    expect((await _receipt(rig, cleared.receiptId!))['summary'], '清空材料标签');
    expect((await service.byId(materialId))!.tagNames, isEmpty);
  });
}
