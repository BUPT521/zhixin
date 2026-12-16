import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/service_runtime.dart';
import 'package:zhixin/application/study_log_service.dart';
import 'package:zhixin/data/repository/settings_repository.dart';
import 'package:zhixin/data/repository/study_log_repository.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/test_db.dart';

void main() {
  test('并发结束同一次专注只结算一次，暂停后不再累计', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final service = StudyLogService(
      studyLogs: StudyLogRepository(rig.db, clock: clock.call),
      settings: SettingsRepository(rig.db),
      transactions: rig.transactions,
      runtime: ServiceRuntime(
        policySource: () => TimePolicy(clock: clock.call),
        filesDirSource: () => rig.filesDir,
      ),
    );
    await service.startFocus();
    clock.advance(const Duration(seconds: 30));
    await service.pauseFocus();
    clock.advance(const Duration(seconds: 10));
    await Future.wait([service.finishFocus(), service.finishFocus()]);
    expect(await rig.db.rawQuery('SELECT duration_seconds FROM study_log'), [
      {'duration_seconds': 30},
    ]);
    expect((await service.focusState()).isActive, isFalse);
  });
}
