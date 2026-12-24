/// 只读相似题：按同标签交集与去除空白后的题干相似度挑出关联题目（ADR-0154 决定 3、02 §3.4）。
///
/// 相似题只用于在题目页旁看一眼相关题目，不改原题、不写回执；这里只做纯计算，
/// 取数由 `LearningService.similarQuestions` 负责。
library;

import '../domain/models/question.dart';

/// 一条只读相似题：关联题目、共同标签与题干相似度（0 到 1）。
class SimilarQuestion {
  const SimilarQuestion({
    required this.question,
    this.sharedTags = const [],
    this.stemSimilarity = 0,
  });

  final Question question;

  /// 与原题共有的标签名称，按候选题目里的写法保留。
  final List<String> sharedTags;

  /// 去除空白与标点后的题干二元组重合度；无法比较时为 0。
  final double stemSimilarity;

  bool get sharesTag => sharedTags.isNotEmpty;

  /// 界面上的一句话来源：先说共同标签，没有标签时只说题干相近。
  String get reason {
    if (sharedTags.isEmpty) return '题干相近';
    if (sharedTags.length == 1) return '同标签：${sharedTags.single}';
    return '同标签：${sharedTags.first} 等 ${sharedTags.length} 个';
  }
}

/// 题干相似度门槛：规范化后的题干二元组重合达到一半才算相似。
///
/// 只按字面比较，不做语义判断；同义改写、换数字的题目不会命中，需要靠标签关联。
const double similarStemThreshold = 0.5;

/// 题干里代表“没有文字”的占位说明，不参与相似比较。
const Set<String> _stemPlaceholders = {'', '图片题目', '图片题', '拍照提问', '拍一道题'};

/// 去除空白与标点后的题干；只剩占位说明或空串时返回空串。
String normalizedQuestionStem(String stem) {
  final text = stem
      .replaceAll(RegExp(r'[\s\p{P}]', unicode: true), '')
      .toLowerCase();
  return _stemPlaceholders.contains(text) ? '' : text;
}

/// 从候选里挑出相似题：同标签交集优先，其次题干相似度，都不沾的不列出。
///
/// [source] 是当前查看的题，[candidates] 是题库候选；结果不含原题自己与被删除
/// 的题，最多 [limit] 条。排序先比共同标签数，再比题干相似度，最后按更新时间
/// 与主键定序，同一份题库每次得到同样的顺序。
List<SimilarQuestion> rankSimilarQuestions({
  required Question source,
  required Iterable<Question> candidates,
  int limit = 3,
}) {
  if (limit <= 0) return const [];
  final sourceStem = normalizedQuestionStem(source.stem);
  // 常用标签（原课程）是所有同门题共有的，按它打分会让同一门课的题全部相似；
  // 相似题只比较非常用标签（清单 B5）。
  final sourceTags = <String>{
    for (final tag in source.looseTags)
      if (tag.title.trim().isNotEmpty) tag.title.trim().toLowerCase(),
  };
  final ranked = <SimilarQuestion>[];
  for (final candidate in candidates) {
    if (candidate.id == source.id || candidate.deletedAt != null) continue;
    final stem = normalizedQuestionStem(candidate.stem);
    final shared = <String>[
      for (final tag in candidate.looseTags)
        if (sourceTags.contains(tag.title.trim().toLowerCase()))
          tag.title.trim(),
    ];
    final similarity = sourceStem.isEmpty || stem.isEmpty
        ? 0.0
        : stemSimilarity(sourceStem, stem);
    // 图片题没有题干，只能靠同标签关联；两样都不沾的不算相似题。
    if (shared.isEmpty && similarity < similarStemThreshold) continue;
    ranked.add(
      SimilarQuestion(
        question: candidate,
        sharedTags: shared,
        stemSimilarity: similarity,
      ),
    );
  }
  ranked.sort((left, right) {
    final tags = right.sharedTags.length.compareTo(left.sharedTags.length);
    if (tags != 0) return tags;
    final similarity = right.stemSimilarity.compareTo(left.stemSimilarity);
    if (similarity != 0) return similarity;
    final leftAt = left.question.updatedAt ?? left.question.createdAt;
    final rightAt = right.question.updatedAt ?? right.question.createdAt;
    if (leftAt != null && rightAt != null && leftAt != rightAt) {
      return rightAt.compareTo(leftAt);
    }
    return left.question.id.compareTo(right.question.id);
  });
  return ranked.take(limit).toList(growable: false);
}

/// 两段规范化题干的重合度：按二元组出现的次数算 Dice 系数，完全相同为 1。
double stemSimilarity(String left, String right) {
  if (left == right) return 1;
  final leftGrams = _bigrams(left);
  final rightGrams = _bigrams(right);
  if (leftGrams.isEmpty || rightGrams.isEmpty) return 0;
  final remaining = <String, int>{...rightGrams};
  var overlap = 0;
  for (final entry in leftGrams.entries) {
    final count = remaining[entry.key] ?? 0;
    if (count <= 0) continue;
    final used = count < entry.value ? count : entry.value;
    overlap += used;
    remaining[entry.key] = count - used;
  }
  final total = _gramCount(leftGrams) + _gramCount(rightGrams);
  return total == 0 ? 0 : 2 * overlap / total;
}

/// 一段文字里相邻两个字符出现的次数（按码位切分，避免把代理对拆开）。
Map<String, int> _bigrams(String text) {
  final runes = text.runes.toList(growable: false);
  final counts = <String, int>{};
  for (var i = 0; i + 1 < runes.length; i++) {
    final gram = String.fromCharCodes([runes[i], runes[i + 1]]);
    counts[gram] = (counts[gram] ?? 0) + 1;
  }
  return counts;
}

int _gramCount(Map<String, int> grams) =>
    grams.values.fold(0, (total, count) => total + count);
