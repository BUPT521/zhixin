import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:zhixin/data/diagnostics/crash_log.dart';
import 'package:zhixin/platform/diagnostics_store.dart';

void main() {
  late bool previousReporting;
  late bool previousConsent;

  setUp(() {
    previousReporting = CrashLog.reportEnabled;
    previousConsent = CrashLog.consentAllowed;
  });

  tearDown(() {
    CrashLog.reportEnabled = previousReporting;
    CrashLog.consentAllowed = previousConsent;
  });

  test('SQLite 异常在本机记录里只保留数字错误码', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_crash_');
    addTearDown(() => dir.delete(recursive: true));
    final log = CrashLog(filesDir: dir.path);
    log.record(
      SqliteException(
        extendedResultCode: 2067,
        message: '示例学习正文',
        causingStatement: 'INSERT INTO message(content) VALUES (?)',
        parametersToStatement: ['示例绑定值'],
      ),
      null,
      kind: 'database',
    );
    expect(log.summary().crashes.single.message, 'SqliteException(2067)');
  });

  test('上报只保留异常类型、分类和代码位置', () {
    final previous = CrashLog.reportEnabled;
    addTearDown(() => CrashLog.reportEnabled = previous);
    final event = SentryEvent(
      throwable: SqliteException(extendedResultCode: 2067, message: '学习内容'),
      release: 'zhixin@test',
      request: SentryRequest(url: 'https://example.test/?q=学习内容'),
      user: SentryUser(email: 'example@example.test'),
      breadcrumbs: [Breadcrumb(message: '学习内容')],
      exceptions: [
        SentryException(
          type: 'SqliteException',
          value: '学习内容',
          mechanism: Mechanism(
            type: 'PlatformDispatcher.onError',
            handled: false,
          ),
          stackTrace: SentryStackTrace(
            frames: [
              SentryStackFrame(
                absPath: 'package:zhixin/app.dart',
                fileName: 'app.dart',
                function: 'read',
                contextLine: '学习内容',
              ),
              SentryStackFrame(absPath: 'file:///tmp/private/answer.dart'),
            ],
          ),
        ),
      ],
    );
    final hint = Hint.withAttachment(
      SentryAttachment.fromUint8List(utf8.encode('学习内容'), 'answer.txt'),
    );

    CrashLog.reportEnabled = false;
    expect(prepareCrashReport(event, hint), isNull);
    CrashLog.reportEnabled = true;
    final filtered = prepareCrashReport(event, hint)!;
    final json = jsonEncode(filtered.toJson());
    expect(filtered.release, 'zhixin@test');
    expect(filtered.exceptions!.single.mechanism!.handled, isFalse);
    expect(json, contains('SQLite 2067'));
    expect(json, contains('package:zhixin/app.dart'));
    expect(json, isNot(contains('学习内容')));
    expect(json, isNot(contains('example.test')));
    expect(json, isNot(contains('answer.dart')));
    expect(hint.attachments, isEmpty);
  });

  test('崩溃报告开关损坏或无法读取时按兜底值处理', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_diagnostics_');
    addTearDown(() => dir.delete(recursive: true));
    final store = DiagnosticsStore(dir.path);
    expect(await store.read(fallback: false), isFalse);
    expect(await store.read(), isTrue);
    await store.write(true);
    expect(await store.read(fallback: false), isTrue);
    // 读不出来的文件按兜底值处理，与文件不存在时一致；显式给出兜底值时用它。
    await File(store.path).writeAsBytes([255, 255]);
    expect(await store.read(), isTrue);
    expect(await store.read(fallback: false), isFalse);
    // 读得出来但不是开关值时按关闭处理。
    await File(store.path).writeAsString('invalid');
    expect(await store.read(), isFalse);
  });

  test('开关连续两次写入同时进行时留下完整的一次', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_diagnostics_');
    addTearDown(() => dir.delete(recursive: true));
    final store = DiagnosticsStore(dir.path);

    await Future.wait([store.write(false), store.write(true)]);

    expect(await store.read(fallback: false), isTrue);
    expect(await File('${store.path}.partial').exists(), isFalse);
  });

  test('诊断记录清除 SQL 文本与绑定参数', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_crash_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final log = CrashLog(
      filesDir: dir.path,
      clock: () => DateTime(2026, 11, 10, 10),
    );
    log.record(
      StateError(
        "database error sql 'INSERT INTO message(content) VALUES (?)' "
        'args [真正的学习正文] parameters: [真正的学习正文]',
      ),
      null,
      kind: 'database',
    );
    final raw = File(log.path).readAsStringSync();
    expect(raw, isNot(contains('真正的学习正文')));
    expect(raw, contains('已清除'));
    final decoded = jsonDecode(raw) as Map<String, Object?>;
    expect(decoded['crashes'], hasLength(1));
  });

  test('诊断记录清除本机绝对路径，保留服务地址', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_crash_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final log = CrashLog(
      filesDir: dir.path,
      clock: () => DateTime(2026, 11, 10, 10),
    );
    log.record(
      StateError(
        r'读取失败 C:\Users\olive\zhixin\question_images\原题.jpg '
        '与 /data/user/0/com.zhixin.app/files/images/题目.jpg，'
        '服务地址 https://api.example.com/v1/chat 不变',
      ),
      null,
      kind: 'read',
    );
    final raw = File(log.path).readAsStringSync();
    expect(raw, isNot(contains(r'C:\Users\olive')));
    expect(raw, isNot(contains('/data/user/0/com.zhixin.app')));
    expect(raw, contains('https://api.example.com/v1/chat'));
    expect(raw, contains('[路径已清除]'));
  });

  test('诊断记录清除服务端错误里带出的密钥', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_crash_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final log = CrashLog(
      filesDir: dir.path,
      clock: () => DateTime(2026, 11, 10, 10),
    );
    log.record(
      StateError(
        '401 invalid key sk-live-1234567890 '
        'Authorization: Bearer token-abcdef '
        'api_key=plain-secret',
      ),
      null,
      kind: 'model_call',
    );
    final raw = File(log.path).readAsStringSync();
    expect(raw, isNot(contains('sk-live-1234567890')));
    expect(raw, isNot(contains('token-abcdef')));
    expect(raw, isNot(contains('plain-secret')));
    expect(raw, contains('[密钥已清除]'));
  });

  test('consentAllowed 默认允许上报', () {
    expect(CrashLog.consentAllowed, isTrue);
  });

  test('未同意用户须知时 record 与 prepareCrashReport 都不上报，本机记录照常写盘', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_crash_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final reported = <String>[];
    final log = CrashLog(
      filesDir: dir.path,
      clock: () => DateTime(2026, 12, 16, 10),
      reportCapture: (error, stack, {required kind}) async {
        reported.add(kind);
      },
    );
    final event = SentryEvent(
      exceptions: [SentryException(type: 'StateError', value: '学习内容')],
    );
    final hint = Hint.withAttachment(
      SentryAttachment.fromUint8List(utf8.encode('学习内容'), 'answer.txt'),
    );

    CrashLog.reportEnabled = true;
    CrashLog.consentAllowed = false;
    expect(prepareCrashReport(event, hint), isNull);
    log.record(StateError('未同意时的异常'), StackTrace.current, kind: 'platform');
    await Future<void>.delayed(Duration.zero);
    expect(reported, isEmpty, reason: '未同意须知时不把本机记录发给 Sentry');
    expect(log.summary().crashes, hasLength(1), reason: '本机写盘不受同意状态影响');
    expect(log.summary().crashes.single.kind, 'platform');
    expect(jsonDecode(File(log.path).readAsStringSync()), isA<Map>());

    // 同意之后恢复上报；显式 report: false 仍然只写本机。
    CrashLog.consentAllowed = true;
    expect(prepareCrashReport(event, hint), isNotNull);
    log.record(StateError('同意后的异常'), StackTrace.current, kind: 'database');
    await Future<void>.delayed(Duration.zero);
    expect(reported, ['database']);
    log.record(
      StateError('只写本机的异常'),
      StackTrace.current,
      kind: 'read',
      report: false,
    );
    await Future<void>.delayed(Duration.zero);
    expect(reported, ['database']);
    expect(log.summary().crashes, hasLength(3));
  });

  test('关闭崩溃报告开关后即使已同意也不上报', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_crash_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final reported = <String>[];
    final log = CrashLog(
      filesDir: dir.path,
      reportCapture: (error, stack, {required kind}) async {
        reported.add(kind);
      },
    );
    CrashLog.reportEnabled = false;
    CrashLog.consentAllowed = true;
    log.record(StateError('关闭上报时的异常'), StackTrace.current);
    await Future<void>.delayed(Duration.zero);
    expect(reported, isEmpty);
    expect(log.summary().crashes, hasLength(1));
  });

  test('上报失败的本机记录在通道恢复后补报，成功后不再重复', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_crash_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final attempts = <String>[];
    var offline = true;
    Future<void> capture(
      Object error,
      StackTrace? stack, {
      required String kind,
    }) async {
      attempts.add(kind);
      if (offline) throw StateError('网络不可用');
    }

    Future<void> flush() async {
      for (var i = 0; i < 5; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    Map<String, dynamic> entryOf(CrashLog log) {
      final raw = jsonDecode(File(log.path).readAsStringSync());
      return (raw['crashes'] as List).single as Map<String, dynamic>;
    }

    CrashLog.reportEnabled = true;
    CrashLog.consentAllowed = true;
    final log = CrashLog(
      filesDir: dir.path,
      clock: () => DateTime(2026, 12, 19, 0, 30),
      reportCapture: capture,
    );
    log.record(StateError('自动同步失败'), StackTrace.current, kind: 'auto_sync');
    await flush();
    expect(attempts, ['auto_sync']);
    expect(entryOf(log)['reportPending'], isTrue, reason: '发送失败时保留待报');
    expect(entryOf(log)['reportType'], 'StateError');
    expect(entryOf(log)['reportId'], isA<int>());

    offline = false;
    final next = CrashLog(
      filesDir: dir.path,
      clock: () => DateTime(2026, 12, 19, 0, 31),
      reportCapture: capture,
    );
    await next.replayPendingReports();
    expect(attempts, ['auto_sync', 'auto_sync'], reason: '重新启动后补报一次');
    expect(entryOf(next)['reportPending'], isFalse, reason: '成功后清除待报');

    await next.replayPendingReports();
    expect(attempts, hasLength(2), reason: '已经成功的条目不再重复发送');
  });

  test('上报成功的条目立即清除待报标记', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_crash_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final reported = <String>[];
    Future<void> capture(
      Object error,
      StackTrace? stack, {
      required String kind,
    }) async {
      reported.add(kind);
    }

    CrashLog.reportEnabled = true;
    CrashLog.consentAllowed = true;
    final log = CrashLog(filesDir: dir.path, reportCapture: capture);
    log.record(StateError('一次失败'), StackTrace.current, kind: 'mine_sync');
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    final raw = jsonDecode(File(log.path).readAsStringSync());
    final entry = (raw['crashes'] as List).single as Map<String, dynamic>;
    expect(reported, ['mine_sync']);
    expect(entry['reportPending'], isFalse);
    await log.replayPendingReports();
    expect(reported, hasLength(1));
  });
}
