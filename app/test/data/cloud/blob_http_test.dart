import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/server_models.dart';

/// 服务端和对象存储分别监听本机随机端口，实际发送 HTTP 请求及文件流。
Future<String> _listen(Future<void> Function(HttpRequest) handler) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) async {
    try {
      await handler(request);
    } catch (_) {
      await request.response.close();
      rethrow;
    }
  });
  return 'http://127.0.0.1:${server.port}';
}

// Flutter 测试环境默认拦截 HTTP。只为这两个回环服务创建无代理的原生客户端。
class _Loopback extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..findProxy = (_) => 'DIRECT';
}

ServerClient _localClient(String service) => HttpOverrides.runWithHttpOverrides(
  () => ServerClient(baseUrl: service),
  _Loopback(),
);

void _checkStorageHeaders(HttpRequest request) {
  expect(request.headers.value('authorization'), isNull);
  expect(request.headers.value('x-zhixin-download-ticket'), isNull);
  expect(request.headers.value('referer'), 'https://app.test');
}

Future<Directory> _newDirectory() async {
  final dir = await Directory.systemTemp.createTemp('zhixin-loopback-');
  addTearDown(() => dir.delete(recursive: true));
  return dir;
}

void main() {
  test('直传 PUT 被拒后沿用已计费会话，最终提交只发送偏移量', () async {
    final dir = await _newDirectory();
    final file = File('${dir.path}/original');
    const size = ServerClient.resumableUploadThreshold + 1;
    final handle = await file.open(mode: FileMode.write);
    await handle.truncate(size);
    await handle.close();
    final hash = (await sha256.bind(file.openRead()).first).toString();
    var put = 0, starts = 0, committed = 0;
    final storage = await _listen((r) async {
      _checkStorageHeaders(r);
      expect(r.method, 'PUT');
      expect(r.contentLength, size);
      expect((await sha256.bind(r).first).toString(), hash);
      r.response.statusCode = ++put == 1 ? 403 : 200;
      await r.response.close();
    });
    final id = 'a' * 32;
    final service = await _listen((r) async {
      expect(r.headers.value('authorization'), 'Bearer local');
      if (r.method == 'POST') {
        final body = jsonDecode(await utf8.decoder.bind(r).join());
        expect(body, {
          'sha256': hash,
          'size': size,
          'direct': true,
          'multipart': true,
          'part_size': ServerClient.defaultUploadChunkBytes,
        });
        r.response.statusCode = 201;
        r.response.write(
          jsonEncode({
            'exists': false,
            'upload_id': id,
            'offset': 0,
            'direct_url': '$storage/staging?attempt=${++starts}',
            'direct_referer': 'https://app.test',
          }),
        );
      } else {
        expect(r.method, 'PATCH');
        expect(r.uri.path, '/v1/blobs/uploads/$id');
        expect(r.headers.value('upload-offset'), '$size');
        expect(r.contentLength, 0);
        expect(await r.isEmpty, isTrue);
        committed++;
        r.response.statusCode = 201;
      }
      await r.response.close();
    });
    final client = _localClient(service);
    addTearDown(client.dispose);
    await client.blobUploadFile('local', hash, file);
    expect([starts, put, committed], [2, 2, 1]);
  });

  test('下载连接中断后跨客户端续传，地址过期沿用原票据，未重复申请额度', () async {
    final dir = await _newDirectory();
    final resume = Directory('${dir.path}/.resume');
    final target = File('${dir.path}/download');
    final bytes = [1, 2, 3, 4];
    final hash = sha256.convert(bytes).toString();
    final ticket = 'b' * 32;
    var attempts = 0, signs = 0, charges = 0;
    final storage = await _listen((r) async {
      _checkStorageHeaders(r);
      await r.drain<void>();
      final response = r.response;
      if (++attempts == 1) {
        response.headers.set('etag', '"object"');
        response.headers.set('accept-ranges', 'bytes');
        response.contentLength = 4;
        final socket = await response.detachSocket();
        socket.add([1, 2]);
        await socket.flush();
        await socket.close();
        return;
      }
      expect(r.headers.value('range'), 'bytes=2-');
      expect(r.headers.value('if-range'), '"object"');
      if (attempts == 2) {
        response.statusCode = 500;
      } else if (attempts == 3) {
        response.statusCode = 403;
      } else {
        response.statusCode = 206;
        response.headers.set('etag', '"object"');
        response.headers.set('content-range', 'bytes 2-3/4');
        response.contentLength = 2;
        response.add([3, 4]);
      }
      await response.close();
    });
    final service = await _listen((r) async {
      await r.drain<void>();
      expect(r.headers.value('authorization'), 'Bearer local');
      expect(r.headers.value('range'), isNull);
      if (r.headers.value('x-zhixin-download-ticket') != ticket) charges++;
      r.response.statusCode = 307;
      r.response.headers.set(
        'location',
        '$storage/download?signature=${++signs}',
      );
      r.response.headers.set('x-zhixin-direct-download', '1');
      r.response.headers.set('x-zhixin-direct-referer', 'https://app.test');
      r.response.headers.set('x-zhixin-download-ticket', ticket);
      await r.response.close();
    });
    final first = _localClient(service);
    await expectLater(
      first.blobDownloadFile('local', hash, target, resumeDirectory: resume),
      throwsA(isA<ServerProblem>().having((e) => e.status, 'status', 500)),
    );
    first.dispose();
    expect(await target.exists(), isFalse);
    expect(await File('${resume.path}/$hash.part').readAsBytes(), [1, 2]);
    final next = _localClient(service);
    addTearDown(next.dispose);
    await next.blobDownloadFile('local', hash, target, resumeDirectory: resume);
    expect([attempts, signs, charges], [4, 3, 1]);
    expect(await target.readAsBytes(), bytes);
    expect(await resume.list().toList(), isEmpty);
  });
}
