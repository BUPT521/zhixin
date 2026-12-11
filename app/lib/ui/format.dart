import 'dart:async';

import '../domain/models/time_values.dart';
import '../domain/rules/time_format.dart';
import '../domain/rules/weekdays.dart';

// 星期名在 domain/rules/weekdays.dart 里只写一份，这里转出给界面使用。
export '../domain/rules/weekdays.dart' show weekdayLabel;
// 等待时长、短时间与紧凑日期的写法共用一份，见 domain/rules/time_format.dart。
export '../domain/rules/time_format.dart' show compactDate, shortTime, waitText;
// 字节数的写法与数据包预算、服务端拒绝共用一份，见 domain/rules/byte_size.dart。
export '../domain/rules/byte_size.dart' show formatBytes;

String clockOf(DateTime time) => ClockTime(time.hour, time.minute).format();

String dayLabel(DateTime time) =>
    '${time.month}月${time.day}日 ${weekdayLabel(time.weekday)}';

/// 日期分组的标题：今天与昨天写相对说法，其余写日期与星期。
///
/// 记录页按日期分组时用这一份。
String relativeDayHeading(DateTime date, {DateTime? now}) {
  final current = now ?? DateTime.now();
  final today = DateTime(current.year, current.month, current.day);
  final day = DateTime(date.year, date.month, date.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return '今天 · ${dayLabel(date)}';
  if (diff == 1) return '昨天 · ${dayLabel(date)}';
  return dayLabel(date);
}

/// 一段日期的月日区间，两侧都只写月与日。
String monthDayRange(DateTime start, DateTime end) =>
    '${start.month}月${start.day}日 – ${end.month}月${end.day}日';

String dateText(DateTime? date) => date == null ? '未定' : formatDate(date);

/// 按每日免费额度算出的天数：十以下保留一位小数，十以上取整。
String quotaDays(double days) {
  if (days >= 10) return days.round().toString();
  return _trimZero(days);
}

/// 整数加千位分隔；积分数量用它。
String groupDigits(int value) => _group(value);

String _trimZero(double value) {
  final text = value.toStringAsFixed(1);
  return text.endsWith('.0') ? text.substring(0, text.length - 2) : text;
}

String _group(int value) {
  final digits = value.abs().toString();
  final buffer = StringBuffer(value < 0 ? '-' : '');
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
    buffer.write(digits[i]);
  }
  return buffer.toString();
}

String statusLabel(String status) => switch (status) {
  'open' => '未作答',
  'unjudged' => '未判断',
  'wrong' => '待处理',
  'correct' => '做对过',
  _ => status,
};

/// 设备标识脱敏：去掉首尾空白，只保留前 [keep] 位，短的标识原样返回。
///
/// 设备标识只用于区分来源，界面不显示整串（ADR-0048）；需要省略整段说明时
/// 判断返回值是否为空串。数据版本页与账号页原先各写一份，这里只留一处。
String maskedDeviceId(String? deviceId, {int keep = 8}) {
  assert(keep > 0, '至少保留一位');
  final value = deviceId?.trim() ?? '';
  if (value.isEmpty || value.length <= keep) return value;
  return value.substring(0, keep);
}

/// 防抖的默认等待：输入停下这么久之后才发起查找，免得每敲一个字都读一遍库。
const Duration kDebounceDelay = Duration(milliseconds: 250);

/// 输入停下之后再动作的定时器；连续调用只保留最后一次。
///
/// 材料页、材料列表与材料选择器原先各写一份 `Timer` 与取消逻辑，这里合成一个
/// 对象：`call` 换成新的等待，[cancel] 撤掉尚未执行的一次，[dispose] 供
/// `State.dispose` 调用。
class Debouncer {
  Debouncer({this.duration = kDebounceDelay});

  /// 从最后一次调用起等待的时长。
  final Duration duration;

  Timer? _timer;

  /// 是否还有一次等待没有执行。
  bool get isPending => _timer?.isActive ?? false;

  /// 重新计时；之前排着的那一次不再执行。
  void call(void Function() action) {
    _timer?.cancel();
    _timer = Timer(duration, action);
  }

  /// 撤掉尚未执行的一次；已经执行的不受影响。
  void cancel() {
    _timer?.cancel();
    _timer = null;
  }

  void dispose() => cancel();
}
