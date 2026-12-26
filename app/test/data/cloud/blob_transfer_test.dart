import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/server_models.dart';

const _size = ServerClient.resumableUploadThreshold + 1;
final _hash = 'a' * 64;

Future<File> _largeFile() async {
  final dir = await Directory.systemTemp.createTemp('zhixin-transfer-');
  addTearDown(() => dir.delete(recursive: true));
  final file = File('${dir.path}/blob');
  final handle = await file.open(mode: FileMode.write);
  await handle.truncate(_size);
  await handle.close();
  return file;
}

http.StreamedResponse _response(int status, [Map<String, Object?>? body]) =>
    http.StreamedResponse(
      body == null
          ? const Stream.empty()
          : Stream.value(utf8.encode(jsonEncode(body))),
      status,
    );

void main() {
  test('用户取消分片备份后不再查询备份列表推断成功', () async {
    final cancel = RequestCancelToken();
    final paths = <String>[];
    final client = ServerClient(
      baseUrl: 'https://api.test',
      httpClient: MockClient.streaming((request, _) async {
        paths.add(request.url.path);
        cancel.cancel();
        throw http.RequestAbortedException(request.url);
      }),
    );
    await expectLater(
      client.backupUpload(
        'tok',
        file: await _largeFile(),
        sha256: _hash,
        schemaVersion: 43,
        deviceName: '测试设备',
        cancelToken: cancel,
      ),
      throwsA(
        isA<ServerProblem>().having((e) => e.isCancelled, 'cancelled', true),
      ),
    );
    expect(paths, ['/v1/blobs/uploads']);
  });

  test('取消在途的游标查询、行收发和附件查重时都中止 HTTP 请求', () async {
    final paths = <String>[];
    late RequestCancelToken cancel;
    final client = ServerClient(
      baseUrl: 'https://api.test',
      httpClient: MockClient.streaming((request, _) async {
        paths.add(request.url.path);
        expect(request, isA<http.Abortable>());
        cancel.cancel();
        await (request as http.Abortable).abortTrigger;
        throw http.RequestAbortedException(request.url);
      }),
    );
    for (final send in [
      () => client.syncState('tok', cancelToken: cancel),
      () => client.pullRows(
        'tok',
        generation: 1,
        afterSeq: 0,
        cancelToken: cancel,
      ),
      () => client.pushRowsEncoded(
        'tok',
        generation: 1,
        encodedRows: const [],
        cancelToken: cancel,
      ),
      () => client.blobsExist('tok', [_hash], cancelToken: cancel),
      () => client.blobDownloadTickets('tok', [_hash], cancelToken: cancel),
    ]) {
      cancel = RequestCancelToken();
      await expectLater(
        send(),
        throwsA(
          isA<ServerProblem>().having((e) => e.isCancelled, 'cancelled', true),
        ),
      );
    }
    expect(paths, [
      '/v2/sync/state',
      '/v2/sync/pull',
      '/v2/sync/push',
      '/v1/blobs/exists',
      '/v1/blobs/downloads',
    ]);
  });

  test('OSS 直传不带账号令牌，丢失确认时只补交空 PATCH', () async {
    final file = await _largeFile();
    var starts = 0, puts = 0, commits = 0;
    final client = ServerClient(
      baseUrl: 'https://api.test',
      httpClient: MockClient.streaming((request, body) async {
        expect(request.followRedirects, isFalse);
        if (request.method == 'PUT') {
          puts++;
          expect(request.url.host, 'oss.test');
          expect(request.headers['authorization'], isNull);
          expect(request.headers['referer'], 'https://app.test');
          expect(request.contentLength, _size);
          expect(
            await body.fold<int>(0, (sum, chunk) => sum + chunk.length),
            _size,
          );
          return _response(200);
        }
        expect(request.url.host, 'api.test');
        expect(request.headers['authorization'], 'Bearer tok');
        if (request.method == 'POST') {
          starts++;
          expect(jsonDecode(await body.bytesToString())['direct'], isTrue);
          return _response(201, {
            'upload_id': 'b' * 32,
            'offset': starts == 1 ? 0 : _size,
            if (starts == 1) 'direct_url': 'https://oss.test/path?signature=s',
            if (starts == 1) 'direct_referer': 'https://app.test',
          });
        }
        expect(request.method, 'PATCH');
        expect(request.headers['upload-offset'], '$_size');
        expect(await body.toBytes(), isEmpty);
        if (++commits == 1) throw const SocketException('drop');
        return _response(201);
      }),
    );
    await client.blobUploadFile('tok', _hash, file);
    expect([starts, puts, commits], [2, 1, 2]);
  });

  test('直传拒绝嵌入凭据的地址，不发送文件', () async {
    final file = await _largeFile();
    final client = ServerClient(
      baseUrl: 'https://api.test',
      httpClient: MockClient.streaming((request, _) async {
        expect(request.method, 'POST');
        return _response(201, {
          'upload_id': 'a' * 32,
          'direct_url': 'https://user:secret@oss.test/path',
        });
      }),
    );
    await expectLater(
      client.blobUploadFile('tok', _hash, file),
      throwsA(
        isA<ServerProblem>().having((e) => e.code, 'code', 'redirect_blocked'),
      ),
    );
  });

  test('直连中断后新客户端复用票据和断点，过期地址只重签一次', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin-resume-');
    addTearDown(() => dir.delete(recursive: true));
    final resume = Directory('${dir.path}/.resume');
    final target = File('${dir.path}/target');
    final payload = [1, 2, 3, 4];
    final hash = sha256.convert(payload).toString();
    final ticket = 'e' * 32;
    final calls = <String>[];
    var restarted = false;
    ServerClient client() => ServerClient(
      baseUrl: 'https://api.test',
      httpClient: MockClient.streaming((request, body) async {
        calls.add(request.url.path);
        expect(request.followRedirects, isFalse);
        if (request.url.host == 'api.test') {
          expect(request.headers['authorization'], 'Bearer app-token');
          if (request.url.path == '/v1/blobs/downloads') {
            expect(jsonDecode(await body.bytesToString())['hashes'], [
              hash,
              _hash,
            ]);
            return _response(200, {
              'items': [
                {
                  'sha256': hash,
                  'size': 4,
                  'ticket': ticket,
                  'url': 'https://oss.test/v1?sig=transient',
                  'referer': 'https://app.test',
                },
              ],
            });
          }
          expect(request.url.path, '/v1/blobs/$hash');
          expect(request.headers['x-zhixin-download-ticket'], ticket);
          expect(request.headers['range'], isNull);
          return http.StreamedResponse(
            const Stream.empty(),
            307,
            headers: {
              'x-zhixin-direct-download': '1',
              'x-zhixin-download-ticket': ticket,
              'x-zhixin-direct-referer': 'https://app.test',
              'location': calls.length == 4
                  ? 'https://oss.test/expired'
                  : 'https://oss.test/new',
            },
          );
        }
        expect(request.headers['authorization'], isNull);
        expect(request.headers['x-zhixin-download-ticket'], isNull);
        expect(request.headers['referer'], 'https://app.test');
        if (calls.length == 2) {
          return http.StreamedResponse(
            Stream<List<int>>.multi((c) {
              c.add([1, 2]);
              c.addError(const SocketException('interrupted'));
              c.close();
            }),
            200,
            contentLength: 4,
            headers: {'etag': '"oss"', 'accept-ranges': 'bytes'},
          );
        }
        expect(request.headers['range'], 'bytes=2-');
        expect(request.headers['if-range'], '"oss"');
        if (!restarted) return _response(500);
        if (request.url.path == '/expired') return _response(403);
        return http.StreamedResponse(
          Stream.value([3, 4]),
          206,
          contentLength: 2,
          headers: {'content-range': 'bytes 2-3/4', 'etag': '"oss"'},
        );
      }),
    );
    final first = client();
    final tickets = await first.blobDownloadTickets('app-token', [
      hash,
      _hash,
    ], resumeDirectory: resume);
    expect(tickets[hash]?.size, 4);
    expect(tickets[_hash], isNull);
    await expectLater(
      first.blobDownloadFile(
        'app-token',
        hash,
        target,
        ticket: tickets[hash],
        resumeDirectory: resume,
      ),
      throwsA(isA<ServerProblem>()),
    );
    first.dispose();
    expect(await target.exists(), isFalse);
    expect(await ServerClient.hasBlobResume(resume, hash), isTrue);
    final sidecar = await File('${resume.path}/$hash.json').readAsString();
    expect(sidecar, isNot(contains('app-token')));
    expect(sidecar, isNot(contains('transient')));
    expect(
      await ServerClient.hasBlobResume(Directory('${dir.path}/other'), hash),
      isFalse,
    );
    restarted = true;
    await client().blobDownloadFile(
      'app-token',
      hash,
      target,
      resumeDirectory: resume,
    );
    expect(await target.readAsBytes(), payload);
    expect(await resume.list().toList(), isEmpty);
    expect(calls, [
      '/v1/blobs/downloads',
      '/v1',
      '/v1',
      '/v1/blobs/$hash',
      '/expired',
      '/v1/blobs/$hash',
      '/new',
    ]);
  });

  test('代理续传核对 ETag 和 SHA，清理过期片段且保留其余文件', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin-resume-p-');
    addTearDown(() => dir.delete(recursive: true));
    final hash = sha256.convert([1, 2, 3]).toString();
    final bad = File('${dir.path}/$hash.part');
    await bad.writeAsBytes([9, 9]);
    await File('${dir.path}/$hash.json')
        .writeAsString(jsonEncode({'etag': '"x"', 'size': 3}));
    final target = File('${dir.path}/target');
    final client = ServerClient(
      baseUrl: 'https://api.test',
      httpClient: MockClient.streaming((r, _) async {
        expect(r.headers['range'], 'bytes=2-');
        expect(r.headers['if-range'], '"x"');
        expect(r.headers['authorization'], 'Bearer app-token');
        return http.StreamedResponse(
          Stream.value([3]),
          206,
          contentLength: 1,
          headers: {'etag': '"x"', 'content-range': 'bytes 2-2/3'},
        );
      }),
    );
    await expectLater(
      client.blobDownloadFile('app-token', hash, target, resumeDirectory: dir),
      throwsFormatException,
    );
    expect(await target.exists(), isFalse);
    expect(await bad.exists(), isFalse);
    final old = DateTime.now().subtract(const Duration(days: 9));
    for (final file in [bad, target]) {
      await file.writeAsBytes([1]);
      await file.setLastModified(old);
    }
    await ServerClient.pruneBlobDownloads(dir);
    expect(await bad.exists(), isFalse);
    expect(await target.exists(), isTrue);
  });
  for (final committed in [false, true]) {
    test('最后一片提交${committed ? "丢失回执" : "暂时失败"}后不重传文件', () async {
      final file = await _largeFile();
      var starts = 0;
      var patches = 0;
      final client = ServerClient(
        baseUrl: 'https://api.test',
        httpClient: MockClient.streaming((request, body) async {
          if (request.method == 'POST') {
            starts++;
            return _response(201, {
              'upload_id': 'a' * 32,
              'offset': starts == 1 ? _size - 1 : _size,
              'exists': starts > 1 && committed,
            });
          }
          expect(request.method, 'PATCH');
          patches++;
          expect(
            request.headers['upload-offset'],
            patches == 1 ? '${_size - 1}' : '$_size',
          );
          expect((await body.toBytes()).length, patches == 1 ? 1 : 0);
          if (patches == 1) {
            if (committed) throw const SocketException('drop');
            return _response(500);
          }
          return _response(201);
        }),
      );
      await client.blobUploadFile('tok', _hash, file);
      expect(starts, 2);
      expect(patches, committed ? 1 : 2);
    });
  }
}
