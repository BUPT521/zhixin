/// 首页的日期戳与问候：只按当前时刻和首页摘要拼一句话，不读主题，也不碰界面。
///
/// 问候的第二句有六种情况，按固定顺序取第一条成立的：首读失败、有待办且有继续
/// 入口、只有待办、第一条继续入口是未提交草稿、有继续入口、空库。写成纯函数，
/// 单测直接覆盖时段边界与六种情况，不必起 widget 测试。
library;

import '../application/continue_service.dart';
import 'format.dart';

/// 日期戳“12月12日 周六”：给下面那句问候一个时间锚点，读的人知道“今天”是哪天。
String nowDateStamp(DateTime now) => dayLabel(now);

/// 问候的第一句按时段，第二句按首页摘要；[home] 为空表示首读还没回来，只写第一句。
///
/// [failed] 为首读失败：第二句换成表里第一条，说明下面可以重试、输入框仍能用。
String nowGreeting(NowHome? home, DateTime now, {bool failed = false}) {
  final time = _timeGreeting(now.hour);
  if (failed) return '$time首页没读出来，下面可以重试；输入框照常能用。';
  if (home == null) return time;

  final pending = home.activity.pending;
  final entries = home.continueEntries;
  if (pending != null && entries.isNotEmpty) {
    final title = _clip(nowEntryTitle(entries.first));
    return '$time今天还有一件事等你开始，做完再接着看《$title》吧。';
  }
  if (pending != null) return '$time今天还有一件事等你开始。';
  if (entries.isEmpty) return '$time拍一道题、导入一份材料，或者直接问我。';

  final first = entries.first;
  final title = _clip(nowEntryTitle(first));
  if (first.hasDraft) return '$time《$title》还有一份草稿没交，接着写完吧。';
  return '$time上次停在《$title》，想接着来，还是问点新的？';
}

/// 继续入口的标题：计划用计划标题，讨论依次取标题、最近一次提问的第一行与类型名。
///
/// 问候与“上次停在这几处”的气泡卡都从这里取标题，两处的回退规则因此一致；问候
/// 另外截到 14 个字，卡片交给单行省略。
String nowEntryTitle(ContinueEntry entry) {
  final plan = entry.plan;
  if (plan != null) return plan.title.trim();
  final record = entry.record!;
  final title = record.title?.trim();
  if (title != null && title.isNotEmpty) return title;
  final line = record.lastUserMessage?.split('\n').first.trim();
  if (line != null && line.isNotEmpty) return line;
  return record.displayTitle;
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
