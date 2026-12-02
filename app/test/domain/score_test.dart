import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/score.dart';
import 'package:zhixin/domain/rules/score_weights.dart';

EvidenceHit _hit(String identity, Score score, {bool literal = false}) {
  return EvidenceHit(
    kind: EvidenceKind.message,
    identity: identity,
    title: '矩阵讨论',
    snippet: '片段 $identity',
    matchedText: '片段 $identity',
    literal: literal,
    score: score,
    location: const EvidenceLocation(
      conversationId: 'conv-1',
      messageId: 'msg-1',
    ),
  );
}

void main() {
  test('构造时把输入夹到 0–1', () {
    expect(Score.clamp(-3).value, 0);
    expect(Score.clamp(0).value, 0);
    expect(Score.clamp(0.42).value, 0.42);
    expect(Score.clamp(1).value, 1);
    expect(Score.clamp(9).value, 1);
  });

  test('NaN 视为没有相关度', () {
    expect(Score.clamp(double.nan), Score.zero);
    expect(Score.clamp(double.nan).value, 0);
  });

  test('按数值比较大小', () {
    expect(Score.clamp(0.8).compareTo(Score.clamp(0.3)), greaterThan(0));
    expect(Score.clamp(0.3).compareTo(Score.clamp(0.8)), lessThan(0));
    expect(Score.clamp(0.8).compareTo(Score.clamp(0.8)), 0);
    expect(Score.zero.compareTo(Score.one), lessThan(0));
  });

  test('同一数值相等且哈希一致，不同数值不相等', () {
    expect(Score.clamp(0.5), Score.clamp(0.5));
    expect(Score.clamp(0.5).hashCode, Score.clamp(0.5).hashCode);
    expect(Score.clamp(0.5) == Score.clamp(0.6), isFalse);
    expect(Score.clamp(-1), Score.zero);
    expect(Score.clamp(2), Score.one);
  });

  test('文本形式带三位小数，便于日志与断言阅读', () {
    expect(Score.clamp(0.5).toString(), 'Score(0.500)');
    expect(Score.zero.toString(), 'Score(0.000)');
  });

  group('计分权重', () {
    test('同一来源内原始位置或顺序越靠前，统一分数越大', () {
      expect(
        literalMatchScore(
          offset: 1,
          textLength: 100,
        ).compareTo(literalMatchScore(offset: 90, textLength: 100)),
        greaterThan(0),
      );
      expect(literalMatchScore(offset: 0, textLength: 100), Score.zero);
      expect(
        literalMatchScore(offset: 10, textLength: 100).compareTo(
          literalMatchScore(offset: 10, textLength: 100, kindPriority: 1),
        ),
        lessThan(0),
      );
      expect(
        crossSessionScore(0).compareTo(crossSessionScore(3)),
        greaterThan(0),
      );
    });

    test('越界输入被夹在 0–1，顺序保持字面命中在前、跨次作答在后', () {
      final literal = literalMatchScore(offset: 5, textLength: 1000);
      final literalMax = literalMatchScore(
        offset: 1,
        textLength: 100,
        kindPriority: 5,
      );
      final cross = crossSessionScore(0);
      final crossExhausted = crossSessionScore(1000);
      expect(literalMax, Score.one);
      expect(crossExhausted, Score.zero);
      expect(cross.value, closeTo(60 / 112, 1e-12));
      for (final score in [literal, cross]) {
        expect(score.value, inInclusiveRange(0, 1));
      }
      expect(literal.compareTo(cross), greaterThan(0));
    });
  });

  group('跨来源合并', () {
    test('原样命中在前，其余按统一分数从高到低', () {
      final bundle = EvidenceBundle.merge('矩阵', const EvidenceScope.userAll(), [
        _hit('message:1', Score.clamp(0.1)),
        _hit('message:2', crossSessionScore(0)),
        _hit(
          'message:3',
          literalMatchScore(offset: 1, textLength: 20),
          literal: true,
        ),
      ]);

      expect(bundle.hits.map((hit) => hit.identity), [
        'message:3',
        'message:2',
        'message:1',
      ]);
    });

    test('同一条证据被两路命中时保留原样命中那条', () {
      final bundle = EvidenceBundle.merge('矩阵', const EvidenceScope.userAll(), [
        _hit('message:1', Score.clamp(0.1)),
        _hit(
          'message:1',
          literalMatchScore(offset: 1, textLength: 20),
          literal: true,
        ),
      ]);

      expect(bundle.hits, hasLength(1));
      expect(bundle.hits.single.literal, isTrue);
    });
  });
}
