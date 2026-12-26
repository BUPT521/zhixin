// 跨次综合的边界：已删除的记录、非常用标签与条数上限都不进入这次的引用。
//
// 回答前的跨次综合沿当前讨论、同一道题、这份材料页与用户选定的标签找齐作答。
// 范围之外的内容不能因为“同一门课”就被带进来：已删除的作答与题目、被改成非常用
// 的标签、以及条数上限之外的记录都要挡在上下文之外；进入上下文的证据摘录只写
// 用户能核对的几件事（提交时间、判断、答案、批改反馈与是否借助提示）。

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/cross_session_service.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/evidence_id.dart';
import 'package:zhixin/domain/rules/time_format.dart';

import '../support/test_db.dart';

/// 一条讨论加一次已提交作答；提交时间直接改写，避免用例依赖真实时钟。
Future<({String conversationId, String questionId, String attemptId})> _record(
  RawDatabase db, {
  required String stem,
  String? goalId,
  required DateTime submittedAt,
  String answer = '答案写在这里',
  bool usedHint = false,
  bool? isCorrect = true,
  String? feedback,
}) async {
  final conversations = ConversationRepository(db);
  final questions = QuestionRepository(db);
  final attempts = AttemptRepository(db);
  final conversationId = await conversations.create(goalId: goalId);
  await conversations.append(
    conversationId,
    role: MessageRole.user,
    content: stem,
  );
  final questionId = await questions.create(
    goalId: goalId,
    conversationId: conversationId,
    stem: stem,
  );
  final attempt = await attempts.ensureOpen(questionId);
  if (usedHint) await attempts.markUsedHint(attempt.id);
  await attempts.submit(attempt.id, answerText: answer, isCorrect: isCorrect);
  await updateRow(
    db,
    'attempt',
    {
      'submitted_at': formatDateTime(submittedAt),
      'created_at': formatDateTime(submittedAt),
      'updated_at': formatDateTime(submittedAt),
      'feedback': ?feedback,
    },
    where: 'id = ?',
    whereArgs: [attempt.id],
  );
  return (
    conversationId: conversationId,
    questionId: questionId,
    attemptId: attempt.id,
  );
}

void main() {
  final now = DateTime(2026, 12, 22, 20);

  test('已删除的作答与题目都不再进入跨次引用', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final attempts = AttemptRepository(db);
    final questions = QuestionRepository(db);
    final goal = await tasks.createGoal(title: '概率论期末');
    final first = await _record(
      db,
      stem: '例 3-2 求条件概率',
      goalId: goal,
      submittedAt: DateTime.utc(2026, 10, 1, 9, 20),
    );
    final service = CrossSessionService(repository: EvidenceRepository(db));
    final scope = EvidenceScope.answer(
      conversationId: first.conversationId,
      goalId: goal,
    );

    final before = await service.resolve(
      query: '上次用了什么帮助',
      scope: scope,
      now: now,
    );
    expect(before.attempts.map((entry) => entry.attempt.id), [first.attemptId]);

    await attempts.delete(first.attemptId);
    final afterDelete = await service.resolve(
      query: '上次用了什么帮助',
      scope: scope,
      now: now,
    );
    expect(afterDelete.isEmpty, isTrue, reason: '删除的作答不进入引用');

    // 同一道题再提交一次：题目还在时仍能读到；题目删除之后连这条也不在。
    final again = await attempts.ensureOpen(first.questionId);
    await attempts.submit(again.id, answerText: '又做了一次', isCorrect: true);
    await updateRow(
      db,
      'attempt',
      {'submitted_at': formatDateTime(DateTime.utc(2026, 10, 3, 20))},
      where: 'id = ?',
      whereArgs: [again.id],
    );
    final afterResubmit = await service.resolve(
      query: '上次用了什么帮助',
      scope: scope,
      now: now,
    );
    expect(afterResubmit.attempts.map((entry) => entry.attempt.id), [again.id]);

    await questions.delete(first.questionId);
    final afterQuestionDelete = await service.resolve(
      query: '上次用了什么帮助',
      scope: scope,
      now: now,
    );
    expect(afterQuestionDelete.isEmpty, isTrue, reason: '题目删除之后同题作答一并离开引用');
  });

  test('标签改成非常用之后不再作为跨次范围，改回常用才重新进入', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final tag = await tasks.createGoal(title: '线代作业');
    final record = await _record(
      db,
      stem: '求矩阵的秩',
      goalId: tag,
      submittedAt: DateTime.utc(2026, 10, 1, 9, 20),
    );
    final service = CrossSessionService(repository: EvidenceRepository(db));
    final scope = EvidenceScope.answer(goalId: tag);

    final pinned = await service.resolve(
      query: '上次用了什么帮助',
      scope: scope,
      now: now,
    );
    expect(pinned.attempts.single.attempt.id, record.attemptId);
    expect(pinned.attempts.single.goalId, tag);

    // 用户把它改成非常用：筛选条不再显示这一门课，跨次范围也随之失效。
    await tasks.setPinned(tag, false);
    expect(
      (await service.resolve(
        query: '上次用了什么帮助',
        scope: scope,
        now: now,
      )).isEmpty,
      isTrue,
      reason: '非常用标签不在筛选条上，也不作为跨次范围',
    );

    await tasks.setPinned(tag, true);
    expect(
      (await service.resolve(
        query: '上次用了什么帮助',
        scope: scope,
        now: now,
      )).attempts.single.attempt.id,
      record.attemptId,
    );
  });

  test('只读范围、没有时间线索与条数上限为 0 时都不读历史', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final record = await _record(
      db,
      stem: '例 3-2 求条件概率',
      submittedAt: DateTime.utc(2026, 10, 1, 9, 20),
    );
    final service = CrossSessionService(repository: EvidenceRepository(db));

    expect(
      (await service.resolve(
        query: '上次用了什么帮助',
        scope: const EvidenceScope.userAll(),
        now: now,
      )).isEmpty,
      isTrue,
      reason: '用户查找的范围不是回答前检索',
    );
    expect(
      (await service.resolve(
        query: '例 3-2 怎么做',
        scope: EvidenceScope.answer(conversationId: record.conversationId),
        now: now,
      )).isEmpty,
      isTrue,
      reason: '没有时间线索与回看意图时不读历史',
    );
    expect(
      (await service.resolve(
        query: '上次用了什么帮助',
        scope: EvidenceScope.answer(conversationId: record.conversationId),
        now: now,
        limit: 0,
      )).isEmpty,
      isTrue,
      reason: '上限为 0 时不取任何一条',
    );
    expect(
      (await service.resolve(
        query: '上次用了什么帮助',
        scope: EvidenceScope.answer(conversationId: record.conversationId),
        now: now,
        excludeAttemptId: record.attemptId,
      )).isEmpty,
      isTrue,
      reason: '当前这次作答排除之后没有别的记录',
    );
  });

  test('证据摘录写清提交时间、判断、答案、批改反馈与是否借助提示', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final longAnswer = '${'换元之后积分区间要跟着变 ' * 6}最后结果 0.4';
    final record = await _record(
      db,
      stem: '例 3-2 求条件概率',
      submittedAt: DateTime.utc(2026, 10, 1, 9, 20),
      answer: '第一行写到一半\n$longAnswer',
      usedHint: true,
      feedback: '漏了 P(B) 不为零这个条件',
    );
    final service = CrossSessionService(repository: EvidenceRepository(db));

    final summary = await service.resolve(
      query: '上次用了什么帮助',
      scope: EvidenceScope.answer(conversationId: record.conversationId),
      now: now,
    );
    final hit = summary.evidence.single;
    expect(hit.kind, EvidenceKind.answer);
    expect(hit.identity, EvidenceId.attempt(record.attemptId).value);
    expect(hit.title, '一次已提交作答 · 10 月 1 日 09:20');
    expect(hit.location.attemptId, record.attemptId);
    expect(hit.location.questionId, record.questionId);
    expect(hit.createdAt, DateTime.utc(2026, 10, 1, 9, 20));
    expect(hit.literal, isFalse);
    expect(hit.score.value, greaterThan(0));

    expect(hit.snippet, startsWith('10 月 1 日 09:20 提交；用户判定：答对；用户作答：'));
    expect(hit.snippet, contains('搭子批改反馈：漏了 P(B) 不为零这个条件'));
    expect(hit.snippet, endsWith('有提示或讲解记录'));
    expect(
      hit.matchedText,
      isNot(contains('\n')),
      reason: '摘录里的空白压成一个空格，界面不出现断行',
    );
    expect(
      hit.snippet.contains('最后结果 0.4'),
      isFalse,
      reason: '答案按码位截断到 60 个字，超出的部分换成省略号',
    );
    expect(hit.snippet, contains('…'));
    expect(hit.text, hit.snippet);
  });

  test('超过五条只留最近五条，问“后来”时把窗口外的对照也留下', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final conversations = ConversationRepository(db);
    final questions = QuestionRepository(db);
    final attempts = AttemptRepository(db);
    final goal = await tasks.createGoal(title: '概率论期末');

    Future<({String conversationId, String questionId})> thread(
      String stem,
    ) async {
      final conversationId = await conversations.create(goalId: goal);
      await conversations.append(
        conversationId,
        role: MessageRole.user,
        content: stem,
      );
      final questionId = await questions.create(
        goalId: goal,
        conversationId: conversationId,
        stem: stem,
      );
      return (conversationId: conversationId, questionId: questionId);
    }

    Future<String> submit(
      String questionId, {
      required DateTime at,
      required bool? correct,
      bool hinted = false,
    }) async {
      final attempt = await attempts.ensureOpen(questionId);
      if (hinted) await attempts.markUsedHint(attempt.id);
      await attempts.submit(
        attempt.id,
        answerText: '作于 ${at.day} 日',
        isCorrect: correct,
      );
      await updateRow(
        db,
        'attempt',
        {
          'submitted_at': formatDateTime(at),
          'created_at': formatDateTime(at),
          'updated_at': formatDateTime(at),
        },
        where: 'id = ?',
        whereArgs: [attempt.id],
      );
      return attempt.id;
    }

    // 当前讨论里六次作答：第一条最早，两个范围都只取到最近五条，它留在窗口外；
    // 第二条写错，之后四次都独立做对。
    final current = await thread('例 3-2 求条件概率');
    await submit(
      current.questionId,
      at: DateTime.utc(2026, 10, 1, 9),
      correct: true,
      hinted: true,
    );
    final wrong = await submit(
      current.questionId,
      at: DateTime.utc(2026, 10, 2, 9),
      correct: false,
    );
    final dropped = await submit(
      current.questionId,
      at: DateTime.utc(2026, 10, 3, 9),
      correct: true,
    );
    for (final day in [4, 5, 6]) {
      await submit(
        current.questionId,
        at: DateTime.utc(2026, 10, day, 9),
        correct: true,
      );
    }
    // 同题的另一条讨论，最近一次独立做对在这里，用来核对“后来”的那一半。
    final other = await thread('例 3-2 求条件概率');
    final later = await submit(
      other.questionId,
      at: DateTime.utc(2026, 10, 7, 9),
      correct: true,
    );

    final summary =
        await CrossSessionService(repository: EvidenceRepository(db)).resolve(
          query: '例 3-2 后来有没有独立做对',
          scope: EvidenceScope.answer(
            conversationId: current.conversationId,
            goalId: goal,
          ),
          now: now,
          stem: '例 3-2 求条件概率',
        );
    final ids = summary.attempts.map((entry) => entry.attempt.id).toList();
    expect(ids, hasLength(5), reason: '一共只给五条');
    expect(ids.first, wrong, reason: '问“后来”时，对照片段在最近五条之外也保留');
    expect(ids.last, later, reason: '后来独立做对的一次排在最后');
    expect(ids, isNot(contains(dropped)), reason: '窗口满了，中间一条让位给对照片段');
    expect(summary.evidence, hasLength(5));
  });
}
