import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/score.dart';

/// 检索范围的说法与命中合并：用户查找与回答前检索不共用默认范围。
void main() {
  test('用户主动查找的三档范围各有一句说明', () {
    const all = EvidenceScope.userAll();
    expect(all.origin, EvidenceOrigin.user);
    expect(all.kind, EvidenceScopeKind.all);
    expect(all.label, '本机全部记录');
    expect(all.isUserSearch, isTrue);
    expect(all.isAnswerContext, isFalse);
    expect(all.limitsToAll, isTrue);
    expect(all.restrictsToCurrentRecord, isFalse);

    final goal = EvidenceScope.userGoal('goal-1');
    expect(goal.label, '标签：goal-1');
    expect(goal.goalId, 'goal-1');
    expect(goal.limitsToAll, isFalse);

    final material = EvidenceScope.userMaterial('material-1');
    expect(material.label, '材料：material-1');
    expect(material.materialId, 'material-1');
    expect(material.limitsToAll, isFalse);

    // 直接构造的范围按同样的说法读，不依赖具名构造函数。
    final goalId = 'goal-2';
    final byHand = EvidenceScope(
      origin: EvidenceOrigin.user,
      kind: EvidenceScopeKind.goal,
      goalId: goalId,
    );
    expect(byHand.label, '标签：goal-2');
  });

  test('回答前检索不带“本机全部记录”，没有标签时只读当前记录', () {
    const bare = EvidenceScope.answer();
    expect(bare.origin, EvidenceOrigin.answer);
    expect(bare.kind, EvidenceScopeKind.all);
    expect(bare.isAnswerContext, isTrue);
    expect(bare.limitsToAll, isFalse);
    expect(bare.restrictsToCurrentRecord, isTrue);
    expect(bare.label, '本次回答范围');

    final scoped = EvidenceScope.answer(
      goalId: 'goal-1',
      materialId: 'material-1',
      pageNo: 2,
      conversationId: 'conversation-1',
      broughtIdentities: {'attempt/a1'},
    );
    expect(scoped.restrictsToCurrentRecord, isFalse);
    expect(scoped.pageNo, 2);
    expect(scoped.conversationId, 'conversation-1');
    expect(scoped.broughtIdentities, {'attempt/a1'});
    expect(scoped.label, '本次回答范围', reason: '回答前检索不再重复标签，只说明本次范围');
  });

  test('按上限截断时，截掉的条数累加进被排除数', () {
    final bundle = EvidenceBundle.merge(
      '矩阵',
      const EvidenceScope.userAll(),
      [
        hit('message/a', score: 0.9),
        hit('message/b', score: 0.8),
        hit('message/c', score: 0.7),
      ],
      limit: 2,
      dropped: 4,
    );

    expect(bundle.hits.map((item) => item.identity), [
      'message/a',
      'message/b',
    ]);
    expect(bundle.dropped, 5);
    expect(bundle.isEmpty, isFalse);
    expect(bundle.scope.label, '本机全部记录');
  });

  test('上限不小于候选数时不丢条目，空候选算空结果', () {
    final bundle = EvidenceBundle.merge('矩阵', const EvidenceScope.userAll(), [
      hit('message/a'),
      hit('message/b'),
    ], limit: 5);
    expect(bundle.hits, hasLength(2));
    expect(bundle.dropped, 0);

    final empty = EvidenceBundle.merge(
      '矩阵',
      const EvidenceScope.userAll(),
      const <EvidenceHit>[],
    );
    expect(empty.isEmpty, isTrue);
    expect(empty.hits, isEmpty);
  });

  test('同一来源被关键词与语义同时命中时保留关键词那条', () {
    // 语义分更高也不换：关键词那条的片段里能直接核对用户输入的词。
    final semanticFirst = EvidenceBundle.merge(
      '矩阵',
      const EvidenceScope.userAll(),
      [
        hit('message/a', semantic: true, score: 0.95),
        hit('message/a', score: 0.1),
      ],
    );
    expect(semanticFirst.hits.single.semantic, isFalse);
    expect(semanticFirst.hits.single.score.value, 0.1);

    final semanticLast = EvidenceBundle.merge(
      '矩阵',
      const EvidenceScope.userAll(),
      [
        hit('message/a', score: 0.1),
        hit('message/a', semantic: true, score: 0.95),
      ],
    );
    expect(semanticLast.hits.single.semantic, isFalse);
  });

  test('分数相同时最近的记录排在前面，没有时间的排最后', () {
    final bundle = EvidenceBundle.merge('矩阵', const EvidenceScope.userAll(), [
      hit('message/old', score: 0.5, createdAt: DateTime.utc(2026, 12, 20)),
      hit('message/none', score: 0.5),
      hit('message/new', score: 0.5, createdAt: DateTime.utc(2026, 12, 22)),
    ]);

    expect(bundle.hits.map((item) => item.identity), [
      'message/new',
      'message/old',
      'message/none',
    ]);
  });

  test('同一来源分数不同时留下分数高的那条', () {
    final bundle = EvidenceBundle.merge('矩阵', const EvidenceScope.userAll(), [
      hit('message/a', score: 0.3),
      hit('message/a', score: 0.6),
      hit('message/a', score: 0.2),
    ]);
    expect(bundle.hits, hasLength(1));
    expect(bundle.hits.single.score.value, 0.6);
  });

  test('改摘要与分数时其他字段原样保留', () {
    final original = hit(
      'message/a',
      literal: true,
      score: 0.4,
      conversationId: 'conversation-1',
      createdAt: DateTime.utc(2026, 12, 22),
    );
    final snippetChanged = original.copyWith(snippet: '新的片段');
    expect(snippetChanged.snippet, '新的片段');
    expect(snippetChanged.score.value, 0.4, reason: '没改分数就保留');

    final scoreChanged = original.copyWith(score: Score.clamp(0.9));
    expect(scoreChanged.score.value, 0.9);
    expect(scoreChanged.snippet, '片段', reason: '没改摘要就保留');

    final changed = snippetChanged;
    expect(changed.identity, 'message/a');
    expect(changed.title, '标题');
    expect(changed.matchedText, '原文');
    expect(changed.literal, isTrue);
    expect(changed.semantic, isFalse);
    expect(changed.createdAt, DateTime.utc(2026, 12, 22));
    expect(changed.location.conversationId, 'conversation-1');
  });

  test('只有讨论消息与题目能回到讨论，作答能回到记录', () {
    expect(hit('message/a', conversationId: 'c').opensDiscussion, isTrue);
    expect(
      hit(
        'question/a',
        kind: EvidenceKind.question,
        conversationId: 'c',
      ).opensDiscussion,
      isTrue,
    );
    expect(
      hit('message/a').opensDiscussion,
      isFalse,
      reason: '没有会话主键就没有可打开的讨论',
    );
    expect(
      hit(
        'answer/a',
        kind: EvidenceKind.answer,
        conversationId: 'c',
      ).opensDiscussion,
      isFalse,
    );
    expect(hit('answer/a', kind: EvidenceKind.answer).opensLearning, isTrue);
    expect(hit('message/a').opensLearning, isFalse);
  });

  test('引用来源以材料与页码为键，记录版本随正文或更新时间变化', () {
    final materialId = 'material-1';
    final source = CitationSource(
      materialId: materialId,
      pageNo: 2,
      content: '正文',
    );
    expect(source.pageKey, ('material-1', 2));
    expect(source.materialTitle, isNull);

    final first = evidenceSourceVersion('正文', DateTime.utc(2026, 12, 22));
    expect(evidenceSourceVersion('正文', DateTime.utc(2026, 12, 22)), first);
    expect(
      evidenceSourceVersion('改过的正文', DateTime.utc(2026, 12, 22)),
      isNot(first),
    );
    expect(
      evidenceSourceVersion('正文', DateTime.utc(2026, 12, 23)),
      isNot(first),
    );
    expect(
      evidenceSourceVersion('正文', null),
      evidenceSourceVersion('正文', ''),
      reason: '没有更新时间时与空串按同一份文本算',
    );
  });
}

EvidenceHit hit(
  String identity, {
  EvidenceKind kind = EvidenceKind.message,
  bool literal = false,
  bool semantic = false,
  double score = 0.5,
  DateTime? createdAt,
  String? conversationId,
}) => EvidenceHit(
  kind: kind,
  identity: identity,
  title: '标题',
  snippet: '片段',
  matchedText: '原文',
  literal: literal,
  semantic: semantic,
  score: Score.clamp(score),
  location: EvidenceLocation(conversationId: conversationId),
  createdAt: createdAt,
);
