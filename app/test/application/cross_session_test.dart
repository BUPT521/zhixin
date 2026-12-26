import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/cross_session_service.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/rules/time_condition.dart';
import 'package:zhixin/domain/rules/time_format.dart';

import '../support/test_db.dart';

import 'package:zhixin/data/db/sql.dart';

String _stamp(
  int year,
  int month,
  int day,
  int hour, [
  int minute = 0,
  int second = 0,
]) => formatDateTime(DateTime(year, month, day, hour, minute, second));

class _Corpus {
  _Corpus({
    required this.goal,
    required this.material,
    required this.conversationA,
    required this.conversationB,
    required this.conversationC,
    required this.conversationSameQuestion,
    required this.attemptHelped,
    required this.attemptIndependent,
    required this.attemptOtherGoalConversation,
  });

  final String goal;
  final String material;
  final String conversationA;
  final String conversationB;
  final String conversationC;
  final String conversationSameQuestion;
  final String attemptHelped;
  final String attemptIndependent;
  final String attemptOtherGoalConversation;
}

Future<_Corpus> _seed(RawDatabase db) async {
  final tasks = TaskRepository(db);
  final materials = MaterialRepository(db);
  final conversations = ConversationRepository(db);
  final questions = QuestionRepository(db);
  final attempts = AttemptRepository(db);
  final goal = await tasks.createGoal(title: '概率论期末');
  final material = await materials.create(title: '概率论讲义', goalId: goal);
  await materials.addPage(materialId: material, pageNo: 7, content: '例 3-2。');
  await materials.addPage(materialId: material, pageNo: 1, content: '条件概率。');

  Future<({String conversationId, String questionId})> thread({
    required String stem,
    int pageNo = 7,
  }) async {
    final id = await conversations.create(goalId: goal, materialId: material);
    await conversations.append(id, role: MessageRole.user, content: stem);
    final qId = await questions.create(
      goalId: goal,
      conversationId: id,
      materialId: material,
      pageNo: pageNo,
      stem: stem,
    );
    return (conversationId: id, questionId: qId);
  }

  final threadA = await thread(stem: '例 3-2 求条件概率');
  final conversationA = threadA.conversationId;
  final helped = await attempts.ensureOpen(threadA.questionId);
  await attempts.markUsedHint(helped.id);
  await attempts.submit(helped.id, answerText: '看过提示才写对。', isCorrect: true);
  await conversations.append(
    conversationA,
    role: MessageRole.assistant,
    content: '先想 P(AB)',
    attemptId: helped.id,
    payload: const ChatMessagePayload(fromModel: true),
  );
  await updateRow(
    db,
    'attempt',
    {
      'submitted_at': _stamp(2026, 10, 1, 9, 20, 0),
      'created_at': _stamp(2026, 10, 1, 9, 5, 0),
      'updated_at': _stamp(2026, 10, 1, 9, 20, 0),
    },
    where: 'id = ?',
    whereArgs: [helped.id],
  );
  final independent = await attempts.restartAsRedo(threadA.questionId);
  await attempts.submit(
    independent.id,
    answerText: 'P(A|B)=P(AB)/P(B)',
    isCorrect: true,
  );
  await updateRow(
    db,
    'attempt',
    {'submitted_at': _stamp(2026, 10, 3, 20, 0, 0)},
    where: 'id = ?',
    whereArgs: [independent.id],
  );

  // 同一目标下无关的记录，范围里不应被带进来。
  final threadB = await thread(stem: '熵与能量');
  final conversationB = threadB.conversationId;
  final other = await attempts.ensureOpen(threadB.questionId);
  await attempts.submit(other.id, answerText: '熵不等于能量。', isCorrect: false);
  await updateRow(
    db,
    'attempt',
    {'submitted_at': _stamp(2026, 10, 5, 19, 0, 0)},
    where: 'id = ?',
    whereArgs: [other.id],
  );

  final threadC = await thread(stem: '同一道题的另一个讨论');
  final conversationC = threadC.conversationId;
  final sameQuestionAttempt = await attempts.ensureOpen(threadC.questionId);
  await attempts.submit(
    sameQuestionAttempt.id,
    answerText: '后来自己算出来了。',
    isCorrect: true,
  );
  await updateRow(
    db,
    'attempt',
    {'submitted_at': _stamp(2026, 10, 10, 20, 0, 0)},
    where: 'id = ?',
    whereArgs: [sameQuestionAttempt.id],
  );

  // 与 A 同题的另一条记录：该题只能沿“同一道题”扩到 A。
  final threadSameQuestion = await thread(stem: '例 3-2 求条件概率');
  final conversationSameQuestion = threadSameQuestion.conversationId;
  final sameQuestion = await attempts.ensureOpen(threadSameQuestion.questionId);
  await attempts.submit(sameQuestion.id, answerText: '又做了一次。', isCorrect: true);
  await updateRow(
    db,
    'attempt',
    {'submitted_at': _stamp(2026, 10, 8, 20, 0, 0)},
    where: 'id = ?',
    whereArgs: [sameQuestion.id],
  );

  // 另一页的作答，用来验证“这份材料页”只取当前页。
  final pageOne = await thread(stem: '条件概率定义', pageNo: 1);
  final pageOneAttempt = await attempts.ensureOpen(pageOne.questionId);
  await attempts.submit(
    pageOneAttempt.id,
    answerText: 'P(A|B)=P(AB)/P(B)',
    isCorrect: true,
  );
  await updateRow(
    db,
    'attempt',
    {'submitted_at': _stamp(2026, 10, 2, 10, 0, 0)},
    where: 'id = ?',
    whereArgs: [pageOneAttempt.id],
  );

  return _Corpus(
    goal: goal,
    material: material,
    conversationA: conversationA,
    conversationB: conversationB,
    conversationC: conversationC,
    conversationSameQuestion: conversationSameQuestion,
    attemptHelped: helped.id,
    attemptIndependent: independent.id,
    attemptOtherGoalConversation: other.id,
  );
}

void main() {
  test('时间条件解析：完整日期、月日、今天与没有日期', () {
    final now = DateTime(2026, 10, 12, 20);
    final full = TimeCondition.parse('2026-10-01 那次的作答', now)!;
    expect(full.from, DateTime(2026, 10, 1));
    expect(full.to, DateTime(2026, 10, 2));
    final monthDay = TimeCondition.parse('10 月 1 日用了什么帮助', now)!;
    expect(monthDay.from, DateTime(2026, 10, 1));
    expect(TimeCondition.parse('昨天做对了吗', now)!.from, DateTime(2026, 10, 11));
    expect(TimeCondition.parse('今天复习了吗', now)!.from, DateTime(2026, 10, 12));
    expect(TimeCondition.parse('例 3-2 怎么做', now), isNull);
    // 不存在的日期不能滚到别的日子：忽略这条条件比按 3 月 2 日查更好。
    expect(TimeCondition.parse('2 月 30 日做对了吗', now), isNull);
    expect(TimeCondition.parse('13 月 1 日做对了吗', now), isNull);
    expect(TimeCondition.parse('2026-02-30 做对了吗', now), isNull);
    expect(
      TimeCondition.parse('2024-02-29 做对了吗', now)!.from,
      DateTime(2024, 2, 29),
    );
    expect(TimeCondition.hasTemporalCue('后来独立做出来了吗'), isTrue);
    expect(TimeCondition.hasTemporalCue('例 3-2 怎么做'), isFalse);
  });

  test('当前讨论够用时只取这条记录，不混入同目标的其他作答', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final service = CrossSessionService(repository: EvidenceRepository(db));

    final summary = await service.resolve(
      query: '上次用了什么帮助',
      scope: EvidenceScope.answer(
        goalId: corpus.goal,
        materialId: corpus.material,
        pageNo: 7,
        conversationId: corpus.conversationA,
      ),
      now: DateTime(2026, 10, 12, 20),
    );
    expect(summary.attempts, hasLength(2));
    expect(summary.evidence, hasLength(2));
    expect(
      summary.evidence.map((hit) => hit.location.conversationId),
      everyElement(corpus.conversationA),
      reason: '每条作答各出一条证据，且都来自当前讨论',
    );
    expect(
      summary.attempts.every(
        (entry) => entry.conversationId == corpus.conversationA,
      ),
      isTrue,
    );
    expect(
      summary.attempts.any(
        (entry) => entry.conversationId == corpus.conversationB,
      ),
      isFalse,
    );
  });

  test('当前作答排除在外，线索不够时沿同题与材料页逐层扩大', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final service = CrossSessionService(repository: EvidenceRepository(db));

    final restricted = await service.resolve(
      query: '那次用了什么帮助',
      scope: EvidenceScope.answer(
        conversationId: corpus.conversationA,
        goalId: corpus.goal,
      ),
      now: DateTime(2026, 10, 12, 20),
      excludeAttemptId: corpus.attemptHelped,
    );
    expect(
      restricted.attempts.any(
        (entry) => entry.attempt.id == corpus.attemptHelped,
      ),
      isFalse,
      reason: '当前这次作答已经在上下文里，不重复列入跨次结果',
    );

    // 同题的另一条记录只有一次作答，需要扩到同题的 A 才能看到后来的独立表现。
    final summary = await service.resolve(
      query: '例 3-2 后来独立做出来了吗',
      scope: EvidenceScope.answer(
        conversationId: corpus.conversationSameQuestion,
        goalId: corpus.goal,
      ),
      now: DateTime(2026, 10, 12, 20),
      stem: '例 3-2 求条件概率',
    );
    expect(
      summary.evidence,
      hasLength(summary.attempts.length),
      reason: '扩到同一道题之后，每条作答仍然各出一条证据',
    );
    expect(
      summary.attempts.any(
        (entry) => entry.conversationId == corpus.conversationA,
      ),
      isTrue,
      reason: '当前讨论只有一次作答时，沿同一道题继续找',
    );
    expect(summary.attempts.length, greaterThanOrEqualTo(2));
    final times = summary.attempts
        .map((entry) => entry.attempt.submittedAt)
        .whereType<DateTime>()
        .toList();
    for (var index = 1; index < times.length; index++) {
      expect(times[index].isBefore(times[index - 1]), isFalse);
    }
  });

  test('显式日期只取当天的作答，并说明时间范围', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final service = CrossSessionService(repository: EvidenceRepository(db));

    final summary = await service.resolve(
      query: '10 月 1 日那次例 3-2 用了什么帮助',
      scope: EvidenceScope.answer(
        conversationId: corpus.conversationA,
        goalId: corpus.goal,
      ),
      now: DateTime(2026, 10, 12, 20),
    );
    expect(
      summary.evidence.single.title,
      contains('10 月 1 日'),
      reason: '证据标题带出这次作答的提交时间，据此核对只取了当天',
    );
    expect(summary.attempts, hasLength(1));
    expect(summary.attempts.single.attempt.id, corpus.attemptHelped);
  });

  test('按材料页找作答时不带出其他页的记录', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final service = CrossSessionService(repository: EvidenceRepository(db));

    final summary = await service.resolve(
      query: '上次复习到哪一步',
      scope: EvidenceScope.answer(
        materialId: corpus.material,
        pageNo: 1,
        goalId: corpus.goal,
      ),
      now: DateTime(2026, 10, 12, 20),
    );
    expect(summary.attempts, isNotEmpty);
    expect(
      summary.attempts.every((entry) => entry.pageNo == 1),
      isTrue,
      reason: '沿这份材料页找作答时只取第 1 页',
    );
  });

  test('没有时间条件与回看意图时不读取历史', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final service = CrossSessionService(repository: EvidenceRepository(db));

    final summary = await service.resolve(
      query: '例 3-2 怎么做',
      scope: EvidenceScope.answer(
        conversationId: corpus.conversationA,
        goalId: corpus.goal,
      ),
      now: DateTime(2026, 10, 12, 20),
    );
    expect(summary.isEmpty, isTrue);
  });

  test('同一道题六次作答时取最近几次，上次与后来的独立表现都进入上下文', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final conversations = ConversationRepository(db);
    final questions = QuestionRepository(db);
    final attempts = AttemptRepository(db);
    final goal = await tasks.createGoal(title: '概率论期末');
    final conversation = await conversations.create(goalId: goal);
    await conversations.append(
      conversation,
      role: MessageRole.user,
      content: '例 3-2 求条件概率',
    );
    final questionId = await questions.create(
      goalId: goal,
      conversationId: conversation,
      stem: '例 3-2 求条件概率',
    );

    Future<String> addAttempt({
      required String submittedAt,
      required String answer,
      required bool? isCorrect,
      bool usedHint = false,
      bool withHint = false,
    }) async {
      final attempt = await attempts.ensureOpen(questionId);
      if (usedHint) {
        await attempts.markUsedHint(attempt.id);
      }
      await attempts.submit(
        attempt.id,
        answerText: answer,
        isCorrect: isCorrect,
      );
      if (withHint) {
        await conversations.append(
          conversation,
          role: MessageRole.assistant,
          content: '先想 P(AB) 与 P(B) 的关系。',
          attemptId: attempt.id,
          payload: const ChatMessagePayload(fromModel: true),
        );
      }
      await updateRow(
        db,
        'attempt',
        {
          'submitted_at': submittedAt,
          'created_at': submittedAt,
          'updated_at': submittedAt,
        },
        where: 'id = ?',
        whereArgs: [attempt.id],
      );
      return attempt.id;
    }

    final first = await addAttempt(
      submittedAt: _stamp(2026, 10, 1, 9, 0, 0),
      answer: '第一次写错',
      isCorrect: false,
    );
    await addAttempt(
      submittedAt: _stamp(2026, 10, 2, 9, 0, 0),
      answer: '第二次写错',
      isCorrect: false,
    );
    final helped = await addAttempt(
      submittedAt: _stamp(2026, 10, 3, 9, 0, 0),
      answer: '看过提示才写对',
      isCorrect: true,
      usedHint: true,
      withHint: true,
    );
    await addAttempt(
      submittedAt: _stamp(2026, 10, 4, 9, 0, 0),
      answer: '第四次写错',
      isCorrect: false,
    );
    await addAttempt(
      submittedAt: _stamp(2026, 10, 5, 9, 0, 0),
      answer: '第五次写错',
      isCorrect: false,
    );
    final independent = await addAttempt(
      submittedAt: _stamp(2026, 10, 6, 9, 0, 0),
      answer: 'P(A|B)=P(AB)/P(B)，答案 0.4。',
      isCorrect: true,
    );

    final service = CrossSessionService(repository: EvidenceRepository(db));
    final scope = EvidenceScope.answer(
      conversationId: conversation,
      goalId: goal,
    );

    final last = await service.resolve(
      query: '上次那道题我做到哪里了',
      scope: scope,
      now: DateTime(2026, 10, 12, 20),
    );
    final lastIds = [for (final entry in last.attempts) entry.attempt.id];
    expect(
      lastIds,
      contains(independent),
      reason: '超过五次作答时，“上次”必须是本次之前最近的一次数，不能退回最早几次',
    );
    expect(last.attempts.last.attempt.id, independent);
    expect(lastIds, isNot(contains(first)), reason: '取最近的若干次，最早的作答让位给后来的记录');

    final later = await service.resolve(
      query: '例 3-2 后来有没有独立做对',
      scope: scope,
      now: DateTime(2026, 10, 12, 20),
    );
    final laterIds = [for (final entry in later.attempts) entry.attempt.id];
    expect(laterIds, containsAll([helped, independent]));
    final helpedEntry = later.attempts.singleWhere(
      (entry) => entry.attempt.id == helped,
    );
    expect(helpedEntry.attempt.hintUsed, isTrue, reason: '当时一次要保留用了什么帮助');
    expect(later.attempts.last.attempt.id, independent);
    expect(
      later.attempts.last.attempt.judgmentLabel,
      '答对',
      reason: '只有答对记录时不能推断独立性',
    );
    expect(
      later.evidence.last.snippet,
      contains('答对'),
      reason: '进入上下文的是证据摘录，后来一次的表现写在里面',
    );
    expect(later.evidence.last.snippet, isNot(contains('独立做对')));
    final times = later.attempts
        .map((entry) => entry.attempt.submittedAt)
        .whereType<DateTime>()
        .toList();
    for (var index = 1; index < times.length; index++) {
      expect(times[index].isBefore(times[index - 1]), isFalse);
    }
  });

  test('无归属求助不沿同题扩到另一条无归属讨论', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final conversations = ConversationRepository(db);
    final questions = QuestionRepository(db);
    final attempts = AttemptRepository(db);

    Future<({String conversationId, String questionId})> record() async {
      final id = await conversations.create();
      await conversations.append(
        id,
        role: MessageRole.user,
        content: '例 3-2 求条件概率',
      );
      final qId = await questions.create(
        conversationId: id,
        stem: '例 3-2 求条件概率',
      );
      return (conversationId: id, questionId: qId);
    }

    Future<void> submit(String questionId, String at) async {
      final attempt = await attempts.ensureOpen(questionId);
      await attempts.submit(attempt.id, answerText: '提交于 $at', isCorrect: true);
      await updateRow(
        db,
        'attempt',
        {'submitted_at': at, 'created_at': at, 'updated_at': at},
        where: 'id = ?',
        whereArgs: [attempt.id],
      );
    }

    final current = await record();
    await submit(current.questionId, _stamp(2026, 10, 1, 9, 0, 0));
    await submit(current.questionId, _stamp(2026, 10, 2, 9, 0, 0));
    final other = await record();
    await submit(other.questionId, _stamp(2026, 10, 3, 9, 0, 0));

    final service = CrossSessionService(repository: EvidenceRepository(db));
    final summary = await service.resolve(
      query: '上次用了什么帮助',
      scope: EvidenceScope.answer(conversationId: current.conversationId),
      now: DateTime(2026, 10, 12, 20),
      stem: '例 3-2 求条件概率',
    );
    expect(summary.attempts, isNotEmpty);
    expect(
      summary.attempts.every(
        (entry) => entry.conversationId == current.conversationId,
      ),
      isTrue,
      reason: '无归属求助只沿当前讨论回看，同一道题的另一条无归属讨论不进入上下文',
    );
  });

  test('同题线索按目标范围限定，不串到另一门课', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final conversations = ConversationRepository(db);
    final questions = QuestionRepository(db);
    final attempts = AttemptRepository(db);
    final goalA = await tasks.createGoal(title: '概率论期末');
    final goalB = await tasks.createGoal(title: '线性代数作业');

    Future<String> record(String? goalId, String at) async {
      final id = await conversations.create(goalId: goalId);
      await conversations.append(
        id,
        role: MessageRole.user,
        content: '例 3-2 求条件概率',
      );
      final qId = await questions.create(
        goalId: goalId,
        conversationId: id,
        stem: '例 3-2 求条件概率',
      );
      final attempt = await attempts.ensureOpen(qId);
      await attempts.submit(attempt.id, answerText: '提交于 $at', isCorrect: true);
      await updateRow(
        db,
        'attempt',
        {'submitted_at': at, 'created_at': at, 'updated_at': at},
        where: 'id = ?',
        whereArgs: [attempt.id],
      );
      return id;
    }

    final inGoal = await record(goalA, _stamp(2026, 10, 1, 9, 0, 0));
    final otherGoal = await record(goalB, _stamp(2026, 10, 2, 9, 0, 0));
    final unassigned = await record(null, _stamp(2026, 10, 3, 9, 0, 0));

    final summary =
        await CrossSessionService(repository: EvidenceRepository(db)).resolve(
          query: '例 3-2 后来独立做对了吗',
          scope: EvidenceScope.answer(goalId: goalA),
          now: DateTime(2026, 10, 12, 20),
          stem: '例 3-2 求条件概率',
        );
    final seen = {for (final entry in summary.attempts) entry.conversationId};
    expect(seen, contains(inGoal));
    expect(seen, contains(unassigned));
    expect(seen, isNot(contains(otherGoal)), reason: '同一道题的另一门课作答不进入本次目标范围');
  });
}
