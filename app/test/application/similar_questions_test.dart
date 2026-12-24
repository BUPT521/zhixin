import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/similar_questions.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';

Tag _tag(String title, {bool pinned = false}) =>
    Tag(id: 'tag-$title', title: title, isPinned: pinned);

Question _question({
  required String id,
  required String stem,
  List<Tag> tags = const [],
}) => Question(id: id, stem: stem, tags: tags);

void main() {
  test('相似题只按非常用标签打分，共同常用标签不把同门题都算成相似', () {
    final source = _question(
      id: 'q1',
      stem: '求函数极限',
      tags: [_tag('高等数学', pinned: true), _tag('极限')],
    );
    final sameCourse = _question(
      id: 'q2',
      stem: '求矩阵的秩',
      tags: [_tag('高等数学', pinned: true)],
    );
    final sharedLoose = _question(
      id: 'q3',
      stem: '求数列的通项',
      tags: [_tag('高等数学', pinned: true), _tag('极限')],
    );

    final ranked = rankSimilarQuestions(
      source: source,
      candidates: [sameCourse, sharedLoose],
    );

    expect(ranked.map((item) => item.question.id), isNot(contains('q2')));
    final hit = ranked.singleWhere((item) => item.question.id == 'q3');
    expect(hit.sharedTags, ['极限']);
    expect(hit.reason, '同标签：极限');
  });

  test('题干相近但没有共同标签的题目仍然列在相似题里', () {
    final source = _question(id: 'q1', stem: '求函数 f(x)=sin x / x 的极限');
    final candidate = _question(id: 'q2', stem: '求函数 f(x)=sin x / x 的极限是多少');

    final ranked = rankSimilarQuestions(
      source: source,
      candidates: [candidate],
    );

    expect(ranked.single.question.id, 'q2');
    expect(ranked.single.sharedTags, isEmpty);
    expect(ranked.single.reason, '题干相近');
  });

  test('题干规范化忽略英文字母大小写', () {
    expect(normalizedQuestionStem('Find X!'), 'findx');
    expect(
      stemSimilarity(
        normalizedQuestionStem('Find X'),
        normalizedQuestionStem('find x'),
      ),
      1,
    );
  });
}
