import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/application/settings_service.dart';
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/repository/settings_repository.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/fake_server.dart';
import '../support/service_runtime.dart';
import '../support/test_db.dart';

/// 设置页订阅（`watchSettings`）与保存相机偏好走同一条 `app_meta` 的通知链路：
/// 保存之后数据库值、写入结果和既有订阅必须同时更新，不能只靠重启后重读。
void main() {
  test('保存相机偏好后数据库、写入结果与 watchSettings 订阅同时更新', () async {
    final clock = MutableTestClock(DateTime.utc(2026, 12, 16, 9));
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final settings = SettingsRepository(rig.db);
    final store = LlmConfigStore(MemorySecretStore());
    final ai = AiChatService(store: store);
    addTearDown(ai.dispose);
    final service = SettingsService(
      settings: settings,
      transactions: rig.transactions,
      llmStore: store,
      ai: ai,
      runtime: testRuntime(
        policy: () => TimePolicy(clock: clock.call),
        filesDir: () => rig.filesDir,
        live: rig.db.live,
      ),
      packages: DataPackageService(
        filesDir: rig.filesDir,
        dbPath: p.join(rig.filesDir, zhixinDbFileName),
        appVersion: 'test',
        schemaVersion: zhixinSchemaVersion,
        clock: clock.call,
      ),
    );
    final live = <bool>[];
    final progressLive = <bool>[];
    final subscription = service.watchSettings().listen((view) {
      live.add(view.useSystemCamera);
      progressLive.add(view.progressNotification);
    });
    addTearDown(subscription.cancel);
    await pumpEventQueue();
    expect(live, [false]);
    expect(progressLive, [true]);

    final saved = await service.setUseSystemCamera(true);

    expect(saved.changed, isTrue, reason: '写入结果不能按空事务跳过');
    expect(await settings.metadata(SettingsService.systemCameraKey), '1');
    await pumpEventQueue();
    expect(live, [false, true], reason: '已有的设置订阅要在提交后重读');
    expect(progressLive, [true, true]);

    final toggled = await service.setProgressNotification(false);

    expect(toggled.changed, isTrue, reason: '写入结果不能按空事务跳过');
    expect(
      await settings.metadata(SettingsService.progressNotificationKey),
      '0',
    );
    await pumpEventQueue();
    expect(progressLive, [true, true, false]);
  });
}
