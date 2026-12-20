import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/application/service_runtime.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/application/active_report_service.dart';
import 'package:zhixin/application/embedding_client.dart';
import 'package:zhixin/application/feedback_service.dart';
import 'package:zhixin/application/search_index_service.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/application/update_check_service.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/data/cloud/telemetry_store.dart';
import 'package:zhixin/data/db/drift/drift_raw.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/data/diagnostics/crash_log.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/rules/embedding.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/domain/rules/time_policy.dart';
import 'package:drift/native.dart';

import '../support/direct_vector_store.dart';
import '../support/fake_server.dart';
import '../support/memory_vector_index.dart';

class _RecordingClient extends http.BaseClient {
  _RecordingClient(this._inner);

  final http.Client _inner;
  List<String> pageHashes = [];
  final emptyPages = <int>{};
  final List<Map<String, Object?>> parseRequests = [];
  bool loseReceipt = false;
  bool losePush = false;
  final List<String> paths = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    paths.add('${request.method} ${request.url.path}');
    if (request.url.path.endsWith('/pdf/parse')) {
      expect(request.headers['X-Zhixin-PDF-Reuse'], '1');
      final body = request is http.Request
          ? (jsonDecode(request.body) as Map).cast<String, Object?>()
          : const <String, Object?>{};
      parseRequests.add(body);
      final from = (body['page_from'] as num?)?.toInt() ?? 1;
      final to = (body['page_to'] as num?)?.toInt() ?? from;
      return http.StreamedResponse(
        Stream.value(
          utf8.encode(
            jsonEncode({
              'cost_points': emptyPages.contains(from) ? 0 : 3,
              'pages': [
                for (var page = from; page <= to; page++)
                  if (!emptyPages.contains(page))
                    {
                      'page_no': page,
                      'content': '精细正文第 $page 页',
                      if (page - from < pageHashes.length)
                        'image_hash': pageHashes[page - from],
                    },
              ],
            }),
          ),
        ),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    final response = await _inner.send(request);
    if (loseReceipt && request.url.path == '/v2/sync/rebaseline') {
      await response.stream.drain<void>();
      throw http.ClientException('lost response');
    }
    if (losePush && request.url.path == '/v2/sync/push') {
      losePush = false;
      await response.stream.drain<void>();
      throw http.ClientException('lost response');
    }
    return response;
  }

  @override
  void close() => _inner.close();
}

/// 第一次写精细解析结果时模拟本机写入失败，用来看已计费回执是否能在重试时复用。
class _FlakyMaterialRepository extends MaterialRepository {
  // 父构造函数的参数是私有位置参数，不能在这里用 super parameter 转发。
  // ignore: use_super_parameters
  _FlakyMaterialRepository(
    RawDatabase database, {
    AssetStore? assets,
    Clock? clock,
  }) : super(database, assets: assets, clock: clock ?? systemClock);

  bool failNextWrite = true;

  @override
  Future<void> replacePageContent({
    required String pageId,
    required String content,
    String? label,
    String? imageHash,
    bool updateImage = false,
    WriteTransaction? transaction,
  }) {
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('simulated local write failure');
    }
    return super.replacePageContent(
      pageId: pageId,
      content: content,
      label: label,
      imageHash: imageHash,
      updateImage: updateImage,
      transaction: transaction,
    );
  }
}

void main() {
  late FakeServer server;
  late _RecordingClient recording;
  late Directory dir;

  setUp(() async {
    server = FakeServer();
    recording = _RecordingClient(server.client);
    dir = await Directory.systemTemp.createTemp('zhixin_consent_services_');
  });

  tearDown(() async {
    recording.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  for (final changed in [false, true]) {
    test('重建响应丢失时逐页核验且不重发，云端内容变化 $changed', () async {
      final account = AccountService(
        store: AccountStore(MemorySecretStore()),
        devicePreferences: DevicePreferencesStore(filesDir: dir.path),
        syncPreferences: SyncPreferencesStore(filesDir: dir.path),
        clientFactory: (baseUrl) =>
            ServerClient(baseUrl: baseUrl, httpClient: recording),
      );
      addTearDown(account.dispose);
      await account.setServerBaseUrl('http://server.test');
      final user = await account.register(
        identifier: 'assets@example.com',
        password: 'password123',
        code: '123456',
      );
      final id = user.session!.userId;
      final db = DriftRawDatabase(AppDatabase(NativeDatabase.memory()));
      addTearDown(db.close);
      final assets = AssetStore(filesDir: dir.path);
      final sync = SyncService(
        account: account,
        database: db,
        assets: assets,
        cache: AttachmentCache(filesDir: () => dir.path),
        clock: systemClock,
        recordFailure: (_, _, {required kind}) {},
      );
      addTearDown(sync.close);

      await sync.repo.markRestored();
      await WriteTransactions(db).run((txn) async {
        for (final key in ['a', 'b']) {
          await txn.insertValues('learning_goal', {'id': key, 'title': key});
        }
      });
      recording.loseReceipt = true;
      server.pullPageSize = 1;
      if (changed) {
        server.onPull = () async {
          (server.v2Rows[id]!['learning_goal|b']!['payload'] as Map)['title'] =
              'other';
        };
      }
      final run = sync.confirmRestore(await sync.prepareRebaseline());
      if (changed) {
        await expectLater(run, throwsStateError);
        expect((await sync.repo.cursor()).generation, 0);
        expect(await sync.repo.pendingCount(), 2);
      } else {
        await run;
        expect(await sync.repo.cursor(), (generation: 2, lastSeq: 2));
        expect(await sync.repo.pendingCount(), 0);
      }
      expect(await sync.repo.needsRebaseline(), changed);
      expect(
        recording.paths.where((p) => p.endsWith('/rebaseline')),
        hasLength(1),
      );
      expect(recording.paths.where((p) => p.endsWith('/pull')), hasLength(2));
    });
  }

  test('旧库没有待推记录时仍要求首次确认，云端已有行时禁止重放', () async {
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: recording),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    final user = await account.register(
      identifier: 'assets@example.com',
      password: 'password123',
      code: '123456',
    );
    final id = user.session!.userId;
    final db = DriftRawDatabase(AppDatabase(NativeDatabase.memory()));
    addTearDown(db.close);
    final assets = AssetStore(filesDir: dir.path);
    final sync = SyncService(
      account: account,
      database: db,
      assets: assets,
      cache: AttachmentCache(filesDir: () => dir.path),
      clock: systemClock,
      recordFailure: (_, _, {required kind}) {},
    );
    addTearDown(sync.close);

    await WriteTransactions(db).run(
      (txn) => txn.insertValues('learning_goal', {'id': 'old', 'title': '存量'}),
    );
    await db.execute('DELETE FROM sync_outbox');
    expect((await sync.status()).baselineNeedsConfirmation, isTrue);
    await expectLater(sync.syncNow(), throwsStateError);
    server.v2Heads[id] = 1;
    await expectLater(
      sync.syncNow(confirmBaseline: true),
      throwsA(isA<SyncGenerationChanged>()),
    );
    expect(recording.paths.where((p) => p.endsWith('/push')), isEmpty);
    server.v2Heads[id] = 0;
    await sync.syncNow(confirmBaseline: true);
    expect(server.v2Rows[id]!.keys, contains('learning_goal|old'));
    expect(await sync.repo.pendingCount(), 0);
  });

  test('首次同步回执丢失后重启仍继续上传，不改方向接收云端', () async {
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: recording),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    final user = await account.register(
      identifier: 'assets@example.com',
      password: 'password123',
      code: '123456',
    );
    final id = user.session!.userId;
    final db = DriftRawDatabase(AppDatabase(NativeDatabase.memory()));
    addTearDown(db.close);
    final assets = AssetStore(filesDir: dir.path);
    SyncService openSync() => SyncService(
      account: account,
      database: db,
      assets: assets,
      cache: AttachmentCache(filesDir: () => dir.path),
      clock: systemClock,
      recordFailure: (_, _, {required kind}) {},
    );
    final sync = openSync();
    addTearDown(sync.close);

    await WriteTransactions(db).run((txn) async {
      for (final key in ['a', 'b']) {
        await txn.insertValues('learning_goal', {'id': key, 'title': key});
      }
    });
    recording.losePush = true;
    await expectLater(sync.syncNow(confirmBaseline: true), throwsA(anything));
    expect(server.v2Heads[id], greaterThan(0));

    final restarted = openSync();
    addTearDown(restarted.close);
    final status = await restarted.status();
    expect(status.baselineNeedsConfirmation, isTrue);
    expect(status.firstPushInterrupted, isTrue);

    await restarted.syncNow(confirmBaseline: true);
    final cursor = await restarted.repo.cursor();
    expect(cursor.generation, 1);
    expect(await restarted.repo.pendingCount(), 0);
    expect(await restarted.repo.rowPayload('learning_goal', 'a'), isNotNull);
    expect(await restarted.repo.rowPayload('learning_goal', 'b'), isNotNull);
    expect(recording.paths.where((p) => p.endsWith('/rebaseline')), isEmpty);
    expect((await restarted.status()).firstPushInterrupted, isFalse);
  });

  test('页范围取消后重建服务只续取未完成页', () async {
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: recording),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    final user = await account.register(
      identifier: 'assets@example.com',
      password: 'password123',
      code: '123456',
    );
    final id = user.session!.userId;
    final db = DriftRawDatabase(AppDatabase(NativeDatabase.memory()));
    addTearDown(db.close);
    final assets = AssetStore(filesDir: dir.path);
    final repository = MaterialRepository(db, assets: assets);
    final bytes = Uint8List.fromList([3, 4, 5]);
    final hash = AssetStore.hashBytes(bytes);
    final materialId = await repository.createWithPages(
      title: 'PDF',
      kind: MaterialSourceKind.pdf,
      sourceRef: 'doc.pdf',
      totalPages: 2,
      pages: const [
        (
          pageNo: 1,
          content: '第一页轻量正文',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
        (
          pageNo: 2,
          content: '第二页轻量正文',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
      sourceFile: (name: 'doc.pdf', hash: hash, bytes: bytes),
    );
    MaterialService openService() => MaterialService(
      materials: repository,
      transactions: WriteTransactions(db),
      assets: assets,
      account: account,
      receipts: ActionReceiptRepository(db),
      runtime: ServiceRuntime(
        policySource: () => TimePolicy(clock: systemClock),
        filesDirSource: () => dir.path,
      ),
    );
    server.blobs[id] = <String, Uint8List>{};
    final job = await openService().pdfJob(materialId);
    final subscription = job.changes.listen((_) {
      if (job.completed == 1 && job.running && !job.cancelling) job.cancel();
    });
    addTearDown(subscription.cancel);
    await job.run(1, 2);
    expect(job.pending, isTrue);
    expect(job.completed, 1);
    final restored = await openService().pdfJob(materialId);
    expect(restored.completed, 1);
    await restored.run(1, 2);
    expect(restored.pending, isFalse);
    expect(restored.cost, 6);
    expect(recording.parseRequests.map((r) => r['page_from']), [1, 2]);
    expect((await repository.page(materialId, 2))!.content, '精细正文第 2 页');

    // 新一轮的首个请求没有正文，后续页仍能完成。再次续取只请求缺页。
    recording.emptyPages.add(1);
    await restored.run(1, 2);
    expect(restored.pending, isTrue);
    expect(restored.completed, 1);
    expect(restored.cost, 3);
    expect((await repository.page(materialId, 1))!.content, '精细正文第 1 页');
    recording.emptyPages.clear();
    await restored.run(1, 2);
    expect(restored.completed, 2);
    expect(restored.cost, 6);
    expect(recording.parseRequests.map((r) => r['page_from']), [1, 2, 1, 2, 1]);
    await expectLater(restored.run(2, 1), throwsA(isA<UserFailure>()));
    await expectLater(restored.run(1, 3), throwsA(isA<UserFailure>()));
  });

  test('精细解析只替换请求的一页，页图下载失败仍保存已计费正文', () async {
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: recording),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    final user = await account.register(
      identifier: 'assets@example.com',
      password: 'password123',
      code: '123456',
    );
    final id = user.session!.userId;
    final db = DriftRawDatabase(AppDatabase(NativeDatabase.memory()));
    addTearDown(db.close);
    final assets = AssetStore(filesDir: dir.path);
    final repository = MaterialRepository(db, assets: assets);
    final bytes = Uint8List.fromList([3, 4, 5]);
    final hash = AssetStore.hashBytes(bytes);
    final materialId = await repository.createWithPages(
      title: 'PDF',
      kind: MaterialSourceKind.pdf,
      sourceRef: 'doc.pdf',
      totalPages: 2,
      pages: const [
        (
          pageNo: 1,
          content: '第一页轻量正文',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
        (
          pageNo: 2,
          content: '第二页轻量正文',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
      sourceFile: (name: 'doc.pdf', hash: hash, bytes: bytes),
    );
    final service = MaterialService(
      materials: repository,
      transactions: WriteTransactions(db),
      assets: assets,
      account: account,
      receipts: ActionReceiptRepository(db),
      runtime: ServiceRuntime(
        policySource: () => TimePolicy(clock: systemClock),
        filesDirSource: () => dir.path,
      ),
    );
    final imageHash = AssetStore.hashBytes(Uint8List.fromList([1]));
    recording.pageHashes = [imageHash];
    server.blobs[id] = <String, Uint8List>{};

    final result = await service.refinePdfPage(
      materialId: materialId,
      pageNo: 2,
      expectedEpoch: 0,
    );

    expect(result.costPoints, 3);
    expect(result.page.content, '精细正文第 2 页');
    expect(result.receiptId, isNotNull);
    expect(recording.parseRequests.single, {
      'sha256': hash,
      'page_from': 2,
      'page_to': 2,
    });
    expect(
      recording.paths.where((p) => p.endsWith('/pdf/parse')),
      hasLength(1),
    );
    expect(recording.paths.where((p) => p.endsWith('/$hash')), hasLength(1));
    expect(
      recording.paths.where((p) => p.endsWith('/$imageHash')),
      hasLength(1),
    );
    expect((await repository.page(materialId, 1))!.content, '第一页轻量正文');
    expect((await repository.page(materialId, 2))!.content, '精细正文第 2 页');
  });

  test('精细解析本机写入失败后重试复用已计费回执，不再次调用解析接口', () async {
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: recording),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    final user = await account.register(
      identifier: 'assets@example.com',
      password: 'password123',
      code: '123456',
    );
    final id = user.session!.userId;
    final db = DriftRawDatabase(AppDatabase(NativeDatabase.memory()));
    addTearDown(db.close);
    final assets = AssetStore(filesDir: dir.path);
    final repository = _FlakyMaterialRepository(db, assets: assets);
    final bytes = Uint8List.fromList([3, 4, 5]);
    final hash = AssetStore.hashBytes(bytes);
    final materialId = await repository.createWithPages(
      title: 'PDF',
      kind: MaterialSourceKind.pdf,
      sourceRef: 'doc.pdf',
      totalPages: 1,
      pages: const [
        (
          pageNo: 1,
          content: '轻量正文',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
      sourceFile: (name: 'doc.pdf', hash: hash, bytes: bytes),
    );
    MaterialService openService() => MaterialService(
      materials: repository,
      transactions: WriteTransactions(db),
      assets: assets,
      account: account,
      runtime: ServiceRuntime(
        policySource: () => TimePolicy(clock: systemClock),
        filesDirSource: () => dir.path,
      ),
    );
    server.blobs[id] = <String, Uint8List>{};

    await expectLater(
      openService().refinePdfPage(
        materialId: materialId,
        pageNo: 1,
        expectedEpoch: 0,
      ),
      throwsA(isA<StateError>()),
    );
    expect((await repository.page(materialId, 1))!.content, '轻量正文');
    expect(
      recording.paths.where((p) => p.endsWith('/pdf/parse')),
      hasLength(1),
    );

    final result = await openService().refinePdfPage(
      materialId: materialId,
      pageNo: 1,
      expectedEpoch: 0,
    );
    expect(result.page.content, '精细正文第 1 页');
    expect(result.costPoints, 3);
    expect(
      recording.paths.where((p) => p.endsWith('/pdf/parse')),
      hasLength(1),
    );
  });

  test('附件校验失败时保留游标和旧库，重试成功后才提交材料', () async {
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: recording),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    final user = await account.register(
      identifier: 'assets@example.com',
      password: 'password123',
      code: '123456',
    );
    final id = user.session!.userId;
    final db = DriftRawDatabase(AppDatabase(NativeDatabase.memory()));
    addTearDown(db.close);
    final assets = AssetStore(filesDir: dir.path);
    final sync = SyncService(
      account: account,
      database: db,
      assets: assets,
      cache: AttachmentCache(filesDir: () => dir.path),
      clock: systemClock,
      recordFailure: (_, _, {required kind}) {},
    );
    addTearDown(sync.close);
    final bytes = Uint8List.fromList([1, 2, 3]);
    final hash = AssetStore.hashBytes(bytes);
    const stamp = '2026-12-15T00:00:00.000Z';
    server.v2Heads[id] = 1;
    server.v2Rows[id] = {
      'material|doc': {
        'table_name': 'material',
        'row_id': 'doc',
        'updated_at': stamp,
        'server_seq': 1,
        'payload': {
          'id': 'doc',
          'goal_id': null,
          'title': '教材',
          'source_kind': 'pdf',
          'source_file_name': 'test.pdf',
          'source_file_hash': hash,
          'last_read_page': 1,
          'total_pages': 1,
          'outline_json': null,
          'parse_status': 'ready',
          'created_at': stamp,
          'updated_at': stamp,
          'deleted_at': null,
        },
      },
    };
    server.blobs[id] = {
      hash: Uint8List.fromList([9]),
    };
    await expectLater(sync.syncNow(), throwsFormatException);
    expect((await sync.repo.cursor()).lastSeq, 0);
    expect(await sync.repo.rowPayload('material', 'doc'), isNull);
    server.blobs[id]![hash] = bytes;
    await sync.syncNow();
    expect((await sync.repo.cursor()).lastSeq, 1);
    expect(await assets.verify(db, hash), isTrue);
    expect(
      (await sync.repo.rowPayload('material', 'doc'))!['source_file_hash'],
      hash,
    );
  });

  test(
    '未同意须知时 AccountService、SyncService 与 ActiveReportService 不发请求，同意后恢复一次',
    () async {
      var allowed = true;
      final store = AccountStore(MemorySecretStore());
      final devicePrefs = DevicePreferencesStore(filesDir: dir.path);
      final syncPrefs = SyncPreferencesStore(filesDir: dir.path);
      final account = AccountService(
        store: store,
        devicePreferences: devicePrefs,
        syncPreferences: syncPrefs,
        networkAllowed: () => allowed,
        clientFactory: (baseUrl) =>
            ServerClient(baseUrl: baseUrl, httpClient: recording),
      );
      addTearDown(account.dispose);

      await account.setServerBaseUrl('http://server.test');
      await account.register(
        identifier: 'consent-test@example.com',
        password: 'password123',
        code: '123456',
      );
      await account.setAutoSync(true);

      final rawDb = DriftRawDatabase(AppDatabase(NativeDatabase.memory()));
      addTearDown(rawDb.close);
      final assets = AssetStore(filesDir: dir.path);
      final cache = AttachmentCache(filesDir: () => dir.path);
      final sync = SyncService(
        account: account,
        database: rawDb,
        assets: assets,
        cache: cache,
        clock: systemClock,
        recordFailure: (_, _, {required kind}) {},
        networkAllowed: () => allowed,
      );
      addTearDown(sync.close);

      // 首次同步先建立云端基线（generation = 1），之后切回未同意状态。
      await sync.syncNow(confirmBaseline: true);
      recording.paths.clear();

      allowed = false;

      // 1. 离线写入并调度自动同步：定时到期也不应发任何同步请求。
      final tx = WriteTransactions(rawDb);
      await tx.run(
        (t) => t.insertValues('learning_goal', {
          'id': 'goal-offline-1',
          'title': '未同意条款前写入的目标',
        }),
      );
      await sync.schedule(delay: const Duration(milliseconds: 20));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(recording.paths, isEmpty, reason: '未同意条款时 schedule 不应触发任何请求');

      // 2. 主动同步、刷新资料、额度查询与托管端点均被拦截且不发请求。
      await expectLater(sync.syncNow(), throwsA(isA<SyncNetworkDisabled>()));
      final refreshed = await account.refreshAccount();
      expect(refreshed.signedIn, isTrue);
      await expectLater(
        account.quota(),
        throwsA(isA<AccountConfigException>()),
      );
      expect(await account.authorizeModelConfig(const LlmConfig()), isNull);
      await expectLater(
        account.embeddingEndpoint(),
        throwsA(isA<EmbeddingSourceUnavailable>()),
      );
      expect(recording.paths, isEmpty);

      // 3. 匿名上报服务在未同意前同样零请求。
      final telemetryStore = TelemetryStore(filesDir: dir.path);
      final activeReport = ActiveReportService(
        store: telemetryStore,
        signedIn: () async => false,
        serverBaseUrl: () async => 'http://server.test',
        crashLog: CrashLog(filesDir: dir.path),
        appVersion: '0.5.0-test',
        platform: () => 'android',
        clientFactory: (baseUrl) =>
            ServerClient(baseUrl: baseUrl, httpClient: recording),
        retryDelay: Duration.zero,
        networkAllowed: () => allowed,
      );
      await activeReport.completeNotice(enabled: true, report: true);
      await activeReport.setEnabled(true);
      expect(recording.paths, isEmpty);

      // 4. 恢复同意后：只补推一次同步、并发调用匿名上报也只上报一次。
      allowed = true;
      await sync.schedule(delay: const Duration(milliseconds: 20));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(
        recording.paths.where((p) => p == 'POST /v2/sync/push'),
        hasLength(1),
      );

      recording.paths.clear();
      await Future.wait([
        activeReport.reportIfDue(),
        activeReport.reportIfDue(),
      ]);
      expect(recording.paths, ['POST /v1/telemetry/active']);
    },
  );

  test('未同意须知时 SearchIndexService 不发远端嵌入请求且保留已有向量，同意后补齐', () async {
    var allowed = true;
    var lookupCalls = 0;
    var embedCalls = 0;
    final embedHttp = MockClient((request) async {
      if (request.url.path.endsWith('/embeddings/lookup')) {
        lookupCalls++;
        return http.Response(jsonEncode({'vectors': []}), 200);
      }
      embedCalls++;
      final decoded = jsonDecode(request.body) as Map;
      final inputs = decoded['input'] as List;
      return http.Response(
        jsonEncode({
          'data': [
            for (var i = 0; i < inputs.length; i++)
              {
                'index': i,
                'embedding': [1.0, 0.0, 0.0, 0.0],
              },
          ],
        }),
        200,
      );
    });
    addTearDown(embedHttp.close);

    final rawDb = DriftRawDatabase(AppDatabase(NativeDatabase.memory()));
    addTearDown(rawDb.close);
    final tasks = TaskRepository(rawDb);
    final materials = MaterialRepository(rawDb);
    final goalId = await tasks.createGoal(title: '数学');
    final matId = await materials.create(title: '讲义', goalId: goalId);
    await materials.addPage(materialId: matId, pageNo: 1, content: '第一页高斯消元法');

    const spec = EmbeddingModelSpec(id: 'embed-v1', dim: 4, provider: 's');
    final store = MemoryVectorIndex(spec);
    final index = SearchIndexService(
      repository: EvidenceRepository(rawDb),
      indexPath: dir.path,
      storeOpener: (_) async => DirectVectorStore(store),
      networkAllowed: () => allowed,
      initialClient: RemoteEmbeddingClient(
        spec: spec,
        credentials: () async =>
            (endpoint: 'http://server.test/v1/llm', apiKey: 'tok'),
        httpClient: embedHttp,
      ),
    );
    addTearDown(index.close);

    // 同意状态下先写入第一页向量。
    final first = await index.refresh();
    expect(first.embedded, 1);
    expect(lookupCalls, 1);
    expect(embedCalls, 1);

    // 取消授权后新增第二页：不发任何嵌入/查找请求，第一页向量保留，全文检索可用。
    allowed = false;
    lookupCalls = 0;
    embedCalls = 0;
    await materials.addPage(
      materialId: matId,
      pageNo: 2,
      content: '第二页特征值与特征向量',
    );

    final blocked = await index.refresh();
    expect(lookupCalls, 0);
    expect(embedCalls, 0);
    expect(blocked.textWritten, 1);
    expect(blocked.failed, 1);
    final indexed = store.indexedSources([
      'material_page:$matId:1',
      'material_page:$matId:2',
    ]);
    expect(indexed['material_page:$matId:1']?.hasVector, isTrue);

    final searchResult = await index.search(
      '特征值',
      scope: const EvidenceScope.userAll(),
    );
    expect(embedCalls, 0);
    expect(searchResult.usable, isTrue);
    expect(searchResult.keywordOnly, isTrue);
    expect(searchResult.hits, isNotEmpty);

    // 恢复同意后刷新：只补算第二页，不再重算已有向量的第一页。
    allowed = true;
    final resumed = await index.refresh();
    expect(resumed.embedded, 1);
    expect(lookupCalls, 1);
    expect(embedCalls, 1);
  });

  test('未同意须知时反馈、更新检查与开发者地址校验零请求，同意后恢复', () async {
    var allowed = false;
    final feedback = FeedbackService(
      serverBaseUrl: () async => 'http://server.test',
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: recording),
      networkAllowed: () => allowed,
    );
    await expectLater(
      feedback.submit(
        const FeedbackDraft(content: '未同意时写的反馈', appVersion: '1.0.0+1'),
      ),
      throwsA(isA<FeedbackConsentRequired>()),
    );
    expect(recording.paths, isEmpty);

    var fetches = 0;
    final diagnostics = <String>[];
    final updates = UpdateCheckService(
      serverBaseUrl: () async => 'http://server.test',
      appVersion: '9.9.9+1',
      publicKeyPem: '内置公钥',
      fetchReleases: (_) async {
        fetches++;
        return const [];
      },
      verifySignature: ({
        required publicKeyPem,
        required releaseTrustJson,
        required release,
      }) async => true,
      recordFailure: (_, _, {required kind}) => diagnostics.add(kind),
      networkAllowed: () => allowed,
    );
    final blockedUpdate = await updates.check();
    expect(blockedUpdate.status, UpdateCheckStatus.failed);
    expect(blockedUpdate.failure, UpdateFailure.consentRequired);
    expect(blockedUpdate.failureMessage, contains('用户须知'));
    expect(fetches, 0, reason: '未同意须知时更新检查不应读发布清单');
    expect(diagnostics, isEmpty, reason: '同意门禁不是检查失败，不写本机诊断');
    expect(recording.paths, isEmpty);

    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      networkAllowed: () => allowed,
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: recording),
    );
    addTearDown(account.dispose);
    await account.setDeveloperMode(true);
    final originalAddress = await account.serverBaseUrl();
    await expectLater(
      account.configureServerBaseUrl(
        'http://server.test',
        schemaVersion: zhixinSyncProtocolVersion,
      ),
      throwsA(isA<AccountConfigException>()),
    );
    expect(recording.paths, isEmpty, reason: '未同意须知时不核对目标实例');
    expect(await account.serverBaseUrl(), originalAddress);

    // 同意之后三项功能恢复：反馈提交、更新检查与地址校验各发出一次请求。
    allowed = true;
    final receipt = await feedback.submit(
      const FeedbackDraft(content: '同意之后写的反馈', appVersion: '1.0.0+1'),
    );
    expect(receipt.id, isNotEmpty);
    expect(recording.paths, ['POST /v1/feedback']);

    recording.paths.clear();
    final checkedUpdate = await updates.check();
    expect(checkedUpdate.status, UpdateCheckStatus.upToDate);
    expect(checkedUpdate.noRelease, isTrue);
    expect(fetches, 1);
    expect(diagnostics, isEmpty);

    await account.configureServerBaseUrl(
      'http://server.test',
      schemaVersion: zhixinSyncProtocolVersion,
    );
    expect(recording.paths, ['GET /readyz']);
    expect(await account.serverBaseUrl(), 'http://server.test');
  });
}
