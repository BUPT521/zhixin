import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/continue_service.dart';
import 'package:zhixin/application/context_service.dart';
import 'package:zhixin/domain/models/conversation.dart';
import 'package:zhixin/ui/features/now_greeting.dart';

NowHome home({bool libraryEmpty = false}) =>
    NowHome(activity: const NowActivity(), libraryEmpty: libraryEmpty);

/// 对话首屏的问候、最近讨论标题与时间说法：只做纯文本计算。
void main() {
  final now = DateTime(2026, 12, 17, 10, 30);

  group('问候', () {
    test('按五个时段给第一句', () {
      expect(nowGreeting(home(), DateTime(2026, 12, 17, 6)), '早上好。');
      expect(nowGreeting(home(), DateTime(2026, 12, 17, 12)), '中午好。');
      expect(nowGreeting(home(), DateTime(2026, 12, 17, 15)), '下午好。');
      expect(nowGreeting(home(), DateTime(2026, 12, 17, 20)), '晚上好。');
      expect(nowGreeting(home(), DateTime(2026, 12, 17, 2)), '这么晚还在学。');
    });

    test('空库说从一道题或一份讲义开始', () {
      final greeting = nowGreeting(home(libraryEmpty: true), now);
      expect(greeting, contains('从一道题、一份讲义或一个问题开始'));
    });

    test('非空库只给时段问候，不重复待办数量', () {
      expect(nowGreeting(home(), now), '早上好。');
    });

    test('首读等待与失败时只显示时段问候', () {
      expect(nowGreeting(null, now), '早上好。');
    });
  });

  group('最近讨论标题', () {
    test('有标题用标题，没有标题用最后一句用户消息首行', () {
      expect(
        nowDiscussionTitle(
          const ConversationRecord(id: 'c1', title: '泰勒展开的余项'),
        ),
        '泰勒展开的余项',
      );
      expect(
        nowDiscussionTitle(
          const ConversationRecord(id: 'c2', lastUserMessage: '余项怎么估？\n后面还有一句'),
        ),
        '余项怎么估？',
      );
      expect(nowDiscussionTitle(const ConversationRecord(id: 'c3')), '未命名学习');
    });
  });

  group('待办开始说法', () {
    test('没有开始日期时行尾不写状态', () {
      expect(todoStartLabel(null, now), isEmpty);
    });

    test('今天、明天、昨天与月日', () {
      expect(todoStartLabel(DateTime(2026, 12, 17), now), '今天');
      expect(todoStartLabel(DateTime(2026, 12, 18), now), '明天');
      expect(todoStartLabel(DateTime(2026, 12, 16), now), '昨天');
      expect(todoStartLabel(DateTime(2026, 12, 25), now), '12月25日');
    });

    test('跨年时带年份', () {
      expect(todoStartLabel(DateTime(2027, 1, 5), now), '2027年1月5日');
    });

    test('带时刻时在后面接上钟点', () {
      expect(todoStartLabel(DateTime(2026, 12, 17, 9), now), '今天 09:00');
      expect(todoStartLabel(DateTime(2026, 12, 18, 20, 5), now), '明天 20:05');
    });

    test('跨年时区分只选日期和明确选择本地零点的待办', () {
      final before = DateTime(2026, 12, 31, 23, 59).toUtc();
      final start = DateTime(2027, 1, 1);
      expect(todoStartLabel(start, before), '明天');
      expect(todoStartLabel(start.toUtc(), before), '明天 00:00');
      expect(todoStartLabel(start.toUtc(), start), '今天 00:00');
    });
  });

  group('到期复习说法', () {
    test('跨本地零点按自然日显示待办、复习和最近讨论', () {
      for (final date in [8, 29]) {
        final evening = DateTime(2026, 3, date, 23, 59).toUtc();
        final midnight = DateTime(2026, 3, date + 1);
        expect(todoStartLabel(midnight, evening), '明天');
        expect(dueReviewLabel(evening, midnight.toUtc()), '昨天到期');
        expect(nowRelativeTime(DateTime(2026, 3, date, 20), midnight), '昨天');
      }
    });

    test('今天、昨天到期与已经过了几天', () {
      expect(dueReviewLabel(DateTime(2026, 12, 17, 8), now), '今天到期');
      expect(dueReviewLabel(DateTime(2026, 12, 16, 23), now), '昨天到期');
      expect(dueReviewLabel(DateTime(2026, 12, 12, 9), now), '已过期 5 天');
    });
  });

  group('相对时间', () {
    test('刚刚、分钟、小时、昨天与月日', () {
      expect(
        nowRelativeTime(now.subtract(const Duration(seconds: 10)), now),
        '刚刚',
      );
      expect(
        nowRelativeTime(now.subtract(const Duration(minutes: 8)), now),
        '8 分钟前',
      );
      expect(
        nowRelativeTime(now.subtract(const Duration(hours: 3)), now),
        '3 小时前',
      );
      expect(nowRelativeTime(DateTime(2026, 12, 16, 9), now), '昨天');
      expect(nowRelativeTime(DateTime(2026, 12, 3, 9), now), '12月3日');
      expect(nowRelativeTime(DateTime(2025, 12, 3, 9), now), '2025年12月3日');
    });
  });
}
