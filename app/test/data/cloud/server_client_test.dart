import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/domain/rules/package_budget.dart';

import '../../support/fake_server.dart';

void main() {
  group('地址规范化', () {
    test('只填域名时补 https 并去掉末尾斜杠', () {
      expect(
        ServerClient.normalizeBaseUrl('zhixin.example.com/'),
        'https://zhixin.example.com',
      );
      expect(
        ServerClient.normalizeBaseUrl('http://127.0.0.1:8080//'),
        'http://127.0.0.1:8080',
      );
    });

    test('空地址与非 http 协议被拒绝', () {
      expect(
        () => ServerClient.normalizeBaseUrl('   '),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => ServerClient.normalizeBaseUrl('ftp://zhixin.example.com'),
        throwsA(isA<FormatException>()),
      );
    });

    test('地址里带用户名或密码时拒绝，避免凭据外泄', () {
      expect(
        () => ServerClient.normalizeBaseUrl(
          'https://user:pass@zhixin.example.com',
        ),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('用户名或密码'),
          ),
        ),
      );
      expect(
        ServerClient.normalizeBaseUrl('https://zhixin.example.com'),
        'https://zhixin.example.com',
      );
    });

    test('正式构建只接受 https，显式打开联调开关时才允许 http', () {
      expect(
        ServerClient.normalizeBaseUrl(
          'https://zhixin.example.com/',
          requireHttps: true,
        ),
        'https://zhixin.example.com',
      );
      expect(
        () => ServerClient.normalizeBaseUrl(
          'http://127.0.0.1:8080',
          requireHttps: true,
        ),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('https'),
          ),
        ),
      );
      expect(
        ServerClient.normalizeBaseUrl(
          'http://127.0.0.1:8080',
          requireHttps: false,
        ),
        'http://127.0.0.1:8080',
      );
    });
  });

  group('重定向', () {
    test('同源 30x 跟随，并保留访问令牌', () async {
      final seen = <String>[];
      final client = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient((request) async {
          seen.add(request.url.toString());
          if (request.url.path == '/v1/sync/head') {
            return http.Response(
              '',
              302,
              headers: {'location': '/v1/sync/head2'},
            );
          }
          expect(
            request.headers['authorization'] ??
                request.headers['Authorization'],
            'Bearer token',
          );
          return http.Response(
            jsonEncode({'head': 3, 'schema_version': 27}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );

      final head = await client.head('token');
      expect(head.head, 3);
      expect(seen, [
        'http://server.test/v1/sync/head',
        'http://server.test/v1/sync/head2',
      ]);
    });

    test('跨域 30x 直接按失败处理，不把带令牌的请求带到别的域', () async {
      var requests = 0;
      final client = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient((request) async {
          requests++;
          return http.Response(
            '',
            302,
            headers: {'location': 'https://evil.test/v1/sync/head'},
          );
        }),
      );

      await expectLater(
        client.head('token'),
        throwsA(
          isA<ServerProblem>()
              .having((error) => error.code, 'code', 'redirect_blocked')
              .having((error) => error.userMessage, 'message', contains('跨域')),
        ),
      );
      expect(requests, 1);
    });
  });

  group('刷新令牌', () {
    test('同一 request_id 重试旧刷新令牌按重试处理', () async {
      final server = FakeServer();
      final client = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: server.client,
      );
      final tokens = await client.register(
        identifier: 'refresh-a@example.com',
        password: 'password123',
        code: '123456',
      );

      final refreshed = await client.refresh(
        tokens.refreshToken,
        requestId: 'request-1',
      );
      expect(refreshed.accessToken, isNot(tokens.accessToken));
      final replay = await client.refresh(
        tokens.refreshToken,
        requestId: 'request-1',
      );
      expect(replay.accessToken, refreshed.accessToken);
      expect(server.refreshRequests.map((entry) => entry.requestId), [
        'request-1',
        'request-1',
      ]);
    });

    test('换一个 request_id 使用旧刷新令牌会撤销会话', () async {
      final server = FakeServer();
      final client = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: server.client,
      );
      final tokens = await client.register(
        identifier: 'refresh-b@example.com',
        password: 'password123',
        code: '123456',
      );
      final refreshed = await client.refresh(
        tokens.refreshToken,
        requestId: 'request-1',
      );

      await expectLater(
        client.refresh(tokens.refreshToken, requestId: 'request-2'),
        throwsA(
          isA<ServerProblem>().having(
            (error) => error.code,
            'code',
            'unauthorized',
          ),
        ),
      );
      await expectLater(
        client.head(refreshed.accessToken),
        throwsA(
          isA<ServerProblem>().having((error) => error.status, 'status', 401),
        ),
      );
    });
  });

  test('注册先发验证码，验证码不对时不建账号', () async {
    final server = FakeServer();
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );
    await client.requestRegisterVerification('code@example.com');
    expect(server.codeFor('code@example.com', 'register'), isNotNull);

    await expectLater(
      client.register(
        identifier: 'code@example.com',
        password: 'password123',
        code: '000000',
      ),
      throwsA(
        isA<ServerProblem>().having(
          (error) => error.code,
          'code',
          'invalid_code',
        ),
      ),
    );
    await expectLater(
      client.login(identifier: 'code@example.com', password: 'password123'),
      throwsA(
        isA<ServerProblem>().having(
          (error) => error.code,
          'code',
          'invalid_credentials',
        ),
      ),
    );

    await client.requestRegisterVerification('code@example.com');
    final code = server.codeFor('code@example.com', 'register')!;
    final tokens = await client.register(
      identifier: 'code@example.com',
      password: 'password123',
      code: code,
    );
    expect(tokens.accessToken, isNotEmpty);
  });
  test('验证码登录先给已注册的邮箱发码，验证码用过之后不能再换令牌', () async {
    final server = FakeServer();
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );
    await client.register(
      identifier: 'a@example.com',
      password: 'password123',
      code: '123456',
    );

    await expectLater(
      client.requestLoginVerification('nobody@example.com'),
      throwsA(
        isA<ServerProblem>()
            .having((error) => error.code, 'code', 'not_found')
            .having((error) => error.userMessage, 'message', isNotEmpty),
      ),
    );
    expect(server.codeFor('nobody@example.com', 'login'), isNull);

    await client.requestLoginVerification('a@example.com');
    final code = server.codeFor('a@example.com', 'login')!;
    await expectLater(
      client.loginWithCode(identifier: 'a@example.com', code: '000000'),
      throwsA(
        isA<ServerProblem>().having(
          (error) => error.code,
          'code',
          'invalid_code',
        ),
      ),
    );
    final tokens = await client.loginWithCode(
      identifier: 'a@example.com',
      code: code,
      deviceName: '测试设备',
    );
    expect(tokens.accessToken, isNotEmpty);
    expect(tokens.refreshToken, isNotEmpty);
    final account = await client.me(tokens.accessToken);
    expect(account.identities.single.verified, isTrue);

    await expectLater(
      client.loginWithCode(identifier: 'a@example.com', code: code),
      throwsA(
        isA<ServerProblem>().having(
          (error) => error.code,
          'code',
          'invalid_code',
        ),
      ),
    );
  });

  test('注册与登录返回令牌，重复注册说明邮箱已占用', () async {
    final server = FakeServer();
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );
    final tokens = await client.register(
      identifier: 'a@example.com',
      password: 'password123',
      code: '123456',
      deviceName: '测试设备',
    );
    expect(tokens.accessToken, isNotEmpty);
    expect(tokens.refreshToken, isNotEmpty);
    expect(tokens.userId, isNotEmpty);

    await expectLater(
      client.register(
        identifier: 'a@example.com',
        password: 'password123',
        code: '123456',
      ),
      throwsA(
        isA<ServerProblem>()
            .having((error) => error.code, 'code', 'identifier_taken')
            .having((error) => error.userMessage, 'message', contains('已经注册')),
      ),
    );
    final again = await client.login(
      identifier: 'a@example.com',
      password: 'password123',
    );
    expect(again.userId, tokens.userId);
  });

  test('令牌失效时返回 unauthorized，界面按登录失效说明', () async {
    final server = FakeServer();
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );
    await expectLater(
      client.head('bad-token'),
      throwsA(
        isA<ServerProblem>()
            .having((error) => error.isUnauthorized, 'unauthorized', true)
            .having((error) => error.userMessage, 'message', contains('重新登录')),
      ),
    );
  });

  test('限流按 Retry-After 给出等待秒数', () async {
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient(
        (request) async => http.Response(
          jsonEncode({
            'type': 'urn:zhixin:problem:rate_limited',
            'title': 'rate_limited',
            'status': 429,
            'code': 'rate_limited',
          }),
          429,
          headers: {'retry-after': '30'},
        ),
      ),
    );
    await expectLater(
      client.deleteMe('token', password: 'wrong-password'),
      throwsA(
        isA<ServerProblem>().having(
          (error) => error.userMessage,
          'message',
          '尝试过于频繁，请 30 秒后再试',
        ),
      ),
    );
  });

  test('长时间的限流按小时说明等待，不写上万秒', () async {
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient(
        (request) async => http.Response(
          jsonEncode({
            'type': 'urn:zhixin:problem:rate_limited',
            'title': 'rate_limited',
            'status': 429,
            'code': 'rate_limited',
          }),
          429,
          headers: {'retry-after': '7200'},
        ),
      ),
    );
    await expectLater(
      client.deleteMe('token', password: 'wrong-password'),
      throwsA(
        isA<ServerProblem>().having(
          (error) => error.userMessage,
          'message',
          '尝试过于频繁，请 2 小时后再试',
        ),
      ),
    );
  });

  test('推送在服务端位置变化时给出 conflict 与最新 head', () async {
    final server = FakeServer();
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );
    final tokens = await client.register(
      identifier: 'b@example.com',
      password: 'password123',
      code: '123456',
    );
    final commit = ServerCommit(
      uid: 'r1',
      deviceId: 'device-a',
      schemaVersion: 27,
      kind: 'write',
      actor: 'user',
      action: '新增记忆',
      createdAt: '2026-11-17 10:00:00',
      changes: const [
        ServerChange(
          table: 'memory',
          rowKey: 'm1',
          op: 'insert',
          after: {
            'id': {'t': 'text', 'v': 'm1'},
          },
        ),
      ],
    );
    final pushed = await client.push(
      tokens.accessToken,
      baseSeq: 0,
      commits: [commit],
    );
    expect(pushed.head, 1);
    expect(pushed.seqs, [1], reason: '逐条序号与请求按顺序对应');
    await expectLater(
      client.push(
        tokens.accessToken,
        baseSeq: 0,
        commits: [
          ServerCommit(
            uid: 'r2',
            deviceId: 'device-a',
            schemaVersion: 27,
            kind: 'write',
            actor: 'user',
            action: '新增记忆',
            createdAt: '2026-11-17 10:00:00',
            changes: const [
              ServerChange(table: 'memory', rowKey: 'm2', op: 'delete'),
            ],
          ),
        ],
      ),
      throwsA(
        isA<ServerProblem>()
            .having((error) => error.isConflict, 'conflict', true)
            .having((error) => error.extra['head'], 'head', 1),
      ),
    );
  });

  test('备份上传从文件流发送，下载写到本地文件并核对哈希', () async {
    final server = FakeServer();
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );
    final tokens = await client.register(
      identifier: 'c@example.com',
      password: 'password123',
      code: '123456',
    );
    final bytes = Uint8List.fromList(utf8.encode('zip-bytes'));
    final sha = _sha256Of(bytes);
    final file = await _tempFile(bytes);
    addTearDown(() => file.parent.delete(recursive: true));

    final uploaded = await client.backupUpload(
      tokens.accessToken,
      file: file,
      sha256: sha,
      schemaVersion: zhixinSchemaVersion,
      deviceName: '测试设备',
    );
    expect(uploaded.sha256, sha);
    expect(uploaded.size, bytes.length);

    final list = await client.backupList(tokens.accessToken);
    expect(list, hasLength(1));
    expect(list.first.id, uploaded.id);
    // 设备名在头里编码，列表里是解码后的原文。
    expect(list.first.deviceName, '测试设备');

    final target = File(p.join(file.parent.path, 'download.zip'));
    final downloaded = await client.backupDownloadTo(
      tokens.accessToken,
      uploaded.id,
      target,
    );
    expect(downloaded.length, bytes.length);
    expect(downloaded.sha256, sha);
    expect(downloaded.declaredSha256, sha);
    expect(await target.readAsBytes(), bytes);

    await client.backupDelete(tokens.accessToken, uploaded.id);
    expect(await client.backupList(tokens.accessToken), isEmpty);
  });

  test('上传途中连接失败按离线处理，不把文件读完', () async {
    final file = await _tempFile(utf8.encode('zip-bytes'));
    addTearDown(() => file.parent.delete(recursive: true));
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient(
        (request) async => throw http.ClientException('网络断了'),
      ),
    );

    await expectLater(
      client.backupUpload(
        'token',
        file: file,
        sha256: _sha256Of(await file.readAsBytes()),
        schemaVersion: zhixinSchemaVersion,
        deviceName: '测试设备',
      ),
      throwsA(
        isA<ServerProblem>().having((error) => error.code, 'code', 'offline'),
      ),
    );
  });

  test('下载校验值不一致时删掉临时文件并失败', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_backup_');
    addTearDown(() => dir.delete(recursive: true));
    final target = File(p.join(dir.path, 'backup.zip'));
    final body = utf8.encode('zip-bytes');
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming(
        (request, bodyStream) async => http.StreamedResponse(
          Stream.value(body),
          200,
          headers: {'x-content-sha256': 'deadbeef'},
          contentLength: body.length,
        ),
      ),
    );

    await expectLater(
      client.backupDownloadTo('token', 'backup-1', target),
      throwsA(isA<FormatException>()),
    );
    expect(await target.exists(), isFalse);
  });

  test('声明长度超过本机上限时不收整包，删掉临时文件', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_backup_');
    addTearDown(() => dir.delete(recursive: true));
    final target = File(p.join(dir.path, 'backup.zip'));
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming(
        (request, bodyStream) async => http.StreamedResponse(
          Stream.value(utf8.encode('zip-bytes')),
          200,
          contentLength: 100,
        ),
      ),
    );

    await expectLater(
      client.backupDownloadTo('token', 'backup-1', target, maxBytes: 10),
      throwsA(isA<DataPackageTooLarge>()),
    );
    expect(await target.exists(), isFalse);
  });

  test('没有声明长度时边收边数，超过本机上限立即停下', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_backup_');
    addTearDown(() => dir.delete(recursive: true));
    final target = File(p.join(dir.path, 'backup.zip'));
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming(
        (request, bodyStream) async => http.StreamedResponse(
          Stream.fromIterable([List<int>.filled(6, 1), List<int>.filled(6, 2)]),
          200,
        ),
      ),
    );

    await expectLater(
      client.backupDownloadTo('token', 'backup-1', target, maxBytes: 10),
      throwsA(isA<DataPackageTooLarge>()),
    );
    expect(await target.exists(), isFalse);
  });

  test('下载中途超时删掉临时文件并按离线处理', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_backup_');
    addTearDown(() => dir.delete(recursive: true));
    final target = File(p.join(dir.path, 'backup.zip'));
    final chunks = StreamController<List<int>>();
    addTearDown(chunks.close);
    final client = ServerClient(
      baseUrl: 'http://server.test',
      timeout: const Duration(milliseconds: 20),
      httpClient: MockClient.streaming((request, bodyStream) async {
        chunks.add(utf8.encode('partial'));
        return http.StreamedResponse(chunks.stream, 200, contentLength: 10);
      }),
    );

    await expectLater(
      client.backupDownloadTo('token', 'backup-1', target),
      throwsA(
        isA<ServerProblem>().having((error) => error.code, 'code', 'offline'),
      ),
    );
    expect(await target.exists(), isFalse);
  });

  test('服务端声明字节数与实际不一致时按离线处理', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_backup_');
    addTearDown(() => dir.delete(recursive: true));
    final target = File(p.join(dir.path, 'backup.zip'));
    final body = utf8.encode('zip-bytes');
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming(
        (request, bodyStream) async => http.StreamedResponse(
          Stream.value(body),
          200,
          headers: {'x-content-sha256': _sha256Of(body)},
          contentLength: body.length + 2,
        ),
      ),
    );

    await expectLater(
      client.backupDownloadTo('token', 'backup-1', target),
      throwsA(
        isA<ServerProblem>().having((error) => error.code, 'code', 'offline'),
      ),
    );
    expect(await target.exists(), isFalse);
  });

  test('附件按内容寻址：上传、存在检查与下载', () async {
    final server = FakeServer();
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );
    final tokens = await client.register(
      identifier: 'd@example.com',
      password: 'password123',
      code: '123456',
    );
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    final sha = _sha256Of(bytes);
    expect(await client.blobExists(tokens.accessToken, sha), isNull);

    await client.blobUpload(tokens.accessToken, sha, bytes);
    expect(await client.blobExists(tokens.accessToken, sha), bytes.length);
    expect(await client.blobDownload(tokens.accessToken, sha), bytes);
  });

  test('批量存在查询去重、按账号隔离并在超过 1000 条时分批请求', () async {
    final server = FakeServer();
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );
    final tokens = await client.register(
      identifier: 'batch-exists@example.com',
      password: 'password123',
      code: '123456',
    );
    final otherTokens = await client.register(
      identifier: 'batch-other@example.com',
      password: 'password123',
      code: '123456',
    );

    expect(await client.blobsExist(tokens.accessToken, const []), isEmpty);
    expect(server.blobExistsRequests, 0);

    final bytesA = Uint8List.fromList([1, 2, 3]);
    final bytesB = Uint8List.fromList([4, 5, 6]);
    final bytesOther = Uint8List.fromList([7, 8, 9]);
    final shaA = _sha256Of(bytesA);
    final shaB = _sha256Of(bytesB);
    final shaOther = _sha256Of(bytesOther);
    await client.blobUpload(tokens.accessToken, shaA, bytesA);
    await client.blobUpload(tokens.accessToken, shaB, bytesB);
    await client.blobUpload(otherTokens.accessToken, shaOther, bytesOther);

    final hashes = <String>[
      shaA,
      shaOther,
      shaA,
      for (var i = 0; i < 1003; i++)
        _sha256Of(Uint8List.fromList(utf8.encode('missing-$i'))),
      shaB,
    ];
    final found = await client.blobsExist(tokens.accessToken, hashes);
    expect(found, {shaA, shaB});
    expect(server.blobExistsRequests, 2);
  });

  test('单个附件超限与账号总量超限分别给出说明', () async {
    final server = FakeServer()
      ..maxAttachmentBytes = 3
      ..storageLimitBytes = 5;
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );
    final tokens = await client.register(
      identifier: 'blob-limit@example.com',
      password: 'password123',
      code: '123456',
    );

    final tooLarge = Uint8List.fromList([1, 2, 3, 4]);
    await expectLater(
      client.blobUpload(tokens.accessToken, _sha256Of(tooLarge), tooLarge),
      throwsA(
        isA<ServerProblem>()
            .having((error) => error.code, 'code', 'payload_too_large')
            .having((error) => error.userMessage, 'message', '文件超过服务端允许的大小'),
      ),
    );

    final first = Uint8List.fromList([1, 2, 3]);
    await client.blobUpload(tokens.accessToken, _sha256Of(first), first);
    final second = Uint8List.fromList([4, 5, 6]);
    await expectLater(
      client.blobUpload(tokens.accessToken, _sha256Of(second), second),
      throwsA(
        isA<ServerProblem>()
            .having((error) => error.code, 'code', 'storage_full')
            .having(
              (error) => error.userMessage,
              'message',
              '云端附件空间已满：已用 3 B，上限 5 B',
            ),
      ),
    );
  });

  test('plumbing: DELETE 全量备份与同步序列返回 204', () async {
    final server = FakeServer();
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );
    final tokens = await client.register(
      identifier: 'e@example.com',
      password: 'password123',
      code: '123456',
    );
    await client.deleteAllBackups(tokens.accessToken, password: 'password1');
    await client.deleteSyncLog(tokens.accessToken, password: 'password1');
    expect(await client.head(tokens.accessToken).then((h) => h.head), 0);
  });

  test('一次清空云端数据走 DELETE /v1/cloud，清除未结束时返回 conflict', () async {
    final server = FakeServer();
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );
    final tokens = await client.register(
      identifier: 'cloud@example.com',
      password: 'password123',
      code: '123456',
    );
    final userId = tokens.userId;
    server.commits[userId] = [
      {'request_id': 'r1', 'seq': 1},
    ];
    server.backups[userId] = [
      FakeBackup(
        meta: {'id': 'backup-1', 'sha256': '', 'size': 0},
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
    ];
    server.blobs[userId] = {
      'a' * 64: Uint8List.fromList([4, 5, 6]),
    };

    await client.deleteCloud(tokens.accessToken, password: 'password123');
    expect(server.cloudClearRequests, 1);
    expect(server.commits[userId], isEmpty);
    expect(server.backups[userId], isNull);
    expect(server.blobs[userId], isNull);

    server.cloudClearConflicts = 1;
    await expectLater(
      client.deleteCloud(tokens.accessToken, password: 'password123'),
      throwsA(
        isA<ServerProblem>()
            .having((error) => error.isConflict, 'conflict', true)
            .having((error) => error.status, 'status', 409),
      ),
    );
  });

  test('非 problem 响应也按状态码归类', () async {
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient((request) async => http.Response('oops', 502)),
    );
    await expectLater(
      client.head('token'),
      throwsA(
        isA<ServerProblem>()
            .having((error) => error.status, 'status', 502)
            .having((error) => error.code, 'code', 'internal'),
      ),
    );
  });

  test('读发布清单不需要登录', () async {
    final server = FakeServer()
      ..releases.add({
        'platform': 'android',
        'version': '0.2.0',
        'build': 2,
        'url': 'https://example.test/zhixin-0.2.0.apk',
        'min_version': '0.1.0',
        'notes': '登录与云端备份',
      });
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );

    final list = await client.releases();
    expect(list, hasLength(1));
    expect(list.single.version, '0.2.0');
    expect(list.single.build, 2);
    expect(list.single.minVersion, '0.1.0');
    expect(list.single.notes, '登录与云端备份');
  });

  test('提交反馈不需要登录，空正文与服务端拒绝一致', () async {
    final server = FakeServer();
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );

    final receipt = await client.sendFeedback(
      content: '记录页按“下一步”没有反应',
      appVersion: '0.2.0-dev+3',
      diagnostics: '2026-11-18 10:00 记录页',
    );
    expect(receipt.id, isNotEmpty);
    expect(server.feedbacks.single['content'], '记录页按“下一步”没有反应');
    expect(server.feedbacks.single['platform'], 'android');
    expect(server.feedbacks.single['app_version'], '0.2.0-dev+3');

    await expectLater(
      client.sendFeedback(content: '   '),
      throwsA(
        isA<ServerProblem>().having(
          (error) => error.code,
          'code',
          'invalid_request',
        ),
      ),
    );
  });

  test('匿名活跃上报不需要登录', () async {
    final server = FakeServer();
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );

    await client.reportActive(
      installId: '0f8fad5b-d9cb-469f-a165-70867728950e',
      appVersion: '0.2.0-dev+3',
    );
    expect(
      server.actives.single['install_id'],
      '0f8fad5b-d9cb-469f-a165-70867728950e',
    );
    expect(server.actives.single['platform'], 'android');
    expect(server.actives.single['app_version'], '0.2.0-dev+3');

    await expectLater(
      client.reportActive(installId: 'too-short'),
      throwsA(
        isA<ServerProblem>().having(
          (error) => error.code,
          'code',
          'invalid_request',
        ),
      ),
    );
  });
  group('即刻收购买', () {
    test('概览读到 balance_unavailable 与 latest_purchase', () async {
      final client = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.url.path, '/v1/me/model-quota-purchases');
          return http.Response(
            jsonEncode({
              'balance_points': 0,
              'balance_unavailable': true,
              'product': {
                'capability_status': 'ENABLED',
                'billing_mode': 'QUANTITY',
                'quota_unit': 'POINT',
                'options': [
                  {
                    'sku_id': 'sku-1',
                    'display_name': '基础包',
                    'price': '6.00',
                    'quota_amount': 100,
                  },
                ],
              },
              'latest_purchase': {
                'out_request_no': 'out-1',
                'sku_id': 'sku-1',
                'purchase_url': 'https://example.test/pay',
                'expires_at': '2026-11-25T12:00:00Z',
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );

      final overview = await client.quotaPurchases('token');
      expect(overview.balanceUnavailable, isTrue);
      expect(overview.balancePoints, 0);
      expect(overview.product!.options.single.skuId, 'sku-1');
      expect(overview.latestPurchase!.purchaseUrl, 'https://example.test/pay');
    });

    test('没有 balance_unavailable 时余额可用', () async {
      final client = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient(
          (request) async => http.Response(
            jsonEncode({'balance_points': 30}),
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );

      final overview = await client.quotaPurchases('token');
      expect(overview.balanceUnavailable, isFalse);
      expect(overview.balancePoints, 30);
      expect(overview.product, isNull);
    });

    test('取购买链接时带 client_request_no，同样的键原样发出', () async {
      final bodies = <Map<String, Object?>>[];
      final client = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/v1/me/model-quota-purchases');
          bodies.add(jsonDecode(request.body) as Map<String, Object?>);
          return http.Response(
            jsonEncode({
              'out_request_no': 'out-1',
              'sku_id': 'sku-1',
              'purchase_url': 'https://example.test/pay',
              'expires_at': '2026-11-25T12:00:00Z',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );

      await client.quotaPurchaseLink(
        'token',
        skuId: 'sku-1',
        clientRequestNo: ' 0190a5b3-8f2c-7a41-b0c6-5d1e2f3a4b5c ',
      );
      await client.quotaPurchaseLink(
        'token',
        skuId: 'sku-1',
        clientRequestNo: '0190a5b3-8f2c-7a41-b0c6-5d1e2f3a4b5c',
      );
      // 不传键时只发 sku_id，由服务端生成随机键。
      await client.quotaPurchaseLink('token', skuId: 'sku-1');

      expect(bodies[0]['sku_id'], 'sku-1');
      expect(
        bodies[0]['client_request_no'],
        '0190a5b3-8f2c-7a41-b0c6-5d1e2f3a4b5c',
      );
      expect(
        bodies[1]['client_request_no'],
        '0190a5b3-8f2c-7a41-b0c6-5d1e2f3a4b5c',
      );
      expect(bodies[2].containsKey('client_request_no'), isFalse);
    });

    test('额度用完的说明按用途与原因分支，不再出现管理员', () {
      String message(Map<String, Object?> extra) => ServerProblem(
        code: 'quota_exceeded',
        status: 429,
        extra: extra,
      ).userMessage;

      expect(
        message({'kind': 'embedding', 'reason': 'points'}),
        contains('购买积分'),
      );
      expect(message({'kind': 'chat', 'reason': 'instance'}), contains('稍后再试'));
      expect(
        message({'kind': 'chat', 'reason': 'instance'}),
        isNot(contains('购买')),
      );
      expect(message({'kind': 'chat', 'reason': 'syncing'}), '积分余额正在同步，请稍后重试');
      for (final reason in ['account', 'points', '']) {
        expect(message({'kind': 'chat', 'reason': reason}), contains('购买积分'));
      }
      expect(message({'kind': 'chat'}), contains('购买积分'));
      for (final reason in ['account', 'points', 'instance', 'syncing', '']) {
        final text = message({'kind': 'chat', 'reason': reason});
        expect(text, isNot(contains('联系管理员')));
      }
    });
    test('注册后缀受限时按服务端清单说明', () {
      String message(Map<String, Object?> extra) => ServerProblem(
        code: 'email_domain_not_allowed',
        status: 400,
        extra: extra,
      ).userMessage;

      expect(
        message({
          'allowed_domains': ['bupt.cn'],
        }),
        '内测期间只接受 @bupt.cn 的邮箱注册',
      );
      expect(
        message({
          'allowed_domains': ['bupt.cn', 'example.com'],
        }),
        contains('@bupt.cn、@example.com'),
      );
      expect(message({}), contains('学校邮箱'));
    });
  });

  group('命名版本', () {
    test('写入与删除都带上本机编辑时间', () async {
      final bodies = <Map<String, Object?>>[];
      final client = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient((request) async {
          bodies.add(jsonDecode(request.body) as Map<String, Object?>);
          return http.Response(
            jsonEncode({
              'name': '期中复习',
              'commit_uid': 'uid-1',
              'note': '',
              'updated_at': '2026-12-01T08:00:00Z',
              'deleted_at': '2026-12-02T08:00:00Z',
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      await client.putRef(
        'token',
        name: '期中复习',
        commitUid: 'uid-1',
        sourceUpdatedAt: DateTime.utc(2026, 12, 1, 8),
      );
      await client.deleteRef(
        'token',
        name: '期中复习',
        sourceUpdatedAt: DateTime.utc(2026, 12, 2, 8),
      );

      expect(bodies[0]['source_updated_at'], '2026-12-01T08:00:00.000Z');
      expect(bodies[1]['delete'], isTrue);
      expect(bodies[1]['source_updated_at'], '2026-12-02T08:00:00.000Z');
    });
  });
}

String _sha256Of(List<int> bytes) => sha256.convert(bytes).toString();

/// 建一个临时目录里的文件，测试结束由调用方按父目录清理。
Future<File> _tempFile(List<int> bytes) async {
  final dir = await Directory.systemTemp.createTemp('zhixin_backup_');
  final file = File(p.join(dir.path, 'backup.zip'));
  await file.writeAsBytes(bytes);
  return file;
}
