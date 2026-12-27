import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/application/context_service.dart';
import 'package:zhixin/application/learning_service.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/link_repository.dart' as links;
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/domain/models/study.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

/// 题目内容与标签的写入不调用模型；这里只需要一个能通过装配的替身。
class _UnusedAi implements BuddyAi {
  @override
  Future<Result<LlmConfig?>> config() async => const Success(null);

  @override
  Future<BuddyReply> ask({
    required BuddyContext context,
    required List<ChatMessage> history,
    required String text,
    String? inputMessageId,
    List<LlmImage> images = const [],
    void Function(String text)? onText,
    LlmCancelToken? cancelToken,
    LlmConfigSnapshot? configSnapshot,
  }) => throw UnsupportedError('题目内容与标签的写入不调用模型');
}

class _Rig {
  _Rig({
    required this.db,
    required this.learning,
    required this.questions,
    required this.conversations,
    required this.tasks,
  });

  final TestRig db;
  final LearningService learning;
  final QuestionRepository questions;
  final ConversationRepository conversations;
  final TaskRepository tasks;

  Future<void> close() => db.close();
}

Future<_Rig> _buildRig() async {
  final rig = await openTestRig();
  final runtime = testRuntime();
  final questions = QuestionRepository(rig.db);
  final attempts = AttemptRepository(rig.db);
  final conversations = ConversationRepository(rig.db);
  final memories = MemoryRepository(rig.db);
  final receipts = ActionReceiptRepository(rig.db);
  final tasks = TaskRepository(rig.db);
  final learning = LearningService(
    questions: questions,
    attempts: attempts,
    conversations: conversations,
    memories: memories,
    receipts: receipts,
    tasks: tasks,
    ai: _UnusedAi(),
    context: ContextService(
      tasks: tasks,
      attempts: attempts,
      memories: memories,
      conversations: conversations,
      materials: MaterialRepository(rig.db),
      runtime: runtime,
    ),
    runtime: runtime,
    transactions: rig.transactions,
    assets: rig.assets,
    cache: rig.cache,
  );
  return _Rig(
    db: rig,
    learning: learning,
    questions: questions,
    conversations: conversations,
    tasks: tasks,
  );
}

Future<Map<String, Object?>> _receipt(TestRig rig, String id) async =>
    (await selectRows(
      rig.db,
      'action_receipt',
      where: 'id = ?',
      whereArgs: [id],
    )).single;

void main() {
  test('修改题干不清除另一设备添加的出处，也不移除暂在回收站的材料页', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final materials = MaterialRepository(rig.db.db);
    final book = await materials.create(title: '概率论教材');
    final notes = await materials.create(title: '课堂讲义');
    final bookPage = await materials.addPage(
      materialId: book,
      pageNo: 7,
      content: '事件的关系',
    );
    final page = await materials.addPage(
      materialId: notes,
      pageNo: 3,
      content: '独立与互斥',
    );
    final id = await rig.questions.create(
      stem: '事件独立吗',
      materialId: book,
      pageNo: 7,
    );
    await rig.db.transactions.run(
      (txn) =>
          links.putLink(txn, 'about', 'question', id, 'material_page', page),
    );
    final stamp = await materials.delete(book);
    final during = await rig.learning.loadQuestion(id);
    expect(during.materialSources.available.single.materialId, notes);
    expect(during.materialSources.hasDeleted, isTrue);
    expect(during.materialSources.hasUnavailable, isFalse);
    expect(await rig.learning.questionsForMaterialPage(bookPage), isEmpty);
    await rig.learning.updateQuestionContent(id, stem: '怎样判断两个事件是否独立？');
    expect(await materials.restore(book, deletionId: stamp), isTrue);
    final linked = await links.relations(rig.db.db, 'question', [id]);
    expect(linked[id]?.materials, unorderedEquals([(book, 7), (notes, 3)]));
    final restored = await rig.learning.loadQuestion(id);
    expect(restored.materialSources.hasDeleted, isFalse);
    expect(
      (await rig.learning.questionsForMaterialPage(bookPage)).single.id,
      id,
    );
    expect(
      restored.materialSources.available.map((s) => s.title),
      unorderedEquals(['概率论教材', '课堂讲义']),
    );
    expect(
      restored.materialSources.available.first.materialId,
      restored.question.materialId,
    );
    expect(
      restored.materialSources.available.first.pageNo,
      restored.question.pageNo,
    );
  });

  test('只有关联到达本机时保留未知，不能认作已删除或用于求助', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final id = await rig.questions.create(stem: '计算余项');
    await rig.db.transactions.run(
      (txn) => links.putLink(
        txn,
        'about',
        'question',
        id,
        'material_page',
        'pending-page',
      ),
    );
    final partial = await rig.learning.loadQuestion(id);
    expect(partial.materialSources.hasUnavailable, isTrue);
    expect(partial.materialSources.hasDeleted, isFalse);
    expect(partial.materialSources.available, isEmpty);
    expect(partial.helpSource.materialId, isNull);
  });

  test('只增删指定出处，撤销时保留后来关联的其他页面、整份材料与标签', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final materials = MaterialRepository(rig.db.db);
    final undo = UndoService(
      receipts: ActionReceiptRepository(rig.db.db),
      transactions: rig.db.transactions,
    );
    final book = await materials.create(title: '概率论教材');
    final pages = [
      for (final n in [1, 2, 3])
        await materials.addPage(materialId: book, pageNo: n, content: '例 $n'),
    ];
    final id = await rig.questions.create(
      stem: '求交集概率',
      materialId: book,
      tags: ['事件'],
    );
    Future<List<QuestionMaterialSource>> sources() async =>
        (await rig.questions.materialSources(id)).available;
    expect((await sources()).single.pageNo, isNull);
    final first = await rig.learning.addQuestionMaterialPage(
      id,
      materialId: book,
      pageNo: 1,
      pageId: pages.first,
    );
    final duplicate = await rig.learning.addQuestionMaterialPage(
      id,
      materialId: book,
      pageNo: 1,
      pageId: pages.first,
    );
    expect(duplicate.changed, isFalse);
    expect(duplicate.receiptId, isNull);
    final before = (await sources()).singleWhere((s) => s.pageNo == 1);
    await rig.learning.addQuestionMaterialPage(
      id,
      materialId: book,
      pageNo: 2,
      pageId: pages[1],
    );
    final removed = await rig.learning.removeQuestionMaterialSource(id, before);
    expect((await sources()).map((s) => s.pageNo), unorderedEquals([2, null]));
    await rig.learning.addQuestionMaterialPage(
      id,
      materialId: book,
      pageNo: 3,
      pageId: pages.last,
    );
    await undo.undoReceipt(removed.receiptId!);
    expect(
      (await sources()).map((s) => s.pageNo),
      unorderedEquals([1, 2, 3, null]),
    );
    expect((await rig.questions.load(id))!.tagNames, ['事件']);
    expect(first.receiptId, isNotNull);
    final whole = (await sources()).singleWhere((s) => s.pageNo == null);
    await rig.learning.removeQuestionMaterialSource(id, whole);
    expect((await sources()).map((s) => s.pageNo), unorderedEquals([1, 2, 3]));
    expect(await materials.byId(book), isNotNull);
  });

  test('已重建、已删除或跨题的出处不沿用旧选择，新增不回落到整份材料', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final materials = MaterialRepository(rig.db.db);
    final book = await materials.create(title: '习题集');
    final page = await materials.addPage(
      materialId: book,
      pageNo: 7,
      content: '原题',
    );
    final id = await rig.questions.create(stem: '求概率');
    final other = await rig.questions.create(stem: '另一题');
    Future<List<QuestionMaterialSource>> sources() async =>
        (await rig.questions.materialSources(id)).available;
    Future<void> add() async {
      await rig.learning.addQuestionMaterialPage(
        id,
        materialId: book,
        pageNo: 7,
        pageId: page,
      );
    }

    await expectLater(
      rig.learning.addQuestionMaterialPage(
        id,
        materialId: book,
        pageNo: 7,
        pageId: 'another-page',
      ),
      throwsA(isA<UserFailure>()),
    );
    expect(await sources(), isEmpty);
    await add();
    final old = (await sources()).single;
    expect(
      (await rig.learning.removeQuestionMaterialSource(other, old)).changed,
      isFalse,
    );
    expect(
      (await rig.learning.removeQuestionMaterialSource(id, old)).changed,
      isTrue,
    );
    await add();
    expect(
      (await rig.learning.removeQuestionMaterialSource(id, old)).changed,
      isFalse,
    );
    final deleted = await materials.delete(book);
    expect(await sources(), isEmpty);
    await expectLater(add(), throwsA(isA<UserFailure>()));
    expect(await materials.restore(book, deletionId: deleted), isTrue);
    final current = (await sources()).single;
    expect(current.pageNo, 7);
    await rig.questions.delete(id);
    await expectLater(add(), throwsA(isA<UserFailure>()));
    await expectLater(
      rig.learning.removeQuestionMaterialSource(id, current),
      throwsA(isA<UserFailure>()),
    );
  });

  test('只编辑参考解法时保留题目的所有常用和非常用标签', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final id = await rig.questions.create(stem: '求条件概率');
    final first = await rig.tasks.createGoal(title: '概率论');
    final second = await rig.tasks.createGoal(title: '考前复习');
    await rig.questions.setTagList(id, [
      Tag(id: first, title: '概率论', isPinned: true),
      Tag(id: second, title: '考前复习', isPinned: true),
      const Tag(id: '', title: '条件概率'),
    ]);
    await rig.learning.updateQuestionContent(id, referenceSolution: '先核对分母。');
    final question = (await rig.questions.load(id))!;
    expect(question.tagNames, unorderedEquals(['概率论', '考前复习', '条件概率']));
  });

  test('编辑题干时内容没变不写回执，只有传了标签才改标签', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final learning = rig.learning;
    final id = await rig.questions.create(
      title: '条件概率',
      stem: '条件概率怎么算',
      referenceSolution: '用 P(AB)/P(B)',
      tags: ['概率'],
    );

    var result = await learning.updateQuestionContent(
      id,
      stem: ' 条件概率怎么算 ',
      referenceSolution: '用 P(AB)/P(B)',
    );
    expect(result.changed, isFalse);
    expect(result.receiptId, isNull);
    expect(result.skippedReason, '题目内容没有变化');

    // 只改题干时不动标签，旧标签在新内容下仍然保留。
    result = await learning.updateQuestionContent(id, stem: '条件概率怎么算：P(A|B)');
    expect(result.changed, isTrue);
    expect(result.receiptId, isNotNull);
    var question = (await rig.questions.load(id))!;
    expect(question.stem, '条件概率怎么算：P(A|B)');
    expect(question.title, '条件概率');
    await learning.updateQuestionContent(id, title: '条件概率的定义');
    expect((await rig.questions.load(id))!.displayTitle, '条件概率的定义');
    expect(question.referenceSolution, '用 P(AB)/P(B)');
    expect(question.tagNames, ['概率']);

    // 显式传入同一组标签也算没有变化，不重复写回执。
    result = await learning.updateQuestionContent(
      id,
      stem: '条件概率怎么算：P(A|B)',
      tagNames: const ['概率'],
    );
    expect(result.changed, isFalse);

    result = await learning.updateQuestionContent(
      id,
      stem: '条件概率怎么算：P(A|B)',
      tagNames: const ['概率', '条件概率'],
    );
    expect(result.changed, isTrue);
    question = (await rig.questions.load(id))!;
    expect(question.tagNames, containsAll(['概率', '条件概率']));

    // 以事务内读到的题图为准。没有题图时不能清空文字。
    await expectLater(
      learning.updateQuestionContent(id, stem: '   '),
      throwsA(isA<UserFailure>()),
    );
  });

  test('题目标签的替换、增删与归属移动各自留下回执', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final learning = rig.learning;
    final goalId = await rig.tasks.createGoal(title: '概率论期末');
    final id = await rig.questions.create(stem: '条件概率怎么算', tags: ['旧标签']);

    final replaced = await learning.setQuestionTagList(id, const [
      Tag(id: '', title: '甲'),
      Tag(id: '', title: '乙'),
      Tag(id: '', title: '丙'),
    ]);
    expect(replaced.receiptId, isNotNull);
    expect(
      (await _receipt(rig.db, replaced.receiptId!))['summary'],
      '更新题目标签（甲、乙 等 3 个）',
    );
    expect((await rig.questions.load(id))!.tagNames, hasLength(3));

    final added = await learning.addQuestionTag(
      id,
      const Tag(id: '', title: '丁'),
    );
    expect(added.receiptId, isNotNull);
    expect((await _receipt(rig.db, added.receiptId!))['summary'], '给题目加标签：丁');
    var question = (await rig.questions.load(id))!;
    expect(question.tagNames, hasLength(4));

    final removed = await learning.removeQuestionTag(
      id,
      question.tags.singleWhere((tag) => tag.title == '甲').id,
    );
    expect(removed.receiptId, isNotNull);
    expect((await _receipt(rig.db, removed.receiptId!))['summary'], '移除题目标签');
    question = (await rig.questions.load(id))!;
    expect(question.tagNames, isNot(contains('甲')));
    expect(question.tagNames, hasLength(3));

    var moved = await learning.setQuestionGoal(id, goalId);
    expect(moved.changed, isTrue);
    expect((await _receipt(rig.db, moved.receiptId!))['summary'], '移动题目到标签');
    expect((await rig.questions.load(id))!.goalId, goalId);

    // 已经在这个标签里的题不重复写回执。
    moved = await learning.setQuestionGoal(id, goalId);
    expect(moved.changed, isFalse);
    expect(moved.skippedReason, '这道题已经在这个标签里');

    await expectLater(
      learning.setQuestionGoal(id, 'goal-404'),
      throwsA(isA<UserFailure>()),
    );
    final cleared = await learning.setQuestionGoal(id, null);
    expect(cleared.changed, isTrue);
    expect((await _receipt(rig.db, cleared.receiptId!))['summary'], '移出标签');
    expect((await rig.questions.load(id))!.goalId, isNull);
  });

  test('按名称整组写题目标签，题目不在时拒绝', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final id = await rig.questions.create(stem: '条件概率怎么算');

    await rig.learning.setQuestionTags(id, ['概率', '条件概率']);
    expect((await rig.questions.load(id))!.tagNames, hasLength(2));

    await expectLater(
      rig.learning.setQuestionTags('question-404', ['概率']),
      throwsA(isA<UserFailure>()),
    );
  });

  test('采用批改建议标签三个以上时摘要写“等 N 个”，处理过后不再重复写入', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final learning = rig.learning;
    final questionId = await rig.questions.create(stem: '需要建议标签的题');
    final attempt = await learning.openAttempt(questionId);
    const tags = ['甲', '乙', '丙'];
    await learning.attempts.setModelAssessment(
      attempt.id,
      result: AttemptModelResult.correct,
      suggestedTags: tags,
    );
    final conversationId = await rig.conversations.create(
      title: '批改线程',
      attemptId: attempt.id,
    );
    final message = await rig.conversations.append(
      conversationId,
      role: MessageRole.assistant,
      content: '批改结论如下。',
      payload: const ChatMessagePayload().addTagProposal(
        id: attempt.id,
        tags: tags,
      ),
    );

    final result = await learning.acceptSuggestedTags(
      questionId: questionId,
      messageId: message.id,
      proposalId: attempt.id,
      tags: tags,
    );
    expect(result.receiptId, isNotNull);
    expect(
      (await _receipt(rig.db, result.receiptId!))['summary'],
      '采用建议标签（甲、乙 等 3 个）',
    );
    final question = (await rig.questions.load(questionId))!;
    expect(question.tagNames, containsAll(['甲', '乙', '丙']));
    final saved = (await rig.conversations.messageById(message.id))!;
    final proposal = saved.payload!.tagProposals.single;
    expect(proposal.status, 'accepted');
    expect(proposal.receiptId, result.receiptId);

    // 提案编号对不上时不写标签，也不留回执。
    await expectLater(
      learning.acceptSuggestedTags(
        questionId: questionId,
        messageId: message.id,
        proposalId: 'proposal-404',
        tags: const ['丁'],
      ),
      throwsA(isA<UserFailure>()),
    );
    await expectLater(
      learning.dismissSuggestedTags(
        messageId: message.id,
        proposalId: 'proposal-404',
      ),
      throwsA(isA<UserFailure>()),
    );
    expect((await rig.questions.load(questionId))!.tagNames, hasLength(3));
  });
}
