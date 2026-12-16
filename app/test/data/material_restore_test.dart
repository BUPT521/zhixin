import 'package:flutter_test/flutter_test.dart';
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
}
