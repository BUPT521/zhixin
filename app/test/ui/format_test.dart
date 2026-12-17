import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/shared/format.dart';
import 'package:zhixin/ui/shared/search_result_widgets.dart';

void main() {
  test('天数十以下保留一位小数，十以上取整', () {
    expect(quotaDays(3.125), '3.1');
    expect(quotaDays(10), '10');
    expect(quotaDays(28.125), '28');
  });

  test('积分只加千位分隔，不换算成万', () {
    expect(groupDigits(1000), '1,000');
    expect(groupDigits(9000), '9,000');
    expect(groupDigits(0), '0');
  });

  test('等待时长按时长换单位并向上取整', () {
    expect(waitText(30), '30 秒');
    expect(waitText(60), '60 秒');
    expect(waitText(90), '2 分钟');
    expect(waitText(3600), '1 小时');
    expect(waitText(21600), '6 小时');
  });

  test('查找结果的日期按本地日历日判断今天与昨天', () {
    final now = DateTime(2026, 12, 18, 0, 10);
    expect(searchDayText(DateTime(2026, 12, 18, 0, 2).toUtc(), now: now), '今天');
    expect(
      searchDayText(DateTime(2026, 12, 17, 23, 50).toUtc(), now: now),
      '昨天',
    );
  });
}
