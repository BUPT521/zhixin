/// 事项截止日期的判定（docs/02 第 3.5 节、V5）。
///
/// 事项的截止日期由日期选择器写入，保存的是所选那一天零点，表示这一天结束之前
/// 做完；因此截止当天整天都算按时，次日零点起才算逾期。按自然日比较，而不是拿
/// 当前时刻与零点直接比，否则当天凌晨新建的事项一出现就标成逾期。
library;

import 'time_policy.dart';

/// 截止日期是否已经过去；没有截止日期时不算逾期。
bool planItemOverdue(DateTime? dueAt, DateTime now) {
  if (dueAt == null) return false;
  return naturalDay(dueAt).isBefore(naturalDay(now));
}
