import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/focus_timer.dart';
import 'package:zhixin/application/service_runtime.dart';
import 'package:zhixin/application/study_log_service.dart';
import 'package:zhixin/data/repository/settings_repository.dart';
import 'package:zhixin/data/repository/study_log_repository.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/test_db.dart';

/// 可控的每秒来源：测试只在自己推进壁钟之后触发一次。
class _FakeTicker {
  void Function()? onTick;
  int intervals = 0;

  Timer call(Duration interval, void Function() tick) {
    intervals++;
    onTick = tick;
    return Timer(const Duration(days: 1), () {});
  }
}

void main() {
  StudyLogService buildService(TestRig rig, MutableTestClock clock) =>
      StudyLogService(
        studyLogs: StudyLogRepository(rig.db, clock: clock.call),
        settings: SettingsRepository(rig.db),
        transactions: rig.transactions,
        runtime: ServiceRuntime(
          policySource: () => TimePolicy(clock: clock.call),
          filesDirSource: () => rig.filesDir,
        ),
      );

  test('开始后读数按壁钟增长，暂停后不再增长，重新读出的状态一致', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final service = buildService(rig, clock);
    final ticker = _FakeTicker();
    final timer = FocusTimer(logs: service, ticker: ticker.call);
    addTearDown(timer.dispose);

    await timer.load();
    expect(timer.isActive, isFalse);
    expect(timer.elapsed, Duration.zero);

    await timer.start();
    expect(timer.isRunning, isTrue);
    expect(ticker.intervals, 1, reason: '运行期间每秒刷新一次读数');

    var notified = 0;
    timer.addListener(() => notified++);
    clock.advance(const Duration(seconds: 65));
    await timer.tick();
    expect(timer.elapsed, const Duration(seconds: 65));
    expect(notified, greaterThan(0));

    await timer.pause();
    expect(timer.isPaused, isTrue);
    clock.advance(const Duration(minutes: 10));
    await timer.tick();
    expect(timer.elapsed, const Duration(seconds: 65), reason: '暂停之后读数停住');

    // 换一个实例相当于重开页面或重启应用：读数从持久化状态恢复。
    final restored = FocusTimer(logs: service, ticker: ticker.call);
    addTearDown(restored.dispose);
    await restored.load();
    expect(restored.isPaused, isTrue);
    expect(restored.elapsed, const Duration(seconds: 65));
  });

  test('倒计时到点自动暂停，结束按目标时长结算', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final service = buildService(rig, clock);
    final timer = FocusTimer(logs: service, ticker: _FakeTicker().call);
    addTearDown(timer.dispose);

    await timer.load();
    await timer.start(countdownSeconds: 60);
    clock.advance(const Duration(seconds: 61));
    await timer.tick();
    expect(timer.isRunning, isFalse);
    expect(timer.isPaused, isTrue);
    expect(timer.elapsed, const Duration(seconds: 60));
    expect(timer.remainingSeconds, 0);

    final done = await timer.finish();
    expect(done.changed, isTrue);
    expect(timer.isActive, isFalse);
    expect(await rig.db.rawQuery('SELECT duration_seconds FROM study_log'), [
      {'duration_seconds': 60},
    ]);
  });

  test('正计时到达 120 分钟自动暂停，上限之后不再增长', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final service = buildService(rig, clock);
    final timer = FocusTimer(logs: service, ticker: _FakeTicker().call);
    addTearDown(timer.dispose);

    await timer.load();
    await timer.start();
    clock.advance(const Duration(hours: 3));
    await timer.tick();
    expect(timer.isPaused, isTrue);
    expect(timer.elapsed, const Duration(minutes: 120));

    final done = await timer.finish();
    expect(done.changed, isTrue);
    expect(await rig.db.rawQuery('SELECT duration_seconds FROM study_log'), [
      {'duration_seconds': 7200},
    ]);
  });

  test('放弃与不足一秒都返回明确结论，不留下学习记录', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final service = buildService(rig, clock);
    final timer = FocusTimer(logs: service, ticker: _FakeTicker().call);
    addTearDown(timer.dispose);

    await timer.load();
    await timer.start();
    await timer.discard();
    expect(timer.isActive, isFalse);

    await timer.start();
    final done = await timer.finish();
    expect(done.changed, isFalse);
    expect(done.skippedReason, contains('不足'));
    expect(await rig.db.rawQuery('SELECT COUNT(*) AS c FROM study_log'), [
      {'c': 0},
    ]);
  });
}
