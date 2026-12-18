import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/application/active_report_service.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/telemetry_store.dart';
import 'package:zhixin/data/diagnostics/crash_log.dart';

void main() {
  test('重试等待期间同意被收回时不再发第二次请求，也不记为当天已上报', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_report_retry_');
    addTearDown(() => dir.delete(recursive: true));
    final store = TelemetryStore(filesDir: dir.path);
    var allowed = true;
    var requests = 0;
    final httpClient = MockClient((request) async {
      requests++;
      // 第一次请求失败时收回同意，模拟等待重试期间联网授权被撤销。
      allowed = false;
      throw http.ClientException('网络断开');
    });
    addTearDown(httpClient.close);
    final service = ActiveReportService(
      store: store,
      signedIn: () async => false,
      serverBaseUrl: () async => 'http://server.test',
      crashLog: CrashLog(filesDir: dir.path),
      appVersion: '0.5.0-test',
      platform: () => 'android',
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: httpClient),
      retryDelay: Duration.zero,
      networkAllowed: () => allowed,
    );

    await service.completeNotice(enabled: true, report: false);
    await service.reportIfDue();

    expect(requests, 1, reason: '同意已收回时不得发出重试请求');
    expect(await store.lastReportDay(), isNull);
  });
}
