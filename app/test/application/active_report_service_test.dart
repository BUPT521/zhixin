import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/application/active_report_service.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/telemetry_store.dart';
import 'package:zhixin/data/diagnostics/crash_log.dart';

http.Response telemetryOk(DateTime now) {
  final next = DateTime(now.year, now.month, now.day + 1);
  final remaining = next.difference(now).inSeconds;
  final month = now.month.toString().padLeft(2, '0');
  final day = now.day.toString().padLeft(2, '0');
  return http.Response(
    '',
    204,
    headers: {
      'x-zhixin-day': '${now.year}-$month-$day',
      'x-zhixin-day-remaining-seconds': '$remaining',
    },
  );
}

/// 匿名活跃上报（ADR-0019）：不登录、开启、说明看过且当天还没报过时才发一次；
/// 失败静默重试一次，仍失败只写本机诊断。
void main() {
  late Directory directory;
  late TelemetryStore store;
  late CrashLog crashLog;
  late bool previousReporting;

  setUp(() async {
    previousReporting = CrashLog.reportEnabled;
    directory = await Directory.systemTemp.createTemp('zhixin-active-report-');
    store = TelemetryStore(filesDir: directory.path);
    crashLog = CrashLog(filesDir: directory.path);
  });

  tearDown(() async {
    CrashLog.reportEnabled = previousReporting;
    await directory.delete(recursive: true);
  });

  ActiveReportService service({
    required http.Client client,
    Future<bool> Function()? signedIn,
    DateTime? now,
  }) => ActiveReportService(
    store: store,
    signedIn: signedIn ?? () async => false,
    serverBaseUrl: () async => 'http://server.test',
    crashLog: crashLog,
    appVersion: '0.5.0-dev+1',
    platform: () => 'android',
    clock: () => now ?? DateTime(2026, 11, 18, 9, 30),
    clientFactory: (baseUrl) =>
        ServerClient(baseUrl: baseUrl, httpClient: client),
    retryDelay: Duration.zero,
  );

  test('读取地址时撤回同意，不创建上报客户端或登记成功', () async {
    await store.markNoticeSeen();
    await store.setEnabled(true);
    var allowed = true;
    var created = false;
    await ActiveReportService(
      store: store,
      signedIn: () async => false,
      networkAllowed: () => allowed,
      serverBaseUrl: () async {
        allowed = false;
        return 'http://server.test';
      },
      crashLog: crashLog,
      appVersion: '0.5.0-dev+1',
      platform: () => 'android',
      clientFactory: (_) {
        created = true;
        throw StateError('unexpected client');
      },
    ).reportIfDue();
    expect(allowed, isFalse);
    expect(created, isFalse);
    expect(await store.lastReportDay(), isNull);
  });

  for (final retry in [false, true]) {
    test('${retry ? '重试' : '首次发送'}前核对登录状态时撤回授权，不再上报', () async {
      await store.saveNotice(enabled: true);
      var addressRead = false;
      var allowed = true;
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        if (retry && requests == 1) throw http.ClientException('连接中断');
        return telemetryOk(DateTime(2026, 11, 18, 9, 30));
      });
      late final ActiveReportService report;
      report = ActiveReportService(
        store: store,
        signedIn: () async {
          if (addressRead && (!retry || requests > 0)) {
            if (retry) {
              await report.setEnabled(false);
            } else {
              allowed = false;
            }
          }
          return false;
        },
        networkAllowed: () => allowed,
        serverBaseUrl: () async {
          addressRead = true;
          return 'http://server.test';
        },
        crashLog: crashLog,
        appVersion: '0.5.0-dev+1',
        platform: () => 'android',
        clientFactory: (baseUrl) =>
            ServerClient(baseUrl: baseUrl, httpClient: client),
        retryDelay: Duration.zero,
      );
      await report.reportIfDue();

      expect(retry ? await store.enabled() : allowed, isFalse);
      expect(requests, retry ? 1 : 0);
      expect(await store.lastReportDay(), isNull);
    });
  }

  test('不登录时每天上报一次，内容只有安装标识、版本、平台与功能位', () async {
    var requests = 0;
    var body = <String, Object?>{};
    final client = MockClient((request) async {
      requests++;
      body = (jsonDecode(request.body) as Map).cast<String, Object?>();
      return telemetryOk(DateTime(2026, 11, 17 + requests, 9, 30));
    });
    await store.markNoticeSeen();
    await store.setEnabled(true);

    await service(client: client).reportIfDue();
    expect(requests, 1);
    expect(body['install_id'], hasLength(32));
    expect(body.keys.toSet(), {'install_id', 'app_version', 'platform'});
    expect(body['app_version'], '0.5.0-dev+1');
    expect(body['platform'], 'android');
    expect(await store.lastReportDay(), '2026-11-18');

    // 同一天再调用不发第二次。
    await service(client: client).reportIfDue();
    expect(requests, 1);

    // 第二天再报一次。
    await service(client: client, now: DateTime(2026, 11, 19, 8)).reportIfDue();
    expect(requests, 2);
    expect(await store.lastReportDay(), '2026-11-19');
  });

  test('关闭统计或没看过说明时都不上报', () async {
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return telemetryOk(DateTime(2026, 11, 18, 9, 30));
    });

    await service(client: client).reportIfDue(); // 没看过说明
    expect(requests, 0);

    await store.markNoticeSeen();

    await store.setEnabled(true);
    await store.setEnabled(false);
    await service(client: client).reportIfDue(); // 关闭
    expect(requests, 0);
  });

  test('第一次失败后静默重试一次，成功就记下当天', () async {
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return requests == 1
          ? http.Response('{"code":"internal"}', 500)
          : telemetryOk(DateTime(2026, 11, 18, 9, 30));
    });
    await store.markNoticeSeen();
    await store.setEnabled(true);

    await service(client: client).reportIfDue();
    expect(requests, 2);
    expect(await store.lastReportDay(), '2026-11-18');
  });

  test('首次说明的选择写进本机状态', () async {
    final client = MockClient(
      (request) async => telemetryOk(DateTime(2026, 11, 18, 9, 30)),
    );
    await service(client: client).completeNotice(enabled: false);
    expect(await store.enabled(), isFalse);
    expect(await store.noticeSeen(), isTrue);
    expect(CrashLog.reportEnabled, isFalse, reason: '统一开关同时管崩溃上报');

    // 再看一次说明并选择开启时，当天就会上报一次。
    await service(client: client).completeNotice(enabled: true);
    expect(await store.enabled(), isTrue);
    expect(await store.noticeSeen(), isTrue);
    expect(CrashLog.reportEnabled, isTrue, reason: '统一开关同时管崩溃上报');
    expect(await store.lastReportDay(), '2026-11-18');
  });

  test('统一开关默认关闭，打开后同时允许匿名统计与崩溃上报', () async {
    final client = MockClient(
      (request) async => telemetryOk(DateTime(2026, 11, 18, 9, 30)),
    );
    final report = service(client: client);

    expect(await store.enabled(), isFalse, reason: '内测包与公开包统一默认关闭');
    expect(CrashLog.reportEnabled, isFalse);

    await report.setEnabled(true);
    expect(await store.enabled(), isTrue);
    expect(CrashLog.reportEnabled, isTrue);

    await report.setEnabled(false);
    expect(await store.enabled(), isFalse);
    expect(CrashLog.reportEnabled, isFalse);
  });

  test('写开关失败时崩溃上报标记回到原值', () async {
    final client = MockClient(
      (request) async => telemetryOk(DateTime(2026, 11, 18, 9, 30)),
    );
    final report = service(client: client);
    // 把开关文件的位置占成目录，写入一定失败。
    await Directory(store.path).create(recursive: true);
    CrashLog.reportEnabled = false;

    final saving = report.setEnabled(true);
    expect(CrashLog.reportEnabled, isFalse, reason: '保存完成前不提前允许上报');
    await expectLater(saving, throwsA(isA<FileSystemException>()));
    expect(CrashLog.reportEnabled, isFalse);
  });

  test('两次都失败时不记日期，只写本机诊断', () async {
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return http.Response('', 500);
    });
    await store.markNoticeSeen();
    await store.setEnabled(true);

    await service(client: client).reportIfDue();
    expect(requests, 2);
    expect(await store.lastReportDay(), isNull);
    final diagnostics = File(p.join(directory.path, CrashLog.fileName));
    expect(await diagnostics.exists(), isTrue);
    expect(await diagnostics.readAsString(), contains('telemetry_report'));
  });

  test('缺少服务端回执时不按本机日期登记，也不标记功能位已发送', () async {
    await store.saveNotice(enabled: true);
    await store.recordFeature('2026-11-18', 'library');
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return http.Response('', 204);
    });
    await service(client: client).reportIfDue();
    expect(requests, 2);
    expect(await store.lastReportDay(), isNull);
    expect(await store.lastReportDayEndsAtMs(), isNull);
    expect(await store.unreportedFeatures('2026-11-18'), {'library'});
  });

  test('失败两次之后，下一次触发可以重新上报并记下当天', () async {
    var requests = 0;
    var failing = true;
    final now = DateTime(2026, 11, 18, 9, 30);
    final client = MockClient((request) async {
      requests++;
      return failing
          ? http.Response('{"code":"internal"}', 500)
          : telemetryOk(now);
    });
    await store.markNoticeSeen();
    await store.setEnabled(true);
    final report = service(client: client, now: now);

    await report.reportIfDue();
    expect(requests, 2);
    expect(await store.lastReportDay(), isNull);

    failing = false;
    await report.reportIfDue();
    expect(requests, 3);
    expect(await store.lastReportDay(), '2026-11-18');
  });

  test('活跃请求进行中新增的功能位在本轮成功后继续补发', () async {
    final now = DateTime(2026, 11, 18, 9, 30);
    final activeStarted = Completer<void>();
    final activeResponse = Completer<http.Response>();
    final paths = <String>[];
    final bodies = <Map<String, Object?>>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      bodies.add((jsonDecode(request.body) as Map).cast<String, Object?>());
      if (request.url.path.endsWith('/active')) {
        activeStarted.complete();
        return activeResponse.future;
      }
      return telemetryOk(now);
    });
    await store.markNoticeSeen();
    await store.setEnabled(true);
    final report = service(client: client, now: now);

    await report.recordFeature('library');
    await activeStarted.future;
    await report.recordFeature('search');
    activeResponse.complete(telemetryOk(now));
    await report.reportIfDue();

    expect(paths, ['/v1/telemetry/active', '/v1/telemetry/features']);
    expect(bodies[0]['features'], ['library']);
    expect(bodies[1]['features'], ['search']);
    expect(
      await store.unreportedFeatures('2026-11-18'),
      isEmpty,
      reason: '请求进行中新增的功能位应在本轮之后补发并标为已发送',
    );
  });

  test('设备本地日期跨天而服务端尚未跨天时，等服务端自然日结束再发下一次活跃', () async {
    var now = DateTime(2026, 11, 19, 1);
    final paths = <String>[];
    final receipts = [
      const ['2026-11-18', '25200'], // 设备 01:00 时服务端仍是 18 日，还剩 7 小时
      const ['2026-11-19', '82800'], // 设备 09:00 已进入服务端 19 日，还剩 23 小时
    ];
    var reply = 0;
    final client = MockClient((request) async {
      paths.add(request.url.path);
      final receipt = receipts[reply++];
      return http.Response(
        '',
        204,
        headers: {
          'x-zhixin-day': receipt[0],
          'x-zhixin-day-remaining-seconds': receipt[1],
        },
      );
    });
    await store.markNoticeSeen();
    await store.setEnabled(true);
    final report = service(client: client, now: now);

    await report.reportIfDue();
    expect(await store.lastReportDay(), '2026-11-18');
    expect(
      await store.lastReportDayEndsAtMs(),
      DateTime(2026, 11, 19, 8).millisecondsSinceEpoch,
    );

    // 设备本地仍是 19 日，但服务端 18 日还没结束，不重复发送。
    now = DateTime(2026, 11, 19, 7);
    await service(client: client, now: now).reportIfDue();
    expect(paths, hasLength(1));

    // 服务端 19 日开始后，即使设备仍处在同一个本地日期，也要再报一次。
    now = DateTime(2026, 11, 19, 9);
    await service(client: client, now: now).reportIfDue();
    expect(paths, ['/v1/telemetry/active', '/v1/telemetry/active']);
    expect(await store.lastReportDay(), '2026-11-19');
    expect(
      await store.lastReportDayEndsAtMs(),
      DateTime(2026, 11, 20, 8).millisecondsSinceEpoch,
    );
  });

  test('未登录首次使用功能时活跃上报带功能位，当天新增功能只补报增量', () async {
    final paths = <String>[];
    final bodies = <Map<String, Object?>>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      bodies.add((jsonDecode(request.body) as Map).cast<String, Object?>());
      return telemetryOk(DateTime(2026, 11, 18, 9, 30));
    });
    await store.markNoticeSeen();
    await store.setEnabled(true);
    final report = service(client: client);

    await report.recordFeature('library');
    await report.reportIfDue();
    expect(paths, ['/v1/telemetry/active']);
    expect(bodies.single['features'], ['library']);
    expect(bodies.single['app_version'], '0.5.0-dev+1');
    expect(bodies.single['platform'], 'android');
    expect(await store.lastReportDay(), '2026-11-18');

    await report.recordFeature('search');
    await report.reportIfDue();
    expect(paths, ['/v1/telemetry/active', '/v1/telemetry/features']);
    expect(bodies.last['features'], ['search']);
    expect(bodies.last.containsKey('app_version'), isFalse);
    expect(bodies.last.containsKey('platform'), isFalse);

    // 同一功能重复使用与同日再次申请不产生新请求。
    await report.recordFeature('search');
    await report.reportIfDue();
    await report.reportIfDue();
    expect(paths, hasLength(2));
    expect(await store.usedFeatures('2026-11-18'), {'library', 'search'});
  });

  test('登录设备每天上报一次全设备日活，稍后新增功能只补报增量', () async {
    final paths = <String>[];
    final bodies = <Map<String, Object?>>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      bodies.add((jsonDecode(request.body) as Map).cast<String, Object?>());
      return telemetryOk(DateTime(2026, 11, 18, 9, 30));
    });
    await store.markNoticeSeen();
    await store.setEnabled(true);
    final report = service(client: client, signedIn: () async => true);

    await report.reportIfDue();
    expect(paths, ['/v1/telemetry/device']);
    expect(bodies.single.keys.toSet(), {
      'install_id',
      'app_version',
      'platform',
    });
    expect(bodies.single['install_id'], hasLength(32));
    expect(bodies.single['app_version'], '0.5.0-dev+1');
    expect(bodies.single['platform'], 'android');
    expect(await store.lastReportDay(), '2026-11-18');

    await report.recordFeature('ai_chat');
    await report.reportIfDue();
    expect(paths, ['/v1/telemetry/device', '/v1/telemetry/features']);
    expect(bodies.last['features'], ['ai_chat']);
    expect(bodies.last.keys.toSet(), {'install_id', 'features'});

    // 同一天再次申请不发活跃，已经补报过的功能也不重复发送。
    await report.reportIfDue();
    await report.recordFeature('ai_chat');
    await report.reportIfDue();
    expect(paths, hasLength(2));
  });

  test('登录状态在上报前改变时撤回，并按新状态选择接口', () async {
    var signedIn = false;
    var baseReads = 0;
    final paths = <String>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      return telemetryOk(DateTime(2026, 11, 18, 9, 30));
    });
    await store.markNoticeSeen();
    await store.setEnabled(true);
    final report = ActiveReportService(
      store: store,
      signedIn: () async => signedIn,
      serverBaseUrl: () async {
        baseReads++;
        // 第一次读取地址前还是未登录，读完地址前已登录，应撤回这次匿名上报。
        if (baseReads == 1) signedIn = true;
        return 'http://server.test';
      },
      crashLog: crashLog,
      appVersion: '0.5.0-dev+1',
      platform: () => 'android',
      clock: () => DateTime(2026, 11, 18, 9, 30),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client),
      retryDelay: Duration.zero,
    );

    await report.reportIfDue();
    expect(paths, isEmpty);
    expect(await store.lastReportDay(), isNull);

    await report.reportIfDue();
    expect(paths, ['/v1/telemetry/device']);
    expect(await store.lastReportDay(), '2026-11-18');
  });

  test('关闭统计或未看首次说明时不记录功能，也不发送', () async {
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return telemetryOk(DateTime(2026, 11, 18, 9, 30));
    });
    final report = service(client: client);

    await report.recordFeature('library');
    await report.reportIfDue();
    expect(requests, 0);
    expect(await store.usedFeatures('2026-11-18'), isEmpty);

    await store.markNoticeSeen();

    await store.setEnabled(true);
    await store.setEnabled(false);
    await report.recordFeature('library');
    await report.reportIfDue();
    expect(requests, 0);
    expect(await store.usedFeatures('2026-11-18'), isEmpty);
  });
}
