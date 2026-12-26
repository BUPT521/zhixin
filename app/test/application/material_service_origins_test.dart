import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

MaterialService _service(TestRig rig) => MaterialService(
  materials: MaterialRepository(rig.db),
  transactions: rig.transactions,
  runtime: testRuntime(),
);

void main() {
  test('材料页码范围返回第一页与最后一页，没有页时都为空', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    final materialId = await service.importMaterial(
      title: '概率论讲义',
      pages: const [
        (
          pageNo: 2,
          content: '第二页',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
        (
          pageNo: 5,
          content: '第五页',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
        (
          pageNo: 9,
          content: '第九页',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
    );
    final emptyId = await service.create(title: '空材料');

    final bounds = await service.pageBounds(materialId);
    expect(bounds.first, 2);
    expect(bounds.last, 9);
    final empty = await service.pageBounds(emptyId);
    expect(empty.first, isNull);
    expect(empty.last, isNull);
  });

  test('笔记来源按目标表分别解析：材料页、讨论、题目与未知来源', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    final materials = MaterialRepository(rig.db);
    final conversations = ConversationRepository(rig.db);
    final questions = QuestionRepository(rig.db);

    final materialId = await materials.create(title: '概率论讲义');
    final page = await materials.addPage(
      materialId: materialId,
      pageNo: 2,
      content: '条件概率的定义。',
    );
    final conversationId = await conversations.create(title: '概率讨论');
    await conversations.append(
      conversationId,
      role: MessageRole.user,
      content: '条件概率怎么算',
    );
    final doomedConversation = await conversations.create(title: '即将删除的讨论');
    final questionId = await questions.create(stem: '长题干\n${'甲' * 50}');

    final note = await service.writeNote(title: '来源笔记', content: '第一段。');
    Future<void> append(String table, String id) => service.appendToNote(
      materialId: note.materialId,
      content: '来自 $table 的一段。',
      originTable: table,
      originId: id,
    );

    await append('material_page', page);
    await append('material_page', 'page-404');
    await append('conversation', conversationId);
    await append('conversation', doomedConversation);
    await append('question', questionId);
    await append('note', 'note-404');

    var origins = await service.noteOrigins(note.materialId);
    expect(origins, hasLength(6));

    final pageOrigin = origins.singleWhere((origin) => origin.id == page);
    expect(pageOrigin.table, 'material_page');
    expect(pageOrigin.title, '概率论讲义');
    expect(pageOrigin.detail, '第 2 页');
    expect(pageOrigin.pageNo, 2);
    expect(pageOrigin.materialId, materialId);
    expect(pageOrigin.deleted, isFalse);

    // 目标页已经被彻底删除时仍按材料页展示，只是页码与材料都读不到。
    final gonePage = origins.singleWhere((origin) => origin.id == 'page-404');
    expect(gonePage.detail, '材料页');
    expect(gonePage.pageNo, isNull);
    expect(gonePage.materialId, isNull);
    expect(gonePage.deleted, isTrue);

    final conversationOrigin = origins.singleWhere(
      (origin) => origin.id == conversationId,
    );
    expect(conversationOrigin.table, 'conversation');
    expect(conversationOrigin.title, '概率讨论');
    expect(conversationOrigin.detail, '讨论');
    expect(conversationOrigin.conversationId, conversationId);
    expect(conversationOrigin.deleted, isFalse);

    final questionOrigin = origins.singleWhere(
      (origin) => origin.table == 'question',
    );
    expect(questionOrigin.detail, '题目');
    expect(questionOrigin.deleted, isFalse);

    final unknown = origins.singleWhere((origin) => origin.table == 'note');
    expect(unknown.title, '');
    expect(unknown.deleted, isTrue);

    // 讨论删除之后来源仍在，但不再提供跳转。
    await conversations.delete(doomedConversation);
    origins = await service.noteOrigins(note.materialId);
    final deletedConversation = origins.singleWhere(
      (origin) => origin.id == doomedConversation,
    );
    expect(deletedConversation.title, isNotEmpty);
    expect(deletedConversation.deleted, isTrue);
  });

  test('材料删除后来源页标成已删除，恢复之后回到有效', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    final materials = MaterialRepository(rig.db);
    final materialId = await materials.create(title: '概率论讲义');
    final page = await materials.addPage(
      materialId: materialId,
      pageNo: 3,
      content: '第三页原文。',
    );
    final note = await service.writeNote(
      title: '来源笔记',
      content: '第一段。',
      originTable: 'material_page',
      originId: page,
    );

    final deleted = await service.delete(materialId);
    expect(deleted.changed, isTrue);
    var origin = (await service.noteOrigins(note.materialId)).single;
    expect(origin.deleted, isTrue);
    expect(origin.pageNo, 3);

    expect(await materials.restore(materialId), isTrue);
    origin = (await service.noteOrigins(note.materialId)).single;
    expect(origin.deleted, isFalse);
    expect(origin.materialId, materialId);
  });

  test('只有图片的题目没有文字题干，笔记仍能打开原题', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    final id = await QuestionRepository(rig.db).create(imageHashes: ['a' * 64]);
    final note = await service.writeNote(
      title: '几何题',
      content: '先找两个相似三角形。',
      originTable: 'question',
      originId: id,
    );
    final source = (await service.noteOrigins(note.materialId)).single;
    expect(source.deleted, isFalse);
    expect(source.id, id);
    expect(source.title, isNotEmpty);
  });

  test('题干来源标题折掉换行与多余空白，超过四十字截断', () async {
    expect(MaterialService.trimOriginTitle(' 甲\n乙\t丙 '), '甲 乙 丙');
    expect(MaterialService.trimOriginTitle('甲' * 40), '甲' * 40);
    expect(MaterialService.trimOriginTitle('甲' * 41), '${'甲' * 39}…');
    expect(
      MaterialService.trimOriginTitle('${'甲' * 38}𝑥乙丙'),
      '${'甲' * 38}𝑥…',
    );
  });
}
