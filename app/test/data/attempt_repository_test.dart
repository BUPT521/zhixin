import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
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
    final questions = QuestionRepository(db);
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

    await attempts.markUsedHint(first.id);
    var stored = await attempts.forQuestion(questionId);
    expect(stored.single.usedHint, isTrue);

    await attempts.submit(first.id, answerText: '用夹逼准则', isCorrect: true);
    expect(await attempts.openFor(questionId), isNull);
    final latestFirst = (await attempts.latestSubmitted(questionId))!;
    expect(latestFirst.id, first.id);
    expect(latestFirst.submitted, isTrue);
    expect(latestFirst.isCorrect, isTrue);
    expect(latestFirst.answerText, '用夹逼准则');

    final second = await attempts.ensureOpen(questionId);
    expect(second.id, isNot(first.id));
    expect(second.submitted, isFalse);
    await attempts.submit(second.id, answerText: '写不出步骤', isCorrect: false);

    stored = await attempts.forQuestion(questionId);
    expect(stored, hasLength(2));
    expect((await attempts.latestSubmitted(questionId))!.isCorrect, isFalse);
  });

  test('模型批改与用户提交的对错分别写入各自字段', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final questions = QuestionRepository(db);
    final attempts = AttemptRepository(db);
    final questionId = await _createQuestion(questions, attempts, stem: '求导数');
    final attempt = await attempts.ensureOpen(questionId);
    await attempts.saveDraft(attempt.id, draftText: '我的推导');

    await attempts.setModelAssessment(
      attempt.id,
      result: AttemptModelResult.partial,
      modelBasis: '链式法则少乘了内层导数',
      feedback: '链式求导漏项',
    );
    var current = (await attempts.byId(attempt.id))!;
    expect(current.modelResult, AttemptModelResult.partial);
    expect(current.modelBasis, '链式法则少乘了内层导数');
    expect(current.feedback, '链式求导漏项');
    expect(current.isCorrect, isNull, reason: '模型批改不覆盖用户判断');

    await attempts.submit(attempt.id, answerText: '我的推导', isCorrect: false);
    current = (await attempts.byId(attempt.id))!;
    expect(current.isCorrect, isFalse);
    expect(current.modelResult, AttemptModelResult.partial);
    expect(current.feedback, '链式求导漏项');
  });

  test('旧版两栏合并与图片规范化保留批改，图片更换后不再沿用', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final attempts = AttemptRepository(db);
    final id = await QuestionRepository(db).create(stem: '图文订正');
    final first = 'a' * 64, second = 'b' * 64;
    final draft = await attempts.ensureOpen(
      id,
      draftText: '第一步',
      approach: '第二步',
      imageHashes: [first, second],
    );
    await attempts.markUsedHint(draft.id);
    await db.execute('UPDATE attempt SET grading_json = ? WHERE id = ?', [
      '{"extension":{"version":2}}',
      draft.id,
    ]);
    await attempts.setModelAssessment(
      draft.id,
      result: AttemptModelResult.wrong,
      firstErrorPoint: '第二步',
      feedback: '旧图片中的符号错误',
      suggestedTags: ['符号'],
      suggestedMastery: QuestionMastery.vague,
    );
    await attempts.saveDraft(
      draft.id,
      draftText: ' 第一步\n第二步 ',
      imageHashes: [first, first, second],
    );
    final same = (await attempts.byId(draft.id))!;
    expect(same.modelResult, AttemptModelResult.wrong);
    expect(same.feedback, '旧图片中的符号错误');
    expect(same.grading!.suggestedTags, ['符号']);
    await attempts.saveDraft(
      draft.id,
      draftText: same.answerText,
      imageHashes: [second, first],
    );
    final changed = (await attempts.byId(draft.id))!;
    expect(changed.imageHashes, [second, first]);
    expect(changed.feedback, isEmpty);
    expect(changed.usedHint, isTrue);
    expect(changed.grading!.toJson(), {
      'extension': {'version': 2},
    });
  });

  test('保存草稿写入内容并可清空', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final questions = QuestionRepository(db);
    final attempts = AttemptRepository(db);
    final questionId = await _createQuestion(questions, attempts, stem: '写出推导');
    final attempt = await attempts.ensureOpen(questionId);

    await attempts.saveDraft(attempt.id, draftText: '先写两步', approach: '注意放缩方向');

    var stored = (await attempts.byId(attempt.id))!;
    expect(stored.submitted, isFalse);
    expect(stored.answerText, '先写两步');
    expect(stored.approach, '注意放缩方向');

    await attempts.saveDraft(attempt.id, draftText: '');
    stored = (await attempts.byId(attempt.id))!;
    expect(stored.answerText, isEmpty);
    expect(stored.approach, isEmpty);
    expect(stored.submitted, isFalse);
  });

  test('题干与图片哈希按题读取，并发开始作答只留下一条草稿', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final goalId = await tasks.createGoal(title: '数学分析');
    final questions = QuestionRepository(db);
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

  test('整页题目的最近作答与草稿按主键批量取回，标签随题读写', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final questions = QuestionRepository(db);
    final attempts = AttemptRepository(db);

    final retried = await _createQuestion(questions, attempts, stem: '甲');
    final drafting = await _createQuestion(questions, attempts, stem: '乙');
    final untouched = await questions.create(stem: '丙');
    final ids = [retried, drafting, untouched];

    final first = await attempts.ensureOpen(retried);
    await attempts.submit(first.id, answerText: '第一轮答案', isCorrect: false);
    final second = await attempts.ensureOpen(retried);
    await attempts.saveDraft(second.id, draftText: '第二轮草稿');
    final draft = await attempts.ensureOpen(drafting);
    await attempts.saveDraft(draft.id, draftText: '乙还没交');

    await questions.setTags(retried, ['极限', '数列']);
    await questions.setTags(drafting, ['导数']);

    final latest = await attempts.latestSubmittedByQuestion(ids);
    expect(latest.keys, [retried], reason: '没有已提交作答的题目不应出现在结果里');
    expect(latest[retried]!.answerText, '第一轮答案');

    final open = await attempts.openByQuestion(ids);
    expect(open[retried]!.answerText, '第二轮草稿');
    expect(open[drafting]!.answerText, '乙还没交');
    expect(open.containsKey(untouched), isFalse);

    expect((await questions.byId(retried))!.tagNames, [
      '数列',
      '极限',
    ], reason: '标签随题目行读写，写入时去空白、去重并按字典序存放');
    expect((await questions.byId(drafting))!.tagNames, ['导数']);
    expect(await questions.tagsFor(untouched), isEmpty);

    expect(await attempts.latestSubmittedByQuestion(const []), isEmpty);
    expect(await attempts.openByQuestion(const []), isEmpty);
  });

  test('草稿与提交都保存作答图片，读回按内容哈希去重并保持顺序', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final questions = QuestionRepository(db);
    final attempts = AttemptRepository(db);
    final questionId = await _createQuestion(questions, attempts, stem: '拍照作答');
    final attempt = await attempts.ensureOpen(questionId);

    final first = 'a' * 64;
    final second = 'b' * 64;
    await attempts.saveDraft(
      attempt.id,
      draftText: '先写两步',
      imageHashes: [first, second, first],
    );
    var stored = (await attempts.byId(attempt.id))!;
    expect(stored.imageHashes, [first, second]);

    await attempts.submit(
      attempt.id,
      answerText: '最终答案',
      imageHashes: [second],
      isCorrect: true,
    );
    stored = (await attempts.byId(attempt.id))!;
    expect(stored.submitted, isTrue);
    expect(stored.imageHashes, [second]);
  });
}
