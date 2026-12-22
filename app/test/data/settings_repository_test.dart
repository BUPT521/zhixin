import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/repository/settings_repository.dart';

import '../support/test_db.dart';

void main() {
  test('设置前缀中的下划线按字面匹配，删除后写回恢复同一键', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final settings = SettingsRepository(rig.db);
    await rig.transactions.run((txn) async {
      await settings.setSetting('study_a', {'n': 1}, txn);
      await settings.setSetting('studyxa', {'n': 2}, txn);
      expect(await settings.settingValues('study_', transaction: txn), {
        'study_a': {'n': 1},
      });
      await settings.deleteSetting('study_a', txn);
      expect(await settings.settingValue('study_a', transaction: txn), isNull);
      await settings.setSetting('study_a', {'n': 3}, txn);
    });
    expect(await settings.settingValues('study_'), {
      'study_a': {'n': 3},
    });
  });

  test('回滚同时撤销设置、待推条目和写入时钟', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final settings = SettingsRepository(rig.db);
    final before = await settings.metadata('hlc_last_ms');
    final pending = await rig.db.selectGenerated((db) => db.listOutbox().get());
    await expectLater(
      rig.transactions.run<void>((txn) async {
        await settings.setSetting('study.rollback', {'enabled': true}, txn);
        throw StateError('取消事务');
      }),
      throwsStateError,
    );
    expect(await settings.settingValue('study.rollback'), isNull);
    expect(await settings.metadata('hlc_last_ms'), before);
    expect(
      await rig.db.selectGenerated((db) => db.listOutbox().get()),
      pending,
    );
  });

  test('元数据保存后提交结果和 app_meta 订阅都收到变更', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final settings = SettingsRepository(rig.db);
    final committed = <Set<String>>[];
    rig.db.onCommitted = committed.add;
    final live = <String?>[];
    final subscription = rig.db
        .watch(
          tables: {'app_meta'},
          read: () => settings.metadata('theme_mode'),
        )
        .listen(live.add);
    addTearDown(subscription.cancel);
    await pumpEventQueue();
    expect(live, [null]);
    final now = DateTime.utc(2026, 12, 16, 9);

    final theme = await rig.transactions.run((txn) async {
      await settings.setMetadata('theme_mode', 'dark', now, transaction: txn);
      return txn.result();
    });
    expect(theme.changed, isTrue);
    expect(await settings.metadata('theme_mode'), 'dark');
    await pumpEventQueue();
    expect(committed.single, contains('app_meta'));
    expect(live.last, 'dark');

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

    // 账号级设置（人格等）走同步表 `setting`，不再写 `app_meta`；这里只关心
    // 本机空间级的元数据仍能写入并广播。
    await settings.setMetadata('last_opened_tab', 'library', now);
    expect(await settings.metadata('last_opened_tab'), 'library');
    await pumpEventQueue();
    expect(committed, hasLength(3));
    expect(committed.last, contains('app_meta'));
  });
}
