import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/rules/time_format.dart';

import '../support/test_db.dart';

/// 清单 B10：`plan_item.start_at` 只选日期时存 `YYYY-MM-DD`，选了时刻时存
/// UTC 毫秒时刻；读取端按文本长度区分，排序把只选日期的按当天开始处理。
void main() {
  test('只选日期时存 YYYY-MM-DD，读成设备本地当天零点', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 11, 10, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db, clock: clock.call);
    final startAt = DateTime(2026, 11, 12);

    final id = await tasks.createItem(title: '整理第三章', startAt: startAt);

    final row = (await selectRows(
      rig.db,
      'plan_item',
      where: 'id = ?',
      whereArgs: [id],
    )).single;
    expect(row['start_at'], '2026-11-12');
    final saved = (await tasks.byId(id))!;
    expect(saved.startAt, startAt);
    expect(saved.startAt!.isUtc, isFalse, reason: '只有日期时按本地当天零点读回');
  });

  test('选了时刻时存 UTC 毫秒时刻，读回同一时刻', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 11, 10, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db, clock: clock.call);
    final localTimed = DateTime(2026, 11, 12, 9, 30);
    final utcTimed = DateTime.utc(2026, 11, 12, 9);

    final localId = await tasks.createItem(title: '上午做题', startAt: localTimed);
    final utcId = await tasks.createItem(title: '定时复习', startAt: utcTimed);

    Future<String> stored(String id) async =>
        (await selectRows(
              rig.db,
              'plan_item',
              where: 'id = ?',
              whereArgs: [id],
            )).single['start_at']
            as String;

    expect(await stored(localId), formatDateTime(localTimed));
    expect(await stored(utcId), formatDateTime(utcTimed));
    expect((await tasks.byId(localId))!.startAt, localTimed.toUtc());
    expect((await tasks.byId(utcId))!.startAt, utcTimed);
  });

  test('改开始时间时按同样的两种写法替换旧值', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 11, 10, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db, clock: clock.call);
    final id = await tasks.createItem(
      title: '重做第 8 题',
      startAt: DateTime(2026, 11, 12, 9),
    );

    await tasks.updateItem(
      id,
      title: '重做第 8 题',
      startAt: DateTime(2026, 11, 13),
    );

    final row = (await selectRows(
      rig.db,
      'plan_item',
      where: 'id = ?',
      whereArgs: [id],
    )).single;
    expect(row['start_at'], '2026-11-13');
    expect((await tasks.byId(id))!.startAt, DateTime(2026, 11, 13));

    await tasks.updateItem(
      id,
      title: '重做第 8 题',
      startAt: DateTime.utc(2026, 11, 14, 8),
    );
    expect(
      (await selectRows(
        rig.db,
        'plan_item',
        where: 'id = ?',
        whereArgs: [id],
      )).single['start_at'],
      formatDateTime(DateTime.utc(2026, 11, 14, 8)),
    );
  });

  test('42 的旧数据都是时刻写法，长度不是 10 时照旧按时刻读', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    await insertRow(rig.db, 'plan_item', {
      'id': 'item-legacy',
      'title': '旧版的开始时间',
      'status': 'todo',
      'start_at': '2026-11-12T00:00:00.000Z',
      'created_at': '2026-11-10 09:00:00',
      'updated_at': '2026-11-10 09:00:00',
    });

    final saved = (await tasks.byId('item-legacy'))!;
    expect(saved.startAt, DateTime.utc(2026, 11, 12));
    expect(saved.startAt!.isUtc, isTrue);
  });

  test('排序把只选日期的按当天开始处理，与时刻写法混排也按真实先后', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 11, 10, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db, clock: clock.call);
    final timedBefore = await tasks.createItem(
      title: '前一天晚上',
      startAt: DateTime(2026, 11, 11, 22),
    );
    final dateOnly = await tasks.createItem(
      title: '当天',
      startAt: DateTime(2026, 11, 12),
    );
    final sameDayTimed = await tasks.createItem(
      title: '当天凌晨四点',
      startAt: DateTime(2026, 11, 12, 4),
    );
    final noStart = await tasks.createItem(title: '没有开始日期');

    // `YYYY-MM-DD` 与时刻文本逐字比较时，“2026-11-11T20:00:00.000Z”（本地
    // 11-12 04:00）会排在“2026-11-12”之前；按读回的时刻重排之后才是真实先后。
    expect((await tasks.items()).map((item) => item.title).toList(), [
      '前一天晚上',
      '当天',
      '当天凌晨四点',
      '没有开始日期',
    ]);
    expect((await tasks.nextDue())!.id, timedBefore);
    expect(
      {for (final item in await tasks.items()) item.id},
      {timedBefore, dateOnly, sameDayTimed, noStart},
    );
  });
}
