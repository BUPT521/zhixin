// 首推标记与云端已有行（01 第 8.2 节“首推中断”与第 8.1 节“先备份再接收”）。
//
// 首次推送的标记在排队时就落盘，回执丢失之后重启仍继续上传本机记录。可这个标记
// 也覆盖“一行都没有落库”的情形：如果云端此时已经有另一台设备的整库，就不能凭
// 标记直接合并。这里核对两种情形：云端行来自本机时继续首推；来自另一台设备时
// 暂停自动同步并要求先备份再接收。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/fake_server.dart';
import '../support/test_db.dart';

class _RecordingClient extends http.BaseClient {
  _RecordingClient(this._inner);

  final http.Client _inner;
  final List<String> paths = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    paths.add('${request.method} ${request.url.path}');
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

class _MergeRig {
  _MergeRig({
    required this.server,
    required this.account,
    required this.sync,
    required this.client,
    required this.rig,
    required this.userId,
  });

  final FakeServer server;
  final AccountService account;
  final SyncService sync;
  final _RecordingClient client;
  final TestRig rig;
  final String userId;
}

Future<_MergeRig> _openRig() async {
  final server = FakeServer();
  final dir = await Directory.systemTemp.createTemp('zhixin_baseline_guard_');
  final client = _RecordingClient(server.client);
  final account = AccountService(
    store: AccountStore(MemorySecretStore()),
    devicePreferences: DevicePreferencesStore(filesDir: dir.path),
    syncPreferences: SyncPreferencesStore(filesDir: dir.path),
    clientFactory: (baseUrl) =>
        ServerClient(baseUrl: baseUrl, httpClient: client),
  );
  await account.setServerBaseUrl('http://server.test');
  final user = await account.register(
    identifier: 'baseline@example.com',
    password: 'password123',
    code: '123456',
  );
  final rig = await openTestRig();
  final sync = SyncService(
    account: account,
    database: rig.db,
    assets: rig.assets,
    cache: AttachmentCache(filesDir: () => dir.path),
    clock: systemClock,
    recordFailure: (_, _, {required kind}) {},
  );
  addTearDown(() async {
    await sync.close();
    account.dispose();
    await rig.close();
    client.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });
  return _MergeRig(
    server: server,
    account: account,
    sync: sync,
    client: client,
    rig: rig,
    userId: user.session!.userId,
  );
}

/// 云端的一行；[payload] 为空时是永久轻量墓碑。
Map<String, Object?> _cloudRow({
  required String table,
  required String rowId,
  required int seq,
  required String updatedAt,
  Map<String, Object?>? payload,
}) => {
  'table_name': table,
  'row_id': rowId,
  'server_seq': seq,
  'updated_at': updatedAt,
  if (payload == null) 'deleted_at': updatedAt else 'payload': payload,
};

void main() {
  test('首推只有标记、云端行来自另一台设备时要求备份并接收云端', () async {
    final rig = await _openRig();
    await rig.rig.transactions.run(
      (txn) => txn.insertValues('tag', {'id': 'mine', 'name': '本机目标'}),
    );

    // 首推排队之后第一次推送失败：本机一行都没有落到云端，标记已经落盘。
    rig.server.pushFailures = 1;
    await expectLater(
      rig.sync.syncNow(confirmBaseline: true),
      throwsA(isA<ServerProblem>()),
    );
    expect(await rig.sync.repo.baselinePushStarted(), isTrue);
    expect(rig.server.v2HeadOf(rig.userId), 0, reason: '本机没有一行落库');

    // 同一账号的另一台设备把云端推到 head = 1。
    rig.server.v2Rows[rig.userId] = {
      'tag|other': _cloudRow(
        table: 'tag',
        rowId: 'other',
        seq: 1,
        updatedAt: '2026-12-16T00:00:00.000Z',
        payload: {
          'id': 'other',
          'name': '另一台设备',
          'created_at': '2026-12-16T00:00:00.000Z',
          'updated_at': '2026-12-16T00:00:00.000Z',
          'target_date': null,
          'deleted_at': null,
        },
      ),
    };
    rig.server.v2Heads[rig.userId] = 1;
    rig.client.paths.clear();

    await expectLater(
      rig.sync.syncNow(confirmBaseline: true),
      throwsA(
        isA<SyncGenerationChanged>().having(
          (error) => error.cause,
          'cause',
          SyncGenerationCause.cloudRowsOnFreshInstall,
        ),
      ),
    );
    expect(
      rig.client.paths.where((path) => path.endsWith('/push')),
      isEmpty,
      reason: '核对不过时不得把本机整库推到另一台设备的基线上',
    );
    expect(
      await rig.account.autoSync(),
      isFalse,
      reason: '暂停自动同步，等用户备份本机之后再接收云端',
    );
    expect(
      await rig.sync.repo.rowPayload('tag', 'other'),
      isNull,
      reason: '不得把另一台设备的记录合并进本机',
    );
    expect(
      await rig.sync.repo.rowPayload('tag', 'mine'),
      isNotNull,
      reason: '本机记录必须保留',
    );
    expect(await rig.sync.repo.pendingCount(), 1);
    expect((await rig.sync.repo.cursor()).generation, 0);
  });

  test('首推回执丢失后主键与时间相同、内容不同的行不能自动合并', () async {
    final rig = await _openRig();
    await rig.rig.transactions.run(
      (txn) => txn.insertValues('tag', {'id': 'mine', 'name': '本机目标'}),
    );
    await rig.sync.repo.queueBaseline(() {});
    final local = (await rig.sync.repo.rowPayload('tag', 'mine'))!;
    rig.server.v2Rows[rig.userId] = {
      'tag|mine': _cloudRow(
        table: 'tag',
        rowId: 'mine',
        seq: 1,
        updatedAt: local['updated_at'] as String,
        payload: {...local, 'name': '云端目标'},
      ),
    };
    rig.server.v2Heads[rig.userId] = 1;

    await expectLater(
      rig.sync.syncNow(confirmBaseline: true),
      throwsA(isA<SyncGenerationChanged>()),
    );
    expect(rig.client.paths.where((path) => path.endsWith('/push')), isEmpty);
    expect((await rig.sync.repo.snapshot()).single.payload!['name'], '本机目标');
    expect((await rig.sync.repo.cursor()).generation, 0);
  });

  test('首推核对途中云端新增记录时不能只凭已核对的第一页继续上传', () async {
    final rig = await _openRig();
    await rig.rig.transactions.run(
      (txn) => txn.insertValues('tag', {'id': 'mine', 'name': '本机目标'}),
    );
    await rig.sync.repo.queueBaseline(() {});
    final local = (await rig.sync.repo.rowPayload('tag', 'mine'))!;
    rig.server.v2Rows[rig.userId] = {
      'tag|mine': _cloudRow(
        table: 'tag',
        rowId: 'mine',
        seq: 1,
        updatedAt: local['updated_at'] as String,
        payload: local,
      ),
    };
    rig.server.v2Heads[rig.userId] = 1;
    rig.server.pullPageSize = 1;
    rig.server.onPull = () async {
      rig.server.putSyncedTag(rig.userId);
    };

    await expectLater(
      rig.sync.syncNow(confirmBaseline: true),
      throwsStateError,
    );
    expect(rig.client.paths.where((path) => path.endsWith('/push')), isEmpty);
    expect(await rig.sync.repo.pendingCount(), 1);
    expect((await rig.sync.repo.cursor()).generation, 0);
  });

  test('首推只有标记、云端行确实来自本机时继续首推', () async {
    final rig = await _openRig();
    await rig.rig.transactions.run(
      (txn) => txn.insertValues('tag', {'id': 'mine', 'name': '本机目标'}),
    );
    final local = (await rig.sync.repo.rowPayload('tag', 'mine'))!;
    final updatedAt = local['updated_at']! as String;

    rig.server.pushFailures = 1;
    await expectLater(
      rig.sync.syncNow(confirmBaseline: true),
      throwsA(isA<ServerProblem>()),
    );
    expect(await rig.sync.repo.baselinePushStarted(), isTrue);

    // 服务端其实已经接受过这一行，只是回执在网络上丢了。
    rig.server.v2Rows[rig.userId] = {
      'tag|mine': _cloudRow(
        table: 'tag',
        rowId: 'mine',
        seq: 1,
        updatedAt: updatedAt,
        payload: local,
      ),
    };
    rig.server.v2Heads[rig.userId] = 1;

    await rig.sync.syncNow(confirmBaseline: true);
    expect(await rig.sync.repo.pendingCount(), 0);
    expect((await rig.sync.repo.cursor()).generation, greaterThan(0));
    expect((await rig.sync.repo.cursor()).lastSeq, greaterThanOrEqualTo(1));
    expect(await rig.sync.repo.baselinePushStarted(), isFalse);
    expect(await rig.sync.repo.rowPayload('tag', 'mine'), isNotNull);
  });
}
