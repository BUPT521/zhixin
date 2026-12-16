import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/repository/settings_repository.dart';

import '../support/test_db.dart';

void main() {
  test('截止小时与相机偏好保存后提交结果和 app_meta 订阅都收到变更', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final settings = SettingsRepository(rig.db);
    final committed = <Set<String>>[];
    rig.db.onCommitted = committed.add;
    final live = <int?>[];
    final subscription = rig.db
        .watch(tables: {'app_meta'}, read: settings.cutoffHour)
        .listen(live.add);
    addTearDown(subscription.cancel);
    await pumpEventQueue();
    expect(live, [null]);
    final now = DateTime.utc(2026, 12, 16, 9);

    final cutoff = await rig.transactions.run((txn) async {
      await settings.setCutoffHour(5, now, transaction: txn);
      return txn.result();
    });
    expect(cutoff.changed, isTrue);
    expect(await settings.cutoffHour(), 5);
    await pumpEventQueue();
    expect(committed.single, contains('app_meta'));
    expect(live.last, 5);

    final camera = await rig.transactions.run((txn) async {
      await settings.setMetadata(
        'use_system_camera',
        '1',
        now,
        transaction: txn,
      );
      return txn.result();
    });
    expect(camera.changed, isTrue);
    expect(await settings.metadata('use_system_camera'), '1');
    expect(committed.last, contains('app_meta'));

    await settings.setMetadata('persona.active', 'p1', now);
    expect(await settings.metadata('persona.active'), 'p1');
    await pumpEventQueue();
    expect(committed, hasLength(3));
    expect(committed.last, contains('app_meta'));
  });
}
