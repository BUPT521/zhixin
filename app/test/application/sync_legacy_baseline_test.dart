// 迁移 0023 的 legacy_baseline：升级前已有云端数据的账号在推送、拉取与重建上
// 都会被 409 拦住，直到用户在一台已经投影到 43 的设备上确认用本机整库重建
// 云端基线。用例核对三件事：状态与说明、未确认前不写坏数据、重建之后恢复同步。

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/drift/drift_raw.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/domain/rules/time_policy.dart';
import 'package:drift/native.dart';

import '../support/fake_server.dart';

/// 假服务端外面套一层：按需在同步接口上返回 409 `legacy_baseline`，并在重建
/// 请求成功之后清掉标记，与服务端迁移 0023 的事务一致。
class _LegacyBaselineServer extends http.BaseClient {
  _LegacyBaselineServer(this._inner);

  final http.Client _inner;

  /// 模拟 `sync_account.legacy_baseline = true`：推送与拉取都被拒绝。
  bool legacy = false;

  /// 重建请求是否也返回 409。真实服务端在标记拦住推送与拉取的同时允许重建，
  /// 用例把它单独打开来覆盖“重建请求也收到这个 reason”的时机。
  bool blockRebaseline = false;

  final List<String> requests = [];
  int rebaselineRequests = 0;

  static const String _problemBody =
      '{"code":"conflict","detail":"replace legacy baseline from upgraded device first",'
      '"extra":{"reason":"legacy_baseline","resource":"sync"}}';

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path;
    final method = request.method;
    requests.add('$method $path');
    if (method == 'POST' && path == '/v2/sync/rebaseline') {
      rebaselineRequests++;
    }
    if (legacy) {
      final blocked =
          (method == 'POST' && path == '/v2/sync/push') ||
          (method == 'GET' && path == '/v2/sync/pull') ||
          (blockRebaseline &&
              method == 'POST' &&
              path == '/v2/sync/rebaseline');
      if (blocked) {
        return http.StreamedResponse(
          Stream.value(utf8.encode(_problemBody)),
          409,
          headers: {'content-type': 'application/problem+json'},
          request: request,
        );
      }
    }
    final response = await _inner.send(request);
    if (method == 'POST' && path == '/v2/sync/rebaseline') {
      if (response.statusCode == 200) legacy = false;
    }
    return response;
  }

  @override
  void close() => _inner.close();
}

class _Rig {
  _Rig(this.server, this.proxy, this.userId, this.sync, this.db);

  final FakeServer server;
  final _LegacyBaselineServer proxy;
  final String userId;
  final SyncService sync;
  final DriftRawDatabase db;

  Future<void> insertTag(String id, String name) =>
      WriteTransactions(db)
          .run((txn) => txn.insertValues('tag', {'id': id, 'name': name}));

  /// 模拟升级前已经存在于云端的行。
  void putLegacyCloudRow(String id) {
    server.v2Rows[userId] = {
      'tag|$id': {
        'table_name': 'tag',
        'row_id': id,
        'server_seq': 1,
        'updated_at': '2026-12-19T10:00:00.000Z',
        'payload': {'id': id, 'name': '升级前的标签'},
      },
    };
    server.v2Heads[userId] = 1;
    server.v2Generations[userId] = 1;
  }
}

Future<_Rig> _openRig() async {
  final dir = await Directory.systemTemp.createTemp('zhixin_legacy_');
  final server = FakeServer();
  final proxy = _LegacyBaselineServer(server.client);
  final account = AccountService(
    store: AccountStore(MemorySecretStore()),
    devicePreferences: DevicePreferencesStore(filesDir: dir.path),
    syncPreferences: SyncPreferencesStore(filesDir: dir.path),
    clientFactory: (baseUrl) =>
        ServerClient(baseUrl: baseUrl, httpClient: proxy),
  );
  await account.setServerBaseUrl('http://server.test');
  final user = await account.register(
    identifier: 'legacy@example.com',
    password: 'password123',
    code: '123456',
  );
  final db = DriftRawDatabase(AppDatabase(NativeDatabase.memory()));
  final sync = SyncService(
    account: account,
    database: db,
    assets: AssetStore(filesDir: dir.path),
    cache: AttachmentCache(filesDir: () => dir.path),
    clock: systemClock,
    recordFailure: (_, _, {required kind}) {},
  );
  addTearDown(() async {
    await sync.close();
    account.dispose();
    await db.close();
    proxy.close();
    for (var attempt = 0; attempt < 5; attempt++) {
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
        break;
      } on FileSystemException {
        // 数据库文件句柄有时晚一点才释放，稍等再删。
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });
  return _Rig(server, proxy, user.session!.userId, sync, db);
}

/// 断言进入待重建状态，并确认失败的一轮没有改动本机游标与云端记录。
Future<void> _expectLegacyState(_Rig rig) async {
  final status = await rig.sync.status();
  expect(status.legacyBaseline, isTrue);
  expect(status.lastError, contains('升级前已有云端数据'));
  expect(status.autoSync, isFalse, reason: '待确认期间暂停自动同步');
  expect(
    rig.proxy.requests.where((path) => path.endsWith('/rebaseline')),
    isEmpty,
    reason: '没有确认之前不能自动重建',
  );
}

void main() {
  test('拉取返回 409 legacy_baseline 时进入待重建状态，不删本机也不改云端', () async {
    final rig = await _openRig();
    rig.proxy.legacy = true;
    rig.putLegacyCloudRow('old');

    await expectLater(
      rig.sync.syncNow(),
      throwsA(
        isA<SyncLegacyBaseline>().having(
          (error) => error.toString(),
          '说明',
          contains('升级前已有云端数据'),
        ),
      ),
    );
    await _expectLegacyState(rig);
    final cursor = await rig.sync.repo.cursor();
    expect(cursor.generation, 0);
    expect(cursor.lastSeq, 0);
    expect(rig.server.v2HeadOf(rig.userId), 1);
    expect(rig.server.v2GenOf(rig.userId), 1);
    expect(rig.server.v2Rows[rig.userId], hasLength(1));

    // 失败之后照常写本机记录：重建入口不会因为这次失败丢下新数据。
    await rig.insertTag('local', '失败之后写的标签');
    expect(await rig.sync.repo.rowPayload('tag', 'local'), isNotNull);
    expect(await rig.sync.status(), isA<SyncStatus>());
    expect((await rig.sync.status()).pendingCommits, greaterThan(0));
  });

  test('推送返回 409 legacy_baseline 时状态与说明一致', () async {
    final rig = await _openRig();
    await rig.insertTag('first', '已同步的标签');
    await rig.sync.syncNow(confirmBaseline: true);
    await rig.insertTag('local', '本机标签');
    rig.proxy.legacy = true;

    await expectLater(rig.sync.syncNow(), throwsA(isA<SyncLegacyBaseline>()));
    await _expectLegacyState(rig);
    final cursor = await rig.sync.repo.cursor();
    expect(cursor.generation, 1);
    expect(cursor.lastSeq, 1, reason: '被拒绝的推送不能推进本机游标');
    expect(
      rig.server.v2Rows[rig.userId]?.containsKey('tag|local') ?? false,
      isFalse,
      reason: '被拒绝的推送不能写进云端',
    );
    expect(await rig.sync.repo.rowPayload('tag', 'local'), isNotNull);
  });

  test('重建请求返回 409 legacy_baseline 时保留状态，不换世代', () async {
    final rig = await _openRig();
    await rig.insertTag('first', '已同步的标签');
    await rig.sync.syncNow(confirmBaseline: true);
    await rig.insertTag('local', '本机标签');
    rig.proxy.legacy = true;
    rig.proxy.blockRebaseline = true;
    await expectLater(rig.sync.syncNow(), throwsA(isA<SyncLegacyBaseline>()));

    final confirmation = await rig.sync.prepareRebaseline();
    await expectLater(
      rig.sync.confirmLegacyRebaseline(confirmation),
      throwsA(isA<SyncLegacyBaseline>()),
    );

    final status = await rig.sync.status();
    expect(status.legacyBaseline, isTrue);
    expect(rig.proxy.rebaselineRequests, 1);
    expect(rig.server.v2GenOf(rig.userId), 1);
    expect((await rig.sync.repo.cursor()).generation, 1);
    expect(await rig.sync.repo.rowPayload('tag', 'local'), isNotNull);
  });

  test('本机没有记录时拒绝重建云端并保留升级前的云端行', () async {
    final rig = await _openRig();
    rig.proxy.legacy = true;
    rig.putLegacyCloudRow('old');
    await expectLater(rig.sync.syncNow(), throwsA(isA<SyncLegacyBaseline>()));

    final confirmation = await rig.sync.prepareRebaseline();
    await expectLater(
      rig.sync.confirmLegacyRebaseline(confirmation),
      throwsA(
        isA<UserFailure>().having(
          (error) => error.message,
          '说明',
          contains('本机没有可上传的学习记录'),
        ),
      ),
    );
    expect(rig.proxy.rebaselineRequests, 0);
    expect(rig.server.v2HeadOf(rig.userId), 1);
    expect(rig.server.v2Rows[rig.userId], hasLength(1));
  });

  test('确认重建之后清除状态、恢复自动同步并继续推送与拉取', () async {
    final rig = await _openRig();
    await rig.sync.account.setAutoSync(true);
    await rig.insertTag('first', '已同步的标签');
    await rig.sync.syncNow(confirmBaseline: true);
    await rig.insertTag('local', '本机标签');
    rig.proxy.legacy = true;
    await expectLater(rig.sync.syncNow(), throwsA(isA<SyncLegacyBaseline>()));
    expect((await rig.sync.status()).autoSync, isFalse);

    final confirmation = await rig.sync.prepareRebaseline();
    final result = await rig.sync.confirmLegacyRebaseline(confirmation);

    expect(result.pushedCommits, 2);
    expect(rig.proxy.rebaselineRequests, 1);
    expect(rig.server.v2GenOf(rig.userId), 2);
    expect(rig.server.v2HeadOf(rig.userId), 2);
    final status = await rig.sync.status();
    expect(status.legacyBaseline, isFalse);
    expect(status.autoSync, isTrue, reason: '恢复被这次冲突暂停的自动同步');
    final cursor = await rig.sync.repo.cursor();
    expect(cursor.generation, 2);
    expect(cursor.lastSeq, 2);

    // 重建之后自动同步恢复：新写入的行由排上的一轮同步推送，云端世代保持 2。
    await rig.insertTag('after', '重建之后的标签');
    for (var attempt = 0; attempt < 40; attempt++) {
      final rows = rig.server.v2Rows[rig.userId] ?? const {};
      if (rows.containsKey('tag|after')) break;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(rig.server.v2GenOf(rig.userId), 2);
    expect(rig.server.v2Rows[rig.userId]?.keys, contains('tag|after'));
  });
}
