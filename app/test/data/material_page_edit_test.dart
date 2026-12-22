import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/domain/rules/uuid_v5.dart';

import '../support/test_db.dart';

void main() {
  test('材料没有页时页码两端为空，新增后按最小与最大页码收口', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final materials = MaterialRepository(db);
    final materialId = await materials.create(title: '讲义');
    expect(await materials.pageBounds(materialId), (first: null, last: null));

    await materials.addPage(materialId: materialId, pageNo: 2, content: '第二页');
    await materials.addPage(materialId: materialId, pageNo: 7, content: '第七页');
    expect(await materials.pageBounds(materialId), (first: 2, last: 7));

    await materials.addPage(materialId: materialId, pageNo: 4, content: '第四页');
    expect(await materials.pageBounds(materialId), (
      first: 2,
      last: 7,
    ), reason: '补中间页不改变两端');
  });

  test('空白正文且没有页图时拒绝新增，只带图片的页可以写入', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final materials = MaterialRepository(db);
    final materialId = await materials.create(title: '讲义');

    await expectLater(
      materials.addPage(materialId: materialId, pageNo: 1, content: '   '),
      throwsArgumentError,
    );
    expect(await materials.page(materialId, 1), isNull);

    final hash = 'a' * 64;
    await materials.addPage(
      materialId: materialId,
      pageNo: 1,
      content: '',
      imageHash: hash,
    );
    final page = (await materials.page(materialId, 1))!;
    expect(page.content, isEmpty);
    expect(page.imageHashes, [hash]);
  });

  test('更正与替换不存在的页时报错，替换页可以换图与清空页图', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final materials = MaterialRepository(db);
    final materialId = await materials.create(title: '讲义');

    await expectLater(
      materials.correctPage(pageId: 'missing-page', content: '正文'),
      throwsStateError,
    );
    await expectLater(
      materials.replacePageContent(pageId: 'missing-page', content: '正文'),
      throwsStateError,
    );

    final firstHash = 'a' * 64;
    final secondHash = 'b' * 64;
    await materials.addPage(
      materialId: materialId,
      pageNo: 3,
      content: '旧正文',
      imageHash: firstHash,
    );
    final pageId = materialPageId(materialId, 3);

    await materials.correctPage(
      pageId: pageId,
      content: '更正后的正文',
      label: ' 第三页 ',
    );
    var page = (await materials.pageById(pageId))!;
    expect(page.content, '更正后的正文');
    expect(page.label, '第三页');
    expect(page.imageHashes, [firstHash], reason: '更正正文不动页图');

    await materials.replacePageContent(
      pageId: pageId,
      content: '解析后的正文',
      imageHash: secondHash,
      updateImage: true,
    );
    page = (await materials.pageById(pageId))!;
    expect(page.content, '解析后的正文');
    expect(page.imageHashes, [secondHash]);

    await materials.replacePageContent(pageId: pageId, content: '只改正文');
    page = (await materials.pageById(pageId))!;
    expect(page.imageHashes, [secondHash], reason: '不换图时保留原页图');

    // 明确要求换图但没给图片：页图被清空，回到纯文本的一页。
    await materials.replacePageContent(
      pageId: pageId,
      content: '清空页图',
      updateImage: true,
    );
    page = (await materials.pageById(pageId))!;
    expect(page.imageHashes, isEmpty);
  });

  test('删除材料后只有删除编号一致才恢复，删除编号不符时不动库', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final materials = MaterialRepository(db);
    final materialId = await materials.create(title: '讲义');
    await materials.addPage(materialId: materialId, pageNo: 1, content: '正文');

    final deletionId = await materials.delete(materialId);
    expect(deletionId, isNotNull);
    expect(await materials.byId(materialId), isNull);
    expect(await materials.pages(materialId), isEmpty);

    expect(
      await materials.restore(materialId, deletionId: 'other-deletion'),
      isFalse,
    );
    expect(await materials.byId(materialId), isNull, reason: '删除编号不符时不恢复');

    expect(await materials.restore(materialId, deletionId: deletionId), isTrue);
    expect((await materials.byId(materialId))!.title, '讲义');
    expect(await materials.pages(materialId), hasLength(1));
  });
}
