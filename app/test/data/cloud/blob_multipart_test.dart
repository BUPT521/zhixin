import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/domain/rules/package_budget.dart';

const _mib = 1024 * 1024;
const _length = 18 * _mib + 3;
final _id = 'b' * 32;
final _hash = 'c' * 64;
final _ticket = 'd' * 32;

http.StreamedResponse _json(int status, [Map<String, Object?>? value]) =>
    http.StreamedResponse(
      value == null
          ? const Stream.empty()
          : Stream.value(utf8.encode(jsonEncode(value))),
      status,
    );

Future<File> _file(Directory dir) async {
  final file = File('${dir.path}/source');
  final fd = await file.open(mode: FileMode.write);
  await fd.truncate(_length);
  await fd.close();
  return file;
}

Map<String, Object?> _plan(
  Iterable<int> numbers,
  int done, {
  bool more = false,
}) => {
  'upload_id': _id,
  'chunk_size': 2 * _mib,
  'offset': done,
  'more_parts': more,
  'direct_referer': 'https://example.com',
  'parts': [
    for (final i in numbers)
      {
        'number': i,
        'url': 'https://oss.test/p$i',
        'size': i == 10 ? 3 : 2 * _mib,
        'offset': (i - 1) * 2 * _mib,
      },
  ],
};

void main() {
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('multipart-');
    addTearDown(() => dir.delete(recursive: true));
  });

  test('中途恢复只直传缺少的分片，最多两路，按服务端窗口补签后空 PATCH 提交', () async {
    var active = 0, peak = 0, starts = 0;
    final sent = <int>{};
    final progress = <int>[];
    final client = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, body) async {
        if (req.method == 'POST') {
          final data = jsonDecode(await body.bytesToString());
          expect(data['multipart'], true);
          expect(data['direct'], true);
          expect(data['part_size'], ++starts == 1 ? 8 * _mib : 2 * _mib);
          return _json(
            201,
            starts == 1
                ? _plan([1, 3, 4, 5, 6, 7, 8, 9], 2 * _mib, more: true)
                : _plan([10], 18 * _mib),
          );
        }
        if (req.method == 'PUT') {
          expect(req.headers['authorization'], isNull);
          expect(req.headers['referer'], 'https://example.com');
          expect(req.followRedirects, false);
          final number = int.parse(req.url.path.substring(2));
          expect(sent.add(number), true);
          active++;
          if (active > peak) peak = active;
          expect(
            await body.fold<int>(0, (n, bytes) => n + bytes.length),
            number == 10 ? 3 : 2 * _mib,
          );
          await Future<void>.delayed(const Duration(milliseconds: 8));
          active--;
          return _json(200);
        }
        expect(req.method, 'PATCH');
        expect(req.headers['upload-offset'], '$_length');
        expect(await body.toBytes(), isEmpty);
        return _json(201);
      }),
    );
    await client.blobUploadFile(
      'tok',
      _hash,
      await _file(dir),
      onProgress: (n, _) => progress.add(n),
    );
    expect(starts, 2);
    expect(peak, 2);
    expect(sent, unorderedEquals([1, 3, 4, 5, 6, 7, 8, 9, 10]));
    expect(progress.first, 2 * _mib);
    expect(progress.last, _length);
  });

  test('直传连续失败使用原会话降级，逐片发送的摘要等于请求体的摘要', () async {
    var puts = 0, starts = 0, offset = 0;
    final client = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, body) async {
        if (req.method == 'POST') {
          final data = jsonDecode(await body.bytesToString());
          if (++starts < 3) return _json(201, _plan([10], 18 * _mib));
          expect(data['fallback_upload_id'], _id);
          expect(data['direct'], false);
          expect(data.containsKey('multipart'), false);
          return _json(201, {
            'upload_id': _id,
            'chunk_size': 8 * _mib,
            'offset': 0,
          });
        }
        if (req.method == 'PUT') {
          puts++;
          expect(req.headers['authorization'], isNull);
          return _json(403);
        }
        expect(req.method, 'PATCH');
        expect(req.headers['upload-offset'], '$offset');
        final chunk = await body.toBytes();
        expect(chunk, isNotEmpty);
        expect(chunk.length, lessThanOrEqualTo(8 * _mib));
        expect(req.headers['x-chunk-sha256'], sha256.convert(chunk).toString());
        offset += chunk.length;
        return http.StreamedResponse(
          const Stream.empty(),
          offset == _length ? 201 : 204,
          headers: {'upload-offset': '$offset'},
        );
      }),
    );
    await client.blobUploadFile('tok', _hash, await _file(dir));
    expect([puts, starts, offset], [2, 3, _length]);
  });

  test('服务端不可用时中转与直传共用两次补偿，外层能识别已耗尽的预算', () async {
    var attempts = 0;
    final client = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, body) async {
        final data = jsonDecode(await body.bytesToString());
        expect(data['direct'], ++attempts == 1);
        return _json(503, {'code': 'unavailable'});
      }),
    );
    await expectLater(
      client.blobUploadFile('tok', _hash, await _file(dir)),
      throwsA(
        isA<ServerProblem>().having(
          (e) => e.extra['transfer_retry_exhausted'],
          'exhausted',
          true,
        ),
      ),
    );
    expect(attempts, 3);
  });

  test('分片上传收到 408 后重新核对偏移，只补传未确认的字节', () async {
    final calls = <String>[];
    final client = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, body) async {
        calls.add(req.method);
        if (req.method == 'POST') {
          return _json(201, {'upload_id': _id, 'offset': _length - 3});
        }
        expect(req.headers['upload-offset'], '${_length - 3}');
        expect((await body.toBytes()).length, 3);
        return calls.length == 2
            ? _json(408, {'code': 'unavailable'})
            : _json(201);
      }),
    );
    await client.blobUploadFile('tok', _hash, await _file(dir));
    expect(calls, ['POST', 'PATCH', 'POST', 'PATCH']);
  });

  test('暂停直传不删除会话，取消后等待断点清除只影响所选附件', () async {
    final cancel = RequestCancelToken();
    final calls = <String>[];
    final client = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, body) async {
        calls.add(req.method);
        if (req.method == 'POST') return _json(201, _plan([10], 18 * _mib));
        cancel.pause();
        await (req as http.Abortable).abortTrigger;
        throw http.RequestAbortedException(req.url);
      }),
    );
    await expectLater(
      client.blobUploadFile(
        'tok',
        _hash,
        await _file(dir),
        cancelToken: cancel,
      ),
      throwsA(
        isA<ServerProblem>().having((e) => e.isCancelled, 'cancel', true),
      ),
    );
    expect(cancel.isPaused, true);
    expect(calls, ['POST', 'PUT']);
    final side = File('${dir.path}/$_hash.json')..writeAsStringSync('{}');
    final part = File('${dir.path}/$_hash.part')..writeAsStringSync('part');
    final other = File('${dir.path}/other.part')..writeAsStringSync('keep');
    await ServerClient.discardBlobDownload(dir, _hash);
    expect(
      [side.existsSync(), part.existsSync(), other.existsSync()],
      [false, false, true],
    );
  });

  test('同批部分额度不足时只拒绝对应附件，允许项仍可下载', () async {
    final small = sha256.convert([1]).toString();
    final client = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, body) async {
        if (req.method == 'POST') {
          expect(jsonDecode(await body.bytesToString())['partial'], true);
          return _json(200, {
            'denied': [_hash],
            'items': [
              {
                'sha256': small,
                'size': 1,
                'url': 'https://oss.test/small',
                'ticket': _ticket,
              },
            ],
          });
        }
        expect(req.url.path, '/small');
        return http.StreamedResponse(Stream.value([1]), 200, contentLength: 1);
      }),
    );
    final tickets = await client.blobDownloadTickets('tok', [
      _hash,
      small,
    ], resumeDirectory: dir);
    final target = File('${dir.path}/out');
    await expectLater(
      client.blobDownloadFile('tok', _hash, target, ticket: tickets[_hash]),
      throwsA(
        isA<ServerProblem>().having(
          (e) => e.isDailyTransferLimit,
          'limit',
          true,
        ),
      ),
    );
    await client.blobDownloadFile(
      'tok',
      small,
      target,
      ticket: tickets[small],
      resumeDirectory: dir,
    );
    expect(await target.readAsBytes(), [1]);
    expect(await dir.list().toList(), hasLength(1));
  });

  test('直连下载重签仍失败时携带原票据降级，代理与 OSS 不共用鉴权头', () async {
    final hash = sha256.convert([1]).toString();
    var direct = 0, failed = 0, proxy = 0;
    final client = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, body) async {
        if (req.url.host == 'oss.test') {
          failed++;
          expect(req.headers['authorization'], isNull);
          expect(req.headers['x-zhixin-download-ticket'], isNull);
          return _json(403);
        }
        expect(req.headers['authorization'], 'Bearer tok');
        if (req.url.queryParameters['direct'] == '1') {
          direct++;
          return http.StreamedResponse(
            const Stream.empty(),
            307,
            headers: {
              'location': 'https://oss.test/file',
              'x-zhixin-direct-download': '1',
              'x-zhixin-download-ticket': _ticket,
            },
          );
        }
        proxy++;
        expect(req.headers['x-zhixin-download-ticket'], _ticket);
        expect(req.headers['range'], isNull);
        return http.StreamedResponse(Stream.value([1]), 200, contentLength: 1);
      }),
    );
    await client.blobDownloadFile(
      'tok',
      hash,
      File('${dir.path}/target'),
      resumeDirectory: dir,
    );
    expect([direct, failed, proxy], [2, 2, 1]);
  });

  test('下载提前结束时只续传缺少的字节', () async {
    final hash = sha256.convert([1, 2, 3]).toString();
    final ranges = <String?>[];
    final client = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, _) async {
        final range = req.headers['range'];
        ranges.add(range);
        if (range == null) {
          return http.StreamedResponse(
            Stream.value([1]),
            200,
            contentLength: 3,
            headers: {'accept-ranges': 'bytes', 'etag': '"v1"'},
          );
        }
        expect(req.headers['if-range'], '"v1"');
        return http.StreamedResponse(
          Stream.value([2, 3]),
          206,
          headers: {'content-range': 'bytes 1-2/3', 'etag': '"v1"'},
        );
      }),
    );
    final target = File('${dir.path}/out');
    await client.blobDownloadFile('tok', hash, target);
    expect(ranges, [null, 'bytes=1-']);
    expect(await target.readAsBytes(), [1, 2, 3]);
  });

  test('续传收到长时间的 Retry-After 时保留断点并交回等待时长', () async {
    final hash = sha256.convert([1, 2]).toString();
    final ranges = <String?>[];
    final client = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, _) async {
        final range = req.headers['range'];
        ranges.add(range);
        if (range != null) {
          return http.StreamedResponse(
            const Stream.empty(),
            503,
            headers: {'retry-after': '120'},
          );
        }
        return http.StreamedResponse(
          Stream<List<int>>.multi((c) {
            c.add([1]);
            c.addError(const SocketException('interrupted'));
            c.close();
          }),
          200,
          contentLength: 2,
          headers: {'accept-ranges': 'bytes', 'etag': '"v1"'},
        );
      }),
    );
    final target = File('${dir.path}/out');
    await expectLater(
      client.blobDownloadFile('tok', hash, target, resumeDirectory: dir),
      throwsA(
        isA<ServerProblem>()
            .having((e) => e.status, 'status', 503)
            .having((e) => e.retryAfterSeconds, 'retryAfter', 120)
            .having(
              (e) => e.extra['transfer_retry_exhausted'],
              'exhausted',
              true,
            ),
      ),
    );
    expect(ranges, [null, 'bytes=1-']);
    expect(await File('${dir.path}/$hash.part').readAsBytes(), [1]);
    expect(await target.exists(), isFalse);
  });

  for (final pause in [false, true]) {
    test(pause ? '并行下载在首段落盘后暂停时不再写后段' : '并行下载的后一区间中断时不重复下载前一区间', () async {
      const size = 8 * _mib + 1;
      final bytes = Uint8List(size)..last = 1;
      final hash = sha256.convert(bytes).toString();
      final ranges = <String>[];
      final client = ServerClient(
        baseUrl: 'https://app.test',
        httpClient: MockClient.streaming((req, _) async {
          final range = req.headers['range']!;
          ranges.add(range);
          final [start, end] = range
              .substring(6)
              .split('-')
              .map(int.parse)
              .toList();
          return http.StreamedResponse(
            !pause && ranges.length == 2
                ? Stream.error(const SocketException('interrupted'))
                : Stream.value(Uint8List.sublistView(bytes, start, end + 1)),
            206,
            contentLength: end - start + 1,
            headers: {
              'content-range': 'bytes $start-$end/$size',
              'etag': '"$hash"',
              'accept-ranges': 'bytes',
            },
          );
        }),
      );
      final cancel = RequestCancelToken();
      final download = client.backupDownloadTo(
        'tok',
        'backup',
        File('${dir.path}/out'),
        expected: ServerBackup(
          id: 'backup',
          sha256: hash,
          size: size,
          schemaVersion: 43,
          deviceName: 'test',
        ),
        resumeDir: dir,
        cancelToken: cancel,
        onProgress: pause ? (_, _) => cancel.pause() : null,
      );
      if (pause) {
        await expectLater(
          download,
          throwsA(
            isA<ServerProblem>().having(
              (e) => e.isCancelled,
              'cancelled',
              true,
            ),
          ),
        );
        final part = await dir.list().single;
        expect(part.path, endsWith('.part'));
        expect((await part.stat()).size, size - 1);
        return;
      }
      final result = await download;
      expect(result.sha256, hash);
      expect(ranges, [
        'bytes=0-${size - 2}',
        'bytes=${size - 1}-${size - 1}',
        'bytes=${size - 1}-${size - 1}',
      ]);
    });
  }

  test('32 MiB 备份并行范围下载检查区间，落盘后校验摘要与大小', () async {
    const size = 32 * _mib;
    final bytes = Uint8List(size);
    for (var i = 0; i < size; i += _mib) {
      bytes[i] = i ~/ _mib;
    }
    final hash = sha256.convert(bytes).toString();
    final expected = ServerBackup(
      id: 'backup',
      sha256: hash,
      size: size,
      schemaVersion: 43,
      deviceName: 'test',
    );
    var active = 0, peak = 0;
    final ranges = <String>[];
    final client = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, body) async {
        final range = req.headers['range']!;
        final sections = range.substring(6).split('-');
        final start = int.parse(sections.first);
        final end = int.parse(sections.last);
        ranges.add(range);
        if (start > 0) expect(req.headers['if-range'], '"$hash"');
        return http.StreamedResponse(
          Stream.multi((controller) async {
            active++;
            if (active > peak) peak = active;
            await Future<void>.delayed(const Duration(milliseconds: 12));
            controller.add(Uint8List.sublistView(bytes, start, end + 1));
            active--;
            controller.close();
          }),
          206,
          contentLength: end - start + 1,
          headers: {
            'content-range': 'bytes $start-$end/$size',
            'etag': '"$hash"',
            'accept-ranges': 'bytes',
          },
        );
      }),
    );
    final file = File('${dir.path}/out');
    final result = await client.backupDownloadTo(
      'tok',
      'backup',
      file,
      expected: expected,
      resumeDir: dir,
    );
    expect(result.sha256, hash);
    expect(await file.length(), size);
    expect(peak, 2);
    expect(ranges, hasLength(4));
  });

  test('拒绝重复的分片编号，没有任何字节交给对象存储', () async {
    var calls = 0;
    final client = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, body) async {
        calls++;
        return _json(201, _plan([1, 1], _length - 4 * _mib));
      }),
    );
    await expectLater(
      client.blobUploadFile('tok', _hash, await _file(dir)),
      throwsFormatException,
    );
    expect(calls, 1);
  });

  test('等待重试时取消上传也会清除服务端的分片会话', () async {
    final cancel = RequestCancelToken();
    final deleted = Completer<String>();
    final calls = <String>[];
    final client = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, body) async {
        calls.add(req.method);
        if (req.method == 'DELETE') {
          deleted.complete(req.url.path);
          return _json(204);
        }
        if (req.method == 'POST') return _json(201, _plan([10], 18 * _mib));
        Timer(const Duration(milliseconds: 20), cancel.cancel);
        return _json(503);
      }),
    );
    await expectLater(
      client.blobUploadFile(
        'tok',
        _hash,
        await _file(dir),
        cancelToken: cancel,
      ),
      throwsA(
        isA<ServerProblem>().having((e) => e.isCancelled, 'cancel', true),
      ),
    );
    expect(
      await deleted.future.timeout(const Duration(seconds: 2)),
      '/v1/blobs/uploads/$_id',
    );
    expect(calls, ['POST', 'PUT', 'DELETE']);
  });

  test('大备份超过本机可用额度时不启动范围下载', () async {
    var calls = 0;
    final client = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, body) async {
        calls++;
        return _json(500);
      }),
    );
    await expectLater(
      client.backupDownloadTo(
        'tok',
        'backup',
        File('${dir.path}/out'),
        maxBytes: 31 * _mib,
        expected: ServerBackup(
          id: 'backup',
          sha256: _hash,
          size: 32 * _mib,
          schemaVersion: 43,
          deviceName: 'test',
        ),
      ),
      throwsA(isA<DataPackageTooLarge>()),
    );
    expect(calls, 0);
  });

  test('打开目标文件失败时停止下载，不重试网络请求', () async {
    var calls = 0;
    final stopped = Completer<void>();
    final stream = StreamController<List<int>>(onCancel: stopped.complete);
    final client = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, body) async {
        calls++;
        return http.StreamedResponse(stream.stream, 200, contentLength: 1);
      }),
    );
    await expectLater(
      client.backupDownloadTo('tok', 'backup', File('${dir.path}/missing/out')),
      throwsA(isA<FileSystemException>()),
    );
    await stopped.future.timeout(const Duration(seconds: 2));
    expect(calls, 1);
  });

  test('5 MiB 中等材料触发分片续传并默认建议 2 MiB 分片', () async {
    const size = 5 * _mib;
    final file = File('${dir.path}/medium');
    final fd = await file.open(mode: FileMode.write);
    await fd.truncate(size);
    await fd.close();
    final sent = <int>[];
    var starts = 0;
    var committed = 0;
    final client = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, body) async {
        if (req.method == 'POST') {
          starts++;
          final data = jsonDecode(await body.bytesToString());
          expect(data['direct'], true);
          expect(data['multipart'], true);
          expect(data['part_size'], 2 * _mib);
          return _json(201, {
            'upload_id': _id,
            'chunk_size': 2 * _mib,
            'offset': 0,
            'parts': [
              for (var i = 1; i <= 3; i++)
                {
                  'number': i,
                  'url': 'https://oss.test/m$i',
                  'offset': (i - 1) * 2 * _mib,
                  'size': i == 3 ? _mib : 2 * _mib,
                },
            ],
          });
        }
        if (req.method == 'PUT') {
          sent.add(int.parse(req.url.path.substring(2)));
          await body.drain<void>();
          return _json(200);
        }
        expect(req.method, 'PATCH');
        expect(req.headers['upload-offset'], '$size');
        committed++;
        return _json(201);
      }),
    );
    await client.blobUploadFile('tok', _hash, file);
    expect(starts, 1);
    expect(sent, unorderedEquals([1, 2, 3]));
    expect(committed, 1);
  });

  test('半程续传偏移持续推进时重置连续重试计数，但仍受整文件总重试上限约束', () async {
    const size = 10 * _mib;
    final file = File('${dir.path}/resumed');
    final fd = await file.open(mode: FileMode.write);
    await fd.truncate(size);
    await fd.close();
    var starts = 0;
    var committed = 0;
    Map<String, Object?> planFrom(int doneParts, int total) {
      final count = total ~/ (2 * _mib);
      final remaining = count - doneParts;
      final windowEnd = doneParts + (remaining > 8 ? 8 : remaining);
      return {
        'upload_id': _id,
        'chunk_size': 2 * _mib,
        'offset': doneParts * 2 * _mib,
        'more_parts': windowEnd < count,
        'parts': [
          for (var i = doneParts + 1; i <= windowEnd; i++)
            {
              'number': i,
              'url': 'https://oss.test/r$i',
              'offset': (i - 1) * 2 * _mib,
              'size': 2 * _mib,
            },
        ],
      };
    }

    final client = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, body) async {
        if (req.method == 'POST') {
          final data = jsonDecode(await body.bytesToString());
          expect(data['direct'], true);
          return _json(201, planFrom(starts++, size));
        }
        if (req.method == 'PUT') {
          final number = int.parse(req.url.path.substring(2));
          await body.drain<void>();
          // 每轮先成功推进一片，再在下一片模拟瞬态失败，验证进度重置不误触发降级或早退。
          return _json(number == starts + 1 ? 502 : 200);
        }
        expect(req.method, 'PATCH');
        expect(req.headers['upload-offset'], '$size');
        committed++;
        return _json(201);
      }),
    );
    await client.blobUploadFile('tok', _hash, file);
    expect(starts, 5);
    expect(committed, 1);

    const cappedSize = 18 * _mib;
    final cappedFile = File('${dir.path}/capped');
    final cappedFd = await cappedFile.open(mode: FileMode.write);
    await cappedFd.truncate(cappedSize);
    await cappedFd.close();
    var cappedStarts = 0;
    final cappedClient = ServerClient(
      baseUrl: 'https://app.test',
      httpClient: MockClient.streaming((req, body) async {
        if (req.method == 'POST') {
          return _json(201, planFrom(cappedStarts++, cappedSize));
        }
        if (req.method == 'PUT') {
          final number = int.parse(req.url.path.substring(2));
          await body.drain<void>();
          return _json(number == cappedStarts + 1 ? 502 : 200);
        }
        fail('unexpected ${req.method}');
      }),
    );
    await expectLater(
      cappedClient.blobUploadFile('tok', _hash, cappedFile),
      throwsA(
        isA<ServerProblem>().having(
          (e) => e.extra['transfer_retry_exhausted'],
          'exhausted',
          true,
        ),
      ),
    );
    expect(cappedStarts, 7);
  });

  test('剩余字节达到 4 MiB 时触发范围下载并按文件总长截断区间，低于 4 MiB 保持整包下载', () async {
    Future<List<String?>> runDownload(int size) async {
      final bytes = Uint8List(size);
      for (var i = 0; i < size; i += _mib) {
        bytes[i] = i ~/ _mib;
      }
      final hash = sha256.convert(bytes).toString();
      final seenRanges = <String?>[];
      final client = ServerClient(
        baseUrl: 'https://app.test',
        httpClient: MockClient.streaming((req, body) async {
          final range = req.headers['range'];
          seenRanges.add(range);
          if (range == null) {
            return http.StreamedResponse(
              Stream.value(bytes),
              200,
              contentLength: size,
              headers: {'etag': '"$hash"', 'accept-ranges': 'bytes'},
            );
          }
          final parts = range.substring(6).split('-');
          final start = int.parse(parts[0]);
          final end = int.parse(parts[1]);
          return http.StreamedResponse(
            Stream.value(Uint8List.sublistView(bytes, start, end + 1)),
            206,
            contentLength: end - start + 1,
            headers: {
              'content-range': 'bytes $start-$end/$size',
              'etag': '"$hash"',
              'accept-ranges': 'bytes',
            },
          );
        }),
      );
      final target = File('${dir.path}/dl-$size');
      final result = await client.backupDownloadTo(
        'tok',
        'backup-$size',
        target,
        expected: ServerBackup(
          id: 'backup-$size',
          sha256: hash,
          size: size,
          schemaVersion: 43,
          deviceName: 'test',
        ),
        resumeDir: dir,
      );
      expect(result.sha256, hash);
      expect(await target.length(), size);
      return seenRanges;
    }

    expect(await runDownload(6 * _mib), ['bytes=0-${6 * _mib - 1}']);
    expect(await runDownload(3 * _mib), [null]);
  });
}
