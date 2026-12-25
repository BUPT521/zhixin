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
  test('就绪状态与同步状态必须分别提供结构和协议版本', () {
    final data = {
      'status': 'ready',
      'head': 0,
      'generation': 1,
      'schema_version': zhixinSchemaVersion,
      'sync_protocol_version': zhixinSyncProtocolVersion,
    };
    expect(
      ServerReady.fromJson(data).protocolVersion,
      zhixinSyncProtocolVersion,
    );
    expect(ServerSyncState.fromJson(data).schemaVersion, zhixinSchemaVersion);
    for (final key in ['schema_version', 'sync_protocol_version']) {
      for (final invalid in [null, 0, 43.5]) {
        final bad = {...data, key: invalid};
        expect(() => ServerReady.fromJson(bad), throwsFormatException);
        expect(() => ServerSyncState.fromJson(bad), throwsFormatException);
      }
    }
    expect(schemaVersionIssue(zhixinSchemaVersion), isNull);
    expect(schemaVersionIssue(zhixinSchemaVersion - 1), contains('服务端待更新'));
    expect(schemaVersionIssue(zhixinSchemaVersion + 1), contains('升级应用'));
  });

  test('服务端在握手前拒绝结构版本时提示更新方向', () {
    final problem = ServerProblem(
      code: 'invalid_request',
      status: 400,
      extra: {'schema_version': zhixinSchemaVersion + 2},
    );
    expect(problem.userMessage, contains('升级应用'));
  });

  test('所有同步请求都上报本机结构版本，无设备编号时也上报', () async {
    final paths = <String>[];
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient((request) async {
        paths.add(request.url.path);
        expect(request.headers['x-schema-version'], '$zhixinSchemaVersion');
        return http.Response('{"code":"invalid_request"}', 400);
      }),
    );
    addTearDown(client.dispose);
    const state = ServerSyncState(
      head: 0,
      generation: 1,
      schemaVersion: zhixinSchemaVersion,
      protocolVersion: zhixinSyncProtocolVersion,
    );
    for (final call in [
      () => client.syncState('token'),
      () => client.pullRows('token', generation: 1, afterSeq: 0),
      () => client.pushRows('token', generation: 1, rows: []),
      () => client.rebaseline(
        'token',
        expected: state,
        rows: [],
        deviceId: 'phone',
      ),
    ]) {
      await expectLater(call(), throwsA(isA<ServerProblem>()));
    }
    expect(paths, [
      '/v2/sync/state',
      '/v2/sync/pull',
      '/v2/sync/push',
      '/v2/sync/rebaseline',
    ]);
  });

  test('推送与两种重基线入口压缩大正文，小请求保持原样', () async {
    final row = SyncPushRowInput(
      tableName: 'tag',
      rowId: 't',
      updatedAt: '2026-12-24T00:00:00Z',
      payload: {'title': '同步内容' * 1024},
    );
    const state = ServerSyncState(
      head: 0,
      generation: 1,
      schemaVersion: zhixinSchemaVersion,
      protocolVersion: zhixinSyncProtocolVersion,
    );
    var calls = 0;
    final client = ServerClient(
      baseUrl: 'https://server.test',
      httpClient: MockClient((r) async {
        calls++;
        expect(r.headers['content-type'], contains('application/json'));
        if (calls == 1) {
          expect(r.headers['content-encoding'], isNull);
          expect(jsonDecode(r.body)['rows'], isEmpty);
        } else {
          expect(r.headers['content-encoding'], 'gzip');
          final raw = gzip.decode(r.bodyBytes);
          expect(raw.length, greaterThan(r.bodyBytes.length));
          final decoded = jsonDecode(utf8.decode(raw));
          expect(decoded['rows'], [row.toJson()]);
          expect(decoded[calls == 2 ? 'generation' : 'expected_generation'], 1);
        }
        return http.Response('{"head":1,"generation":1,"results":[]}', 200);
      }),
    );
    addTearDown(client.dispose);
    await client.pushRows('token', generation: 1, rows: []);
    await client.pushRows('token', generation: 1, rows: [row]);
    await client.rebaseline('token', expected: state, rows: [row]);
    await client.rebaselineEncoded(
      'token',
      expected: state,
      encodedRows: [utf8.encode(jsonEncode(row.toJson()))],
    );
    expect(calls, 4);
  });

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
          if (request.url.path == '/v2/sync/state') {
            return http.Response(
              '',
              302,
              headers: {'location': '/v2/sync/state2'},
            );
          }
          expect(
            request.headers['authorization'] ??
                request.headers['Authorization'],
            'Bearer token',
          );
          return http.Response(
            jsonEncode({
              'head': 3,
              'generation': 1,
              'schema_version': zhixinSchemaVersion,
              'sync_protocol_version': zhixinSyncProtocolVersion,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );

      final head = await client.syncState('token');
      expect(head.head, 3);
      expect(seen, [
        'http://server.test/v2/sync/state',
        'http://server.test/v2/sync/state2',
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
            headers: {'location': 'https://evil.test/v2/sync/state'},
          );
        }),
      );

      await expectLater(
        client.syncState('token'),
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
        client.syncState(refreshed.accessToken),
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

    await client.requestLoginVerification('nobody@example.com');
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
            .having((error) => error.code, 'code', 'invalid_code')
            .having((error) => error.userMessage, 'message', contains('验证码')),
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
      client.syncState('bad-token'),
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

  test('推送在服务端世代变化时给出 conflict 与最新状态', () async {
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
    final beforePush = await client.syncState(tokens.accessToken);
    final pushed = await client.pushRows(
      tokens.accessToken,
      generation: 1,
      rows: const [
        SyncPushRowInput(
          tableName: 'memory',
          rowId: 'm1',
          updatedAt: '2026-11-17T10:00:00.000Z',
          payload: {'id': 'm1', 'content': '先看例子'},
        ),
      ],
    );
    expect(pushed.head, 1);
    expect(pushed.generation, 1);
    expect(pushed.rows.single.serverSeq, 1);

    await expectLater(
      client.rebaseline(
        tokens.accessToken,
        expected: beforePush,
        rows: const [],
      ),
      throwsA(isA<ServerProblem>()),
    );
    await client.rebaseline(
      tokens.accessToken,
      expected: await client.syncState(tokens.accessToken),
      rows: const [],
    );
    await expectLater(
      client.pushRows(
        tokens.accessToken,
        generation: 1,
        rows: const [
          SyncPushRowInput(
            tableName: 'memory',
            rowId: 'm2',
            updatedAt: '2026-11-17T10:00:00.000Z',
            deletedAt: '2026-11-17T10:00:00.000Z',
          ),
        ],
      ),
      throwsA(
        isA<ServerProblem>()
            .having((error) => error.isConflict, 'conflict', true)
            .having((error) => error.extra['generation'], 'generation', 2),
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

    await expectLater(
      client.backupDelete(tokens.accessToken, uploaded.id, password: 'invalid'),
      throwsA(isA<ServerProblem>().having((e) => e.status, 'status', 401)),
    );
    await client.backupDelete(
      tokens.accessToken,
      uploaded.id,
      password: 'password123',
    );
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

  test('plumbing: DELETE 全量备份返回 204，清云后同步 head 为 0', () async {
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
    await client.deleteCloud(tokens.accessToken, password: 'password1');
    expect(await client.syncState(tokens.accessToken).then((s) => s.head), 0);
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
    server.putSyncedTag(userId);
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
    expect(server.v2Rows[userId], isNull);
    expect(server.v2HeadOf(userId), 0);
    expect(server.v2GenOf(userId), 2);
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
      client.syncState('token'),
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
    );
    expect(
      server.actives.single['install_id'],
      '0f8fad5b-d9cb-469f-a165-70867728950e',
    );
    expect(server.actives.single.keys, ['install_id']);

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

  test('登录设备活跃与功能补报拒绝不完整或无效的日期回执', () async {
    for (final headers in [
      {'x-zhixin-day': '2026-11-18'},
      {'x-zhixin-day-remaining-seconds': '5'},
      {'x-zhixin-day': '2026-02-30', 'x-zhixin-day-remaining-seconds': '5'},
      {'x-zhixin-day': '2026-11-18', 'x-zhixin-day-remaining-seconds': '-1'},
      {'x-zhixin-day': '2026-11-18', 'x-zhixin-day-remaining-seconds': '1.5'},
    ]) {
      final client = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient(
          (_) async => http.Response('', 204, headers: headers),
        ),
      );
      addTearDown(client.dispose);
      await expectLater(
        client.reportDevice(installId: 'install-1'),
        throwsFormatException,
      );
      await expectLater(
        client.reportFeatures(installId: 'install-1', features: ['library']),
        throwsFormatException,
      );
    }
  });

  test('登录设备活跃上报走设备接口并带版本、平台与功能位', () async {
    final server = FakeServer();
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );

    await client.reportDevice(
      installId: '0f8fad5b-d9cb-469f-a165-70867728950e',
      appVersion: '0.5.0-dev+7',
      platform: 'android',
      features: const ['ai_chat', 'library'],
    );

    expect(server.actives, isEmpty);
    expect(
      server.deviceActives.single['install_id'],
      '0f8fad5b-d9cb-469f-a165-70867728950e',
    );
    expect(server.deviceActives.single['app_version'], '0.5.0-dev+7');
    expect(server.deviceActives.single['platform'], 'android');
    expect(server.deviceActives.single['features'], ['ai_chat', 'library']);

    await client.reportFeatures(
      installId: '0f8fad5b-d9cb-469f-a165-70867728950e',
      features: const ['memory'],
    );
    expect(server.telemetryFeatures.single['features'], ['memory']);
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
      for (final reason in ['account', 'points']) {
        expect(message({'kind': 'chat', 'reason': reason}), contains('购买积分'));
      }
      expect(message({'kind': 'chat'}), isNot(contains('购买积分')));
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

  test('parsePdf 使用覆盖生产 10 分钟总超时的独立长超时，支持超时与主动取消', () async {
    expect(
      ServerClient.pdfParseTimeout,
      greaterThanOrEqualTo(const Duration(minutes: 12)),
    );
    final client = ServerClient(
      baseUrl: 'http://server.test',
      timeout: const Duration(milliseconds: 20),
      httpClient: MockClient((request) async {
        expect(request.url.path, '/v1/materials/pdf/parse');
        await Future<void>.delayed(const Duration(milliseconds: 60));
        return http.Response(
          jsonEncode({
            'pages': [
              {'page_no': 1, 'content': '精细正文'},
            ],
            'cost_points': 1,
          }),
          200,
          headers: const {'content-type': 'application/json'},
        );
      }),
    );
    final result = await client.parsePdf(
      'tok',
      sha256: 'a' * 64,
      pageFrom: 1,
      pageTo: 1,
    );
    expect(result.pages.single.content, '精细正文');

    final cancelToken = RequestCancelToken();
    final cancelClient = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming((request, _) async {
        cancelToken.cancel();
        if (request is http.Abortable) {
          await request.abortTrigger;
          throw http.RequestAbortedException(request.url);
        }
        return http.StreamedResponse(Stream.value(utf8.encode('{}')), 200);
      }),
    );
    await expectLater(
      cancelClient.parsePdf(
        'tok',
        sha256: 'a' * 64,
        pageFrom: 1,
        pageTo: 1,
        cancelToken: cancelToken,
      ),
      throwsA(
        isA<ServerProblem>().having((e) => e.isCancelled, 'isCancelled', true),
      ),
    );
  });

  test('blobUploadFile 大文件走分片续传并处理 409 偏移同步、进度回调，404 时停止上传', () async {
    final size = ServerClient.defaultUploadChunkBytes * 2 + 1024;
    final bytes = Uint8List.fromList(List<int>.generate(size, (i) => i % 251));
    final hash = _sha256Of(bytes);
    final file = await _tempFile(bytes);
    addTearDown(() => file.parent.delete(recursive: true));

    final staged = <int>[];
    var patchCount = 0;
    final progress = <int>[];
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming((request, bodyStream) async {
        if (request.method == 'POST' &&
            request.url.path == '/v1/blobs/uploads') {
          return http.StreamedResponse(
            Stream.value(
              utf8.encode(
                jsonEncode({
                  'exists': false,
                  'upload_id': 'a' * 32,
                  'sha256': hash,
                  'size': size,
                  'offset': 0,
                  'chunk_size': ServerClient.defaultUploadChunkBytes,
                }),
              ),
            ),
            201,
            headers: const {'content-type': 'application/json'},
          );
        }
        if (request.method == 'PATCH') {
          patchCount++;
          final chunk = await bodyStream.toBytes();
          final reqOffset = int.parse(request.headers['upload-offset']!);
          if (patchCount == 2) {
            // Simulate offset mismatch once to verify client resyncs cleanly.
            return http.StreamedResponse(
              Stream.value(
                utf8.encode(
                  jsonEncode({
                    'code': 'conflict',
                    'extra': {'offset': staged.length},
                  }),
                ),
              ),
              409,
              headers: {
                'content-type': 'application/json',
                'upload-offset': '${staged.length}',
              },
            );
          }
          expect(reqOffset, staged.length);
          staged.addAll(chunk);
          final done = staged.length == size;
          return http.StreamedResponse(
            const Stream.empty(),
            done ? 201 : 204,
            headers: {'upload-offset': '${staged.length}'},
          );
        }
        fail('unexpected ${request.method} ${request.url.path}');
      }),
    );
    await client.blobUploadFile(
      'tok',
      hash,
      file,
      onProgress: (sent, total) {
        expect(total, size);
        progress.add(sent);
      },
    );
    expect(staged.length, size);
    expect(_sha256Of(staged), hash);
    expect(progress.last, size);

    // 分片接口缺失时不再发起整文件上传。
    var sawPut = false;
    final missingClient = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming((request, bodyStream) async {
        if (request.method == 'POST' &&
            request.url.path == '/v1/blobs/uploads') {
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({'code': 'not_found'}))),
            404,
            headers: const {'content-type': 'application/json'},
          );
        }
        if (request.method == 'PUT' && request.url.path == '/v1/blobs/$hash') {
          sawPut = true;
          final uploaded = await bodyStream.toBytes();
          expect(uploaded.length, size);
          return http.StreamedResponse(const Stream.empty(), 201);
        }
        fail('unexpected ${request.method} ${request.url.path}');
      }),
    );
    await expectLater(
      missingClient.blobUploadFile('tok', hash, file),
      throwsA(isA<ServerProblem>()),
    );
    expect(sawPut, isFalse);
  });

  test('附件错误正文停滞时取消接收并返回离线错误', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_blob_timeout_');
    addTearDown(() => dir.delete(recursive: true));
    final target = File(p.join(dir.path, 'blob.bin'));
    final body = StreamController<List<int>>();
    addTearDown(body.close);
    final client = ServerClient(
      baseUrl: 'http://server.test',
      timeout: const Duration(milliseconds: 30),
      httpClient: MockClient.streaming((request, _) async {
        body.add(utf8.encode('{"code":'));
        return http.StreamedResponse(body.stream, 503);
      }),
    );
    await expectLater(
      client.blobDownloadFile('tok', _sha256Of(Uint8List(1)), target),
      throwsA(isA<ServerProblem>().having((e) => e.code, 'code', 'offline')),
    );
    expect(body.hasListener, isFalse);
    expect(await target.exists(), isFalse);
  });

  test('附件续传的错误正文断流时区分离线和主动取消，清理半成品', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_blob_retry_');
    addTearDown(() => dir.delete(recursive: true));
    final target = File(p.join(dir.path, 'blob.bin'));
    final hash = _sha256Of(Uint8List.fromList([1, 2]));
    for (final cancel in [false, true]) {
      final token = RequestCancelToken();
      var attempts = 0;
      final client = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient.streaming((request, _) async {
          if (++attempts == 1) {
            return http.StreamedResponse(
              Stream<List<int>>.multi((controller) {
                controller.add([1]);
                controller.addError(const SocketException('dropped'));
                controller.close();
              }),
              200,
              contentLength: 2,
              headers: {'accept-ranges': 'bytes', 'etag': '"$hash"'},
            );
          }
          expect(request.headers['range'], 'bytes=1-');
          if (cancel) token.cancel();
          return http.StreamedResponse(
            Stream.error(http.ClientException('dropped')),
            500,
          );
        }),
      );
      await expectLater(
        client.blobDownloadFile('tok', hash, target, cancelToken: token),
        throwsA(
          isA<ServerProblem>().having(
            (e) => e.code,
            'code',
            cancel ? 'cancelled' : 'offline',
          ),
        ),
      );
      expect(attempts, 2);
      expect(await target.exists(), isFalse);
    }
  });

  test('附件续传拒绝总长度、区间或 ETag 变化并清理残留', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_range_invalid_');
    addTearDown(() => dir.delete(recursive: true));
    final target = File(p.join(dir.path, 'blob.bin'));
    final hash = _sha256Of(Uint8List.fromList([1, 2, 3]));
    for (final range in ['bytes 1-2/4', 'bytes 1-1/3', 'bytes 1-2/3']) {
      final client = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient.streaming((request, _) async {
          if (request.headers['range'] == null) {
            return http.StreamedResponse(
              Stream<List<int>>.multi((controller) {
                controller.add([1]);
                controller.addError(const SocketException('dropped'));
                controller.close();
              }),
              200,
              contentLength: 3,
              headers: {'accept-ranges': 'bytes', 'etag': '"$hash"'},
            );
          }
          return http.StreamedResponse(
            Stream.value([2, 3]),
            206,
            contentLength: 2,
            headers: {
              'content-range': range,
              'etag': range == 'bytes 1-2/3' ? '"other"' : '"$hash"',
            },
          );
        }),
      );
      await expectLater(
        client.blobDownloadFile('tok', hash, target),
        throwsA(isA<ServerProblem>()),
      );
      expect(await target.exists(), isFalse);
    }
  });

  test('blobDownloadFile 在流中断后自动带 Range 续传并核对最终哈希', () async {
    final payload = Uint8List.fromList(
      List<int>.generate(1000, (i) => i % 256),
    );
    final hash = _sha256Of(payload);
    final dir = await Directory.systemTemp.createTemp('zhixin_range_dl_');
    addTearDown(() => dir.delete(recursive: true));
    final target = File(p.join(dir.path, 'blob.bin'));
    var attempts = 0;
    final progress = <int>[];
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming((request, _) async {
        attempts++;
        if (attempts == 1) {
          return http.StreamedResponse(
            Stream<List<int>>.multi((controller) {
              controller.add(payload.sublist(0, 400));
              controller.addError(const SocketException('dropped'));
              controller.close();
            }),
            200,
            contentLength: payload.length,
            headers: {
              'accept-ranges': 'bytes',
              'etag': '"$hash"',
              'x-content-sha256': hash,
            },
          );
        }
        if (attempts == 2) throw const SocketException('retry dropped');
        expect(request.headers['range'], 'bytes=400-');
        expect(request.headers['if-range'], '"$hash"');
        return http.StreamedResponse(
          Stream.value(payload.sublist(400)),
          206,
          contentLength: 600,
          headers: {
            'content-range': 'bytes 400-999/1000',
            'accept-ranges': 'bytes',
            'etag': '"$hash"',
            'x-content-sha256': hash,
          },
        );
      }),
    );
    await client.blobDownloadFile(
      'tok',
      hash,
      target,
      onProgress: (received, _) => progress.add(received),
    );
    expect(attempts, 3);
    expect(await target.readAsBytes(), payload);
    expect(progress.last, payload.length);
  });

  test('响应头和正文一致但不匹配备份列表时拒绝落盘', () async {
    final file = await Directory.systemTemp.createTemp('zhixin_integrity_');
    addTearDown(() => file.delete(recursive: true));
    final target = File(p.join(file.path, 'backup.zip'));
    final bytes = Uint8List.fromList([4, 5, 6]);
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient(
        (request) async => http.Response.bytes(
          bytes,
          200,
          headers: {'x-content-sha256': _sha256Of(bytes)},
        ),
      ),
    );
    final expected = ServerBackup(
      id: 'backup',
      size: 3,
      sha256: _sha256Of(Uint8List(3)),
      schemaVersion: 43,
      deviceName: 'test',
    );
    await expectLater(
      client.backupDownloadTo(
        'tok',
        'backup',
        target,
        expected: expected,
        resumeDir: file,
      ),
      throwsFormatException,
    );
    expect(await file.list().isEmpty, isTrue);
  });

  test('blobDownloadFile 在下次下载时从持久化断点继续', () async {
    final payload = Uint8List.fromList(
      List<int>.generate(1000, (i) => i % 256),
    );
    final hash = _sha256Of(payload);
    final dir = await Directory.systemTemp.createTemp('zhixin_range_dl_');
    addTearDown(() => dir.delete(recursive: true));
    final target = File(p.join(dir.path, 'blob.bin'));
    var attempts = 0;
    final progress = <int>[];
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming((request, _) async {
        attempts++;
        if (attempts == 1) {
          return http.StreamedResponse(
            Stream<List<int>>.multi((controller) {
              controller.add(payload.sublist(0, 400));
              controller.addError(const SocketException('dropped'));
              controller.close();
            }),
            200,
            contentLength: payload.length,
            headers: {
              'accept-ranges': 'bytes',
              'etag': '"$hash"',
              'x-content-sha256': hash,
            },
          );
        }
        if (attempts <= 3) throw const SocketException('retry dropped');
        expect(request.headers['range'], 'bytes=400-');
        expect(request.headers['if-range'], '"$hash"');
        return http.StreamedResponse(
          Stream.value(payload.sublist(400)),
          206,
          contentLength: 600,
          headers: {
            'content-range': 'bytes 400-999/1000',
            'accept-ranges': 'bytes',
            'etag': '"$hash"',
            'x-content-sha256': hash,
          },
        );
      }),
    );
    await expectLater(
      client.blobDownloadFile('tok', hash, target, resumeDirectory: dir),
      throwsA(isA<ServerProblem>()),
    );
    expect(await target.exists(), isFalse);
    expect(await File('${dir.path}/$hash.part').length(), 400);
    await client.blobDownloadFile(
      'tok',
      hash,
      target,
      resumeDirectory: dir,
      onProgress: (received, _) => progress.add(received),
    );
    expect(attempts, 4);
    expect(await target.readAsBytes(), payload);
    expect(progress.last, payload.length);
  });

  test('缺少强 ETag 时不发送 Range 续传，避免按合成 SHA 校验误判 206 不匹配', () async {
    final payload = Uint8List.fromList(List<int>.generate(200, (i) => i));
    final hash = _sha256Of(payload);
    final dir = await Directory.systemTemp.createTemp('zhixin_no_etag_');
    addTearDown(() => dir.delete(recursive: true));
    final target = File(p.join(dir.path, 'blob.bin'));
    for (final headers in [
      {'accept-ranges': 'bytes', 'x-content-sha256': hash},
      {'accept-ranges': 'bytes', 'etag': 'W/"$hash"', 'x-content-sha256': hash},
    ]) {
      var attempts = 0;
      final client = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient.streaming((request, _) async {
          attempts++;
          expect(request.headers['range'], isNull);
          return http.StreamedResponse(
            Stream<List<int>>.multi((controller) {
              controller.add(payload.sublist(0, 50));
              controller.addError(const SocketException('dropped'));
              controller.close();
            }),
            200,
            contentLength: payload.length,
            headers: headers,
          );
        }),
      );
      await expectLater(
        client.blobDownloadFile('tok', hash, target),
        throwsA(
          isA<ServerProblem>().having((e) => e.detail, 'detail', 'dropped'),
        ),
      );
      expect(attempts, 1);
      expect(await target.exists(), isFalse);
    }
  });

  test('blobDownloadFile 跟随同源重定向并阻止跨域重定向', () async {
    final payload = Uint8List.fromList([10, 20, 30, 40]);
    final hash = _sha256Of(payload);
    final dir = await Directory.systemTemp.createTemp('zhixin_blob_redirect_');
    addTearDown(() => dir.delete(recursive: true));
    final target = File(p.join(dir.path, 'blob.bin'));

    final sameOrigin = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming((request, _) async {
        if (request.url.path == '/v1/blobs/$hash') {
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': '/cdn/blobs/$hash'},
          );
        }
        expect(request.url.path, '/cdn/blobs/$hash');
        expect(request.headers['authorization'], 'Bearer tok');
        return http.StreamedResponse(
          Stream.value(payload),
          200,
          contentLength: payload.length,
          headers: {'x-content-sha256': hash, 'etag': '"$hash"'},
        );
      }),
    );
    await sameOrigin.blobDownloadFile('tok', hash, target);
    expect(await target.readAsBytes(), payload);

    final crossOrigin = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming((request, _) async {
        return http.StreamedResponse(
          const Stream.empty(),
          302,
          headers: {'location': 'https://evil.test/blob'},
        );
      }),
    );
    await expectLater(
      crossOrigin.blobDownloadFile('tok', hash, target),
      throwsA(
        isA<ServerProblem>().having((e) => e.code, 'code', 'redirect_blocked'),
      ),
    );
    expect(await target.exists(), isFalse);
  });

  test('blobDownloadFile 直连 307 移除 Authorization、附带 Referer 并支持直连续传', () async {
    final payload = Uint8List.fromList(List.generate(64, (i) => i));
    final hash = _sha256Of(payload);
    final dir = await Directory.systemTemp.createTemp('zhixin_direct_blob_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final target = File(p.join(dir.path, 'file.bin'));
    var step = 0;
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming((request, _) async {
        step++;
        if (step == 1) {
          expect(request.url.path, '/v1/blobs/$hash');
          expect(request.url.queryParameters['direct'], '1');
          expect(request.headers['authorization'], 'Bearer secret-tok');
          return http.StreamedResponse(
            const Stream.empty(),
            307,
            headers: {
              'location': 'https://oss.example.com/signed/obj?sig=1',
              'x-zhixin-direct-download': '1',
              'x-content-sha256': hash,
              'x-zhixin-direct-size': '${payload.length}',
              'x-zhixin-direct-referer': 'https://zhixin.example.com',
            },
          );
        }
        expect(request.url.host, 'oss.example.com');
        expect(request.headers['authorization'], isNull);
        expect(request.headers['referer'], 'https://zhixin.example.com');
        if (step == 2) {
          final broken =
              Stream<List<int>>.fromIterable([payload.sublist(0, 20)])
                  .asyncExpand((chunk) async* {
                    yield chunk;
                    throw const SocketException('drop');
                  });
          return http.StreamedResponse(
            broken,
            200,
            contentLength: payload.length,
            headers: {'accept-ranges': 'bytes', 'etag': '"oss-etag"'},
          );
        }
        expect(request.headers['range'], 'bytes=20-');
        expect(request.headers['if-range'], '"oss-etag"');
        return http.StreamedResponse(
          Stream.value(payload.sublist(20)),
          206,
          contentLength: payload.length - 20,
          headers: {
            'accept-ranges': 'bytes',
            'etag': '"oss-etag"',
            'content-range': 'bytes 20-${payload.length - 1}/${payload.length}',
          },
        );
      }),
    );
    await client.blobDownloadFile('secret-tok', hash, target);
    expect(await target.readAsBytes(), payload);
    expect(step, 3);
  });

  test('blobDownloadFile 拒绝无契约头的 307 与超限直连大小', () async {
    final hash = _sha256Of(Uint8List.fromList([1, 2, 3]));
    final dir = await Directory.systemTemp.createTemp('zhixin_direct_guard_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final target = File(p.join(dir.path, 'file.bin'));
    final missingHeader = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming((request, _) async {
        return http.StreamedResponse(
          const Stream.empty(),
          307,
          headers: {'location': 'https://evil.test/obj'},
        );
      }),
    );
    await expectLater(
      missingHeader.blobDownloadFile('tok', hash, target),
      throwsA(
        isA<ServerProblem>().having((e) => e.code, 'code', 'redirect_blocked'),
      ),
    );
    final tooLarge = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient.streaming((request, _) async {
        return http.StreamedResponse(
          const Stream.empty(),
          307,
          headers: {
            'location': 'https://oss.example.com/big',
            'x-zhixin-direct-download': '1',
            'x-zhixin-direct-size': '${dataPackageMaxAttachmentBytes + 1}',
          },
        );
      }),
    );
    await expectLater(
      tooLarge.blobDownloadFile('tok', hash, target),
      throwsA(isA<DataPackageTooLarge>()),
    );
  });

  test('pullRows 传入 limit 时写入查询参数', () async {
    Uri? seen;
    final client = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient((request) async {
        seen = request.url;
        return http.Response(
          jsonEncode({
            'head': 0,
            'generation': 1,
            'reset_required': false,
            'has_more': false,
            'rows': const [],
          }),
          200,
        );
      }),
    );
    addTearDown(client.dispose);
    await client.pullRows('tok', generation: 1, afterSeq: 0, limit: 1000);
    expect(seen?.queryParameters['limit'], '1000');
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
