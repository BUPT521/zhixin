import '../models/score.dart';

/// 字面命中的满分量程：起始位置分最高 10 分，加上类别加分最高 2 分。
const double _literalSpan = 12;

/// 跨次作答排在字面命中（1.0）之后，最高分取 60 / 112 ≈ 0.536，每往后一条
/// 递减，保证同一线程越靠前越高，且不会盖过字面命中。
const double _crossSessionWeight = 60 / 112;

/// 字面命中的分数：命中位置越靠前越高，题目加 2、作答加 1，没有找到位置时为 0。
///
/// [offset] 是命中起始位置（从 1 开始），[textLength] 是参与匹配的原文长度。
Score literalMatchScore({
  required int offset,
  required int textLength,
  int kindPriority = 0,
}) {
  if (offset <= 0) return Score.zero;
  final length = textLength <= 0 ? 1 : textLength;
  final position = (1 - (offset - 1) / length) * 10;
  return Score.clamp(
    (position + kindPriority).clamp(0.0, _literalSpan) / _literalSpan,
  );
}

/// 跨次作答的分数：同一线程里越靠前越高，从 [_crossSessionWeight] 起按步长递减。
Score crossSessionScore(int index) {
  final raw = 60 - index * 0.1;
  if (raw <= 0) return Score.zero;
  return Score.clamp((raw / 60).clamp(0.0, 1.0) * _crossSessionWeight);
}
