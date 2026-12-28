import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/evidence_service.dart';
import 'package:zhixin/application/search_service.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/search.dart';
import 'package:zhixin/domain/rules/question_search.dart';

import '../support/test_db.dart';

void main() {
  late RawDatabase db;
  late SearchService service;
  late QuestionRepository questions;
  late AttemptRepository attempts;
  late TaskRepository tags;

  setUp(() async {
    db = await openTestDb();
    addTearDown(db.close);
    questions = QuestionRepository(db);
    attempts = AttemptRepository(db);
    tags = TaskRepository(db);
    service = SearchService(
      evidence: EvidenceService(repository: EvidenceRepository(db)),
    );
  });

  const all = EvidenceScope.userAll();
  Future<List<SearchEntry>> search(
    String text, {
    EvidenceScope scope = all,
  }) async => (await service.searchGroupPage(
    text,
    kind: RecordSearchKind.question,
    scope: scope,
  )).items;

  test('查找结果只补读本页题目，保留顺序、标签和复习日期', () async {
    final tag = await tags.createGoal(title: '课后练习');
    final date = DateTime.utc(2027, 1, 2);
    final first = await questions.create(
      stem: '计算第一次抽到红球的概率。',
      nextReviewAt: date,
      goalId: tag,
    );
    await questions.create(stem: '本页以外的例题。');
    final last = await questions.create(stem: '如果第一次没有放回呢？');
    final rows = await questions.byIds({last, 'missing', first});
    expect(rows.map((row) => row.id), [last, first]);
    expect(rows.last.tagNames, contains('课后练习'));
    expect(rows.last.nextReviewAt, date);
    expect(await questions.byIds({}), isEmpty);
  });

  test('同词在两题、多次提交及反馈里出现时，一题一行且每段原话各有归属', () async {
    final tag = await tags.createGoal(title: '错题复习');
    final id = await questions.create(
      goalId: tag,
      title: '相似三角形',
      stem: '用辅助线证明两个角相等。',
      referenceSolution: '作过顶点的辅助线。',
    );
    final first = await attempts.ensureOpen(id);
    await attempts.submit(
      first.id,
      answerText: '我需要辅助线。',
      approach: '辅助线和底边平行。',
    );
    await attempts.setModelAssessment(
      first.id,
      result: AttemptModelResult.partial,
      feedback: '请说明是哪一条辅助线。',
      modelBasis: '尚缺证明。',
    );
    final second = await attempts.ensureOpen(id);
    await attempts.submit(second.id, answerText: '辅助线可以画在图外。');
    await attempts.ensureOpen(id, draftText: '不交这份辅助线草稿。');
    await questions.create(stem: '另一题也能画辅助线。');
    final grouped = await search('辅助线');
    expect(grouped, hasLength(2));
    final entry = (await search(
      '辅助线',
      scope: EvidenceScope.userGoal(tag),
    )).single;
    expect(entry.hits, hasLength(3));
    final matches = questionMatches(entry.hits, '辅助线');
    expect(
      matches.map((m) => (m.hit.location.attemptId, m.field, m.excerpt)),
      unorderedEquals([
        (null, QuestionField.stem, '用辅助线证明两个角相等。'),
        (null, QuestionField.referenceSolution, '作过顶点的辅助线。'),
        (first.id, QuestionField.answer, '我需要辅助线。'),
        (first.id, QuestionField.approach, '辅助线和底边平行。'),
        (first.id, QuestionField.feedback, '请说明是哪一条辅助线。'),
        (second.id, QuestionField.answer, '辅助线可以画在图外。'),
      ]),
    );
    expect(await search('不交这份'), isEmpty);
    expect(await search('尚缺证明'), isEmpty);
    final title = (await search('相似三角形')).single.hits.single;
    expect(questionMatches([title], '相似三角形').single.field, QuestionField.title);
    for (final hit in entry.hits) {
      final current = await service.evidence.repository.currentByIdentity(
        hit.identity,
      );
      expect(current!.questionFields, hit.questionFields);
      expect(hit.copyWith(semantic: true).questionFields, hit.questionFields);
    }
    expect(await service.currentQuestionSources(entry, scope: all), isNotNull);
    expect(
      await service.currentQuestionSources(
        entry,
        scope: EvidenceScope.userGoal(tag),
      ),
      isNotNull,
    );
    await questions.setGoal(id, null);
    expect(
      await service.currentQuestionSources(
        entry,
        scope: EvidenceScope.userGoal(tag),
      ),
      isNull,
    );
  });

  test('精确题号按字段核对数字边界，反馈不能借用同一次作答里的近似原句', () async {
    final id = await questions.create(
      title: '例3-20',
      stem: '核对符号。',
      referenceSolution: '按例3-2的做法求导。',
    );
    final attempt = await attempts.ensureOpen(id);
    await attempts.submit(attempt.id, answerText: '例3-20里有类似的步骤。');
    await attempts.setModelAssessment(
      attempt.id,
      result: AttemptModelResult.uncertain,
      feedback: '建议先重看例3-2。',
    );
    final entry = (await search('例3-2')).single;
    final matches = questionMatches(entry.hits, '例3-2');
    expect(matches.map((m) => m.field), [
      QuestionField.referenceSolution,
      QuestionField.feedback,
    ]);
    expect(matches.map((m) => m.excerpt), ['按例3-2的做法求导。', '建议先重看例3-2。']);
    expect(questionMatches(entry.hits, ''), isEmpty);
    expect(answerFields('结论\n思路', '思路', '').keys, [QuestionField.answer]);
  });

  test('同样的原文从作答移到反馈后，即使索引版本没变也重新核对署名', () async {
    final id = await questions.create(stem: '求导');
    final attempt = await attempts.ensureOpen(id);
    const original = '先用复合函数求导法则。';
    await attempts.submit(attempt.id, answerText: original);
    final entry = (await search('复合函数')).single;
    await updateRow(
      db,
      'attempt',
      {'answer_text': '', 'feedback': original},
      where: 'id = ?',
      whereArgs: [attempt.id],
    );
    final fresh = (await search('复合函数')).single;
    expect(fresh.hits.single.sourceVersion, entry.hits.single.sourceVersion);
    expect(await service.currentQuestionSources(entry, scope: all), isNull);
    expect(
      questionMatches(fresh.hits, '复合函数').single.field,
      QuestionField.feedback,
    );
  });

  test('语义片段跨越作答与反馈时分开引用，未能在原文中核对时不给出摘录', () async {
    final id = await questions.create(stem: '化简');
    final attempt = await attempts.ensureOpen(id);
    await attempts.submit(attempt.id, answerText: '分子分母可以约掉。');
    await attempts.setModelAssessment(
      attempt.id,
      result: AttemptModelResult.partial,
      feedback: '先检查分母非零。',
    );
    final hit = (await search('约掉')).single.hits.single
        .copyWith(literal: false, semantic: true, snippet: '…约掉。 先检查…');
    final related = questionMatches([hit], '约分前提');
    expect(related.map((m) => m.field), [
      QuestionField.answer,
      QuestionField.feedback,
    ]);
    expect(related.map((m) => m.excerpt), ['分子分母可以约掉。', '先检查分母非零。']);
    expect(questionMatches([hit.copyWith(snippet: '别的原文。')], '约分前提'), isEmpty);
  });

  test('已更换题目、删除和回收后恢复的作答只按当前归属显示', () async {
    final id = await questions.create(stem: '分部积分');
    final other = await questions.create(stem: '换元法');
    final attempt = await attempts.ensureOpen(id);
    await attempts.submit(attempt.id, answerText: '先写不定积分。');
    final entry = (await search('不定积分')).single;
    final hit = entry.hits.single;
    final foreign = SearchEntry(
      key: entry.key,
      hits: [
        hit.copyWith(
          location: EvidenceLocation(questionId: other, attemptId: attempt.id),
        ),
      ],
    );
    expect(await service.currentQuestionSources(foreign, scope: all), isNull);
    await attempts.delete(attempt.id);
    expect(await service.currentQuestionSources(entry, scope: all), isNull);
    expect(await search('不定积分'), isEmpty);
    await attempts.restore(attempt.id);
    expect(await service.currentQuestionSources(entry, scope: all), isNotNull);
    await questions.delete(id);
    expect(await search('不定积分'), isEmpty);
    await questions.restore(id);
    expect(
      (await search('不定积分')).single.hits.single.location.attemptId,
      attempt.id,
    );
    await attempts.setModelAssessment(
      attempt.id,
      result: AttemptModelResult.partial,
      feedback: '还要写常数项。',
    );
    expect(await service.currentQuestionSources(entry, scope: all), isNull);
    expect(
      questionMatches((await search('常数项')).single.hits, '常数项').single.field,
      QuestionField.feedback,
    );
  });
}
