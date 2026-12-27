import 'format.dart';

const pointLimitError = '请输入 0 到 1,000,000 之间的整数。';

int? parsePointLimit(String text) {
  final input = text.trim();
  if (!RegExp(r'^[0-9]+$').hasMatch(input)) return null;
  final amount = int.tryParse(input);
  return amount != null && amount <= 1000000 ? amount : null;
}

String pointAmount(num value) {
  if (value == value.truncate()) return groupDigits(value.truncate());
  if (value > 0 && value < 0.000001) return '<0.000001';
  return value
      .toStringAsFixed(6)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}

/// 每日免费额度的说法：服务端以 0 表示不限。
String freeQuotaText(int freePoints) =>
    freePoints > 0 ? '每日免费额度 ${groupDigits(freePoints)} 积分' : '每日免费额度不限';

/// 只列当天实际使用的服务，按明细页的精度显示。
String modelUsageText({
  required double chatPoints,
  required double embeddingPoints,
  required double pdfPoints,
}) => [
  if (chatPoints > 0) '对话 ${pointAmount(chatPoints)} 分',
  if (embeddingPoints > 0) '语义检索 ${pointAmount(embeddingPoints)} 分',
  if (pdfPoints > 0) '图片与 PDF 识别 ${pointAmount(pdfPoints)} 分',
].join(' · ');

/// 购买积分的当日视图：今天已经从积分扣了多少、余额副本里还剩多少。
///
/// 两个数字各按自己的可用性显示：服务端没有开通收款时两个都不给，调用方按空串
/// 处理、不显示这一行；开通了收款但余额副本还没建好或账号还没有副本时只给已扣
/// 积分，这一行仍然要说明今天扣了多少，不因为缺少剩余而整行藏掉。个人 API
/// 直接使用购买积分，应用内免费额度还有剩余时也可能已经核销。
String pointsQuotaText({
  required int? chargedPoints,
  required int? remainingPoints,
}) {
  final charged = chargedPoints;
  final remaining = remainingPoints;
  if (charged == null && remaining == null) return '';
  final left = remaining == null ? '' : '剩余 ${groupDigits(remaining)} 分';
  if (charged == null) return '$left。';
  final used = charged <= 0 ? '今日未扣积分' : '今天已从积分扣除 ${groupDigits(charged)} 分';
  return left.isEmpty ? '$used。' : '$used，$left。';
}
