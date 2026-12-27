/// 对话首屏的问候、待办时间与相对时间写法：只做纯文本计算，不读主题，也不碰
/// 界面。
///
/// 首屏的待办区块已经逐行写出开始时间与到期时间，问候不再重复数量，只按空库
/// 与时段给一句。标题、相对时间与时间说法供待办与最近讨论两节共用。
library;

import '../../application/continue_service.dart';
import '../../domain/models/conversation.dart';
import '../../domain/models/study.dart';
import '../../domain/models/time_values.dart';
import '../../domain/rules/text.dart';
import '../shared/format.dart';

/// 首读期间和失败后都保留时段问候，失败原因与重试只在内容区说明。
String nowGreeting(NowHome? home, DateTime now) => _timeGreeting(now.hour);

/// 最近讨论的标题：记录标题，其次最后一条用户消息的首行，最后回退显示名。
String nowDiscussionTitle(ConversationRecord record) {
  final title = record.title.trim();
  if (title.isNotEmpty) return title;
  final line = record.lastUserMessage?.split('\n').first.trim();
  if (line != null && line.isNotEmpty) return line;
  return record.displayTitle;
}

/// 仅摘录用户最后一条消息。标题已经取自这句话时不重复，也不拿搭子的回答补空。
String? nowDiscussionExcerpt(ConversationRecord record) {
  if (record.title.trim().isEmpty) return null;
  final message = record.lastUserMessage?.trim();
  if (message == null || message.isEmpty || message == record.title.trim()) {
    return null;
  }
  return truncateCodePoints(message, 100);
}

/// 最近时间：不到一分钟写“刚刚”，一小时内写分钟，当天写小时，昨天写“昨天”，
/// 更早写月日（跨年时带年份）。
String nowRelativeTime(DateTime time, DateTime now) {
  final local = time.toLocal();
  final current = now.toLocal();
  var elapsed = current.difference(local);
  if (elapsed.isNegative) elapsed = Duration.zero;
  if (elapsed.inMinutes < 1) return '刚刚';
  if (elapsed.inMinutes < 60) return '${elapsed.inMinutes} 分钟前';
  final days = _calendarDay(current).difference(_calendarDay(local)).inDays;
  if (days == 0) return '${elapsed.inHours} 小时前';
  if (days == 1) return '昨天';
  if (local.year == current.year) return monthDay(local);
  return '${local.year}年${monthDay(local)}';
}

// 按本地年月日计算天数，避免夏令时切换使相邻零点只相隔 23 小时。
DateTime _calendarDay(DateTime local) =>
    DateTime.utc(local.year, local.month, local.day);

/// 待办的开始时间：今天、明天、月日；带时刻时在后面接上钟点。
///
/// 没有开始日期时返回空串，行尾不写状态；开始日期只到天的待办写“今天”“明天”
/// 或月日，带时刻的写“今天 09:00”这种形式（[ClockTime] 固定 24 小时制）。
String todoStartLabel(DateTime? startAt, DateTime now) {
  if (startAt == null) return '';
  final start = startAt.toLocal();
  final current = now.toLocal();
  final days = _calendarDay(start).difference(_calendarDay(current)).inDays;
  final String date;
  if (days == 0) {
    date = '今天';
  } else if (days == 1) {
    date = '明天';
  } else if (days == -1) {
    date = '昨天';
  } else if (start.year == current.year) {
    date = monthDay(start);
  } else {
    date = '${start.year}年${monthDay(start)}';
  }
  return _withStartTime(date, startAt);
}

/// 待办面板固定显示月日，时刻与首屏的待办行保持一致。
String todoStartDetail(DateTime startAt) =>
    _withStartTime(monthDay(startAt), startAt);

/// 完成前后都能看出待办指向何处，关联未到齐时不推断目标。
String? todoLinkLabel(PlanItem item) {
  if (item.hasUnavailableTargets) {
    return item.targets.isEmpty ? '关联内容暂时无法打开' : '部分关联内容暂时无法打开';
  }
  if (item.targets.isEmpty) return null;
  if (item.targets.length > 1) return '关联 ${item.targets.length} 项内容';
  return item.targets.single.isQuestion ? '关联题目' : '关联材料';
}

String _withStartTime(String date, DateTime startAt) {
  final start = startAt.toLocal();
  // 只选日期时仓库返回本地零点，明确选了 00:00 时返回 UTC 时刻。
  if (!startAt.isUtc && start.hour == 0 && start.minute == 0) return date;
  return '$date ${ClockTime(start.hour, start.minute).format()}';
}

/// 只显示建议日期，经过这一天也不视为用户错过了自己的安排。
String dueReviewLabel(DateTime dueAt, DateTime now) {
  final due = dueAt.toLocal();
  final date = DateTime(due.year, due.month, due.day);
  return '建议复习日：${todoStartLabel(date, now)}';
}

/// 五个时段的第一句：5–11 早上，11–13 中午，13–18 下午，18–23 晚上，其余是深夜。
String _timeGreeting(int hour) {
  if (hour >= 5 && hour < 11) return '早上好。';
  if (hour >= 11 && hour < 13) return '中午好。';
  if (hour >= 13 && hour < 18) return '下午好。';
  if (hour >= 18 && hour < 23) return '晚上好。';
  return '你好。';
}
