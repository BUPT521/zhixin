import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/widgets.dart' show SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/app_composition.dart';
import 'package:zhixin/app_maintenance.dart';
import 'package:zhixin/domain/models/embedding_config.dart';
import 'package:zhixin/domain/models/restore_inspection.dart';
import 'package:zhixin/domain/rules/time_policy.dart';
import 'package:zhixin/platform/app_paths.dart';

import '../support/telemetry.dart';
import '../support/ui_harness.dart';

/// 维护器的关闭与批次放回：关闭之后残留的周期定时器到点自行停掉，放回全量扫描
/// 批次时行明细让位于一次全量刷新。
void main() {
  setUp(useFakeSecureStorage);

  test('全量扫描批次放回时清掉行明细，只留下一次全量刷新', () {
    final queue = SearchIndexChangeQueue(tables: {'material_page', 'question'});
    // 没有行明细的变化（按条件删除、旧写入口）按全量扫描处理。
    queue.add({'material_page'}, const {});
    queue.add(
      {'question'},
      {
        'question': {'q1'},
      },
    );
    final batch = queue.take();
    expect(batch.fullScan, isTrue);
    expect(batch.rows['question'], {'q1'});

    // 批次取出之后新来的行明细留在队列里。
    queue.add(
      {'question'},
      {
        'question': {'q2'},
      },
    );
    queue.putBack(batch);

    final merged = queue.take();
    expect(merged.fullScan, isTrue);
    expect(merged.rows, isEmpty, reason: '全量扫描批次放回时行明细让位给一次全量刷新');
    expect(queue.isEmpty, isTrue);
  });

  testWidgets('维护器关闭之后不再安排附件维护，残留定时器到点自行停掉', (tester) async {
    final dataVersion = ValueNotifier(0);
    addTearDown(dataVersion.dispose);
    final composition = AppComposition(
      clock: systemClock,
      dataVersion: dataVersion,
      networkAllowedSource: () => false,
    );
    addTearDown(composition.close);
    final maintenance = composition.maintenance;

    await maintenance.dispose();
    // 关闭之后还有调用方安排维护：只挂一个定时器，第一次到点就退出，不再清理。
    maintenance.scheduleAttachmentMaintenance();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(AppMaintenance.defaultMaintenanceInterval);

    // 到点之后定时器已经停掉，再推进一个周期不会再有任务。
    await tester.pump(AppMaintenance.defaultMaintenanceInterval);
    await maintenance.maintainAttachments();
    await maintenance.maintainAssetPresence();
    maintenance.refreshSearchIndexNow();
    maintenance.onCommitted({'tag'}, const {});
    expect(composition.crashLogOrNull, isNull, reason: '关闭之后不应再写诊断记录');
  });

  test('开库不等待临时目录扫描，后台维护再清理过期的预检目录', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_sweep_');
    addTearDown(() => dir.delete(recursive: true));
    final temp = await dir.createTemp('cache_');
    final stale = await temp.createTemp(restoreStagingPrefix);
    await disableTelemetryForTests(dir.path);
    final spaces = AppSpaces(AppPaths(dir.path, cacheDir: temp.path));
    await spaces.open(AppSpaces.local);
    final version = ValueNotifier(0);
    addTearDown(version.dispose);
    final now = DateTime.now().add(const Duration(days: 2));
    final composition = AppComposition(
      clock: () => now,
      dataVersion: version,
      networkAllowedSource: () => false,
      spaces: spaces,
      spaceId: AppSpaces.local,
    );
    addTearDown(composition.close);
    await IOOverrides.runZoned(() async {
      await composition.initialize();
      expect(await stale.exists(), isTrue);
      await composition.maintenance.maintainAttachments();
      expect(await stale.exists(), isFalse);
    }, getSystemTempDirectory: () => temp);
  });

  test('联网维护核对存量附件，未登录时不做任何下载', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_verify_assets_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    await disableTelemetryForTests(dir.path);
    final spaces = AppSpaces(
      AppPaths(dir.path, cacheDir: p.join(dir.path, 'cache')),
    );
    await spaces.open(AppSpaces.local);
    final dataVersion = ValueNotifier(0);
    addTearDown(dataVersion.dispose);
    final composition = AppComposition(
      clock: systemClock,
      dataVersion: dataVersion,
      networkAllowedSource: () => true,
      spaces: spaces,
      spaceId: AppSpaces.local,
    );
    addTearDown(composition.close);
    await composition.initialize();
    await composition.account.setAutoSync(false);

    // 未登录：存量核对照常走一次，账号服务直接跳过，没有诊断记录。
    await composition.maintenance.maintainAssetPresence();
    expect(composition.networkAllowed, isTrue);
    expect(
      composition.crashLog.summary().crashes.where(
        (entry) => entry.kind == 'verify_assets',
      ),
      isEmpty,
    );
  });

  test('启用本机哈希嵌入之后重开装配会立即补算索引，可发送范围写进索引签名', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_embed_startup_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    await disableTelemetryForTests(dir.path);
    final spaces = AppSpaces(
      AppPaths(dir.path, cacheDir: p.join(dir.path, 'cache')),
    );
    await spaces.open(AppSpaces.local);

    // 第一次装配只写入一套本机哈希嵌入配置，随后关闭，模拟上次退出前的设置。
    final firstVersion = ValueNotifier(0);
    addTearDown(firstVersion.dispose);
    final first = AppComposition(
      clock: systemClock,
      dataVersion: firstVersion,
      networkAllowedSource: () => false,
      spaces: spaces,
      spaceId: AppSpaces.local,
    );
    await first.initialize();
    await first.services.settings.embedding.save(
      const EmbeddingConfig(enabled: true, provider: 'local', dim: 4),
    );
    await first.close();

    // 第二次装配在启动时读到配置：索引按已启用处理，并立即补算一次。
    final secondVersion = ValueNotifier(0);
    addTearDown(secondVersion.dispose);
    final second = AppComposition(
      clock: systemClock,
      dataVersion: secondVersion,
      networkAllowedSource: () => false,
      spaces: spaces,
      spaceId: AppSpaces.local,
      // 缩短周期维护间隔：启用索引之后，定时那一轮也要补一次索引。
      attachmentMaintenanceInterval: const Duration(milliseconds: 40),
    );
    addTearDown(second.close);
    await second.initialize();

    expect(second.services.settings.embedding.configured, isTrue);
    expect(second.currentSearchIndex?.configured, isTrue);
    await second.maintenance.refreshSearchIndexNowAndWait();
    expect(await Directory(second.paths.vectorIndexPath).exists(), isTrue);
    final stats = await second.currentSearchIndex!.stats();
    expect(stats.configured, isTrue);
    expect(stats.entries, 0, reason: '空库没有可写入索引的来源');

    // 等两轮周期维护到点：索引已启用时每轮都会再排一次补算，且不记失败。
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(
      second.crashLog.summary().crashes.where(
        (entry) => entry.kind == 'semantic_index',
      ),
      isEmpty,
    );
    expect((await second.currentSearchIndex!.stats()).configured, isTrue);
  });
}
