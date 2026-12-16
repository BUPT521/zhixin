import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/app_maintenance.dart';

void main() {
  test('只有业务行与待推队列同时变化才调度同步', () {
    // 同步回执与游标只写队列和 app_meta：再调度一轮就是空同步。
    expect(AppMaintenance.shouldScheduleSync({'app_meta'}), isFalse);
    expect(AppMaintenance.shouldScheduleSync({'sync_outbox'}), isFalse);
    expect(AppMaintenance.shouldScheduleSync({'learning_goal'}), isFalse);
    expect(
      AppMaintenance.shouldScheduleSync({'app_meta', 'sync_outbox'}),
      isFalse,
    );
    expect(
      AppMaintenance.shouldScheduleSync({
        'app_meta',
        'sync_outbox',
        'learning_goal',
      }),
      isTrue,
    );
  });
}
