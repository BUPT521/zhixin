import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/data/db/database_gate.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/data/revisions/asset_store.dart';
import 'package:zhixin/domain/models/revision_models.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/domain/rules/uuid_v7.dart';

import '../support/fake_server.dart';
import '../support/sync_rig.dart';
import '../support/test_db.dart';

DateTime _fixedClock() => DateTime(2026, 11, 17, 10);

/// 读同步位置时库已经关掉：共享访问直接失败，模拟换空间先关库的那一刻。
class _ClosedGate extends DatabaseGate {
  @override
  Future<T> shared<T>(Future<T> Function() action, {bool newReader = false}) =>
      Future<T>.error(StateError('库已经关闭'));
}

class _CountingAssetStore extends AssetStore {
  int objectHashesCalls = 0;

  @override
  Future<Set<String>> objectHashes(RawExecutor executor) {
    objectHashesCalls++;
    return super.objectHashes(executor);
  }
}

/// 一台设备：本机库、账号服务与同步服务。
class _Device {
  _Device({
    required this.rig,
    required this.account,
    required this.sync,
    required this.dir,
  });

  final TestRig rig;
  final AccountService account;
  final SyncService sync;
  final Directory dir;

  Future<void> close() async {
    sync.dispose();
    account.dispose();
    await rig.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}

Future<_Device> _openDevice(
  FakeServer server, {
  required String email,
  required String password,
  required bool register,
  String? deviceId,
  AssetStore? assets,
  void Function(Object error, StackTrace stack, {required String kind})?
  recordFailure,
}) async {
  final rig = await openTestRig(clock: _fixedClock);
  final dir = await Directory.systemTemp.createTemp('zhixin_sync_test');
  final syncPreferences = SyncPreferencesStore(filesDir: dir.path);
  final account = AccountService(
    store: AccountStore(
      MemorySecretStore(
        deviceId == null ? null : {AccountStore.deviceIdKey: deviceId},
      ),
    ),
    devicePreferences: DevicePreferencesStore(filesDir: dir.path),
    syncPreferences: syncPreferences,
    now: _fixedClock,
    clientFactory: (baseUrl) =>
        ServerClient(baseUrl: baseUrl, httpClient: server.client),
  );
  await account.setServerBaseUrl('http://server.test');
  if (register) {
    await account.register(
      identifier: email,
      password: password,
      code: '123456',
    );
  } else {
    await account.login(identifier: email, password: password);
  }
  final sync = SyncService(
    account: account,
    syncPreferences: syncPreferences,
    revisions: rig.revisions,
    engine: rig.engine,
    database: rig.db,
    transactions: WriteTransactions(rig.db, revisions: rig.engine),
    assets: assets ?? rig.engine.assets,
    cache: AttachmentCache(filesDir: () => dir.path),
    clock: _fixedClock,
    recordFailure: recordFailure ?? (error, stack, {required kind}) {},
  );
  return _Device(rig: rig, account: account, sync: sync, dir: dir);
}

Future<void> _updateMemory(TestRig rig, String id, String content) {
  return rig.db.command((txn) async {
    await updateRow(
      txn,
      'memory',
      {'content': content, 'updated_at': '2026-11-17 10:05:00'},
      where: 'id = ?',
      whereArgs: [id],
    );
  }, label: '修改记忆');
}

Future<String?> _memoryContent(TestRig rig, String id) async {
  final rows = await selectRows(
    rig.raw,
    'memory',
    columns: ['content'],
    where: 'id = ?',
    whereArgs: [id],
  );
  return rows.isEmpty ? null : rows.single['content'] as String?;
}

Future<void> _insertMemory(TestRig rig, String id, String content) {
  return rig.db.command((txn) async {
    await insertRow(txn, 'memory', {
      'id': id,
      'kind': 'semantic',
      'content': content,
      'scope': null,
      'source_kind': 'user',
      'source_id': null,
      'valid_until': null,
      'status': 'active',
      'created_at': '2026-11-17 10:00:00',
      'updated_at': '2026-11-17 10:00:00',
    });
  }, label: '新增记忆');
}

Future<List<Map<String, Object?>>> _memories(TestRig rig) =>
    rig.raw.rawQuery('SELECT id, content FROM memory ORDER BY id');

/// 推送位置：同步失败时它不能前进，否则没送上去的提交会被当作已推送。
Future<int> _pushedPosition(TestRig rig) async {
  final rows = await selectRows(
    rig.raw,
    'revision_cursor',
    columns: ['position'],
    where: 'name = ?',
    whereArgs: [RevisionCursor.syncPushed],
  );
  return rows.single['position']! as int;
}

/// 附件引用只认表结构里声明的列（审查 S17）：用材料行的文件哈希引用附件，
/// 不再把哈希写进记忆正文。
Future<void> _insertMaterialWithFile(TestRig rig, String id, String hash) {
  return rig.db.command((txn) async {
    await insertRow(txn, 'material', {
      'id': id,
      'title': '带附件的材料',
      'kind': 'text',
      'source_file_name': '$id.png',
      'source_file_hash': hash,
      'created_at': '2026-11-17 10:00:00',
      'updated_at': '2026-11-17 10:00:00',
    });
  }, label: '保存材料');
}

Future<String?> _materialFileHash(TestRig rig, String id) async {
  final rows = await selectRows(
    rig.raw,
    'material',
    columns: ['source_file_hash'],
    where: 'id = ?',
    whereArgs: [id],
  );
  return rows.isEmpty ? null : rows.single['source_file_hash'] as String?;
}

void main() {
  late FakeServer server;
  final devices = <_Device>[];

  setUp(() {
    server = FakeServer();
    devices.clear();
  });

  tearDown(() async {
    for (final device in devices) {
      await device.close();
    }
  });

  Future<_Device> device(
    String email, {
    bool register = false,
    String? deviceId,
    AssetStore? assets,
    void Function(Object error, StackTrace stack, {required String kind})?
    recordFailure,
  }) async {
    final opened = await _openDevice(
      server,
      email: email,
      password: 'password123',
      register: register,
      deviceId: deviceId,
      assets: assets,
      recordFailure: recordFailure,
    );
    devices.add(opened);
    return opened;
  }

  test('首次同步上传当前数据为基线，另一台设备拉取后得到同一条记录', () async {
    final a = await device('a@example.com', register: true);
    await _insertMemory(a.rig, 'm1', '喜欢先看例子');
    await a.sync.syncNow(confirmBaseline: true);

    final userId = (await a.account.snapshot()).session!.userId;
    expect(server.headOf(userId), 1);
    final baseline = server.commits[userId]!.single;
    expect(baseline['action'], '首次同步基线');
    final changes = baseline['changes']! as List;
    expect(
      changes.map((change) => (change as Map)['table']),
      contains('memory'),
    );

    final b = await device('a@example.com');
    await b.sync.syncNow();
    final rows = await _memories(b.rig);
    expect(rows.map((row) => row['content']), contains('喜欢先看例子'));
    final history = await b.rig.revisions.history();
    expect(history.commits.length, greaterThanOrEqualTo(2));
  });

  test('新设备首次同步只拉取、不上传基线，服务端序列长度不变', () async {
    final a = await device(
      'a@example.com',
      register: true,
      deviceId: 'device-a',
    );
    final bytes = [4, 4, 4, 2];
    final hash = AssetStore.hashBytes(bytes);
    await a.rig.db.command((txn) async {
      await a.rig.engine.assets.putBytes(txn, hash, Uint8List.fromList(bytes));
    }, label: '保存附件');
    await _insertMemory(a.rig, 'm1', '带附件的讲义');
    await _insertMaterialWithFile(a.rig, 'mat1', hash);
    await a.sync.syncNow(confirmBaseline: true);
    final userId = (await a.account.snapshot()).session!.userId;
    final headAfterA = server.headOf(userId);
    expect(headAfterA, greaterThan(0));
    expect(server.blobs[userId]!.keys, contains(hash));
    final uploadsBefore = server.blobUploadAttempts;

    // B 是本机投影为空的新设备：拉完之后本机每一行都由远端提交表达，一条基线
    // 也不产生，服务端序列长度、附件与推送次数都不变，和 `git clone` 一样。
    final b = await device('a@example.com', deviceId: 'device-b');
    final result = await b.sync.syncNow();
    expect(result.pulledCommits, greaterThanOrEqualTo(1));
    expect(result.pushedCommits, 0);
    expect(result.uploadedAssets, 0);
    expect(result.downloadedAssets, 1);
    expect(
      server.headOf(userId),
      headAfterA,
      reason:
          '新设备首次同步不该上传基线：服务端现在有 ${server.headOf(userId)} 条，'
          '期望 $headAfterA 条',
    );
    expect(server.blobUploadAttempts, uploadsBefore, reason: '拉到的附件不该再传一遍');
    expect(await _memoryContent(b.rig, 'm1'), '带附件的讲义');
    expect(await _materialFileHash(b.rig, 'mat1'), hash);
    final bytesOnB = await b.rig.engine.assets.readBytes(b.rig.raw, hash);
    expect(bytesOnB, bytes);

    // 第二轮同步同样没有可推的东西：拉下来的远端提交不会再传回去。
    final again = await b.sync.syncNow();
    expect(again.pushedCommits, 0);
    expect(server.headOf(userId), headAfterA);
  });

  test('已有本地数据的设备首次同步只上传本机独有的行', () async {
    final a = await device(
      'a@example.com',
      register: true,
      deviceId: 'device-a',
    );
    await _insertMemory(a.rig, 'm1', 'A 先有的记录');
    await a.sync.syncNow(confirmBaseline: true);
    final userId = (await a.account.snapshot()).session!.userId;
    final headAfterA = server.headOf(userId);

    // B 在首次同步之前已经有一条自己的记录，还有一条带附件：两条都是本机独有
    // 的数据；服务端已有的 m1 与 profile 行不进基线。
    final b = await device('a@example.com', deviceId: 'device-b');
    await _insertMemory(b.rig, 'm2', 'B 先有的记录');
    final bytes = [7, 5, 3, 1];
    final hash = AssetStore.hashBytes(bytes);
    await b.rig.db.command((txn) async {
      await b.rig.engine.assets.putBytes(txn, hash, Uint8List.fromList(bytes));
    }, label: '保存附件');
    await _insertMaterialWithFile(b.rig, 'mat-b', hash);
    await expectLater(
      b.sync.syncNow(),
      throwsA(isA<BaselineConfirmationRequired>()),
      reason: '本机有记录、账号还没同步过时仍然要先确认一次',
    );
    expect(server.headOf(userId), headAfterA, reason: '确认之前不向服务端写任何记录');

    final result = await b.sync.syncNow(confirmBaseline: true);
    expect(result.pulledCommits, greaterThanOrEqualTo(1));
    expect(result.pushedCommits, 1);
    expect(result.uploadedAssets, 1);
    expect(server.headOf(userId), headAfterA + 1);
    final baseline = server.commits[userId]!.last;
    expect(baseline['action'], '首次同步基线');
    final changes = baseline['changes']! as List;
    expect(
      [
        for (final change in changes)
          '${(change as Map)['table']}/${change['row_key']}',
      ],
      ['material/mat-b', 'memory/m2'],
      reason: '服务端已有的 m1 与 profile 行不该重复上传：$changes',
    );
    expect(server.blobs[userId]!.keys, contains(hash), reason: '本机独有行的附件要跟着上传');

    // 两边互相拿到对方的记录；B 的第二轮同步没有可推的东西。
    await a.sync.syncNow();
    expect(await _memoryContent(a.rig, 'm2'), 'B 先有的记录');
    expect(await _materialFileHash(a.rig, 'mat-b'), hash);
    expect(await _memoryContent(b.rig, 'm1'), 'A 先有的记录');
    final again = await b.sync.syncNow();
    expect(again.pushedCommits, 0);
    expect(server.headOf(userId), headAfterA + 1);
  });

  test('之后的本机写入按提交推送，另一台设备拉取后看到新记录与附件', () async {
    final a = await device('a@example.com', register: true);
    await _insertMemory(a.rig, 'm1', '喜欢先看例子');
    await a.sync.syncNow(confirmBaseline: true);

    final b = await device('a@example.com');
    await b.sync.syncNow();
    expect((await _memories(b.rig)), hasLength(1));

    final bytes = [9, 8, 7, 6, 5];
    final hash = AssetStore.hashBytes(bytes);
    await a.rig.db.command((txn) async {
      await a.rig.engine.assets.putBytes(txn, hash, Uint8List.fromList(bytes));
    }, label: '保存附件');
    await _insertMaterialWithFile(a.rig, 'mat1', hash);
    final pushed = await a.sync.syncNow();
    expect(pushed.pushedCommits, greaterThanOrEqualTo(1));
    expect(pushed.uploadedAssets, 1);

    final pulled = await b.sync.syncNow();
    expect(pulled.pulledCommits, greaterThanOrEqualTo(1));
    expect(pulled.downloadedAssets, 1);
    expect(await _materialFileHash(b.rig, 'mat1'), hash);
    final bytesOnB = await b.rig.engine.assets.readBytes(b.rig.raw, hash);
    expect(bytesOnB, bytes);
  });

  test('服务端序列被清空之后重新上传基线', () async {
    final a = await device('a@example.com', register: true);
    await _insertMemory(a.rig, 'm1', '喜欢先看例子');
    await a.sync.syncNow(confirmBaseline: true);
    final userId = (await a.account.snapshot()).session!.userId;
    expect(server.headOf(userId), 1);

    await a.account.clearCloudData(password: 'password1');
    await a.sync.clearState();
    await a.sync.syncNow(confirmBaseline: true);
    // 清除云端数据之后服务端位置回到 0，同步重新上传了一份基线。
    expect(server.headOf(userId), 1);
    final last = server.commits[userId]!.last;
    expect(last['action'], '首次同步基线');
  });

  test('换实例重新登录后自动同步先暂停，同步位置只看库里还在不在', () async {
    final a = await device('a@example.com', register: true);
    await _insertMemory(a.rig, 'm1', '喜欢先看例子');
    await a.sync.syncNow(confirmBaseline: true);
    expect((await a.sync.status()).serverHead, isNotNull);
    final positionBefore = await a.rig.raw
        .rawQuery('SELECT position FROM revision_cursor WHERE name = ?', [
          RevisionCursor.syncPushed,
        ])
        .then((rows) => rows.single['position']);

    await a.account.setServerBaseUrl('http://other.test');
    final snapshot = await a.account.login(
      identifier: 'a@example.com',
      password: 'password123',
    );
    expect(snapshot.signedIn, isTrue);
    expect(snapshot.autoSync, isFalse);
    expect(await a.account.syncPreferences.syncState(), isNull);
    final status = await a.sync.status();
    // 游标不再带账号与实例的 scope：本机空间标识只用于名册与诊断，同步位置
    // 只看库里还在不在（ADR-0056 第 9 条）。换实例之后的这一轮因此仍从原位置
    // 继续，不再有“位置属于别的实例就把下一次当基线”的分支。
    expect(
      await a.rig.raw
          .rawQuery('SELECT position FROM revision_cursor WHERE name = ?', [
            RevisionCursor.syncPushed,
          ])
          .then((rows) => rows.single['position']),
      positionBefore,
    );
    expect(status.needsBootstrap, isFalse);
    expect(status.serverHead, isNotNull);
  });

  test('首次基线上传前必须确认，未确认时不向服务端写任何记录', () async {
    final a = await device('a@example.com', register: true);
    await _insertMemory(a.rig, 'm1', '喜欢先看例子');
    final userId = (await a.account.snapshot()).session!.userId;

    await expectLater(
      a.sync.syncNow(),
      throwsA(
        isA<BaselineConfirmationRequired>().having(
          (error) => error.localCommits,
          'localCommits',
          1,
        ),
      ),
    );
    expect(server.headOf(userId), 0);
    final status = await a.sync.status();
    expect(status.baselineNeedsConfirmation, isTrue);
    expect(status.needsBootstrap, isTrue);

    await a.sync.syncNow(confirmBaseline: true);
    expect(server.headOf(userId), 1);
    final after = await a.sync.status();
    expect(after.baselineNeedsConfirmation, isFalse);
    expect(after.serverHead, 1);
  });

  test('账号附件总量超限时停止上传，游标不写回', () async {
    server.storageLimitBytes = 2;
    final a = await device('a@example.com', register: true);
    final first = [1, 2, 3];
    final second = [4, 5, 6];
    final firstHash = AssetStore.hashBytes(first);
    final secondHash = AssetStore.hashBytes(second);
    await a.rig.db.command((txn) async {
      await a.rig.engine.assets.putBytes(
        txn,
        firstHash,
        Uint8List.fromList(first),
      );
      await a.rig.engine.assets.putBytes(
        txn,
        secondHash,
        Uint8List.fromList(second),
      );
    }, label: '保存附件');
    await _insertMaterialWithFile(a.rig, 'mat1', firstHash);
    await _insertMaterialWithFile(a.rig, 'mat2', secondHash);

    await expectLater(
      a.sync.syncNow(confirmBaseline: true),
      throwsA(
        isA<ServerProblem>()
            .having((error) => error.code, 'code', 'storage_full')
            .having(
              (error) => error.userMessage,
              'message',
              contains('云端附件空间已满'),
            ),
      ),
    );
    // 第一个附件超限之后不再尝试后面的附件，也没有写回同步游标。
    expect(server.blobUploadAttempts, 1);
    expect(await a.account.syncPreferences.syncState(), isNull);
  });

  test('上传途中切换实例，进行中的同步结果被丢弃', () async {
    final a = await device('a@example.com', register: true);
    final bytes = [1, 2, 3];
    final hash = AssetStore.hashBytes(bytes);
    await a.rig.db.command((txn) async {
      await a.rig.engine.assets.putBytes(txn, hash, Uint8List.fromList(bytes));
    }, label: '保存附件');
    await _insertMaterialWithFile(a.rig, 'mat1', hash);

    final gate = Completer<void>();
    server.delayBlobUpload = gate.future;
    final pending = a.sync.syncNow(confirmBaseline: true);
    while (server.blobUploadAttempts == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    // 附件已经发到旧实例，但同步还没收尾；这时切走，旧结果不能写回。
    await a.account.setServerBaseUrl('http://other.test');
    gate.complete();

    await expectLater(pending, throwsA(isA<SyncIdentityChanged>()));
    expect(await a.account.syncPreferences.syncState(), isNull);
  });

  test('推送响应缺 seqs 时按失败处理，推送位置不前进且下一轮照常推送', () async {
    final a = await device('a@example.com', register: true);
    await a.sync.syncNow();
    final userId = (await a.account.snapshot()).session!.userId;
    final pushedBefore = await _pushedPosition(a.rig);
    final headBefore = server.headOf(userId);

    await _insertMemory(a.rig, 'm1', '喜欢先看例子');
    server.omitPushSeqs = 1;
    await expectLater(
      a.sync.syncNow(),
      throwsA(
        isA<ServerProblem>().having(
          (error) => error.code,
          'code',
          'invalid_response',
        ),
      ),
      reason: '没有逐条序号时不能认为这批提交已经送达',
    );
    expect(
      await _pushedPosition(a.rig),
      pushedBefore,
      reason: '响应不符合契约时推送位置不前进',
    );
    expect(
      server.headOf(userId),
      headBefore + 1,
      reason: '准备阶段：服务端已经收下这批提交，只是响应缺字段',
    );

    // 下一轮从原推送位置重发；服务端按 uid 去重，不会重复计入。
    final retried = await a.sync.syncNow();
    expect(retried.pushedCommits, greaterThanOrEqualTo(1));
    expect(await _pushedPosition(a.rig), greaterThan(pushedBefore));
    expect(server.headOf(userId), headBefore + 1);
  });

  test('推送填提交的 uid：参数再长也不影响推送，重复推送按 uid 去重', () async {
    final a = await device('a@example.com', register: true);
    await a.sync.syncNow();
    final userId = (await a.account.snapshot()).session!.userId;
    // 首次同步已经上传了本机投影作为基线。
    final baselineHead = server.headOf(userId);

    // 以前按动作参数派生的请求编号（JSON 编码的“动作 + 参数”原文）会把整条
    // 参数写进提交身份，按 UTF-8 可能超过服务端的 64 字节上限。现在提交身份由
    // 界面在动作开始时生成 UUIDv7，参数再长也只影响动作说明与行内容。
    final long = jsonEncode([
      'correct-material-page',
      '01a1f4d1-78ae-7000-befb-f35f122c1838',
      '',
      '方阵的迹为主对角元素之和。',
    ]);
    expect(utf8.encode(long).length, greaterThan(64));
    final uid = newUuidV7();
    final outcome = await a.rig.db.commandOutcome(
      (txn) => insertRow(txn, 'memory', {
        'id': 'm1',
        'kind': 'semantic',
        'content': '长参数的写入：$long',
        'source_kind': 'user',
        'status': 'active',
        'created_at': '2026-11-17 10:00:00',
        'updated_at': '2026-11-17 10:00:00',
      }),
      label: '更正材料页',
      uid: uid,
    );
    final commit = outcome.commit!;
    expect(commit.uid, uid);
    expect(commit.uid, hasLength(36));
    expect(utf8.encode(commit.uid).length, lessThanOrEqualTo(64));

    await a.sync.syncNow();
    expect(server.headOf(userId), baselineHead + 1);
    final pushed = server.commits[userId]!.last;
    expect(pushed['uid'], commit.uid);
    expect(utf8.encode(pushed['uid']! as String).length, lessThanOrEqualTo(64));

    // 服务端已经见过这条 uid：同一条提交再推一次不增加序列长度。
    await a.sync.syncNow();
    expect(server.headOf(userId), baselineHead + 1);
  });

  test('同步位置写进库里的读取位置，偏好文件只留账号与实例', () async {
    final a = await device('a@example.com', register: true);
    await _insertMemory(a.rig, 'm1', '喜欢先看例子');
    await a.sync.syncNow(confirmBaseline: true);
    final userId = (await a.account.snapshot()).session!.userId;

    final rows = await a.rig.raw.rawQuery(
      'SELECT name, position, blocking FROM revision_cursor ORDER BY name',
    );
    final byName = {for (final row in rows) row['name']! as String: row};
    expect(
      byName.keys,
      containsAll([RevisionCursor.syncPushed, RevisionCursor.syncServerHead]),
    );
    // 推送会丢数据：没有推完的位置阻止裁剪与清理历史。
    expect(byName[RevisionCursor.syncPushed]!['blocking'], 1);
    expect(
      byName[RevisionCursor.syncPushed]!['position'],
      await a.rig.engine.headId(a.rig.raw),
    );
    // 服务端位置只登记，不阻塞裁剪。
    expect(byName[RevisionCursor.syncServerHead]!['blocking'], 0);
    expect(
      byName[RevisionCursor.syncServerHead]!['position'],
      server.headOf(userId),
    );
    expect((await a.sync.status()).serverHead, server.headOf(userId));

    // 同步位置不再写进偏好文件，只留账号与实例的标识。
    final file = File(SyncPreferencesStore(filesDir: a.dir.path).path);
    final raw = await file.readAsString();
    expect(raw, isNot(contains('pushed_through')));
    expect(raw, isNot(contains('remote_local_ids')));
    expect(raw, isNot(contains('server_head')));
    final decoded = (jsonDecode(raw) as Map).cast<String, Object?>();
    final state = (decoded['sync_state']! as Map).cast<String, Object?>();
    expect(state['user_id'], userId);
    expect(state['server_origin'], 'http://server.test');
    expect(state['synced_at'], isNotNull);
  });

  test('同步位置不再带 scope：退出登录只解除阻塞，位置保留', () async {
    final a = await device(
      'a@example.com',
      register: true,
      deviceId: 'device-a',
    );
    await _insertMemory(a.rig, 'm1', '喜欢先看例子');
    await a.sync.syncNow(confirmBaseline: true);
    final userId = (await a.account.snapshot()).session!.userId;
    // 本机空间标识仍由 syncScopeFor 给出，服务端名册与诊断用它；游标本身只记
    // 位置，一个库只属于一个账号与实例，不再按 scope 区分（ADR-0056 第 9 条）。
    expect(syncScopeFor(userId, 'http://server.test'), isNotEmpty);

    Future<Map<String, Map<String, Object?>>> cursors() async {
      final rows = await selectRows(a.rig.raw, 'revision_cursor');
      return {for (final row in rows) row['name']! as String: row};
    }

    final before = await cursors();
    expect(
      before[RevisionCursor.syncPushed]!.containsKey('scope'),
      isFalse,
      reason: '游标表没有 scope 列',
    );
    final pushedPosition = before[RevisionCursor.syncPushed]!['position'];
    expect(before[RevisionCursor.syncPushed]!['blocking'], 1);
    expect(before.containsKey(RevisionCursor.syncServerHead), isTrue);

    // 退出登录只把推送位置改成不阻塞：位置留着，重新登录同一账号时从原位置
    // 继续增量同步（同步方案 3.3）。
    await a.account.logout();
    await a.sync.clearState();
    final after = await cursors();
    expect(after[RevisionCursor.syncPushed]!['blocking'], 0);
    expect(after[RevisionCursor.syncPushed]!['position'], pushedPosition);
  });

  test('拉下来的远端提交不会再推回服务端，同步两轮提交数不变', () async {
    final a = await device('a@example.com', register: true);
    await _insertMemory(a.rig, 'm1', '喜欢先看例子');
    await a.sync.syncNow(confirmBaseline: true);
    final userId = (await a.account.snapshot()).session!.userId;

    final b = await device('a@example.com');
    await b.sync.syncNow();
    final afterBootstrap = server.headOf(userId);

    // 设备 A 再写一条并推送；设备 B 拉取时把它应用为一条 remote 提交。
    await _insertMemory(a.rig, 'm2', '晚上效率低');
    await a.sync.syncNow();
    final afterPush = server.headOf(userId);
    expect(afterPush, greaterThan(afterBootstrap));

    final pulled = await b.sync.syncNow();
    expect(pulled.pulledCommits, greaterThanOrEqualTo(1));
    expect(pulled.pushedCommits, 0);
    expect(server.headOf(userId), afterPush);

    // 再同步一轮：本机没有新写入，服务端提交数不变。
    final again = await b.sync.syncNow();
    expect(again.pushedCommits, 0);
    expect(server.headOf(userId), afterPush);
    final kinds = await b.rig.engine.commitsAfter(b.rig.raw, 0);
    expect(
      kinds.where((commit) => commit.isRemote).map((commit) => commit.kind),
      contains(RevisionKind.write),
    );
  });
  test('两台设备改同一行时列出被覆盖的本机修改，保留本机修改写回并推到另一台', () async {
    final a = await device('a@example.com', register: true);
    await _insertMemory(a.rig, 'm1', '喜欢先看例子');
    await a.sync.syncNow(confirmBaseline: true);

    final b = await device('a@example.com');
    await b.sync.syncNow();
    await _updateMemory(b.rig, 'm1', '先看例子再看定义');
    await b.sync.syncNow();

    // A 在本机改过一次、还没有推送，拉取时后到的远端值覆盖了这一次修改。
    await _updateMemory(a.rig, 'm1', '本机偏好：先自己做');
    await a.sync.syncNow();

    final conflicts = await a.rig.revisions.conflicts();
    expect(conflicts, hasLength(1));
    final conflict = conflicts.single;
    expect(conflict.table, 'memory');
    expect(conflict.rowKey, 'm1');
    expect(conflict.column, 'content');
    expect(conflict.reason, RevisionConflict.concurrentUpdate);
    expect(conflict.local['content']!.value, '本机偏好：先自己做');
    expect(conflict.remoteAfter['content']!.value, '先看例子再看定义');
    expect(await _memoryContent(a.rig, 'm1'), '先看例子再看定义');

    final commit = await a.rig.revisions.keepLocal(conflict.id);
    expect(commit, isNotNull);
    expect(commit!.kind, RevisionKind.write);
    expect(commit.action, '保留本机修改');
    expect(await _memoryContent(a.rig, 'm1'), '本机偏好：先自己做');
    expect(await a.rig.revisions.conflicts(), isEmpty);

    // 写回的是一条普通提交，推送之后另一台设备看到的是这个值。
    await a.sync.syncNow();
    await b.sync.syncNow();
    expect(await _memoryContent(b.rig, 'm1'), '本机偏好：先自己做');
  });
  test('拉取之后不把被远端覆盖的本机旧提交推回服务端', () async {
    final a = await device(
      'a@example.com',
      register: true,
      deviceId: 'device-a',
    );
    await _insertMemory(a.rig, 'm1', '喜欢先看例子');
    await a.sync.syncNow(confirmBaseline: true);

    // B 首次同步只拉取、不上传基线；A 再同步一次把两边的服务端位置归一，
    // 后面这一轮只比较两边各自改过的内容。
    final b = await device('a@example.com', deviceId: 'device-b');
    await b.sync.syncNow();
    await a.sync.syncNow();

    await _updateMemory(a.rig, 'm1', '本机偏好：先自己做');
    await _updateMemory(b.rig, 'm1', '先看例子再看定义');
    await b.sync.syncNow();

    // A 在拉取之前也改过这一行：拉取把本机值覆盖成 B 的值，这条本机提交
    // 不能再推回去，否则服务端会被旧值覆盖，两台设备从此不一致。
    await a.sync.syncNow();
    expect(await _memoryContent(a.rig, 'm1'), '先看例子再看定义');
    final conflict = (await a.rig.revisions.conflicts()).singleWhere(
      (item) =>
          item.reason == RevisionConflict.concurrentUpdate &&
          item.column == 'content',
    );
    expect(conflict.local['content']!.value, '本机偏好：先自己做');
    expect(conflict.remoteAfter['content']!.value, '先看例子再看定义');

    // 另一台设备看到的仍是自己的值，说明 A 的旧提交没有被推上去。
    await b.sync.syncNow();
    expect(await _memoryContent(b.rig, 'm1'), '先看例子再看定义');
  });

  test('拉取把被覆盖的格子写进 sync_shadow，推送失败不丢，推完清掉', () async {
    final a = await device(
      'a@example.com',
      register: true,
      deviceId: 'device-a',
    );
    await _insertMemory(a.rig, 'm1', '喜欢先看例子');
    await a.sync.syncNow(confirmBaseline: true);
    final b = await device('a@example.com', deviceId: 'device-b');
    await b.sync.syncNow();
    await a.sync.syncNow();
    final userId = (await a.account.snapshot()).session!.userId;

    await _updateMemory(b.rig, 'm1', '先看例子再看定义');
    await b.sync.syncNow();

    // A 在拉取之前也改过这一行：拉取会把本机值覆盖成 B 的值，这条本机提交的
    // 格子要登记成遮蔽行。另加一条不受覆盖的写入，这一轮才会真的发推送请求。
    await _updateMemory(a.rig, 'm1', '本机偏好：先自己做');
    await _insertMemory(a.rig, 'm2', 'A 新增的一行');
    final headBeforePull = await a.rig.engine.headId(a.rig.raw);
    final headBeforeServer = server.headOf(userId);

    server.pushFailures = 1;
    await expectLater(
      a.sync.syncNow(),
      throwsA(
        isA<ServerProblem>().having(
          (error) => error.code,
          'code',
          'unavailable',
        ),
      ),
      reason: '准备阶段：这一轮应当拉取成功、推送失败',
    );

    // 遮蔽行在应用远端提交的事务里落库，推送失败之后仍然在，`upto_commit` 是
    // 拉取之前的本机 HEAD：编号不大于它的本机提交在这些格子上作废。
    final shadows = await selectRows(a.rig.raw, 'sync_shadow');
    expect(
      [
        for (final row in shadows)
          '${row['table_name']}/${row['row_key']}/${row['column_name']}',
      ],
      containsAll(['memory/m1/content', 'memory/m1/updated_at']),
      reason: '拉取应用远端提交时应当把它写进本机的格子登记下来：$shadows',
    );
    for (final row in shadows) {
      expect(
        row['upto_commit'],
        headBeforePull,
        reason: '遮蔽行的 upto_commit 取应用远端提交之前的本机 HEAD',
      );
    }
    expect(server.headOf(userId), headBeforeServer, reason: '准备阶段：推送失败时序列没有前进');

    // 下一轮同步：被覆盖的格子不再推，只推剩下的那条新增；推送位置越过之后
    // 遮蔽行删掉。
    final next = await a.sync.syncNow();
    expect(next.pushedCommits, 1, reason: '只有不受遮蔽的那条提交需要推送');
    expect(
      await selectRows(a.rig.raw, 'sync_shadow'),
      isEmpty,
      reason: '推送位置越过 upto_commit 之后遮蔽行应当删掉',
    );
    final pushed = server.commits[userId]!.last['changes']! as List;
    expect(
      [for (final change in pushed) (change as Map)['row_key']],
      ['m2'],
      reason: '被遮蔽的 m1 不能再推回服务端，剩下的 m2 照常推',
    );

    await b.sync.syncNow();
    expect(
      await _memoryContent(b.rig, 'm1'),
      '先看例子再看定义',
      reason: '被远端覆盖的旧值不应该在下一轮又被推上去',
    );
    expect(await _memoryContent(b.rig, 'm2'), 'A 新增的一行');
  });

  test('一条提交同时改两行时，被遮蔽的行去掉、剩下的行照常推送', () async {
    final a = await device(
      'a@example.com',
      register: true,
      deviceId: 'device-a',
    );
    await _insertMemory(a.rig, 'm1', '第一条');
    await _insertMemory(a.rig, 'm2', '第二条');
    await a.sync.syncNow(confirmBaseline: true);
    final b = await device('a@example.com', deviceId: 'device-b');
    await b.sync.syncNow();
    await a.sync.syncNow();
    final userId = (await a.account.snapshot()).session!.userId;

    await _updateMemory(b.rig, 'm1', 'B 的新内容');
    await b.sync.syncNow();

    // A 一条提交同时改两行：m1 会被远端提交覆盖，m2 只有本机改过。
    await a.rig.db.command((txn) async {
      await updateRow(
        txn,
        'memory',
        {'content': 'A 改的 m1', 'updated_at': '2026-11-17 10:06:00'},
        where: 'id = ?',
        whereArgs: ['m1'],
      );
      await updateRow(
        txn,
        'memory',
        {'content': 'A 改的 m2', 'updated_at': '2026-11-17 10:06:00'},
        where: 'id = ?',
        whereArgs: ['m2'],
      );
    }, label: '一次改两条记忆');

    await a.sync.syncNow();

    // 推上去的是按格变基之后的剩余部分：只有 m2 那一行，m1 的格子已经被远端
    // 覆盖，不再推。
    final changes = server.commits[userId]!.last['changes']! as List;
    expect(changes, hasLength(1), reason: '一条提交只推剩下的那一行');
    final change = changes.single as Map;
    expect(change['row_key'], 'm2');
    final after = change['after']! as Map;
    expect((after['content']! as Map)['v'], 'A 改的 m2');

    await b.sync.syncNow();
    expect(await _memoryContent(b.rig, 'm2'), 'A 改的 m2');
    expect(await _memoryContent(b.rig, 'm1'), 'B 的新内容');
    expect(await _memoryContent(a.rig, 'm1'), 'B 的新内容');
  });

  test('上传前批量查存在且整轮只读一次本机附件哈希，不逐个发 HEAD', () async {
    final a = await device(
      'a@example.com',
      register: true,
      deviceId: 'device-a',
    );
    final countingAssets = _CountingAssetStore();
    final b = await device(
      'a@example.com',
      deviceId: 'device-b',
      assets: countingAssets,
    );
    await b.sync.syncNow();
    expect(countingAssets.objectHashesCalls, 0);

    // A 上传两份远端附件并同步，B 先拉一次建立同步位置。
    final remoteA = Uint8List.fromList([1, 1, 1]);
    final remoteB = Uint8List.fromList([2, 2, 2]);
    final hashRemoteA = AssetStore.hashBytes(remoteA);
    final hashRemoteB = AssetStore.hashBytes(remoteB);
    await a.rig.db.command((txn) async {
      await a.rig.engine.assets.putBytes(txn, hashRemoteA, remoteA);
      await a.rig.engine.assets.putBytes(txn, hashRemoteB, remoteB);
      await insertRow(txn, 'material', {
        'id': 'mat-ra',
        'title': '远端甲',
        'kind': 'text',
        'source_file_name': 'ra.png',
        'source_file_hash': hashRemoteA,
        'created_at': '2026-11-17 10:00:00',
        'updated_at': '2026-11-17 10:00:00',
      });
      await insertRow(txn, 'material', {
        'id': 'mat-rb',
        'title': '远端乙',
        'kind': 'text',
        'source_file_name': 'rb.png',
        'source_file_hash': hashRemoteB,
        'created_at': '2026-11-17 10:00:00',
        'updated_at': '2026-11-17 10:00:00',
      });
    }, label: 'A 新增两份附件');
    await a.sync.syncNow(confirmBaseline: true);

    // 关闭快照登记以只测量附件上传路径；批量存在查询只在上传前发一次，没有逐个 HEAD。
    server.compact = false;
    server.blobHeadAttempts = 0;
    server.blobExistsRequests = 0;
    server.blobUploadAttempts = 0;
    final userId = (await a.account.snapshot()).session!.userId;
    final b1 = Uint8List.fromList([10, 1]);
    final b2 = Uint8List.fromList([10, 2]);
    final b3 = Uint8List.fromList([10, 3]);
    final h1 = AssetStore.hashBytes(b1);
    final h2 = AssetStore.hashBytes(b2);
    final h3 = AssetStore.hashBytes(b3);
    // 先把 h1 放到服务端已有集合里，验证批量存在查询只上传缺失的 h2 与 h3。
    server.blobs[userId]![h1] = b1;

    await b.rig.db.command((txn) async {
      await b.rig.engine.assets.putBytes(txn, h1, b1);
      await b.rig.engine.assets.putBytes(txn, h2, b2);
      await b.rig.engine.assets.putBytes(txn, h3, b3);
      for (final item in [('m1', h1), ('m2', h2), ('m3', h3)]) {
        await insertRow(txn, 'material', {
          'id': item.$1,
          'title': item.$1,
          'kind': 'text',
          'source_file_name': '${item.$1}.png',
          'source_file_hash': item.$2,
          'created_at': '2026-11-17 10:01:00',
          'updated_at': '2026-11-17 10:01:00',
        });
      }
    }, label: 'B 新增三份附件');

    final result = await b.sync.syncNow();
    expect(result.downloadedAssets, 2);
    expect(result.uploadedAssets, 2);
    expect(server.blobHeadAttempts, 0);
    expect(server.blobExistsRequests, 1);
    expect(server.blobUploadAttempts, 2);
    // 同一轮同步先后经过拉取下载与推送上传，objectHashes 只读了一次。
    expect(countingAssets.objectHashesCalls, 1);
  });

  test('下载附件按 8 张分批落库，第 9 张失败时前 8 张保留且重同步不重下', () async {
    final a = await device(
      'a@example.com',
      register: true,
      deviceId: 'device-a',
    );
    await a.rig.db.command((txn) async {
      for (var i = 0; i < 10; i++) {
        final bytes = Uint8List.fromList([42, i]);
        final hash = AssetStore.hashBytes(bytes);
        await a.rig.engine.assets.putBytes(txn, hash, bytes);
        await insertRow(txn, 'material', {
          'id': 'mat-${i.toString().padLeft(2, '0')}',
          'title': '材料 $i',
          'kind': 'text',
          'source_file_name': 'p$i.png',
          'source_file_hash': hash,
          'created_at': '2026-11-17 10:00:00',
          'updated_at': '2026-11-17 10:00:00',
        });
      }
    }, label: '保存十份附件');
    await a.sync.syncNow(confirmBaseline: true);

    final b = await device('a@example.com', deviceId: 'device-b');
    server.blobDownloadAttempts = 0;
    server.failBlobDownloadOnAttempt = 9;
    await expectLater(
      b.sync.syncNow(),
      throwsA(
        isA<ServerProblem>().having((e) => e.code, 'code', 'unavailable'),
      ),
    );
    // 前 8 张已成批落库，第 9 张失败后重同步只拉剩下的 2 张。
    expect(await b.rig.engine.assets.objectHashes(b.rig.raw), hasLength(8));

    final retry = await b.sync.syncNow();
    expect(retry.downloadedAssets, 2);
    expect(await b.rig.engine.assets.objectHashes(b.rig.raw), hasLength(10));
    expect(server.blobDownloadAttempts, 11);
  });

  test('拉取时服务端已经回收附件，去掉引用照常应用并留下诊断', () async {
    final a = await device(
      'a@example.com',
      register: true,
      deviceId: 'device-a',
    );
    final bytes = Uint8List.fromList([9, 9, 9]);
    final hash = AssetStore.hashBytes(bytes);
    await a.rig.db.command((txn) async {
      await a.rig.engine.assets.putBytes(txn, hash, bytes);
      await insertRow(txn, 'material', {
        'id': 'mat-gone',
        'title': '附件已经被回收的材料',
        'kind': 'text',
        'source_file_name': 'gone.png',
        'source_file_hash': hash,
        'created_at': '2026-11-17 10:00:00',
        'updated_at': '2026-11-17 10:00:00',
      });
    }, label: '保存带附件的材料');
    await a.sync.syncNow(confirmBaseline: true);

    // 服务端回收这份附件之后，另一台设备拉取同一条提交只能拿到 404。同步不再整批
    // 失败：材料行照常落库，文件名与文件哈希成对置空，诊断留下一条。
    final userId = (await a.account.snapshot()).session!.userId;
    server.blobs[userId]!.remove(hash);
    final failures = <String>[];
    final b = await device(
      'a@example.com',
      deviceId: 'device-b',
      recordFailure: (error, stack, {required kind}) => failures.add(kind),
    );
    final result = await b.sync.syncNow();
    expect(result.pulledCommits, greaterThanOrEqualTo(1));
    final rows = await selectRows(
      b.rig.raw,
      'material',
      columns: ['title', 'source_file_name', 'source_file_hash'],
      where: 'id = ?',
      whereArgs: ['mat-gone'],
    );
    expect(rows, hasLength(1), reason: '材料行本身仍要应用');
    expect(rows.single['title'], '附件已经被回收的材料');
    expect(rows.single['source_file_name'], isNull);
    expect(rows.single['source_file_hash'], isNull);
    expect(failures, contains('cloud_sync_asset_missing'));
    // 缺失的附件不落库，业务行因此没有指向一个不存在的对象。
    expect(
      await b.rig.engine.assets.objectHashes(b.rig.raw),
      isNot(contains(hash)),
    );
  });

  test('下载附件超过 4 MiB 时提前成批落库，中途失败保留已写批次', () async {
    final a = await device(
      'a@example.com',
      register: true,
      deviceId: 'device-a',
    );
    await a.rig.db.command((txn) async {
      for (var i = 0; i < 3; i++) {
        final bytes = Uint8List(3 << 20);
        bytes[0] = i + 1;
        final hash = AssetStore.hashBytes(bytes);
        await a.rig.engine.assets.putBytes(txn, hash, bytes);
        await insertRow(txn, 'material', {
          'id': 'big-$i',
          'title': '大图 $i',
          'kind': 'text',
          'source_file_name': 'big$i.png',
          'source_file_hash': hash,
          'created_at': '2026-11-17 10:00:00',
          'updated_at': '2026-11-17 10:00:00',
        });
      }
    }, label: '保存三份大图');
    await a.sync.syncNow(confirmBaseline: true);

    final b = await device('a@example.com', deviceId: 'device-b');
    server.blobDownloadAttempts = 0;
    server.failBlobDownloadOnAttempt = 3;
    await expectLater(
      b.sync.syncNow(),
      throwsA(
        isA<ServerProblem>().having((e) => e.code, 'code', 'unavailable'),
      ),
    );
    // 第 1 份 3 MiB、第 2 份 3 MiB 合计超过 4 MiB，第 2 份到来时第 1 份先落库；
    // 第 3 份失败后本机已保留第 1 份，重同步只拉剩下的 2 份。
    expect(await b.rig.engine.assets.objectHashes(b.rig.raw), hasLength(1));

    final retry = await b.sync.syncNow();
    expect(retry.downloadedAssets, 2);
    expect(await b.rig.engine.assets.objectHashes(b.rig.raw), hasLength(3));
    expect(server.blobDownloadAttempts, 5);
  });

  test('云端序列属于旧同步协议版本时阻断并提示重基线，重建后代次推进并恢复同步', () async {
    final a = await device(
      'rebaseline@example.com',
      register: true,
      deviceId: 'device-a',
    );
    await a.rig.db.command((txn) async {
      await insertRow(txn, 'learning_goal', {
        'id': 'goal-old-proto',
        'title': '保留本地学习目标',
        'status': 'active',
        'created_at': '2026-11-17 10:00:00',
        'updated_at': '2026-11-17 10:00:00',
      });
    }, label: '写入目标');
    final userId = server.userIdOf('rebaseline@example.com');
    server.logProtocolVersions[userId] = 34;

    await expectLater(
      a.sync.syncNow(confirmBaseline: true),
      throwsA(
        isA<SyncLogRebaselineRequired>()
            .having((e) => e.cloudVersion, 'cloudVersion', 34)
            .having(
              (e) => e.clientVersion,
              'clientVersion',
              zhixinSyncProtocolVersion,
            ),
      ),
    );
    expect(
      (await a.sync.status()).protocolRebaseline,
      isTrue,
      reason: '旧协议要记成待重建，账号页才会显示重建入口',
    );

    final rebuilt = await a.sync.rebuildCloudFromLocal(password: 'password123');
    expect(rebuilt.pushedCommits, greaterThan(0));
    expect(server.logProtocolVersions[userId], zhixinSyncProtocolVersion);
    expect(server.logGenerations[userId], 1);
    expect((await a.sync.status()).protocolRebaseline, isFalse);
  });

  test('其他设备重置云端导致 generation 前进时即使 head 未变小也遗忘旧游标重新对齐', () async {
    final a = await device(
      'gen@example.com',
      register: true,
      deviceId: 'device-a',
    );
    await a.rig.db.command((txn) async {
      await insertRow(txn, 'learning_goal', {
        'id': 'goal-a',
        'title': '设备A目标',
        'status': 'active',
        'created_at': '2026-11-17 10:00:00',
        'updated_at': '2026-11-17 10:00:00',
      });
    }, label: '设备A写入');
    await a.sync.syncNow(confirmBaseline: true);

    final b = await device('gen@example.com', deviceId: 'device-b');
    await b.sync.syncNow();
    await b.rig.db.command((txn) async {
      await insertRow(txn, 'learning_goal', {
        'id': 'goal-b',
        'title': '设备B重置后新目标',
        'status': 'active',
        'created_at': '2026-11-17 10:05:00',
        'updated_at': '2026-11-17 10:05:00',
      });
    }, label: '设备B新写');
    await b.sync.rebuildCloudFromLocal(password: 'password123');

    final userId = server.userIdOf('gen@example.com');
    expect(server.logGenerations[userId], 1);
    expect(server.headOf(userId), greaterThanOrEqualTo(1));

    await a.sync.syncNow();
    final goalsOnA = await selectRows(a.rig.raw, 'learning_goal');
    expect(
      goalsOnA.map((row) => row['id']),
      unorderedEquals(['goal-a', 'goal-b']),
    );
    expect((await a.sync.syncPreferences.syncState())?.logGeneration, 1);
  });

  test('同步追平后通过快照或 /v1/sync/assets 上报本机当前引用的附件哈希清单', () async {
    server.compact = false;
    final a = await device(
      'assets@example.com',
      register: true,
      deviceId: 'device-a',
    );
    final bytes = Uint8List.fromList([11, 22, 33, 44]);
    final hash = AssetStore.hashBytes(bytes);
    await a.rig.db.command((txn) async {
      await a.rig.engine.assets.putBytes(txn, hash, bytes);
      await insertRow(txn, 'material', {
        'id': 'mat-asset-1',
        'title': '带原文件材料',
        'kind': 'text',
        'source_file_name': 'doc.bin',
        'source_file_hash': hash,
        'created_at': '2026-11-17 10:00:00',
        'updated_at': '2026-11-17 10:00:00',
      });
    }, label: '保存附件材料');

    await a.sync.syncNow(confirmBaseline: true);
    final userId = server.userIdOf('assets@example.com');
    expect(server.assetManifestSyncs, 1);
    expect(server.assetManifests[userId], {hash});

    // 删除材料并清理历史后同步，新的清单不再包含已失活的附件哈希。
    await a.rig.db.command((txn) async {
      await deleteRows(
        txn,
        'material',
        where: 'id = ?',
        whereArgs: ['mat-asset-1'],
      );
    }, label: '删除材料');
    await a.sync.syncNow();
    await a.rig.revisions.clearHistory();
    await a.sync.syncNow();
    expect(server.assetManifestSyncs, greaterThanOrEqualTo(2));
    expect(server.assetManifests[userId], isEmpty);
  });

  test('换空间把库关掉之后，排同步不再抛出未捕获的异常', () async {
    // 换空间先关掉这一份装配的库，再打开新目录；启动装配结尾排的那次同步检查
    // 可能正在读同步位置，读到已经关掉的库不能变成一个没人接的异常。
    final failures = <String>[];
    final rig = await openTestRig(clock: _fixedClock, gate: _ClosedGate());
    final device = await openSyncDevice(
      server,
      rig: rig,
      email: 'closing@example.com',
      register: true,
      deviceId: 'device-closing',
      clock: TestClock(),
      recordFailure: (error, stack, {required kind}) => failures.add(kind),
    );
    addTearDown(device.close);
    // 换服务地址会把自动同步先停掉；用例要先打开，才走得到读同步位置这一步。
    await device.account.setAutoSync(true);

    final snapshot = await device.account.snapshot();
    expect(snapshot.signedIn, isTrue);
    expect(snapshot.autoSync, isTrue);
    await expectLater(device.sync.schedule(), completes);
    expect(failures, ['sync_schedule'], reason: '读同步位置失败要留在本机诊断里');
  });

  test('整批重放时响应序号不大于 base，服务端位置保持不变且下一轮拉到其他设备的提交', () async {
    final a = await device(
      'replay-pos@example.com',
      register: true,
      deviceId: 'device-a',
    );
    await a.sync.syncNow();
    final b = await device('replay-pos@example.com', deviceId: 'device-b');
    await b.sync.syncNow();
    final userId = server.userIdOf('replay-pos@example.com');

    await _insertMemory(a.rig, 'm1', '设备 A 的记忆');
    server.omitPushSeqs = 1;
    await expectLater(
      a.sync.syncNow(),
      throwsA(
        isA<ServerProblem>().having(
          (error) => error.code,
          'code',
          'invalid_response',
        ),
      ),
    );
    expect(server.headOf(userId), 1);

    // A 拉完自己的 m1 并准备重发之前，设备 B 并发推了 m2（seq 2）；
    // 服务端对整批重放回 {head: 2, seqs: [1]}，A 看到 1 <= base(1) 不能跳到 2。
    server.onPush = () async {
      server.onPush = null;
      await _insertMemory(b.rig, 'm2', '设备 B 的并发记忆');
      await b.sync.syncNow();
    };
    await a.sync.syncNow();

    expect(server.headOf(userId), 2);
    expect(
      (await a.sync.status()).serverHead,
      1,
      reason: '整批重放的序号不大于 base，服务端位置不能跳过设备 B 的提交',
    );
    expect((await _memories(a.rig)).map((row) => row['id']), ['m1']);

    await a.sync.syncNow();
    expect((await a.sync.status()).serverHead, 2);
    expect((await _memories(a.rig)).map((row) => row['id']), ['m1', 'm2']);
  });

  test('推送遇 409 冲突时先拉取远端新提交再重试推送，不跳过远端变更', () async {
    final a = await device(
      'conflict-pull@example.com',
      register: true,
      deviceId: 'device-a',
    );
    await a.sync.syncNow();
    final b = await device('conflict-pull@example.com', deviceId: 'device-b');
    await b.sync.syncNow();
    final userId = server.userIdOf('conflict-pull@example.com');

    await _insertMemory(a.rig, 'm1', '设备 A 的新记忆');
    server.onPush = () async {
      server.onPush = null;
      await _insertMemory(b.rig, 'm2', '设备 B 的新记忆');
      await b.sync.syncNow();
    };

    await a.sync.syncNow();
    expect(server.headOf(userId), 2);
    expect((await a.sync.status()).serverHead, 2);
    expect((await _memories(a.rig)).map((row) => row['id']), ['m1', 'm2']);

    await b.sync.syncNow();
    expect((await _memories(b.rig)).map((row) => row['id']), ['m1', 'm2']);
  });
}
