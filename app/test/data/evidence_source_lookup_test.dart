import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/evidence_id.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/rules/embedding.dart';

import '../support/test_db.dart';

/// 四类来源各一条：材料页、讨论消息、独立题目与已提交作答。
class _Corpus {
  const _Corpus({
    required this.materialId,
    required this.conversationId,
    required this.messageId,
    required this.questionId,
    required this.attemptId,
  });

  final String materialId;
  final String conversationId;
  final String messageId;
  final String questionId;
  final String attemptId;
}

Future<_Corpus> _seed(RawDatabase db) async {
  final materials = MaterialRepository(db);
  final conversations = ConversationRepository(db);
  final questions = QuestionRepository(db);
  final attempts = AttemptRepository(db);
  final materialId = await materials.create(
    title: '热力学讲义',
    kind: MaterialSourceKind.pdf,
  );
  await materials.addPage(
    materialId: materialId,
    pageNo: 1,
    content: '熵是状态函数，孤立系统的熵不会减少。',
  );
  final conversationId = await conversations.create(title: '熵与时间');
  final message = await conversations.append(
    conversationId,
    role: MessageRole.user,
    content: '熵增与时间箭头有什么关系？',
  );
  final questionId = await questions.create(stem: '熵的本质是什么？');
  final attempt = await attempts.ensureOpen(questionId);
  await attempts.submit(attempt.id, answerText: '熵是状态函数。', isCorrect: true);
  return _Corpus(
    materialId: materialId,
    conversationId: conversationId,
    messageId: message.id,
    questionId: questionId,
    attemptId: attempt.id,
  );
}

/// 命中条数按四类错开的语料：材料页 4、消息 3、题目 2、作答 7。
///
/// 条数刻意不等，这样按批读时某几类会在不同的批次里先读完，续读位置才需要
/// 沿用上一批的游标而不是重新从头上读。
Future<void> _seedWideCorpus(RawDatabase db) async {
  final materials = MaterialRepository(db);
  final conversations = ConversationRepository(db);
  final questions = QuestionRepository(db);
  final attempts = AttemptRepository(db);

  final materialId = await materials.create(title: '统计物理讲义');
  for (var pageNo = 1; pageNo <= 4; pageNo++) {
    await materials.addPage(
      materialId: materialId,
      pageNo: pageNo,
      content: '熵的第 $pageNo 页。',
    );
  }
  final conversationId = await conversations.create(title: '熵的讨论');
  for (var index = 0; index < 3; index++) {
    await conversations.append(
      conversationId,
      role: MessageRole.user,
      content: '熵的消息 $index',
    );
  }
  final firstQuestion = await questions.create(stem: '第一题：熵是什么？');
  final secondQuestion = await questions.create(stem: '第二题：熵增是什么？');
  for (var index = 0; index < 4; index++) {
    final attempt = await attempts.ensureOpen(firstQuestion);
    await attempts.submit(
      attempt.id,
      answerText: '熵的作答 $index',
      isCorrect: true,
    );
  }
  for (var index = 0; index < 3; index++) {
    final attempt = await attempts.ensureOpen(secondQuestion);
    await attempts.submit(
      attempt.id,
      answerText: '熵的复述 $index',
      isCorrect: false,
    );
  }
}

/// 按批读完全部候选，返回每一批的命中和这一批之后的游标。
Future<({List<List<EvidenceHit>> batches, List<SearchCursor> cursors})>
_pageThrough(
  EvidenceRepository repository, {
  required EvidenceScope scope,
  required int batchSize,
}) async {
  final batches = <List<EvidenceHit>>[];
  final cursors = <SearchCursor>[];
  SearchCursor? cursor;
  do {
    final page = await repository.searchBatch(
      '熵',
      scope: scope,
      batchSize: batchSize,
      after: cursor,
    );
    batches.add(page.hits);
    if (page.hasMore) cursors.add(page.cursor!);
    cursor = page.hasMore ? page.cursor : null;
  } while (cursor != null);
  return (batches: batches, cursors: cursors);
}

void main() {
  test('分批读到游标为空才停，各批合起来正好是全部命中', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seedWideCorpus(db);
    final repository = EvidenceRepository(db);
    const scope = EvidenceScope.userAll();
    final everything = await repository.literal(
      '熵',
      scope: scope,
      limitPerKind: 100,
    );
    expect(everything, hasLength(16));

    final all = await repository.allLiteral('熵', scope: scope, batchSize: 2);
    expect(all, hasLength(everything.length));
    expect(
      all.map((hit) => hit.identity).toSet(),
      everything.map((hit) => hit.identity).toSet(),
    );
    expect(
      all.map((hit) => hit.identity).toSet(),
      hasLength(all.length),
      reason: '续读位置准确时同一条来源不会被读两次',
    );
  });

  test('某一类这一批没有记录时沿用上一批的游标位置', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seedWideCorpus(db);
    final repository = EvidenceRepository(db);
    const scope = EvidenceScope.userAll();

    final paged = await _pageThrough(repository, scope: scope, batchSize: 2);
    expect(paged.batches, hasLength(4));
    expect(paged.cursors, hasLength(3));
    final first = paged.cursors[0];
    final second = paged.cursors[1];
    final third = paged.cursors[2];
    expect(first.materialPage, isNotNull);
    expect(first.messageId, isNotNull);
    expect(first.questionId, isNotNull);
    expect(first.answer, isNotNull);

    // 第一批之后题目已经读完：这一批不再返回题目，位置停在第一批的题目上。
    expect(second.questionId, first.questionId);
    expect(second.materialPage, isNot(first.materialPage));
    // 第三批材料页与消息都读完了：两者的位置留在上一批，作答继续往后读。
    expect(third.materialPage, second.materialPage);
    expect(
      third.messageId,
      second.messageId,
      reason: '消息在上一批读完，这一批不再返回消息时沿用上一批的位置',
    );
    expect(third.answer, isNot(second.answer), reason: '作答还有候选时游标要继续往后走');

    final hits = paged.batches.expand((batch) => batch).toList();
    expect(
      hits.where((hit) => hit.kind == EvidenceKind.materialPage),
      hasLength(4),
    );
    expect(hits.where((hit) => hit.kind == EvidenceKind.message), hasLength(3));
    expect(
      hits.where((hit) => hit.kind == EvidenceKind.question),
      hasLength(2),
    );
    expect(hits.where((hit) => hit.kind == EvidenceKind.answer), hasLength(7));
  });

  test('作答读完以后游标保留作答位置，材料页继续读到读完为止', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final materials = MaterialRepository(db);
    final questions = QuestionRepository(db);
    final attempts = AttemptRepository(db);
    final materialId = await materials.create(title: '长讲义');
    for (var pageNo = 1; pageNo <= 8; pageNo++) {
      await materials.addPage(
        materialId: materialId,
        pageNo: pageNo,
        content: '熵的第 $pageNo 页。',
      );
    }
    final questionId = await questions.create(stem: '应用题');
    final attempt = await attempts.ensureOpen(questionId);
    await attempts.submit(attempt.id, answerText: '熵的应用题作答', isCorrect: true);

    final repository = EvidenceRepository(db);
    final paged = await _pageThrough(
      repository,
      scope: const EvidenceScope.userAll(),
      batchSize: 2,
    );
    expect(paged.cursors, hasLength(3));
    expect(paged.cursors[0].answer, isNotNull);
    for (final cursor in paged.cursors.skip(1)) {
      expect(
        cursor.answer,
        paged.cursors[0].answer,
        reason: '这一批没有作答记录时沿用上一批的作答位置',
      );
    }
    final hits = paged.batches.expand((batch) => batch).toList();
    expect(hits, hasLength(9));
    expect(hits.where((hit) => hit.kind == EvidenceKind.answer), hasLength(1));
  });

  test('按来源标识读回当前记录：题目与作答都能取到摘录', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final repository = EvidenceRepository(db);

    final question = await repository.currentByIdentity(
      EvidenceId.question(corpus.questionId).value,
    );
    expect(question?.kind, EvidenceKind.question);
    expect(question?.title, '熵的本质是什么？');
    expect(question?.snippet, isNotEmpty);
    expect(question?.location.questionId, corpus.questionId);

    final answer = await repository.currentByIdentity(
      EvidenceId.attempt(corpus.attemptId).value,
    );
    expect(answer?.kind, EvidenceKind.answer);
    expect(answer?.text, '熵是状态函数。');
    expect(answer?.snippet, isNotEmpty);

    expect(
      await repository.currentByIdentity(
        EvidenceId.conversation(corpus.conversationId).value,
      ),
      isNull,
      reason: '讨论不是证据来源，按标识读回为空',
    );
    expect(await repository.currentByIdentity('nonsense'), isNull);
    expect(await repository.currentByIdentity('question/'), isNull);
  });

  test('语义来源列表可按上限截断，读回的定位与正文和业务库一致', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final repository = EvidenceRepository(db);

    final all = await repository.semanticSources();
    expect(all.map((source) => source.locator.kind).toSet(), {
      'material_page',
      'question',
      'message',
      'answer',
    });
    expect(all, hasLength(4));

    final limited = await repository.semanticSources(limit: 2);
    expect(limited, hasLength(2));
    expect(
      limited.map((source) => source.locator.sourceKey),
      all.take(2).map((source) => source.locator.sourceKey),
    );
    expect(
      await repository.semanticSources(limit: 100),
      hasLength(all.length),
      reason: '上限大于来源总数时不截断',
    );

    final pageLocator = SemanticLocator(
      kind: 'material_page',
      sourceKey: EvidenceId.materialPage(corpus.materialId, 1).value,
      materialId: corpus.materialId,
      pageNo: 1,
    );
    final page = await repository.semanticSource(pageLocator);
    expect(page?.content, '熵是状态函数，孤立系统的熵不会减少。');
    expect(page?.locator.sourceKey, pageLocator.sourceKey);

    final question = await repository.semanticSource(
      SemanticLocator(
        kind: 'question',
        sourceKey: EvidenceId.question(corpus.questionId).value,
        questionId: corpus.questionId,
      ),
    );
    expect(question?.content, '熵的本质是什么？');

    final message = await repository.semanticSource(
      SemanticLocator(
        kind: 'message',
        sourceKey: EvidenceId.message(corpus.messageId).value,
        messageId: corpus.messageId,
      ),
    );
    expect(message?.content, '熵增与时间箭头有什么关系？');

    // 定位缺主键、来源已删除或表不在来源集合里时都返回空。
    expect(
      await repository.semanticSource(
        const SemanticLocator(
          kind: 'material_page',
          sourceKey: 'material_page/missing',
        ),
      ),
      isNull,
    );
    expect(
      await repository.semanticSource(
        SemanticLocator(
          kind: 'question',
          sourceKey: EvidenceId.question(corpus.questionId).value,
        ),
      ),
      isNull,
      reason: '定位里没有题目主键时放弃读取',
    );
    expect(
      await repository.semanticSource(
        SemanticLocator(
          kind: 'message',
          sourceKey: EvidenceId.message(corpus.messageId).value,
        ),
      ),
      isNull,
      reason: '定位里没有消息主键时放弃读取',
    );
    expect(
      await repository.semanticSource(
        const SemanticLocator(kind: 'memory', sourceKey: 'memory:1'),
      ),
      isNull,
    );
  });

  test('按主键读回一条题目来源，行不在或正文为空时返回空', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final repository = EvidenceRepository(db);

    final source = await repository.semanticSourceOfRow(
      'question',
      corpus.questionId,
    );
    expect(source?.locator.questionId, corpus.questionId);
    expect(
      source?.locator.sourceKey,
      EvidenceId.question(corpus.questionId).value,
    );
    expect(source?.content, '熵的本质是什么？');

    expect(await repository.semanticSourceOfRow('question', 'missing'), isNull);
    expect(await repository.semanticSourceOfRow('setting', 'any'), isNull);
  });

  test('删除前的整行能还原来源定位，缺字段时放弃', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final repository = EvidenceRepository(db);

    final page = repository.semanticLocatorOfRemovedRow('material_page', {
      'id': 'page-1',
      'material_id': 'material-1',
      'page_no': 3,
    });
    expect(page?.sourceKey, EvidenceId.page('page-1').value);
    expect(page?.materialId, 'material-1');
    expect(page?.pageNo, 3);
    // 整行里没有页主键时按材料编号与页码重算，与写入时用的是同一个算法。
    final recomputed = repository.semanticLocatorOfRemovedRow('material_page', {
      'material_id': 'material-1',
      'page_no': 3,
    });
    expect(
      recomputed?.sourceKey,
      EvidenceId.materialPage('material-1', 3).value,
    );
    expect(
      repository.semanticLocatorOfRemovedRow('material_page', const {}),
      isNull,
    );
    expect(
      repository.semanticLocatorOfRemovedRow('material_page', {
        'material_id': '',
        'page_no': 3,
      }),
      isNull,
    );

    final question = repository.semanticLocatorOfRemovedRow('question', {
      'id': 'question-1',
      'origin_link': 'zhixin://conversation/conversation-1#message-1',
      'material_id': 'material-1',
      'page_no': 2,
    });
    expect(question?.questionId, 'question-1');
    expect(question?.conversationId, 'conversation-1');
    expect(question?.materialId, 'material-1');
    expect(question?.pageNo, 2);
    final fallback = repository.semanticLocatorOfRemovedRow('question', {
      'id': 'question-2',
      'conversation_id': 'conversation-2',
    });
    expect(fallback?.conversationId, 'conversation-2');
    expect(
      repository.semanticLocatorOfRemovedRow('question', {'id': ''}),
      isNull,
    );

    expect(
      repository.semanticLocatorOfRemovedRow('message', {
        'id': 'message-1',
        'content': '   ',
      }),
      isNull,
      reason: '正文为空的消息不进索引',
    );
    final message = repository.semanticLocatorOfRemovedRow('message', {
      'id': 'message-1',
      'content': '熵增与时间箭头。',
      'conversation_id': 'conversation-1',
    });
    expect(message?.messageId, 'message-1');
    expect(message?.conversationId, 'conversation-1');

    final attempt = repository.semanticLocatorOfRemovedRow('attempt', {
      'id': 'attempt-1',
      'question_id': 'question-1',
    });
    expect(attempt?.attemptId, 'attempt-1');
    expect(attempt?.questionId, 'question-1');
    expect(
      repository.semanticLocatorOfRemovedRow('attempt', {'id': ''}),
      isNull,
    );
    expect(
      repository.semanticLocatorOfRemovedRow('setting', {'id': 'setting-1'}),
      isNull,
    );
  });

  test('题干为空只有图片或参考解法的题目按兜底标题显示', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final questions = QuestionRepository(db);
    final imageQuestion = await questions.create(
      stem: '   ',
      imageHashes: ['c' * 64],
      referenceSolution: '熵增的图片推导',
    );
    final plainQuestion = await questions.create(
      stem: '  ',
      referenceSolution: '熵的另一种说法',
    );
    final repository = EvidenceRepository(db);
    final hits = await repository.literal(
      '熵',
      scope: const EvidenceScope.userAll(),
      limitPerKind: 100,
    );
    String titleOf(String questionId) => hits
        .firstWhere(
          (hit) => hit.identity == EvidenceId.question(questionId).value,
        )
        .title;
    expect(titleOf(imageQuestion), '图片题目');
    expect(titleOf(plainQuestion), '未命名题目');
  });
}
