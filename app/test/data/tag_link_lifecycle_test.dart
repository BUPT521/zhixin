import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/link_repository.dart' as links;
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/models/zhixin_link.dart';

import '../support/test_db.dart';

void main() {
  test('复制标签只带非常用标签，关联读回把常用与细标签分开放', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final questions = QuestionRepository(db);
    final goalId = await tasks.createGoal(title: '数学');
    final source = await questions.create(
      stem: '源题',
      goalId: goalId,
      tags: ['导数'],
    );
    final destination = await questions.create(stem: '结果题');

    // 复制与替换都由调用方持有事务，这里自己开一次写事务传入。
    final writes = WriteTransactions(db);
    await writes.run(
      (txn) => links.copyTags(txn, 'question', source, 'question', destination),
    );

    expect((await questions.byId(destination))!.tagNames, ['导数']);
    final related = await links.relations(db, 'question', <String>[source]);
    expect(related[source]!.pinned, [goalId]);
    expect(related[source]!.tags, ['导数']);
    expect(related[source]!.isEmpty, isFalse);
    expect(await links.relations(db, 'question', const <String>[]), isEmpty);
  });

  test('同一标签再次写入时合并常用与截止日期，不新增第二行', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final writes = WriteTransactions(db);
    late String tagId;
    await writes.run((txn) async {
      tagId = await links.ensureTag(txn, '极限');
    });
    await writes.run((txn) async {
      expect(
        await links.ensureTag(
          txn,
          ' 极限 ',
          pinned: true,
          targetDate: '2026-12-31',
        ),
        tagId,
        reason: '规范化名称相同，沿用原标签主键',
      );
    });
    // 已经常用、只有截止日期不同：仍然合进同一行，不新建第二个同名标签。
    await writes.run((txn) async {
      expect(
        await links.ensureTag(
          txn,
          '极限',
          pinned: true,
          targetDate: '2027-01-15',
        ),
        tagId,
      );
    });

    final rows = await db.rawQuery(
      'SELECT id, name, is_pinned, target_date FROM tag',
    );
    expect(rows, hasLength(1));
    expect(rows.single['name'], '极限');
    expect(rows.single['is_pinned'], 1);
    expect(rows.single['target_date'], '2027-01-15');
  });

  test('讨论标签按关联增删，空消息与未知角色在写入前被拒绝', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final conversations = ConversationRepository(db);
    final conversationId = await conversations.create(title: '熵与时间');

    await conversations.addTag(conversationId, const Tag(id: '', title: '导数'));
    var record = (await conversations.byId(conversationId))!;
    expect(record.tagNames, ['导数']);
    await conversations.addTag(conversationId, const Tag(id: '', title: '导数'));
    record = (await conversations.byId(conversationId))!;
    expect(record.tags, hasLength(1), reason: '同一标签只保留一条关联');
    final tagId = record.tags.single.id;

    await expectLater(
      conversations.append(
        conversationId,
        role: MessageRole.unknown,
        content: '正文',
      ),
      throwsArgumentError,
    );
    await expectLater(
      conversations.append(
        conversationId,
        role: MessageRole.user,
        content: '   ',
      ),
      throwsArgumentError,
    );
    expect(
      await db.rawQuery('SELECT id FROM message'),
      isEmpty,
      reason: '被拒绝的追加不留下消息行',
    );

    await conversations.removeTag(conversationId, tagId);
    expect((await conversations.byId(conversationId))!.tags, isEmpty);
    expect(
      await db.rawQuery('SELECT id FROM tag'),
      hasLength(1),
      reason: '解除关联不删除标签行本身',
    );
  });

  test('材料补标签与改归属各写关联，归属到已删除的标签时整体回滚', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final materials = MaterialRepository(db);
    final materialId = await materials.create(title: '热力学讲义');

    await materials.addTag(materialId, const Tag(id: '', title: '热力学'));
    var material = (await materials.byId(materialId))!;
    expect(material.tagNames, ['热力学']);
    await materials.removeTag(materialId, material.tags.single.id);
    expect((await materials.byId(materialId))!.tags, isEmpty);

    await expectLater(
      materials.setGoal(materialId, 'missing-tag'),
      throwsArgumentError,
    );
    expect(
      (await materials.byId(materialId))!.goalId,
      isNull,
      reason: '归属失败时整条命令回滚',
    );

    final goalId = await tasks.createGoal(title: '数学');
    await materials.setGoal(materialId, goalId);
    material = (await materials.byId(materialId))!;
    expect(material.goalId, goalId);
    await materials.setGoal(materialId, null);
    expect((await materials.byId(materialId))!.goalId, isNull);
  });

  test('题目内容更新按参数替换标签与来源，未传的保持原样', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final materials = MaterialRepository(db);
    final conversations = ConversationRepository(db);
    final questions = QuestionRepository(db);
    final materialId = await materials.create(title: '讲义');
    await materials.addPage(materialId: materialId, pageNo: 2, content: '第二页');
    final conversationId = await conversations.create(title: '讨论');
    final questionId = await questions.create(stem: '旧题干', tags: ['导数']);

    await questions.updateContent(
      questionId,
      stem: '新题干',
      materialId: materialId,
      pageNo: 2,
      tags: ['积分'],
      originLink: ZhixinLink.conversation(conversationId),
    );
    var updated = (await questions.byId(questionId))!;
    expect(updated.stem, '新题干');
    expect(updated.tagNames, ['积分']);
    expect(updated.materialId, materialId);
    expect(updated.pageNo, 2);
    expect(updated.originLink?.conversationId, conversationId);

    await questions.updateContent(questionId, stem: '再改一次');
    updated = (await questions.byId(questionId))!;
    expect(updated.stem, '再改一次');
    expect(updated.tagNames, ['积分'], reason: '不传标签时保留原有标签');
    expect(
      updated.originLink?.conversationId,
      conversationId,
      reason: '不传来源时保留原有来源',
    );
  });

  test('删除讨论后消息随讨论隐去，同一讨论再删一次报错', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final conversations = ConversationRepository(db);
    final conversationId = await conversations.create(title: '熵与时间');
    await conversations.append(
      conversationId,
      role: MessageRole.user,
      content: '熵增与时间箭头',
    );

    expect(await conversations.delete(conversationId), isEmpty);
    expect(await conversations.byId(conversationId), isNull);
    final message = (await db.rawQuery('SELECT deleted_at FROM message'))
        .single;
    expect(message['deleted_at'], isNotNull, reason: '消息与讨论按同一次删除时间一起置为删除');
    await expectLater(
      conversations.delete(conversationId),
      throwsStateError,
      reason: '已删除的讨论不能删第二次',
    );
  });

  test('旧列里的标签 JSON 按宽容口径解析，规范化去空白、去重并排序', () {
    expect(decodeQuestionTags(null), isEmpty);
    expect(decodeQuestionTags(''), isEmpty);
    expect(decodeQuestionTags('   '), isEmpty);
    expect(decodeQuestionTags('[" 数学 ", "", 3, "极限"]'), ['数学', '极限']);
    expect(decodeQuestionTags('{"a": 1}'), isEmpty, reason: '不是数组时按空处理');
    expect(decodeQuestionTags('["未闭合"'), isEmpty, reason: '损坏的 JSON 按空处理');

    expect(normalizeQuestionTags(const <String>[]), isEmpty);
    expect(normalizeQuestionTags([' 极限 ', '', '   ', '导数', '极限']), [
      '导数',
      '极限',
    ]);
  });
}
