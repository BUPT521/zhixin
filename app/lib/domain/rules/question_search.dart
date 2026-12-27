import '../models/evidence.dart';
import '../models/question.dart' show QuestionText;
import 'query_shape.dart';
import 'search_terms.dart';
import 'time_format.dart';

Map<QuestionField, String> questionFields(String storedStem, String solution) {
  final body = QuestionText.decode(storedStem);
  return {
    if (body.title.trim().isNotEmpty) QuestionField.title: body.title,
    if (body.stem.trim().isNotEmpty && body.stem != body.title)
      QuestionField.stem: body.stem,
    if (solution.trim().isNotEmpty) QuestionField.referenceSolution: solution,
  };
}

Map<QuestionField, String> answerFields(
  String answer,
  String approach,
  String feedback,
) {
  final extra = approach.trim();
  return {
    if (answer.trim().isNotEmpty) QuestionField.answer: answer,
    if (extra.isNotEmpty &&
        answer.trim() != extra &&
        !answer.trim().endsWith('\n$extra'))
      QuestionField.approach: approach,
    if (feedback.trim().isNotEmpty) QuestionField.feedback: feedback,
  };
}

/// 一题保留一行，行内的不同出处仍能分别回到原题或当时的提交。
class QuestionMatch {
  const QuestionMatch(
    this.hit,
    this.field,
    this.excerpt, {
    required this.literal,
  });

  final EvidenceHit hit;
  final QuestionField field;
  final String excerpt;
  final bool literal;

  String label(DateTime now, {int? submission}) {
    final time = hit.createdAt;
    return [
      field.label,
      if (submission != null) '第 $submission 次提交',
      if (hit.kind == EvidenceKind.answer && time != null)
        sourceTime(time, now: now),
    ].join(' · ');
  }
}

/// 每段单独截取原文。即使检索词同时出现在答案和反馈里，两段也各自保留。
List<QuestionMatch> questionMatches(
  Iterable<EvidenceHit> hits,
  String rawQuery,
) {
  final shape = shapeQuery(rawQuery);
  if (shape.isEmpty) return const [];
  final query = shape.text;
  final exact = <QuestionMatch>[];
  final related = <QuestionMatch>[];
  late final terms = shape.literal
      ? [query]
      : searchTerms(shape.libraryKeywords, maxTerms: 16);
  for (final hit in hits) {
    if (hit.kind == EvidenceKind.answer && hit.location.attemptId == null) {
      continue;
    }
    final before = related.length;
    for (final field in hit.questionFields.entries) {
      final value = field.value;
      final literal = literalMatchIndex(value, query) >= 0;
      if (!literal) {
        if (hit.literal) continue;
        final lower = value.toLowerCase();
        if (terms.every((term) => !lower.contains(term.toLowerCase()))) {
          continue;
        }
      }
      final excerpt = searchSnippet(
        value,
        literal ? [query] : terms,
        literal: literal,
        preferShared: true,
        limit: 64,
      );
      (literal ? exact : related).add(
        QuestionMatch(hit, field.key, excerpt, literal: literal),
      );
    }
    if (!hit.literal && exact.isEmpty && related.length == before) {
      related.addAll(_indexExcerpts(hit));
    }
  }
  if (exact.isNotEmpty) return exact;
  if (terms.length < 2) return related;
  final shared = <QuestionMatch>[];
  final partial = <QuestionMatch>[];
  for (final match in related) {
    (containsSearchTerms(match.excerpt, terms) ? shared : partial).add(match);
  }
  return [...shared, ...partial];
}

/// 索引片段可能跨过作答和反馈的分界。先在原文中核对位置，再分别引用涉及的段落。
Iterable<QuestionMatch> _indexExcerpts(EvidenceHit hit) sync* {
  String normalize(String value) =>
      value.replaceAll(RegExp(r'\s+'), ' ').trim();
  final snippet = normalize(hit.snippet)
      .replaceAll(RegExp(r'^…|…$'), '')
      .trim();
  if (snippet.isEmpty) return;
  final text = normalize(hit.text);
  final start = text.indexOf(snippet);
  if (start < 0) return;
  final end = start + snippet.length;
  var cursor = 0;
  for (final field in hit.questionFields.entries) {
    final original = normalize(field.value);
    final at = text.indexOf(original, cursor);
    if (at < 0) continue;
    cursor = at + original.length;
    if (at >= end || cursor <= start) continue;
    final phrase = text
        .substring(start.clamp(at, cursor), end.clamp(at, cursor))
        .trim();
    if (phrase.isEmpty) continue;
    yield QuestionMatch(
      hit,
      field.key,
      searchSnippet(original, [phrase], limit: 64),
      literal: false,
    );
  }
}
