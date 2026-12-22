import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/domain/rules/mastery_rules.dart';

import '../support/test_db.dart';

void main() {
  test('统计窗口只收未删除的已提交作答，起点包含、终点不包含', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final questions = QuestionRepository(db);
    final attempts = AttemptRepository(db);
    final questionId = await questions.create(stem: '积分换元');
    final first = await attempts.ensureOpen(questionId);
    await attempts.submit(first.id, answerText: '第一次', isCorrect: true);
    final second = await attempts.ensureOpen(questionId);
    await attempts.submit(second.id, answerText: '第二次', isCorrect: false);
    // 草稿行也在 attempt 表里，但没有提交时间，不能进统计。
    final draft = await attempts.ensureOpen(questionId);
    await attempts.saveDraft(draft.id, draftText: '还没交');

    final rows = await attempts.forQuestion(questionId);
    final firstAt = rows.firstWhere((row) => row.id == first.id).submittedAt!;
    final secondAt = rows.firstWhere((row) => row.id == second.id).submittedAt!;
    expect(firstAt.isBefore(secondAt), isTrue);

    final whole = await attempts.submittedBetween(
      firstAt,
      secondAt.add(const Duration(milliseconds: 1)),
    );
    expect(whole.map((row) => row.id), unorderedEquals([first.id, second.id]));

    final beforeEnd = await attempts.submittedBetween(firstAt, secondAt);
    expect(beforeEnd.map((row) => row.id), [
      first.id,
    ], reason: '与终点同一毫秒提交的作答不算进这一段');

    expect(
      await attempts.submittedBetween(
        firstAt.subtract(const Duration(days: 1)),
        firstAt,
      ),
      isEmpty,
      reason: '窗口起点之前的作答不计入',
    );
  });

  test('删除的作答不进统计与最近一次已提交，恢复后重新可见', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final questions = QuestionRepository(db);
    final attempts = AttemptRepository(db);
    final questionId = await questions.create(stem: '求导');
    final first = await attempts.ensureOpen(questionId);
    await attempts.submit(first.id, answerText: '第一轮', isCorrect: false);
    final second = await attempts.ensureOpen(questionId);
    await attempts.submit(second.id, answerText: '第二轮', isCorrect: true);

    final rows = await attempts.forQuestion(questionId);
    final firstAt = rows.firstWhere((row) => row.id == first.id).submittedAt!;
    final secondAt = rows.firstWhere((row) => row.id == second.id).submittedAt!;
    final windowEnd = secondAt.add(const Duration(milliseconds: 1));

    await attempts.delete(second.id);
    expect(await attempts.byId(second.id), isNull);
    expect((await attempts.latestSubmitted(questionId))!.id, first.id);
    expect((await attempts.forQuestion(questionId)).map((row) => row.id), [
      first.id,
    ]);
    expect(
      (await attempts.submittedBetween(
        firstAt,
        windowEnd,
      )).map((row) => row.id),
      [first.id],
    );

    await attempts.restore(second.id);
    expect((await attempts.byId(second.id))!.id, second.id);
    expect(
      (await attempts.latestSubmitted(questionId))!.id,
      second.id,
      reason: '恢复之后按提交时间重新排到最新一次',
    );
    expect(
      (await attempts.submittedBetween(
        firstAt,
        windowEnd,
      )).map((row) => row.id),
      unorderedEquals([first.id, second.id]),
    );
  });

  test('到期数量只数到点且未掌握的题目，已掌握与不设日期的都不算', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final questions = QuestionRepository(db);
    final now = DateTime.utc(2026, 12, 20, 12);
    final due = await questions.create(
      stem: '该复习了',
      mastery: QuestionMastery.vague,
      intervalDays: 6,
      nextReviewAt: now.subtract(const Duration(hours: 2)),
    );
    await questions.create(
      stem: '还没到期',
      intervalDays: 1,
      nextReviewAt: now.add(const Duration(hours: 2)),
    );
    await questions.create(stem: '已经掌握', mastery: QuestionMastery.mastered);
    await questions.create(stem: '不设日期');
    final removed = await questions.create(
      stem: '删掉的题',
      mastery: QuestionMastery.unmastered,
      nextReviewAt: now.subtract(const Duration(days: 1)),
    );
    await questions.delete(removed);

    expect(await questions.dueCount(now), 1);
    expect((await questions.due(now)).map((question) => question.id), [due]);
    expect(
      await questions.dueCount(now.subtract(const Duration(days: 2))),
      0,
      reason: '到期判断按传入的时刻比较，不读本机当前时间',
    );
  });
}
