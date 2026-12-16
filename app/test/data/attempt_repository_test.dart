import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/knowledge_tag_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/question.dart';

import '../support/test_db.dart';

Future<String> _createQuestion(
  QuestionRepository questions,
  AttemptRepository attempts, {
  String stem = '',
  List<String> imageHashes = const [],
  String? goalId,
}) async {
  final id = await questions.create(
    stem: stem,
    imageHashes: imageHashes,
    goalId: goalId,
  );
  await attempts.ensureOpen(id);
  return id;
}

void main() {
  test('作答记录按题目聚合：区分未提交草稿与最近一次已提交结果', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final questions = QuestionRepository(db, tags: KnowledgeTagRepository(db));
    final attempts = AttemptRepository(db);
    final questionId = await _createQuestion(
      questions,
      attempts,
      stem: '证明数列极限',
    );

    final first = await attempts.ensureOpen(questionId);
    expect(first.submitted, isFalse);
    expect((await attempts.openFor(questionId))?.id, first.id);
    expect(await attempts.latestSubmitted(questionId), isNull);

    await attempts.raiseHintLevel(first.id, 2);
    var stored = await attempts.forQuestion(questionId);
    expect(stored.single.maxHintLevel, 2);

    await attempts.submit(
      first.id,
      answerText: '用夹逼准则',
      isCorrect: true,
      userBasis: '两端极限相等',
    );
    expect(await attempts.openFor(questionId), isNull);
    final latestFirst = (await attempts.latestSubmitted(questionId))!;
    expect(latestFirst.id, first.id);
    expect(latestFirst.submitted, isTrue);
    expect(latestFirst.isCorrect, isTrue);
    expect(latestFirst.answerText, '用夹逼准则');

    final second = await attempts.ensureOpen(
      questionId,
      redoOfAttemptId: first.id,
    );
    expect(second.id, isNot(first.id));
    expect(second.redoOfAttemptId, first.id);
    await attempts.submit(second.id, answerText: '写不出步骤', isCorrect: false);

    stored = await attempts.forQuestion(questionId);
    expect(stored, hasLength(2));
    expect((await attempts.latestSubmitted(questionId))!.isCorrect, isFalse);
  });

  test('模型批改与用户自评分别写入各自字段', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final questions = QuestionRepository(db, tags: KnowledgeTagRepository(db));
    final attempts = AttemptRepository(db);
    final questionId = await _createQuestion(questions, attempts, stem: '求导数');
    final attempt = await attempts.ensureOpen(questionId);

    await attempts.setModelAssessment(
      attempt.id,
      result: AttemptModelResult.partial,
      modelBasis: '链式法则少乘了内层导数',
      feedback: '链式求导漏项',
    );
    var current = (await attempts.byId(attempt.id))!;
    expect(current.modelResult, AttemptModelResult.partial);
    expect(current.modelBasis, '链式法则少乘了内层导数');
    expect(current.isCorrect, isNull, reason: '未指定 isCorrect 时不覆盖用户判断');

    await attempts.setUserJudgment(
      attempt.id,
      isCorrect: false,
      userBasis: '自己核对确实漏掉常数项导数',
      feedback: '重做一遍复合函数求导',
    );
    current = (await attempts.byId(attempt.id))!;
    expect(current.isCorrect, isFalse);
    expect(current.userBasis, '自己核对确实漏掉常数项导数');
    expect(current.feedback, '重做一遍复合函数求导');
  });

  test('保存草稿写入内容并可清空', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final questions = QuestionRepository(db, tags: KnowledgeTagRepository(db));
    final attempts = AttemptRepository(db);
    final questionId = await _createQuestion(questions, attempts, stem: '写出推导');
    final attempt = await attempts.ensureOpen(questionId);

    await attempts.saveDraft(
      attempt.id,
      draftText: '先写两步',
      solutionNote: '注意放缩方向',
    );

    var stored = (await attempts.byId(attempt.id))!;
    expect(stored.submitted, isFalse);
    expect(stored.draftText, '先写两步');
    expect(stored.solutionNote, '注意放缩方向');

    await attempts.saveDraft(attempt.id, draftText: '');
    stored = (await attempts.byId(attempt.id))!;
    expect(stored.draftText, isEmpty);
    expect(stored.solutionNote, isEmpty);
    expect(stored.submitted, isFalse);
  });

  test('题干与图片哈希按题读取，并发开始作答只留下一条草稿', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final goalId = await tasks.createGoal(title: '数学分析');
    final questions = QuestionRepository(db, tags: KnowledgeTagRepository(db));
    final attempts = AttemptRepository(db);

    final hash = 'b' * 64;
    final photoId = await questions.create(goalId: goalId, imageHashes: [hash]);
    final photo = (await questions.byId(photoId))!;
    expect(photo.stem, isEmpty);
    expect(photo.imageHashes, [hash]);
    expect(photo.goalId, goalId);

    final started = await Future.wait([
      attempts.ensureOpen(photoId),
      attempts.ensureOpen(photoId),
      attempts.ensureOpen(photoId),
    ]);
    expect(started.map((attempt) => attempt.id).toSet(), hasLength(1));
    expect(await attempts.forQuestion(photoId), hasLength(1));
  });

  test('整页题目的最近作答、草稿与标签按主键批量取回', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tags = KnowledgeTagRepository(db);
    final questions = QuestionRepository(db, tags: tags);
    final attempts = AttemptRepository(db);

    final retried = await _createQuestion(questions, attempts, stem: '甲');
    final drafting = await _createQuestion(questions, attempts, stem: '乙');
    final untouched = await questions.create(stem: '丙');
    final ids = [retried, drafting, untouched];

    final first = await attempts.ensureOpen(retried);
    await attempts.submit(first.id, answerText: '第一轮答案', isCorrect: false);
    final second = await attempts.ensureOpen(
      retried,
      redoOfAttemptId: first.id,
    );
    await attempts.saveDraft(second.id, draftText: '第二轮草稿');
    final draft = await attempts.ensureOpen(drafting);
    await attempts.saveDraft(draft.id, draftText: '乙还没交');

    await questions.setTags(retried, ['极限', '数列']);
    await questions.setTags(drafting, ['导数']);

    final latest = await attempts.latestSubmittedByQuestion(ids);
    expect(latest.keys, [retried], reason: '没有已提交作答的题目不应出现在结果里');
    expect(latest[retried]!.answerText, '第一轮答案');

    final open = await attempts.openByQuestion(ids);
    expect(open[retried]!.draftText, '第二轮草稿');
    expect(open[drafting]!.draftText, '乙还没交');
    expect(open.containsKey(untouched), isFalse);

    final grouped = await tags.byQuestion(ids);
    expect(grouped.keys.toSet(), {retried, drafting});
    expect(
      [for (final tag in grouped[retried]!) tag.id],
      [for (final tag in await tags.forQuestion(retried)) tag.id],
      reason: '批量读取的标签顺序要与单题查询一致',
    );
    expect(grouped[drafting]!.single.name, '导数');

    expect(await attempts.latestSubmittedByQuestion(const []), isEmpty);
    expect(await attempts.openByQuestion(const []), isEmpty);
    expect(await tags.byQuestion(const []), isEmpty);
  });
}
