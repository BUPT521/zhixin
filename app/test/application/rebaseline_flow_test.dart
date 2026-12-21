// 整库重基线的三条客户端链路（01 第 8.1 节第 3 条）。
//
// 预检超限、确认后另一端写入、已提交但响应丢失，三种情形都不能拆成多次
// 覆盖，也不能直接重发重建请求。响应丢失那条在 network_consent_services_test
// 中已有用例，这里补超限与确认后写入两组端到端核对。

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
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/drift/drift_raw.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/domain/rules/time_policy.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:drift/native.dart';

import '../support/fake_server.dart';

/// 记录请求路径，用请求数核对重建只发过一次、失败时没有再拆成多次。
class _RecordingClient extends http.BaseClient {
  _RecordingClient(this._inner);

  final http.Client _inner;
  final List<String> requests = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add('${request.method} ${request.url.path}');
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

class _Rig {
  _Rig(this.server, this.userId, this.sync, this.db, this.recording);

  final FakeServer server;
  final String userId;
  final SyncService sync;
  final DriftRawDatabase db;
  final _RecordingClient recording;

  Future<void> insertGoal(
    String id,
    String title, {
    WriteTransactions? transactions,
  }) async {
    await (transactions ?? WriteTransactions(db)).run(
      (txn) => txn.insertValues('learning_goal', {'id': id, 'title': title}),
    );
  }
}

Future<_Rig> _openRig({int maximum = zhixinSchemaVersion}) async {
  final dir = await Directory.systemTemp.createTemp('zhixin_rebaseline_');
  final server = FakeServer(backupSchemaVersion: maximum);
  final recording = _RecordingClient(server.client);
  final account = AccountService(
    store: AccountStore(MemorySecretStore()),
    devicePreferences: DevicePreferencesStore(filesDir: dir.path),
    syncPreferences: SyncPreferencesStore(filesDir: dir.path),
    clientFactory: (baseUrl) =>
        ServerClient(baseUrl: baseUrl, httpClient: recording),
  );
  await account.setServerBaseUrl('http://server.test');
  final user = await account.register(
    identifier: 'rebaseline@example.com',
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
    recording.close();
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
  return _Rig(server, user.session!.userId, sync, db, recording);
}

/// 预检阶段的超限必须显示实际值与限制，并且不向云端发重建请求。
Future<void> _expectPrecheckRejected(_Rig rig, String message) async {
  final confirmation = await rig.sync.prepareRebaseline();
  final generation = rig.server.v2GenOf(rig.userId);
  final rowsBefore = rig.server.v2Rows[rig.userId]?.length ?? 0;
  rig.recording.requests.clear();

  await expectLater(
    rig.sync.confirmRestore(confirmation),
    throwsA(
      isA<StateError>().having(
        (error) => error.message,
        'message',
        contains(message),
      ),
    ),
  );

  expect(rig.server.v2GenOf(rig.userId), generation, reason: '超限时不能换代');
  expect(rig.server.v2Rows[rig.userId]?.length ?? 0, rowsBefore);
  expect(
    rig.recording.requests.where((path) => path.endsWith('/rebaseline')),
    isEmpty,
    reason: '超限时不应把请求拆成多次覆盖',
  );
  expect(await rig.sync.repo.needsRebaseline(), isTrue);
  expect((await rig.sync.repo.cursor()).generation, 0);
  expect(await rig.sync.repo.hasLocalRows(), isTrue, reason: '本机记录要保留');
}

void main() {
  test('重建前服务端提高结构下限，停止覆盖并保留本机恢复标记', () async {
    final rig = await _openRig(maximum: zhixinSchemaVersion + 1);
    rig.server.minClientSchemaVersion = zhixinSchemaVersion;
    await rig.sync.repo.markRestored();
    await rig.insertGoal('local', '本机目标');
    final confirmation = await rig.sync.prepareRebaseline();
    var checks = 0;
    rig.server.onHead = () async {
      if (++checks == 2) {
        rig.server.minClientSchemaVersion = zhixinSchemaVersion + 1;
      }
    };
    await expectLater(
      rig.sync.confirmRestore(confirmation),
      throwsA(
        isA<SyncSchemaMismatch>().having(
          (e) => e.toString(),
          '提示',
          contains('升级应用'),
        ),
      ),
    );
    expect(checks, 2);
    expect(rig.recording.requests, isNot(contains('POST /v2/sync/rebaseline')));
    expect(await rig.sync.repo.needsRebaseline(), isTrue);
  });

  test('单行超过 2 MiB 时拒绝重建并保留本机与云端', () async {
    final rig = await _openRig();
    await rig.sync.repo.markRestored();
    await rig.insertGoal('local', 'x' * (2 * 1024 * 1024));
    await _expectPrecheckRejected(rig, '单行数据');
  });

  test('整库超过 32 MiB 时拒绝重建并保留本机与云端', () async {
    final rig = await _openRig();
    await rig.sync.repo.markRestored();
    for (var index = 0; index < 18; index++) {
      await rig.insertGoal('local-$index', 'x' * 1900000);
    }
    await _expectPrecheckRejected(rig, '超过 32 MiB');
  });

  test('行数超过 50000 时拒绝重建并保留本机与云端', () async {
    final rig = await _openRig();
    await rig.sync.repo.markRestored();
    await WriteTransactions(rig.db).run((txn) async {
      for (var index = 0; index <= 50000; index++) {
        await txn.insertValues('learning_goal', {
          'id': 'row-$index',
          'title': '目标 $index',
        });
      }
    });
    await _expectPrecheckRejected(rig, '超过 50000 行');
  });

  test('确认后另一端写入时重新读到的 head 变化会要求重新核对', () async {
    final rig = await _openRig();
    await rig.sync.repo.markRestored();
    await rig.insertGoal('local', '本地行');
    final confirmation = await rig.sync.prepareRebaseline();
    final generation = rig.server.v2GenOf(rig.userId);

    // 确认之后、提交之前，另一端已经写入一行。
    rig.server.v2Rows[rig.userId] = {
      'learning_goal|other': {
        'table_name': 'learning_goal',
        'row_id': 'other',
        'server_seq': 1,
        'updated_at': '2026-12-16T00:00:00.000Z',
        'payload': {'id': 'other', 'title': '另一端'},
      },
    };
    rig.server.v2Heads[rig.userId] = 1;
    rig.recording.requests.clear();

    await expectLater(
      rig.sync.confirmRestore(confirmation),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('确认后云端数据已变化'),
        ),
      ),
    );

    expect(rig.server.v2GenOf(rig.userId), generation, reason: '被拒绝时不能换代');
    expect(
      rig.server.v2Rows[rig.userId]!.keys,
      contains('learning_goal|other'),
    );
    expect(
      rig.recording.requests.where((path) => path.endsWith('/rebaseline')),
      isEmpty,
    );
    expect(await rig.sync.repo.needsRebaseline(), isTrue);
    expect((await rig.sync.repo.cursor()).generation, 0);
    expect(await rig.sync.repo.rowPayload('learning_goal', 'local'), isNotNull);
  });

  test('核对之后另一端写入时服务端拒绝重建并要求重新确认', () async {
    final rig = await _openRig();
    await rig.sync.repo.markRestored();
    await rig.insertGoal('local', '本地行');
    final confirmation = await rig.sync.prepareRebaseline();
    final generation = rig.server.v2GenOf(rig.userId);

    // 客户端核对 head 之后、服务端事务之前另一端写入，服务端返回 409。
    rig.server.onRebaseline = () async {
      rig.server.v2Heads[rig.userId] = rig.server.v2HeadOf(rig.userId) + 1;
    };
    rig.recording.requests.clear();

    await expectLater(
      rig.sync.confirmRestore(confirmation),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('确认后云端数据已变化'),
        ),
      ),
    );

    expect(rig.server.v2GenOf(rig.userId), generation, reason: '被拒绝时不能换代');
    expect(
      rig.recording.requests.where((path) => path.endsWith('/rebaseline')),
      hasLength(1),
      reason: '只尝试一次，失败后不拆成多次覆盖',
    );
    expect(await rig.sync.repo.needsRebaseline(), isTrue);
    expect((await rig.sync.repo.cursor()).generation, 0);
    expect(await rig.sync.repo.rowPayload('learning_goal', 'local'), isNotNull);
  });
}
