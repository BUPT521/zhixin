/// 为本轮选择用户明确问到的未完成事项。只按请求中的范围缩小候选，
/// 找不到匹配项时不以其他私人的安排补足。
library;

import '../models/study.dart';
import 'time_policy.dart';

/// 只有明确查看日程、安排学习或询问待办先后时才读取个人事项。
bool wantsPlanContext(String query) => planIntent(query) != null;

final _date = RegExp(
  '(?:今天|今日|明天|后天)?(?:上午|下午|晚上)|今晚|明晚|今天|今日|明天|后天|'
  '下周末|这周末|本周末|周末|本周|这周|下周',
);
final _hours = RegExp(
  r'(?:从)?(\d{1,2})(?:点|[:：]([0-5]\d))(?:到|至|-|—)'
  r'(\d{1,2})(?:点|[:：]([0-5]\d))(?:之间|期间|的)?[，,]?',
);
final _ignore = RegExp('不要|别查|别看|别用|别读|不需要|不必|不用|无需|忽略|不参考|排除|禁止|请勿');
final _basis = RegExp(
  r'^(?:请)?(?:根据|按|按照|参考|结合)(?:我的)?(?:当前|已有|现有)?(?:待办(?:清单|事项)?|日程)[，,]?',
);
final _budget = RegExp(
  r'^(?:我)?(?:只有|只剩|还有|剩下|有)?[零一二两三四五六七八九十半\d]+(?:小时|分钟)(?:的?时间)?[，,]?',
);
final _pending = RegExp(
  r'^(?:我)?(?:还)?(?:有)?(?:哪些|什么|多少|几件|几项)(?:事(?:情|项)?|任务|待办)?(?:还)?(?:没(?:有)?(?:做|完成|办|处理)(?:完)?|未(?:完成|做|办)|要做|要处理)$',
);
final _priority = RegExp(
  r'^(?:我)?(?:该|应该|要)?(?:哪(?:一)?(?:项|件事|个任务)(?:最急|最紧急|最重要|优先|先做)|'
  r'(?:优先|先)(?:做|处理|完成)(?:哪(?:个|项|件事|一件|一个|一项)|什么))$',
);
final _studyChoice = RegExp(
  r'^(?:我)?(?:该|应该|要)?(?:先|优先)?(?:学|学习|复习|预习)(?:什么|哪(?:一)?(?:门|科|章|节|课|部分))$|'
  r'^(?:我)?(?:该|应该|要)?(?:先|优先)(?:做|复习|练)哪(?:一)?道题$',
);
final _planning = RegExp(
  r'^(?:(?:怎么|如何|怎样)(?:来)?)?(?:安排|规划|制定|调整|排|制订)(?:一下|一份|一个|下|一排)?(?:我的)?',
);
final _lookup = RegExp(
  r'^(?:查看|查一下|查查|看看|看一下|只看|列出|列一下|显示|告诉我|查询|整理|梳理|找出|结合|根据|按照|参考)?'
  r'(?:我的|我|个人)?(?:还|都)?(?:有(?:哪些|什么|多少|几项|什么样的))?',
);
final _list = RegExp(
  r'^(.*?)(?:待办(?:事项|清单|列表)?|事项|日程(?:安排|表)?|任务(?:清单|列表)?|计划(?:表)?|安排)'
  r'((?:还有|有|都有)?(?:哪些|什么|几项|多少|哪些没做)|是什么|怎么排|怎么安排|哪项最急)?$',
);
final _studyLabel = RegExp(r'(?:学习|复习|预习|备考)(?:时间|顺序|内容)?$');
final _exerciseTitle = RegExp(r'错题|试卷|习题|刷题|练习题|做.*题|第.*题');
final _learningTitle = RegExp(
  r'^(?:学习|复习|预习|备考|练习|背诵|背.*单词|(?:读|写|看|整理|完成|提交).*(?:作业|讲义|笔记))|'
  r'(?:学习|复习|预习|备考|练习|作业|讲义|笔记)$',
);

/// 未识别的限定保留为标题条件，不能因匹配了“安排”就带入整份待办。
PlanIntent? planIntent(String query) {
  var text = query.trim().replaceAll(RegExp(r'\s+'), '');
  if (text.isEmpty || _ignore.hasMatch(text)) return null;
  final beforeExam = RegExp(
    r'^(?:我)?(?:考前|考试前|离考试)(?:还剩|还有|只剩)?(\d{1,2})天[，,]?(?:怎么|怎样|如何)(?:安排)?(?:学习|复习|备考)[呢吗？?。]*$',
  ).firstMatch(text);
  if (beforeExam != null) {
    return PlanIntent._('', '', true, days: int.parse(beforeExam[1]!));
  }
  final dates = _date.allMatches(text);
  if (dates.length > 1) return null;
  final date = dates.firstOrNull?.group(0) ?? '';
  if (date.isNotEmpty) {
    text = text.replaceFirst(RegExp('$date的?'), '');
  }
  ({int from, int until})? minutes;
  final times = _hours.allMatches(text);
  if (times.length > 1) return null;
  if (times.firstOrNull case final time?) {
    if (date.contains('周')) return null;
    final afternoon = date.contains('晚') || date.endsWith('下午');
    int read(int index) {
      final hour = int.parse(time[index]!);
      final pm = afternoon && hour > 0 && hour < 12 && time[index + 1] == null;
      return (hour + (pm ? 12 : 0)) * 60 + int.parse(time[index + 1] ?? '0');
    }

    final from = read(1);
    final until = read(3);
    if (until <= from || until > 1440 || (afternoon && from < 720)) {
      return null;
    }
    minutes = (from: from, until: until);
    text = text.replaceFirst(time[0]!, '');
  }
  text = text
      .replaceFirst(RegExp(r'[吗呢吧？?。！!]+$'), '')
      .replaceFirst(RegExp(r'^(?:我)?(?:目前|现在|接下来|接着|考前|考试前)[，,]?'), '')
      .replaceFirst(_budget, '')
      .replaceFirst(_basis, '')
      .replaceFirst(
        RegExp(r'^(?:请问|请你|请|麻烦你|麻烦|可以|能否|能不能)?(?:帮我|为我|给我|替我|我想|我需要)?'),
        '',
      );
  if (_pending.hasMatch(text) || _priority.hasMatch(text)) {
    return PlanIntent._(date, '', false, minutes: minutes);
  }
  if (_studyChoice.hasMatch(text)) {
    return PlanIntent._(
      date,
      '',
      true,
      exercises: text.endsWith('道题'),
      minutes: minutes,
    );
  }

  final planning =
      _planning.hasMatch(text) && !text.startsWith('安排是') && text != '安排';
  final request = text.replaceFirst(planning ? _planning : _lookup, '');
  final list = _list.firstMatch(request);
  var subject = (list?.group(1) ?? request).replaceFirst(RegExp(r'的$'), '');
  final study = _studyLabel.hasMatch(subject);
  if (study) subject = subject.replaceFirst(_studyLabel, '');
  if (list == null && !(planning && study)) return null;
  if (request == text && date.isEmpty && minutes == null) {
    if (list?.group(2) == '是什么') return null;
    if (list?.group(2) == null &&
        !text.startsWith('待办') &&
        !text.startsWith('日程')) {
      return null;
    }
  }
  if (subject.isNotEmpty && request == text && list?.group(2) == null) {
    return null;
  }
  return PlanIntent._(date, subject, study, minutes: minutes);
}

final class PlanIntent {
  const PlanIntent._(
    this._date,
    this._subject,
    this._study, {
    this.days,
    this.exercises = false,
    this.minutes,
  });

  final String _date;
  final String _subject;
  final bool _study;
  final int? days;
  final bool exercises;
  final ({int from, int until})? minutes;

  bool includes(PlanItem item, TimePolicy policy, DateTime now) {
    if (!item.open) return false;
    final title = item.title.replaceAll(RegExp(r'\s+'), '');
    if (_subject.isNotEmpty && !title.contains(_subject)) return false;
    if (_study &&
        !(exercises ? item.isReview : item.targets.isNotEmpty) &&
        !_exerciseTitle.hasMatch(title) &&
        (exercises || !_learningTitle.hasMatch(title))) {
      return false;
    }
    final range = window(policy, now);
    if (range == null) return true;
    final start = item.startAt;
    if (start == null) return false;
    // 只选日期时，仓库读回的是本地午夜，不能据此推断用户安排在上午。
    final partialDay =
        range.start != naturalDay(range.start) ||
        range.endExclusive != naturalDay(range.endExclusive);
    if (partialDay && !start.isUtc && start == naturalDay(start)) return false;
    return !start.isBefore(range.start) && start.isBefore(range.endExclusive);
  }

  /// 提示词和实际筛选共用本机自然日区间，避免把选中的记录说成全天的待办。
  ({DateTime start, DateTime endExclusive})? window(
    TimePolicy policy,
    DateTime now,
  ) {
    if (_date.isEmpty && days == null && minutes == null) return null;
    final day = policy.naturalDate(now);
    if (days case final span?) {
      return (
        start: day,
        endExclusive: DateTime(day.year, day.month, day.day + span),
      );
    }
    if (_date.contains('周')) {
      final monday = policy.naturalWeekStart(day);
      final shift = _date.startsWith('下') ? 7 : 0;
      final first = shift + (_date.endsWith('末') ? 5 : 0);
      return (
        start: DateTime(monday.year, monday.month, monday.day + first),
        endExclusive: DateTime(
          monday.year,
          monday.month,
          monday.day + shift + 7,
        ),
      );
    }
    final shift = _date.startsWith('明')
        ? 1
        : _date.startsWith('后')
        ? 2
        : 0;
    DateTime at(int minute) =>
        DateTime(day.year, day.month, day.day + shift, 0, minute);
    if (minutes case final times?) {
      return (start: at(times.from), endExclusive: at(times.until));
    }
    if (_date.endsWith('上午')) return (start: at(0), endExclusive: at(720));
    if (_date.endsWith('下午')) return (start: at(720), endExclusive: at(1080));
    if (_date.contains('晚')) return (start: at(1080), endExclusive: at(1440));
    return policy.naturalDayRange(at(0));
  }
}
