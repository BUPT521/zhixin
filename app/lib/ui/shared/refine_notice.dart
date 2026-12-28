import 'format.dart';

/// 积分数字：整数不加小数，非整数保留一位；千位分隔与其余积分用法一致。
String pointsText(double points) => points == points.roundToDouble()
    ? groupDigits(points.round())
    : points.toStringAsFixed(1);

/// 精细解析一页之后的提示语，按本次是否扣费分开写。
///
/// [changed] 为假表示这一次没有得到新的正文；[chargedPoints] 是这一次实际结算
/// 的积分；[reusedPoints] 是命中本机已扣费回执时此前结算的积分，没有复用时为
/// 空。两者互斥，所以先判复用再判本次扣费。
String refinePageNotice({
  required int pageNo,
  required bool changed,
  required double chargedPoints,
  double? reusedPoints,
}) {
  final head = changed ? '已精细解析第 $pageNo 页' : '第 $pageNo 页无新结果';
  final reused = reusedPoints;
  if (reused != null) {
    final result = changed ? '第 $pageNo 页已复用' : '$head，已复用';
    return reused > 0 ? '$result，不重复扣积分' : '$result，未扣积分';
  }
  return chargedPoints > 0 ? '$head，消耗 ${pointsText(chargedPoints)} 积分' : head;
}

/// 按范围精细解析的进度行：积分只累计本次任务实际结算的部分，复用页不计入。
String refineRangeProgressText({
  required int from,
  required int to,
  required int completed,
  required int total,
  required double chargedPoints,
}) =>
    '第 $from–$to 页 · 已保存 $completed/$total 页 · 本次已扣 ${chargedPoints.toStringAsFixed(1)} 积分';

/// 范围任务里有多少页复用了此前的解析结果；这些页没有再次计费。
String refineRangeReuseText(int pages) => '其中 $pages 页复用此前已解析的结果，未再扣积分';
