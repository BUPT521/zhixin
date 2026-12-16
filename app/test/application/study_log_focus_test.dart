import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/service_runtime.dart';
import 'package:zhixin/application/study_log_service.dart';
import 'package:zhixin/data/repository/settings_repository.dart';
import 'package:zhixin/data/repository/study_log_repository.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/test_db.dart';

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

  test('旧页面拿旧实例编号结束时不结算已经开始的新一轮', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final service = buildService(rig, clock);

    final first = await service.startFocus();
    expect(first.instanceId, isNotNull);
    clock.advance(const Duration(minutes: 20));

    final stale = await service.finishFocus(instanceId: '上次页面记下的编号');
    expect(stale.changed, isFalse);
    expect(stale.skippedReason, isNotNull);
    expect(await rig.db.rawQuery('SELECT COUNT(*) AS c FROM study_log'), [
      {'c': 0},
    ]);
    expect((await service.focusState()).isActive, isTrue);

    final done = await service.finishFocus(instanceId: first.instanceId);
    expect(done.changed, isTrue);
    expect(await rig.db.rawQuery('SELECT duration_seconds FROM study_log'), [
      {'duration_seconds': 1200},
    ]);
  });

  test('正计时到达 120 分钟自动暂停，结算只记上限并开启新实例', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final service = buildService(rig, clock);

    await service.startFocus();
    clock.advance(const Duration(hours: 3));
    final paused = await service.pauseFocus();
    expect(paused.status.name, 'paused');
    expect(paused.accumulatedMillis, Duration(minutes: 120).inMilliseconds);

    final done = await service.finishFocus();
    expect(done.changed, isTrue);
    expect(await rig.db.rawQuery('SELECT duration_seconds FROM study_log'), [
      {'duration_seconds': 7200},
    ]);

    final next = await service.startFocus();
    expect(next.accumulatedMillis, 0);
    expect(next.instanceId, isNot(paused.instanceId));
  });

  test('倒计时到点自动停止，结算按目标时长', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final service = buildService(rig, clock);

    final started = await service.startFocus(countdownSeconds: 60);
    expect(started.countdownSeconds, 60);
    clock.advance(const Duration(minutes: 5));

    final paused = await service.pauseFocus();
    expect(paused.accumulatedMillis, 60000);

    final done = await service.finishFocus();
    expect(done.changed, isTrue);
    expect(await rig.db.rawQuery('SELECT duration_seconds FROM study_log'), [
      {'duration_seconds': 60},
    ]);
  });

  test('时钟倒退保留待确认状态，确认前不计入学习时长', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final service = buildService(rig, clock);

    await service.startFocus();
    clock.now = clock.now.subtract(const Duration(minutes: 10));

    final blocked = await service.finishFocus();
    expect(blocked.changed, isFalse);
    expect(blocked.skippedReason, contains('异常'));
    expect(await rig.db.rawQuery('SELECT COUNT(*) AS c FROM study_log'), [
      {'c': 0},
    ]);
    final flagged = await service.focusState();
    expect(flagged.needsConfirmation, isTrue);
    expect(flagged.isActive, isTrue);

    final tooLong = await service.confirmFocus(seconds: 8000);
    expect(tooLong.changed, isFalse);
    expect((await service.focusState()).isActive, isTrue);

    final confirmed = await service.confirmFocus(seconds: 600);
    expect(confirmed.changed, isTrue);
    expect(await rig.db.rawQuery('SELECT duration_seconds FROM study_log'), [
      {'duration_seconds': 600},
    ]);
    expect((await service.focusState()).isActive, isFalse);
  });

  test('没有待确认记录时确认不写学习时长', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final service = buildService(rig, clock);

    final result = await service.confirmFocus(seconds: 600);
    expect(result.changed, isFalse);
    expect(await rig.db.rawQuery('SELECT COUNT(*) AS c FROM study_log'), [
      {'c': 0},
    ]);
  });

  test('记下上一次专注设置，恢复暂停的一轮时不覆盖', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final service = buildService(rig, clock);

    // 没有选择记录时按正计时处理。
    expect(await service.focusCountdownSeconds(), isNull);

    final first = await service.startFocus(countdownSeconds: 25 * 60);
    expect(await service.focusCountdownSeconds(), 25 * 60);
    clock.advance(const Duration(minutes: 5));
    await service.pauseFocus();
    await service.startFocus();
    expect(await service.focusCountdownSeconds(), 25 * 60);
    await service.finishFocus(instanceId: first.instanceId);

    // 新一轮选正计时时写成 0，读回仍是 null。
    await service.startFocus();
    expect(await service.focusCountdownSeconds(), isNull);
  });
}
