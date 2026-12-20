import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/cloud/telemetry_store.dart';

/// 隐私上报的本机状态：安装标识只生成一次，统一开关默认关闭，说明与日期都按
/// 文件保存；文件损坏时退回空状态，不影响启动。
void main() {
  late Directory directory;
  late TelemetryStore store;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('zhixin-telemetry-');
    store = TelemetryStore(filesDir: directory.path);
  });

  tearDown(() async {
    await directory.delete(recursive: true);
  });

  test('安装标识首次生成后保持不变', () async {
    final first = await store.installId();
    expect(first, hasLength(32));
    expect(RegExp(r'^[0-9a-f]{32}$').hasMatch(first), isTrue);
    expect(await store.installId(), first);
  });

  test('默认关闭，打开之后读出打开状态', () async {
    expect(await store.enabled(), isFalse);
    await store.setEnabled(true);
    expect(await store.enabled(), isTrue);
  });

  test('首次说明默认没看过，看过之后不再弹出', () async {
    expect(await store.noticeSeen(), isFalse);
    await store.markNoticeSeen();
    expect(await store.noticeSeen(), isTrue);
  });

  test('上次上报日期与截止时刻按服务端回执保存', () async {
    expect(await store.lastReportDay(), isNull);
    expect(await store.lastReportDayEndsAtMs(), isNull);
    final endsAt = DateTime(2026, 11, 19).millisecondsSinceEpoch;
    await store.setLastReport(day: '2026-11-18', dayEndsAtMs: endsAt);
    expect(await store.lastReportDay(), '2026-11-18');
    expect(await store.lastReportDayEndsAtMs(), endsAt);
  });

  test('文件损坏时按空状态处理', () async {
    await File(store.path).parent.create(recursive: true);
    await File(store.path).writeAsString('not-json');
    expect(await store.enabled(), isFalse);
    expect(await store.lastReportDay(), isNull);
    expect(await store.installId(), hasLength(32));
  });

  test('同时改不同的键，各自改的键都写进文件', () async {
    await Future.wait([
      store.setEnabled(false),
      store.setLastReport(
        day: '2026-11-21',
        dayEndsAtMs: DateTime(2026, 11, 22).millisecondsSinceEpoch,
      ),
      store.markNoticeSeen(),
    ]);

    final raw = (jsonDecode(await File(store.path).readAsString()) as Map)
        .cast<String, Object?>();
    expect(raw['enabled'], isFalse);
    expect(raw['last_report_day'], '2026-11-21');
    expect(
      raw['last_report_day_ends_at'],
      DateTime(2026, 11, 22).millisecondsSinceEpoch,
    );
    expect(raw['notice_seen'], isTrue);
    expect(await File('${store.path}.partial').exists(), isFalse);
  });

  test('同时取安装标识只生成一个', () async {
    final ids = await Future.wait([
      for (var i = 0; i < 6; i++) store.installId(),
    ]);

    expect(ids.toSet(), hasLength(1));
    expect(await store.installId(), ids.first);
    final raw = (jsonDecode(await File(store.path).readAsString()) as Map)
        .cast<String, Object?>();
    expect(raw['install_id'], ids.first);
  });

  test('写入失败时不留临时文件', () async {
    // 把目标路径占成目录，临时文件改名成它时一定失败。
    await Directory(store.path).create(recursive: true);
    await expectLater(
      store.setEnabled(false),
      throwsA(isA<FileSystemException>()),
    );
    expect(await File('${store.path}.partial').exists(), isFalse);
  });

  test('功能位按自然日去重保存，发送记录只覆盖已经发送的集合', () async {
    expect(await store.recordFeature('2026-11-18', 'library'), isTrue);
    expect(await store.recordFeature('2026-11-18', 'library'), isFalse);
    expect(await store.recordFeature('2026-11-18', 'search'), isTrue);
    expect(
      await store.recordFeature('2026-11-18', 'not_in_whitelist'),
      isFalse,
    );
    expect(await store.usedFeatures('2026-11-18'), {'library', 'search'});
    expect(await store.unreportedFeatures('2026-11-18'), {'library', 'search'});

    await store.markFeaturesReported('2026-11-18', {'library'});
    expect(await store.unreportedFeatures('2026-11-18'), {'search'});
    // 请求进行期间新增的功能不被记为已发送。
    expect(await store.recordFeature('2026-11-18', 'memory'), isTrue);
    await store.markFeaturesReported('2026-11-18', {'search'});
    expect(await store.unreportedFeatures('2026-11-18'), {'memory'});

    final raw = (jsonDecode(await File(store.path).readAsString()) as Map)
        .cast<String, Object?>();
    expect(raw['feature_day'], '2026-11-18');
    expect(raw['features'], ['library', 'search', 'memory']);
    expect(raw['reported_features'], ['library', 'search']);

    expect(await store.recordFeature('2026-11-19', 'ai_chat'), isTrue);
    expect(await store.usedFeatures('2026-11-19'), {'ai_chat'});
    expect(await store.unreportedFeatures('2026-11-19'), {'ai_chat'});
    expect(await store.usedFeatures('2026-11-18'), isEmpty);
  });
}
