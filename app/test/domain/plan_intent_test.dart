import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/rules/plan_intent.dart';

/// 判断这一轮是否在问学习安排：安排类问题才带上未完成事项。
void main() {
  test('安排、期限与时间预算的说法算在问安排', () {
    for (final query in [
      '帮我安排一下这周的复习',
      '接下来先做哪道题',
      '考前还有 3 天怎么复习',
      '今晚先复习哪一章',
      '月底之前要把错题过一遍',
      '20 分钟够不够',
      '到期前再看一遍',
      '明天有两场考试',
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
    ]) {
      expect(wantsPlanContext(query), isFalse, reason: query);
    }
  });

  test('只有数字加时间单位才算预算，光说“三天”不算', () {
    expect(wantsPlanContext('三天能复习完吗'), isFalse);
    expect(wantsPlanContext('给 40 分钟够吗'), isTrue);
  });

  test('判断前去掉首尾空白，空问题不算问安排', () {
    expect(wantsPlanContext('  计划  '), isTrue);
    expect(wantsPlanContext(''), isFalse);
    expect(wantsPlanContext('   '), isFalse);
  });
}
