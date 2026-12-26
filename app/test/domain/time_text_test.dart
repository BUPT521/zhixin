import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/time_values.dart';
import 'package:zhixin/domain/rules/time_format.dart';
import 'package:zhixin/domain/rules/weekdays.dart';

/// 时间文本的解析、格式化与往返：库里的时刻、界面上的读数和文件名共用这一套。
void main() {
  test('备份时间按本地日期显示到秒，缺失时不补当前时间', () {
    final instant = DateTime(2026, 12, 24, 4, 1, 3, 125).toUtc();
    expect(backupTimeText(instant), '2026-12-24 04:01:03');
    expect(backupTimeText(null), '时间未知');
  });

  test('时刻按 HH:MM 解析，个位不补零也接受', () {
    expect(ClockTime.parse('09:05').format(), '09:05');
    expect(ClockTime.parse(' 9:5 ').minutesOfDay, 9 * 60 + 5);
    expect(ClockTime.parse('0:0'), const ClockTime(0, 0));
    expect(ClockTime.parse('23:59').minutesOfDay, 23 * 60 + 59);
  });

  test('时刻格式或范围不对时抛错，tryParse 给出空', () {
    for (final bad in [
      '',
      '   ',
      '9',
      '9:',
      '09:05:00',
      '24:00',
      '23:60',
      '-1:00',
      'ab:cd',
    ]) {
      expect(() => ClockTime.parse(bad), throwsFormatException, reason: bad);
      expect(ClockTime.tryParse(bad), isNull, reason: bad);
    }
    expect(ClockTime.tryParse('07:30'), const ClockTime(7, 30));
  });

  test('时刻相等按小时与分钟，比较按一天内的分钟数', () {
    const early = ClockTime(9, 5);
    expect(early, const ClockTime(9, 5));
    expect(early.hashCode, const ClockTime(9, 5).hashCode);
    expect(early == const ClockTime(5, 9), isFalse);
    expect(
      const ClockTime(0, 59).compareTo(const ClockTime(1, 0)),
      lessThan(0),
    );
    expect(const ClockTime(23, 59).compareTo(const ClockTime(23, 59)), 0);
    expect('${const ClockTime(8, 7)}', '08:07');
  });

  test('日期文本按本地时区补零，同一时刻的两种写法落到同一天', () {
    expect(formatDate(DateTime(2026, 1, 5)), '2026-01-05');
    expect(formatDate(DateTime(2026, 12, 31, 23, 59)), '2026-12-31');
    // 库里存的是 UTC 时刻，格式化前先换成本地日期。
    final utc = DateTime.utc(2026, 1, 5, 20, 30);
    expect(formatDate(utc), formatDate(utc.toLocal()));
    expect(
      formatDate(DateTime.parse('2026-01-06T04:30:00+08:00')),
      formatDate(utc),
    );
  });

  test('时刻文本写成 UTC 毫秒 ISO-8601，本地时刻换回同一时刻', () {
    expect(
      formatDateTime(DateTime.utc(2026, 1, 5, 8, 7, 6, 5)),
      '2026-01-05T08:07:06.005Z',
    );
    expect(
      formatDateTime(DateTime.utc(2026, 12, 15, 22, 5, 9, 42)),
      '2026-12-15T22:05:09.042Z',
    );
    final local = DateTime(2026, 12, 31, 23, 59, 58, 7);
    final text = formatDateTime(local);
    expect(text.endsWith('Z'), isTrue, reason: '统一按 UTC 写，末尾带 Z');
    expect(DateTime.parse(text).isAtSameMomentAs(local), isTrue);
  });

  test('两条时刻文本按时刻比较，写法不同不算改动', () {
    expect(
      sameStoredInstant(
        '2026-12-15T22:05:09.042Z',
        '2026-12-16T06:05:09.042+08:00',
      ),
      isTrue,
    );
    expect(
      sameStoredInstant('2026-12-15T22:05:09.042Z', '2026-12-15T22:05:09.042Z'),
      isTrue,
    );
    expect(
      sameStoredInstant('2026-12-15T22:05:09.042Z', '2026-12-15T22:05:09.043Z'),
      isFalse,
    );
    expect(sameStoredInstant(null, '2026-12-15T22:05:09.042Z'), isFalse);
    expect(sameStoredInstant('2026-12-15T22:05:09.042Z', null), isFalse);
    expect(sameStoredInstant(null, null), isTrue);
    expect(
      sameStoredInstant('坏了', '2026-12-15T22:05:09.042Z'),
      isFalse,
      reason: '解析不了的值不能当成同一时刻',
    );
  });

  test('必需时刻解析成 UTC，坏值直接抛错不伪装成当前时间', () {
    final parsed = requiredDateTime('2026-12-16T06:05:09.042+08:00');
    expect(parsed.isUtc, isTrue);
    expect(parsed, DateTime.utc(2026, 12, 15, 22, 5, 9, 42));
    expect(() => requiredDateTime('2026-12-15T'), throwsFormatException);
    expect(() => requiredDateTime('  '), throwsFormatException);
  });

  test('可空时刻缺失或空串给 null，非空坏值仍抛错', () {
    expect(optionalDateTime(null), isNull);
    expect(optionalDateTime(''), isNull);
    expect(optionalDateTime('   '), isNull);
    expect(
      optionalDateTime(' 2026-12-15T22:05:09.042Z '),
      DateTime.utc(2026, 12, 15, 22, 5, 9, 42),
    );
    expect(() => optionalDateTime('不是时间'), throwsFormatException);
  });

  test('等待说明向上取整，跨过一分钟与一小时换单位', () {
    expect(waitText(0), '0 秒');
    expect(waitText(60), '60 秒');
    expect(waitText(61), '2 分钟');
    expect(waitText(3599), '60 分钟');
    expect(waitText(3600), '1 小时');
    expect(waitText(3601), '2 小时');
    expect(waitText(21600), '6 小时');
  });

  test('界面月日不补零也不带年份', () {
    expect(monthDay(DateTime(2026, 7, 3)), '7月3日');
    expect(monthDay(DateTime(2026, 12, 25)), '12月25日');
  });

  test('计时读数一小时以内写分秒，超过一小时带上小时', () {
    expect(clockDuration(Duration.zero), '00:00');
    expect(clockDuration(const Duration(seconds: 59)), '00:59');
    expect(clockDuration(const Duration(seconds: 61)), '01:01');
    expect(clockDuration(const Duration(seconds: 3599)), '59:59');
    expect(clockDuration(const Duration(hours: 1)), '1:00:00');
    expect(
      clockDuration(const Duration(hours: 10, minutes: 1, seconds: 1)),
      '10:01:01',
    );
  });

  test('倒计时读数为负数时按零显示', () {
    expect(clockDuration(const Duration(seconds: -5)), '00:00');
  });

  test('短时间当天只写时刻，跨天补上月日', () {
    final now = DateTime(2026, 12, 22, 10, 30);
    expect(shortTime(DateTime(2026, 12, 22, 9, 5), now: now), '09:05');
    expect(shortTime(DateTime(2026, 12, 21, 20, 5), now: now), '12月21日 20:05');
    // 库里是 UTC 时刻，判断是不是同一天要先换成本地时间。
    expect(shortTime(DateTime(2026, 12, 22, 9, 5).toUtc(), now: now), '09:05');
  });

  test('查找和记忆出处用当时的时间，跨年时补全年份', () {
    final now = DateTime(2026, 1, 1, 8);
    expect(
      sourceTime(DateTime(2025, 12, 31, 23, 56).toUtc(), now: now),
      '2025年12月31日 23:56',
    );
    expect(sourceTime(DateTime(2026, 1, 1, 7, 30), now: now), '07:30');
  });

  test('没有时间时写时间未知，有值按短时间写', () {
    final now = DateTime(2026, 12, 22, 10, 30);
    expect(timeText(null), '时间未知');
    expect(timeText(DateTime(2026, 12, 22, 9, 5), now: now), '09:05');
    expect(timeText(DateTime(2026, 12, 20, 9, 5), now: now), '12月20日 09:05');
  });

  test('文件名里的日期去掉分隔符，与界面日期分开', () {
    expect(compactDate(DateTime(2026, 1, 5)), '20260105');
    expect(compactDate(DateTime(2026, 12, 31)), '20261231');
  });

  test('一周七天的中文名按周一起算，越界给空串', () {
    expect(weekdayNames, hasLength(7));
    expect(weekdayLabel(DateTime.monday), '周一');
    expect(weekdayLabel(DateTime.sunday), '周日');
    expect(weekdayLabel(0), '');
    expect(weekdayLabel(8), '');
    expect(weekdayLabel(-1), '');
  });
}
