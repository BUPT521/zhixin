import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:zhixin/data/diagnostics/crash_log.dart';

/// 崩溃记录的留存规则：超过条数上限丢掉最旧的，清空只清错误、启动次数不变，
/// 文件读不出来时导出仍然可用，坏文件当空记录；交给 Sentry 的说明带记录时的
/// 类别与 SQLite 错误码。
void main() {
  late bool previousReporting;
  late bool previousConsent;
  late Directory dir;

  setUp(() async {
    previousReporting = CrashLog.reportEnabled;
    previousConsent = CrashLog.consentAllowed;
    CrashLog.reportEnabled = false;
    CrashLog.consentAllowed = true;
    dir = await Directory.systemTemp.createTemp('zhixin_crash_keep_');
  });

  tearDown(() async {
    CrashLog.reportEnabled = previousReporting;
    CrashLog.consentAllowed = previousConsent;
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // Windows 上句柄稍后释放，清理报错不影响断言。
    }
  });

  test('错误条数超过上限时丢掉最旧的，只留最近的几条', () async {
    var tick = 0;
    final log = CrashLog(
      filesDir: dir.path,
      keep: 2,
      clock: () => DateTime(2026, 12, 22, 10).add(Duration(minutes: tick++)),
    );
    for (final kind in ['first', 'second', 'third']) {
      log.record(StateError('$kind 的错误'), null, kind: kind);
    }

    final summary = log.summary();
    expect(summary.crashes.map((entry) => entry.kind), ['third', 'second']);
    expect(summary.crashes.first.message, contains('third 的错误'));
    final raw = jsonDecode(File(log.path).readAsStringSync()) as Map;
    expect((raw['crashes'] as List), hasLength(2), reason: '本机文件同样只留两条');
  });

  test('清空只清错误，启动次数不变', () async {
    final log = CrashLog(
      filesDir: dir.path,
      clock: () => DateTime(2026, 12, 22, 10),
    );
    log.recordLaunch();
    log.recordLaunch();
    log.record(StateError('待清除的错误'), null, kind: 'database');
    expect(log.summary().crashes, hasLength(1));

    log.clear();
    final summary = log.summary();
    expect(summary.crashes, isEmpty);
    expect(summary.launches, 2, reason: '崩溃率的分母保留');
    expect(log.bytes(), isNotEmpty);
  });

  test('记录文件读不出来时导出当前汇总，而不是空文件', () async {
    final log = CrashLog(
      filesDir: dir.path,
      clock: () => DateTime(2026, 12, 22, 10),
    );
    expect(File(log.path).existsSync(), isFalse);
    final fallback = jsonDecode(utf8.decode(log.bytes())) as Map;
    expect(fallback['launches'], 0);
    expect(fallback['crashes'], isEmpty);

    // 文件存在时原样导出文件字节，让排查拿到的是本机真实记录。
    log.recordLaunch();
    log.record(StateError('一条记录'), null, kind: 'platform');
    expect(log.bytes(), File(log.path).readAsBytesSync());
  });

  test('本机文件损坏时当作空记录，下一次写入覆盖旧文件', () async {
    final log = CrashLog(
      filesDir: dir.path,
      clock: () => DateTime(2026, 12, 22, 10),
    );
    File(log.path).writeAsStringSync('{"crashes": [不是 JSON');
    final broken = log.summary();
    expect(broken.launches, 0);
    expect(broken.crashes, isEmpty);

    log.recordLaunch();
    expect(log.summary().launches, 1);
    expect(jsonDecode(File(log.path).readAsStringSync()), isA<Map>());
  });

  test('交给上报 SDK 的说明带记录时的类别与 SQLite 错误码', () async {
    Object? captured;
    CrashLog.reportEnabled = true;
    final log = CrashLog(
      filesDir: dir.path,
      clock: () => DateTime(2026, 12, 22, 10),
      reportCapture: (error, stack, {required kind}) async {
        captured = error;
      },
    );
    log.record(
      SqliteException(extendedResultCode: 2067, message: '示例学习正文'),
      StackTrace.current,
      kind: 'database',
    );
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(captured, isNotNull);

    final filtered = prepareCrashReport(
      SentryEvent(
        throwable: captured,
        exceptions: [SentryException(type: 'SqliteException', value: '学习内容')],
      ),
      Hint(),
    );
    expect(filtered, isNotNull);
    final exception = filtered!.exceptions!.single;
    expect(exception.type, 'SqliteException');
    expect(exception.value, 'database · SQLite 2067');
    expect(exception.value, isNot(contains('学习内容')));
  });
}
