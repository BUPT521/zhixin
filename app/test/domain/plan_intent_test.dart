import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/rules/plan_intent.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

/// 判断这一轮是否在问学习安排：安排类问题才带上未完成事项。
void main() {
  test('明确要求规划学习、查看未完成事项或决定先后才查询待办', () {
    for (final query in [
      '帮我安排一下这周的复习',
      '接下来先做哪道题',
      '考前还有 3 天怎么复习',
      '今晚先复习哪一章',
      '今晚还有哪些事情没做？',
      '目前哪项最急',
      '我有哪些待办',
      '请查看我的日程',
      '待办',
      '我的计划',
      '帮我安排明天的数学复习',
      '我的英语待办有哪些',
      '今晚只有二十分钟，先复习什么',
      '帮我规划学习时间',
      '请根据我的待办，帮我安排今晚的复习',
      '查看个人待办',
    ]) {
      expect(wantsPlanContext(query), isTrue, reason: query);
    }
  });

  test('问定义与问解法不带未完成事项', () {
    for (final query in [
      '什么是分配律',
      '这道题怎么解',
      '把这段材料解释一下',
      '复习三天够不够',
      '特征值为什么等于迹',
      '月底之前要把错题过一遍',
      '20 分钟够不够',
      '到期前再看一遍',
      '明天有两场考试',
      '请用 5 分钟解释运算顺序',
      '考试真题中这一段怎么理解',
      '接下来先做哪一步',
      '请出 3 道题',
      '用一个例子解释动态规划',
      '任务调度为什么要考虑优先级',
      '什么是计划',
      '计划',
      '任务',
      '安排',
      '学习计划',
      '待办是什么',
      '安排是什么',
      '学习计划是什么',
      '看什么',
      '请翻译“我的待办有哪些”',
      '不用看我的待办，帮我规划学习时间',
      '帮我安排明天的复习，不要读取个人计划',
      '安排这三句话的顺序',
      '今晚21:00到19:00有哪些待办',
      '今晚9:00到10:00有哪些待办',
      '今天和明天有哪些待办',
      '下周17点到21点有哪些待办',
    ]) {
      expect(wantsPlanContext(query), isFalse, reason: query);
    }
  });

  test('单独询问时长是否足够，无论数字写法都不引入私人安排', () {
    expect(wantsPlanContext('三天能复习完吗'), isFalse);
    expect(wantsPlanContext('3 天能复习完吗'), isFalse);
    expect(wantsPlanContext('给 40 分钟够吗'), isFalse);
  });

  test('按本地日历选取明确时段，只有日期的事项不冒充早晚安排', () {
    final now = DateTime(2026, 12, 31, 17);
    final policy = TimePolicy(clock: () => now);
    bool includes(String query, DateTime? at) => planIntent(
      query,
    )!.includes(PlanItem(id: 'task', title: '复习英语', startAt: at), policy, now);
    expect(includes('今天的安排', DateTime(2026, 12, 31)), isTrue);
    expect(includes('今天上午有哪些待办', DateTime(2026, 12, 31)), isFalse);
    expect(includes('今天上午有哪些待办', DateTime(2026, 12, 31, 9)), isTrue);
    expect(includes('今天下午有哪些待办', DateTime(2026, 12, 31, 18)), isFalse);
    expect(includes('今晚有哪些待办', DateTime(2026, 12, 31, 18).toUtc()), isTrue);
    expect(includes('今晚有哪些待办', DateTime(2027, 1, 1).toUtc()), isFalse);
    expect(includes('今晚从17点到21点有哪些待办', DateTime(2026, 12, 31, 17)), isTrue);
    expect(includes('今晚从17点到21点有哪些待办', DateTime(2026, 12, 31, 21)), isFalse);
    expect(includes('今晚7点到8点有哪些待办', DateTime(2026, 12, 31, 19, 30)), isTrue);
    expect(includes('明天18:15至20:30有哪些待办', DateTime(2026, 12, 31, 19)), isFalse);
    expect(
      includes('明天18:15至20:30有哪些待办', DateTime(2027, 1, 1, 18, 15)),
      isTrue,
    );
    expect(includes('明天的安排', DateTime(2027, 1, 1)), isTrue);
    expect(includes('明天的安排', null), isFalse);
    expect(includes('本周的待办', DateTime(2027, 1, 3)), isTrue);
    expect(includes('周末有哪些待办', DateTime(2027, 1, 1)), isFalse);
    expect(includes('周末有哪些待办', DateTime(2027, 1, 2)), isTrue);
    expect(includes('下周有什么安排', DateTime(2027, 1, 3)), isFalse);
    expect(includes('下周有什么安排', DateTime(2027, 1, 4)), isTrue);
    expect(includes('考前还有3天怎么复习', DateTime(2027, 1, 3)), isFalse);
  });

  test('学习和做题的范围不同，普通事项不能因标题里有学习用品就当作学习任务', () {
    final now = DateTime(2026, 12, 31, 17);
    final policy = TimePolicy(clock: () => now);
    final study = planIntent('帮我安排学习')!;
    final exercise = planIntent('我先做哪道题')!;
    const personal = PlanItem(id: 'one', title: '给家人买学习用品');
    const vocabulary = PlanItem(id: 'two', title: '背英语单词');
    const chapter = PlanTarget.material('m', '讲义', pageNo: 2);
    const linked = PlanItem(
      id: 'three',
      title: '看第二部分',
      targets: [chapter, PlanTarget.question('q', '例题')],
    );
    const reading = PlanItem(id: 'four', title: '看第二部分', targets: [chapter]);
    const unavailable = PlanItem(
      id: 'five',
      title: '看第二部分',
      hasUnavailableTargets: true,
    );
    expect(study.includes(personal, policy, now), isFalse);
    expect(study.includes(vocabulary, policy, now), isTrue);
    expect(exercise.includes(vocabulary, policy, now), isFalse);
    expect(exercise.includes(linked, policy, now), isTrue);
    expect(study.includes(reading, policy, now), isTrue);
    expect(exercise.includes(reading, policy, now), isFalse);
    expect(study.includes(unavailable, policy, now), isFalse);
  });

  test('判断前去掉首尾空白，空问题不算问安排', () {
    expect(wantsPlanContext('  我的计划  '), isTrue);
    expect(wantsPlanContext('  计划  '), isFalse);
    expect(wantsPlanContext(''), isFalse);
    expect(wantsPlanContext('   '), isFalse);
  });
}
