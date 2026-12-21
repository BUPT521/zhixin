import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/material_repository.dart';

import '../support/test_db.dart';

void main() {
  test('后补的一页随材料删除进入回收站，还原时一起回来', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final materials = MaterialRepository(rig.db, assets: rig.assets);
    final id = await materials.create(title: '讲义');
    await materials.addPage(materialId: id, pageNo: 1, content: '第一页');
    await materials.delete(id);
    expect(await materials.restore(id), isTrue);
    expect(await materials.byId(id), isNotNull);
    expect(await materials.pages(id), hasLength(1));
  });

  test('删除后同步回写等价的本地时间文本仍能还原材料与当次隐藏的页', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 1, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final materials = MaterialRepository(
      rig.db,
      assets: rig.assets,
      clock: clock.call,
    );
    final id = await materials.create(title: '讲义');
    await materials.addPage(materialId: id, pageNo: 1, content: '第一页');
    await materials.delete(id);

    // 同步回写把 deleted_at 与 updated_at 的同一时刻规范为本机时区文本。
    final deleted =
        (await rig.db.rawQuery('SELECT deleted_at FROM material WHERE id = ?', [
              id,
            ])).single['deleted_at']
            as String;
    final normalized = DateTime.parse(deleted)
        .add(const Duration(hours: 8))
        .toIso8601String()
        .replaceFirst('Z', '+08:00');
    await updateRow(
      rig.db,
      'material',
      {'deleted_at': normalized, 'updated_at': normalized},
      where: 'id = ?',
      whereArgs: [id],
    );
    await updateRow(
      rig.db,
      'material_page',
      {'deleted_at': normalized, 'updated_at': normalized},
      where: 'material_id = ?',
      whereArgs: [id],
    );

    expect(await materials.restore(id), isTrue);
    expect(await materials.byId(id), isNotNull);
    expect((await materials.pages(id)).map((page) => page.content), ['第一页']);
  });
}
