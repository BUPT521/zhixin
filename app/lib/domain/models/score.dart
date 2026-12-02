/// 相关度分数：0 到 1 的闭区间，越大越相关，1 表示最相关。
///
/// 字面命中、跨次作答与索引候选都换算到同一区间，供排序与合并使用；其中字面
/// 命中与跨次作答的换算见 `domain/rules/score_weights.dart`，关键词与语义
/// 候选由索引一次给出，分数是引擎的融合分，只在同一批索引结果内部比较。
///
/// 构造时一律把输入夹到 0–1，包括负数、大于 1 的值与 NaN，因此 `value`
/// 始终在值域内，调用方不需要再判一次。
class Score implements Comparable<Score> {
  /// 把任意实数夹到 0–1；NaN 视为 0，表示没有相关度。
  factory Score.clamp(double value) {
    if (value.isNaN || value <= 0) return zero;
    if (value >= 1) return one;
    return Score._(value);
  }

  const Score._(this.value);

  /// 下限：没有相关度。
  static const Score zero = Score._(0);

  /// 上限：最相关。
  static const Score one = Score._(1);

  final double value;

  /// 按数值比较，供排序使用；分数越高排得越前。
  @override
  int compareTo(Score other) => value.compareTo(other.value);

  @override
  bool operator ==(Object other) => other is Score && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => 'Score(${value.toStringAsFixed(3)})';
}
