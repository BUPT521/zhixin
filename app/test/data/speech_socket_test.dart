import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/server_models.dart';

// Bypass the widget test binding's mock HTTP client for loopback only.
class _Loopback extends HttpOverrides {}

void main() {
  test('语音连接保留部署子路径，只用请求头传令牌，升级后可双向传输', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final client = ServerClient(
        baseUrl: 'http://127.0.0.1:${server.port}/api/',
      );
      addTearDown(client.dispose);
      addTearDown(() => server.close(force: true));
      final served = server.take(4).asyncMap((request) async {
        expect(request.uri.toString(), '/api/v1/llm/speech');
        if (request.method == 'HEAD') {
          expect(request.headers.value('upgrade'), isNull);
          request.response.statusCode =
              request.headers.value('authorization') == 'Bearer active'
              ? 204
              : 503;
          await request.response.close();
          return;
        }
        if (request.headers.value('authorization') == 'Bearer expired') {
          request.response.statusCode = 401;
          await request.response.close();
          return;
        }
        expect(request.headers.value('authorization'), 'Bearer active');
        final socket = await WebSocketTransformer.upgrade(request);
        socket.add('{"type":"ready"}');
        expect(await socket.first, [1, 2]);
        await socket.close();
      }).drain<void>();
      await expectLater(
        client.checkSpeech('disabled'),
        throwsA(isA<ServerProblem>().having((e) => e.status, 'status', 503)),
      );
      await client.checkSpeech('active');
      await expectLater(
        client.openSpeech('expired'),
        throwsA(
          isA<ServerProblem>().having(
            (e) => e.isUnauthorized,
            'unauthorized',
            true,
          ),
        ),
      );
      final ws = await client.openSpeech('active');
      ws.add([1, 2]);
      expect(await ws.first, '{"type":"ready"}');
      await ws.close();
      await served.timeout(const Duration(seconds: 5));
    }, _Loopback());
  });
}
