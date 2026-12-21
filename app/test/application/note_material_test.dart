import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/material.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

MaterialService _service(TestRig rig, ActionReceiptRepository receipts) =>
    MaterialService(
      materials: MaterialRepository(rig.db),
      transactions: rig.transactions,
      runtime: testRuntime(),
      receipts: receipts,
    );

void main() {
  test('新建笔记写第 1 页、图片与来源，撤销后笔记、页面与来源一起软删', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final service = _service(rig, receipts);

    final written = await service.writeNote(
      title: '条件概率笔记',
      content: '先缩小范围，再算条件概率。',
      imageHashes: const ['hash-a', 'hash-b'],
      originTable: 'question',
      originId: 'question-1',
    );
    expect(written.created, isTrue);
    expect(written.title, '条件概率笔记');
    expect(written.receiptId, isNotNull);

    final note = await service.byId(written.materialId);
    expect(note, isNotNull);
    expect(note!.sourceKind, MaterialSourceKind.manual);
    expect(note.totalPages, 1);
    final page = await service.page(written.materialId, 1);
    expect(page!.content, '先缩小范围，再算条件概率。');
    expect(page.imageHashes, ['hash-a', 'hash-b']);
    final links = await selectRows(
      rig.db,
      'link',
      where: "kind = 'origin' AND deleted_at IS NULL",
    );
    expect(links, hasLength(1));
    expect(links.single['source_table'], 'material');
    expect(links.single['target_table'], 'question');
    expect(links.single['target_id'], 'question-1');

    final undo = UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    );
    await undo.undoReceipt(written.receiptId!);
    expect(await service.byId(written.materialId), isNull);
    final afterPage = await service.page(written.materialId, 1);
    expect(afterPage, isNull);
    final afterLinks = await selectRows(rig.db, 'link');
    expect(afterLinks.single['deleted_at'], isNotNull);
  });

  test('追加到已有笔记用分隔线接第 1 页末尾，并入图片并另记来源，撤销恢复', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final service = _service(rig, receipts);

    final first = await service.writeNote(
      title: '整理笔记',
      content: '第一段：先看定义。',
      imageHashes: const ['hash-first'],
      originTable: 'message',
      originId: 'message-1',
    );
    final second = await service.appendToNote(
      materialId: first.materialId,
      content: '第二段：再回到这一步。',
      imageHashes: const ['hash-second'],
      originTable: 'message',
      originId: 'message-2',
    );
    expect(second.created, isFalse);
    expect(second.title, '整理笔记');
    expect(second.receiptId, isNotNull);

    final page = await service.page(first.materialId, 1);
    expect(page!.content, contains('第一段：先看定义。'));
    expect(page.content, contains('---'));
    expect(page.content, contains('第二段：再回到这一步。'));
    expect(
      page.content.indexOf('第二段：再回到这一步。'),
      greaterThan(page.content.indexOf('第一段：先看定义。')),
    );
    expect(page.imageHashes, ['hash-first', 'hash-second']);
    final activeLinks = await selectRows(
      rig.db,
      'link',
      where: "kind = 'origin' AND deleted_at IS NULL",
      orderBy: 'created_at ASC, id',
    );
    expect(activeLinks, hasLength(2));
    expect(activeLinks.map((row) => row['target_id']), [
      'message-1',
      'message-2',
    ]);

    final undo = UndoService(
      receipts: receipts,
      transactions: rig.transactions,
    );
    await undo.undoReceipt(second.receiptId!);
    final reverted = await service.page(first.materialId, 1);
    expect(reverted!.content, contains('第一段：先看定义。'));
    expect(reverted.content, isNot(contains('第二段：再回到这一步。')));
    expect(reverted.imageHashes, ['hash-first']);
    final afterLinks = await selectRows(
      rig.db,
      'link',
      where: "kind = 'origin' AND deleted_at IS NULL",
    );
    expect(afterLinks.map((row) => row['target_id']), ['message-1']);
  });

  test('只能追加到笔记，导入的材料拒绝追加', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final service = _service(rig, receipts);
    final materialId = await service.importMaterial(
      title: '概率论讲义',
      kind: MaterialSourceKind.pdf,
      pages: const [
        (
          pageNo: 1,
          content: '第一页原文。',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
    );

    await expectLater(
      service.appendToNote(materialId: materialId, content: '一段正文'),
      throwsA(isA<UserFailure>()),
    );
    final page = await service.page(materialId, 1);
    expect(page!.content, '第一页原文。');
  });

  test('笔记来源按建立顺序返回全部来源，目标删除后标成来源已删除', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db);
    final service = _service(rig, receipts);
    final clock = DateTime(2026, 12, 22, 10);
    final questions = QuestionRepository(rig.db, clock: () => clock);
    final conversations = ConversationRepository(rig.db, clock: () => clock);
    final questionId = await questions.create(stem: '条件概率怎么算');
    final conversationId = await conversations.create(title: '概率讨论');
    final message = await conversations.append(
      conversationId,
      role: MessageRole.assistant,
      content: '先看条件概率的定义。',
    );
    final note = await service.writeNote(
      title: '条件概率笔记',
      content: '第一段。',
      originTable: 'question',
      originId: questionId,
    );
    await service.appendToNote(
      materialId: note.materialId,
      content: '第二段。',
      originTable: 'message',
      originId: message.id,
    );

    var origins = await service.noteOrigins(note.materialId);
    expect(origins, hasLength(2));
    expect(origins.first.table, 'question');
    expect(origins.first.title, '条件概率怎么算');
    expect(origins.first.deleted, isFalse);
    expect(origins.last.table, 'message');
    expect(origins.last.title, '概率讨论');
    expect(origins.last.conversationId, conversationId);
    expect(origins.last.deleted, isFalse);

    // 题目被删除之后来源仍在，但显示为“来源已删除”，也不再有题目标题。
    await questions.delete(questionId);
    origins = await service.noteOrigins(note.materialId);
    expect(origins.first.table, 'question');
    expect(origins.first.deleted, isTrue);
  });
}
