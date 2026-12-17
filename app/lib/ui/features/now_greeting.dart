/// 首页的问候、继续行标题、相对时间与截止日期写法：只做纯文本计算，不读
/// 主题，也不碰界面。
///
/// 问候只说一句和今天有关、且温故区没写的事，按固定顺序取第一条成立的：
/// 首读失败、空库、未提交的草稿、专注计时、快到期的事项、仅时段问候。到期题数
/// 已经写在温故区的大数字里，问候不再重复。
library;

import '../../application/continue_service.dart';
import '../../domain/models/conversation.dart';
import '../../domain/rules/time_format.dart' show clockDuration, monthDay;
import '../shared/format.dart';

/// 日期戳“12月12日 周六”：读的人知道“今天”是哪天。
String nowDateStamp(DateTime now) => dayLabel(now);

/// 今天页的问候：时段开头加一句与今天有关的事；[home] 为空表示首读还没回来。
///
/// [failed] 为首读失败：说明下面可以重试、输入框仍能用。
/// [focusing] / [focusPending] / [focusElapsed] 来自应用根上的专注计时。
/// [roundQuestionIds] 是这一轮已经开始的题号，用来把草稿写成“这一轮的第 N 题”。
String nowGreeting(
  NowHome? home,
  DateTime now, {
  bool failed = false,
  bool focusing = false,
  bool focusPending = false,
  Duration focusElapsed = Duration.zero,
  List<String> roundQuestionIds = const [],
}) {
  final time = _timeGreeting(now.hour);
  if (failed) return '$time今天页没读出来，下面可以重试；输入框照常能用。';
  if (home == null) return time;
  if (home.libraryEmpty) {
    return '$time从一道题或一份讲义开始，之后的复习和统计都会出现在这里。';
  }

  final draft = home.continueEntries
      .whereType<DraftContinueEntry>()
      .firstOrNull;
  if (draft != null) {
    final index = roundQuestionIds.indexOf(draft.questionId);
    if (index >= 0) {
      return '$time这一轮的第 ${index + 1} 题还有一份草稿没交。';
    }
    return '$time还有一份草稿还没交。';
  }

  if (focusPending) return '$time专注计时还在等确认，打开计时面板确认时长。';
  if (focusing) {
    return '$time专注计时中，已经过去 ${clockDuration(focusElapsed)}。';
  }

  final items = home.activity.upcomingItems;
  if (items.isNotEmpty) {
    final first = _clip(items.first.title);
    if (items.length == 1) return '$time还有一件事快到期：「$first」。';
    return '$time还有 ${items.length} 件事快到期，最急的是「$first」。';
  }
  return time;
}

/// 继续入口的标题：草稿用题干摘要，材料用书名，讨论沿用讨论标题规则。
String nowEntryTitle(ContinueEntry entry) => switch (entry) {
  DraftContinueEntry(:final title) => title,
  MaterialContinueEntry(:final title) => title,
  ConversationContinueEntry(:final record) => _conversationTitle(record),
};

String _conversationTitle(ConversationRecord record) {
  final title = record.title.trim();
  if (title.isNotEmpty) return title;
  final line = record.lastUserMessage?.split('\n').first.trim();
  if (line != null && line.isNotEmpty) return line;
  return record.displayTitle;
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
  final day = DateTime(local.year, local.month, local.day);
  final today = DateTime(current.year, current.month, current.day);
  final days = today.difference(day).inDays;
  if (days == 0) return '${elapsed.inHours} 小时前';
  if (days == 1) return '昨天';
  if (local.year == current.year) return monthDay(local);
  return '${local.year}年${monthDay(local)}';
}

/// 事项右侧的截止说法：今天、明天、已过期 N 天，其余写月日。
String nowDueLabel(DateTime dueAt, DateTime now) {
  final due = dueAt.toLocal();
  final current = now.toLocal();
  final today = DateTime(current.year, current.month, current.day);
  final day = DateTime(due.year, due.month, due.day);
  final days = day.difference(today).inDays;
  if (days < 0) return '已过期 ${-days} 天';
  if (days == 0) return '今天';
  if (days == 1) return '明天';
  if (due.year == current.year) return monthDay(due);
  return '${due.year}年${monthDay(due)}';
}

/// 截止日是否已经早于今天（按设备本地自然日）。
bool nowDueOverdue(DateTime dueAt, DateTime now) {
  final due = dueAt.toLocal();
  final current = now.toLocal();
  final today = DateTime(current.year, current.month, current.day);
  return DateTime(due.year, due.month, due.day).isBefore(today);
}

/// 五个时段的第一句：5–11 早上，11–13 中午，13–18 下午，18–23 晚上，其余是深夜。
String _timeGreeting(int hour) {
  if (hour >= 5 && hour < 11) return '早上好。';
  if (hour >= 11 && hour < 13) return '中午好。';
  if (hour >= 13 && hour < 18) return '下午好。';
  if (hour >= 18 && hour < 23) return '晚上好。';
  return '这么晚还在学。';
}

/// 标题超过 14 个字截断加省略号：再长就会把问候挤成三行以上。
String _clip(String text, {int max = 14}) =>
    text.length <= max ? text : '${text.substring(0, max)}…';
