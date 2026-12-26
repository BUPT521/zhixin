/// 日期与 SQLite 时间文本的统一格式（01 D9）。
///
/// 页面、仓库和备份只从这里取日期字符串，避免各处自己补零。
library;

import '../models/time_values.dart';

/// `YYYY-MM-DD`，按设备本地时区。
String formatDate(DateTime day) {
  final local = day.toLocal();
  final month = local.month.toString().padLeft(2, '0');
  final date = local.day.toString().padLeft(2, '0');
  return '${local.year.toString().padLeft(4, '0')}-$month-$date';
}

/// `YYYY-MM-DDTHH:MM:SS.SSSZ`，UTC 毫秒 ISO-8601（01 D7、ADR-0125）。
String formatDateTime(DateTime time) {
  final utc = time.toUtc();
  String two(int value) => value.toString().padLeft(2, '0');
  String three(int value) => value.toString().padLeft(3, '0');
  return '${utc.year.toString().padLeft(4, '0')}-'
      '${two(utc.month)}-${two(utc.day)}'
      'T${two(utc.hour)}:${two(utc.minute)}:${two(utc.second)}.'
      '${three(utc.millisecond)}Z';
}

/// 两条存储的时刻文本是否表示同一时刻。
///
/// 同步回写可能把同一时刻写成 UTC 的 `Z` 或带本机偏移的 ISO-8601 文本，
/// 数据库文本比较与撤销快照不能用写法差异判断记录是否被他人改过。
bool sameStoredInstant(String? a, String? b) {
  if (a == b) return true;
  if (a == null || b == null) return false;
  final left = DateTime.tryParse(a);
  final right = DateTime.tryParse(b);
  return left != null && right != null && left.isAtSameMomentAs(right);
}

/// 解析数据库中的必需时刻；坏值必须暴露，不能伪装成当前时间。
DateTime requiredDateTime(String value) {
  final parsed = DateTime.tryParse(value);
  if (parsed == null) throw FormatException('无效的时间值：$value');
  return parsed.toUtc();
}

/// 还要等多久的短说明：一分钟以内写秒，一小时以内写分钟，再长写小时。
///
/// 限流给出的等待秒数动辄上万（验证码的收信预算用完时要等几个小时），界面直接
/// 写秒数读不出还剩多久；一律向上取整，避免提前放行之后再被拒绝一次。
String waitText(int seconds) {
  if (seconds >= 3600) return '${(seconds / 3600).ceil()} 小时';
  if (seconds > 60) return '${(seconds / 60).ceil()} 分钟';
  return '$seconds 秒';
}

/// 界面上的月日：`7月3日`，不带年份。
///
/// 日期标题、短时间与提交明细里的日期都按这一句写；各处原先各写一遍
/// `month月day日`，补零或换写法时容易漏掉一处。
String monthDay(DateTime time) {
  final local = time.toLocal();
  return '${local.month}月${local.day}日';
}

/// 计时读数：一小时以内写 `MM:SS`，超过一小时写 `H:MM:SS`。
///
/// 计时面板与通知文案共用同一句，避免各处自己补零。
String clockDuration(Duration elapsed) {
  final total = elapsed.inSeconds < 0 ? 0 : elapsed.inSeconds;
  String two(int value) => value.toString().padLeft(2, '0');
  final hours = total ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  final seconds = total % 60;
  return hours > 0
      ? '$hours:${two(minutes)}:${two(seconds)}'
      : '${two(minutes)}:${two(seconds)}';
}

/// 界面上的短时间：今天显示时刻，其余显示日期。
String shortTime(DateTime time, {DateTime? now}) {
  final local = time.toLocal();
  final current = (now ?? DateTime.now()).toLocal();
  final sameDay =
      local.year == current.year &&
      local.month == current.month &&
      local.day == current.day;
  final clock = ClockTime(local.hour, local.minute).format();
  if (sameDay) return clock;
  return '${monthDay(local)} $clock';
}

/// 查找结果和记忆出处可能跨年，显示原消息或作答发生的时间。
String sourceTime(DateTime time, {required DateTime now}) {
  final text = shortTime(time, now: now);
  final year = time.toLocal().year;
  return year == now.toLocal().year ? text : '$year年$text';
}

/// 备份可能跨年或在同一分钟内生成多份，列表和恢复确认都显示本地日期与秒。
String backupTimeText(DateTime? time) {
  if (time == null) return '时间未知';
  final local = time.toLocal();
  final clock = ClockTime(local.hour, local.minute).format();
  return '${formatDate(local)} $clock:${local.second.toString().padLeft(2, '0')}';
}

/// 可空时刻的说法：没有时间时写“时间未知”，否则按 [shortTime] 写。
///
/// 数据版本页、材料页的更正记录与恢复点都按这一句写；各处原先各写
/// 一遍“为空写时间未知”的三元，改的时候容易漏掉一处。
String timeText(DateTime? time, {DateTime? now}) =>
    time == null ? '时间未知' : shortTime(time, now: now);

/// 文件名里的紧凑日期：`YYYYMMDD`，与界面日期分开，不带分隔符。
String compactDate(DateTime time) => formatDate(time).replaceAll('-', '');

/// 解析可空时刻：缺失或空串返回 null，非空坏值仍抛错。
DateTime? optionalDateTime(String? value) {
  final text = value?.trim();
  if (text == null || text.isEmpty) return null;
  return requiredDateTime(text);
}
