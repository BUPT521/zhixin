import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/server_models.dart';

/// 客户端遇到坏响应与网络中断时的判定：非 JSON 的成功响应按无效请求，下载的
/// 重定向只在同源且有限次内跟随，连接断开按离线处理并删掉半个包。
Future<Directory> _tempDir() =>
    Directory.systemTemp.createTemp('zhixin_server_fail_');

void main() {
  for (final headersReceived in [false, true]) {
    testWidgets('等待同步${headersReceived ? '正文' : '响应头'}超时只中止当前请求', (
      tester,
    ) async {
      final cancel = RequestCancelToken();
      var aborted = false;
      var attempts = 0;
      final client = ServerClient(
        baseUrl: 'https://server.test',
        timeout: const Duration(seconds: 2),
        httpClient: MockClient.streaming((request, _) async {
          if (++attempts > 1) {
            return http.StreamedResponse(
              Stream.value(
                utf8.encode(
                  '{"head":1,"generation":1,"schema_version":43,"sync_protocol_version":2}',
                ),
              ),
              200,
            );
          }
          final stop = (request as http.Abortable).abortTrigger!;
          unawaited(stop.then((_) => aborted = true));
          if (!headersReceived) {
            await stop;
            throw http.RequestAbortedException(request.url);
          }
          return http.StreamedResponse(
            Stream.fromFuture(
              stop.then<List<int>>((_) {
                throw http.RequestAbortedException(request.url);
              }),
            ),
            200,
          );
        }),
      );
      final result = expectLater(
        client.syncState('tok', cancelToken: cancel),
        throwsA(isA<ServerProblem>().having((e) => e.code, 'code', 'offline')),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await result;
      expect(aborted, isTrue);
      expect(cancel.isCancelled, isFalse);
      expect((await client.syncState('tok', cancelToken: cancel)).head, 1);
    });
  }

  test('下载跳转不等待不会结束的响应正文', () async {
    final dir = await _tempDir();
    addTearDown(() => dir.delete(recursive: true));
    final body = StreamController<List<int>>();
    addTearDown(body.close);
    final client = ServerClient(
      baseUrl: 'https://server.test',
      httpClient: MockClient.streaming((request, _) async {
        if (request.url.path.endsWith('/one')) {
          return http.StreamedResponse(
            body.stream,
            307,
            headers: {'location': '/v1/backups/two'},
          );
        }
        expect(body.hasListener, isFalse);
        return http.StreamedResponse(Stream.value([1, 2, 3]), 200);
      }),
    );
    final target = File(p.join(dir.path, 'file.zip'));
    final result = await client
        .backupDownloadTo('tok', 'one', target)
        .timeout(const Duration(seconds: 3));
    expect(result.length, 3);
  });

  test('上传备份后回执一直没有正文，停止读取并按离线处理', () async {
    final dir = await _tempDir();
    addTearDown(() => dir.delete(recursive: true));
    final body = StreamController<List<int>>();
    addTearDown(body.close);
    final client = ServerClient(
      baseUrl: 'https://server.test',
      timeout: const Duration(milliseconds: 50),
      httpClient: MockClient.streaming((_, stream) async {
        await stream.drain<void>();
        return http.StreamedResponse(body.stream, 201);
      }),
    );
    await expectLater(
      client
          .backupUpload(
            'tok',
            file: File(p.join(dir.path, 'file.zip'))
              ..writeAsBytesSync([1, 2, 3]),
            sha256: 'a' * 64,
            schemaVersion: 43,
            deviceName: '测试设备',
          )
          .timeout(const Duration(seconds: 3)),
      throwsA(isA<ServerProblem>().having((e) => e.code, 'code', 'offline')),
    );
    expect(body.hasListener, isFalse);
  });

  test('没有注入工厂时顺手构造一个客户端并关闭', () async {
    final baseUrl = await withServerClient(
      'server.test/',
      (client) async => client.baseUrl,
    );
    expect(baseUrl, 'https://server.test');
  });

  test('额度余额按 remaining、total、used 三个整数字段读取', () async {
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient((request) async {
        expect(request.url.path, '/v1/me/model-quota-purchases/quota');
        return http.Response('{"remaining": 7, "total": 10, "used": 3}', 200);
      }),
    );
    addTearDown(client.dispose);

    final balance = await client.quotaBalance('token');
    expect(balance.remaining, 7);
    expect(balance.total, 10);
    expect(balance.used, 3);
  });

  test('上传返回成功状态但正文不是对象时按无效请求失败', () async {
    final dir = await _tempDir();
    addTearDown(() => dir.delete(recursive: true));
    final file = File(p.join(dir.path, 'backup.zip'))
      ..writeAsBytesSync(Uint8List.fromList([1, 2, 3]));
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient((request) async => http.Response('[1,2,3]', 200)),
    );
    addTearDown(client.dispose);

    await expectLater(
      client.backupUpload(
        'token',
        file: file,
        sha256: 'a' * 64,
        schemaVersion: 43,
        deviceName: '测试设备',
      ),
      throwsA(
        isA<ServerProblem>()
            .having((error) => error.code, 'code', 'invalid_request')
            .having((error) => error.status, 'status', 200),
      ),
    );
  });

  test('下载跟随同源重定向，跨域与超过次数都拒绝', () async {
    final dir = await _tempDir();
    addTearDown(() => dir.delete(recursive: true));
    final body = utf8.encode('zip-bytes');
    final target = File(p.join(dir.path, 'same-origin.zip'));
    final visited = <String>[];
    final sameOrigin = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming((request, bodyStream) async {
        visited.add(request.url.path);
        if (request.url.path == '/v1/backups/b1') {
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': '/v1/backups/b2'},
          );
        }
        return http.StreamedResponse(
          Stream.value(body),
          200,
          contentLength: body.length,
        );
      }),
    );
    addTearDown(sameOrigin.dispose);
    final downloaded = await sameOrigin.backupDownloadTo('token', 'b1', target);
    expect(visited, ['/v1/backups/b1', '/v1/backups/b2']);
    expect(downloaded.length, body.length);
    expect(await target.readAsBytes(), body);

    final crossOrigin = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming(
        (request, bodyStream) async => http.StreamedResponse(
          const Stream.empty(),
          302,
          headers: {'location': 'https://other.test/v1/backups/b1'},
        ),
      ),
    );
    addTearDown(crossOrigin.dispose);
    await expectLater(
      crossOrigin.backupDownloadTo(
        'token',
        'b1',
        File(p.join(dir.path, 'cross.zip')),
      ),
      throwsA(
        isA<ServerProblem>()
            .having((error) => error.code, 'code', 'redirect_blocked')
            .having((error) => error.detail, 'detail', '拒绝跟随跨域重定向'),
      ),
    );

    var redirects = 0;
    final looping = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming((request, bodyStream) async {
        redirects++;
        return http.StreamedResponse(
          const Stream.empty(),
          307,
          headers: {'location': '/v1/backups/loop'},
        );
      }),
    );
    addTearDown(looping.dispose);
    await expectLater(
      looping.backupDownloadTo(
        'token',
        'loop',
        File(p.join(dir.path, 'loop.zip')),
      ),
      throwsA(
        isA<ServerProblem>().having(
          (error) => error.detail,
          'detail',
          '重定向次数超过上限',
        ),
      ),
    );
    expect(redirects, 6, reason: '同源跳转最多跟 5 次，第 6 次回包按失败处理');
  });

  test('普通请求的重定向同样限制次数与同源', () async {
    var attempts = 0;
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient((request) async {
        attempts++;
        return http.Response(
          '',
          302,
          headers: {'location': '/v1/telemetry/features'},
        );
      }),
    );
    addTearDown(client.dispose);

    await expectLater(
      client.reportFeatures(installId: 'install-1', features: const ['now']),
      throwsA(
        isA<ServerProblem>().having(
          (error) => error.code,
          'code',
          'redirect_blocked',
        ),
      ),
    );
    expect(attempts, 6);
  });

  test('建立连接时被重置按离线处理', () async {
    final dir = await _tempDir();
    addTearDown(() => dir.delete(recursive: true));
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient(
        (request) async => throw const SocketException('连接被重置'),
      ),
    );
    addTearDown(client.dispose);

    await expectLater(
      client.backupDownloadTo(
        'token',
        'backup-1',
        File(p.join(dir.path, 'reset.zip')),
      ),
      throwsA(
        isA<ServerProblem>()
            .having((error) => error.code, 'code', 'offline')
            .having((error) => error.detail, 'detail', '连接被重置'),
      ),
    );
    expect(File(p.join(dir.path, 'reset.zip')).existsSync(), isFalse);
  });

  test('下载流中途断开时删掉半个包并按离线处理', () async {
    final dir = await _tempDir();
    addTearDown(() => dir.delete(recursive: true));
    for (final error in <Object>[
      const SocketException('连接断开了'),
      http.ClientException('连接断开了'),
    ]) {
      final target = File(p.join(dir.path, 'broken-${error.runtimeType}.zip'));
      final client = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient.streaming(
          (request, bodyStream) async =>
              http.StreamedResponse(Stream.error(error), 200),
        ),
      );
      addTearDown(client.dispose);

      await expectLater(
        client.backupDownloadTo('token', 'backup-1', target),
        throwsA(
          isA<ServerProblem>()
              .having((error) => error.code, 'code', 'offline')
              .having((error) => error.detail, 'detail', '连接断开了'),
        ),
      );
      expect(target.existsSync(), isFalse);
    }
  });

  test('功能位上报表被拒绝时按状态码归类', () async {
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient((request) async {
        expect(request.url.path, '/v1/telemetry/features');
        return http.Response('{"code": "internal"}', 503);
      }),
    );
    addTearDown(client.dispose);

    await expectLater(
      client.reportFeatures(installId: 'install-1', features: const ['now']),
      throwsA(
        isA<ServerProblem>()
            .having((error) => error.code, 'code', 'internal')
            .having((error) => error.status, 'status', 503),
      ),
    );
  });
}
