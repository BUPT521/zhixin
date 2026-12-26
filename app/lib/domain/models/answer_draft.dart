import 'question.dart';

/// 草稿的三项内容：答案步骤、思路与作答图片。
class AnswerDraft {
  const AnswerDraft({
    this.answer = '',
    this.solution = '',
    this.images = const [],
  });

  factory AnswerDraft.from(Attempt? attempt) {
    if (attempt == null) return const AnswerDraft();
    return AnswerDraft(
      answer: attempt.answerText,
      solution: attempt.approach,
      images: attempt.imageHashes,
    );
  }

  /// 旧作答两栏只在读回时合并。此后每次保存只写统一文本，避免重复追加。
  factory AnswerDraft.forEditing(Attempt? attempt) => AnswerDraft(
    answer: attempt?.fullAnswerText ?? '',
    images: attempt?.imageHashes ?? const [],
  );

  final String answer;
  final String solution;

  /// 作答图片的内容哈希，按添加顺序排列（01 `attempt.image_hashes_json`）。
  final List<String> images;

  bool get hasContent =>
      answer.trim().isNotEmpty ||
      solution.trim().isNotEmpty ||
      images.isNotEmpty;

  @override
  bool operator ==(Object other) =>
      other is AnswerDraft &&
      other.answer.trim() == answer.trim() &&
      other.solution.trim() == solution.trim() &&
      _sameImages(other.images, images);

  @override
  int get hashCode =>
      Object.hash(answer.trim(), solution.trim(), Object.hashAll(images));

  static bool _sameImages(List<String> left, List<String> right) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (left[index] != right[index]) return false;
    }
    return true;
  }
}
