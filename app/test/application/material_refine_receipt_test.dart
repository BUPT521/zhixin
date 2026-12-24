import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/domain/models/material.dart';

import '../support/fake_server.dart';
import '../support/service_runtime.dart';
import '../support/test_db.dart';

/// 解析请求按页返回固定正文并计 3 分；用例只关心客户端有没有再次请求。
class _ParseClient extends http.BaseClient {
  _ParseClient(this._inner);

  final http.Client _inner;
  final List<Map<String, Object?>> parseRequests = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.path.endsWith('/pdf/parse')) {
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
              'cost_points': 3,
              'pages': [
                for (var page = from; page <= to; page++)
                  {'page_no': page, 'content': '精细正文第 $page 页'},
              ],
            }),
          ),
        ),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

/// 第一次写精细解析结果时模拟本机写入失败，用来看已扣费回执能否在重试时复用。
class _FlakyMaterialRepository extends MaterialRepository {
  // 父构造函数的参数是私有位置参数，不能在这里用 super parameter 转发。
  // ignore: use_super_parameters
  _FlakyMaterialRepository(RawDatabase database, {AssetStore? assets})
    : super(database, assets: assets);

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
  late TestRig rig;
  late FakeServer server;
  late _ParseClient client;
  late AccountService account;

  setUp(() async {
    rig = await openTestRig();
    server = FakeServer();
    client = _ParseClient(server.client);
    account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: rig.filesDir),
      syncPreferences: SyncPreferencesStore(filesDir: rig.filesDir),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    final user = await account.register(
      identifier: 'refine@example.com',
      password: 'password123',
      code: '123456',
    );
    server.blobs[user.session!.userId] = <String, Uint8List>{};
  });

  tearDown(() async {
    client.close();
    await rig.close();
  });

  /// 建一份两页的 PDF 材料，正文先用轻量解析的结果占位。
  Future<String> createMaterial(MaterialRepository repository) {
    final bytes = Uint8List.fromList([3, 4, 5]);
    return repository.createWithPages(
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
      sourceFile: (
        name: 'doc.pdf',
        hash: AssetStore.hashBytes(bytes),
        bytes: bytes,
      ),
    );
  }

  MaterialService openService(MaterialRepository repository) => MaterialService(
    materials: repository,
    transactions: rig.transactions,
    assets: rig.assets,
    account: account,
    receipts: ActionReceiptRepository(rig.raw),
    runtime: testRuntime(filesDir: () => rig.filesDir),
  );

  test('本次精细解析按实际结算的积分返回', () async {
    final repository = MaterialRepository(rig.raw, assets: rig.assets);
    final materialId = await createMaterial(repository);

    final result = await openService(repository)
        .refinePdfPage(materialId: materialId, pageNo: 1, expectedEpoch: 0);

    expect(result.page.content, '精细正文第 1 页');
    expect(result.chargedPoints, 3);
    expect(result.reusedPoints, isNull);
    expect(result.receiptId, isNotNull);
    expect(client.parseRequests, hasLength(1));
  });

  test('本机写入失败后重试复用已扣费回执，本次不再计费', () async {
    final repository = _FlakyMaterialRepository(rig.raw, assets: rig.assets);
    final materialId = await createMaterial(repository);

    await expectLater(
      openService(repository)
          .refinePdfPage(materialId: materialId, pageNo: 1, expectedEpoch: 0),
      throwsA(isA<StateError>()),
    );
    expect((await repository.page(materialId, 1))!.content, '第一页轻量正文');
    expect(client.parseRequests, hasLength(1));

    final result = await openService(repository)
        .refinePdfPage(materialId: materialId, pageNo: 1, expectedEpoch: 0);

    expect(result.page.content, '精细正文第 1 页');
    expect(result.chargedPoints, 0);
    expect(result.reusedPoints, 3);
    expect(result.receiptId, isNotNull);
    expect(client.parseRequests, hasLength(1), reason: '命中已扣费回执时不再请求解析接口');
  });

  test('范围任务续取时复用页不计入本次已扣积分', () async {
    final repository = _FlakyMaterialRepository(rig.raw, assets: rig.assets);
    final materialId = await createMaterial(repository);
    final job = await openService(repository).pdfJob(materialId);

    // 两页已完成结算，第一页写入失败时两份回执都应保留。
    await job.run(1, 2);
    expect(job.completed, 0);
    expect(job.pending, isTrue);

    await job.run(1, 2);

    expect(job.pending, isFalse);
    expect(job.cost, 3, reason: '整组只结算一次，续取时不再次计费');
    expect(job.reused, 2);
    expect(client.parseRequests.single['page_from'], 1);
    expect(client.parseRequests.single['page_to'], 2);
    expect((await repository.page(materialId, 1))!.content, '精细正文第 1 页');
    expect((await repository.page(materialId, 2))!.content, '精细正文第 2 页');
  });

  test('首批写库失败时不提前计入 job.cost，直到首个成功落库页才结算', () async {
    final repository = _FlakyMaterialRepository(rig.raw, assets: rig.assets);
    final materialId = await createMaterial(repository);
    final job = await openService(repository).pdfJob(materialId);

    await job.run(1, 2);
    expect(job.completed, 0);
    expect(job.cost, 0, reason: '还没有任何页成功落库时不应记录已扣费用');
  });

  Future<void> checkPageImage({required bool replaceDatabase}) async {
    var epoch = 0;
    final imageBytes = Uint8List.fromList([7, 8, 9, 10]);
    final imageHash = AssetStore.hashBytes(imageBytes);
    var downloadedRangePath = false;
    final imgClient = _ImageParseClient(
      server.client,
      imageHash: imageHash,
      onBlobGet: () {
        downloadedRangePath = true;
        if (replaceDatabase) epoch++;
        return http.StreamedResponse(
          Stream.value(imageBytes),
          200,
          contentLength: imageBytes.length,
          headers: {'x-content-sha256': imageHash, 'etag': '"$imageHash"'},
        );
      },
    );
    addTearDown(imgClient.close);
    final imgAccount = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: rig.filesDir),
      syncPreferences: SyncPreferencesStore(filesDir: rig.filesDir),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: imgClient),
    );
    addTearDown(imgAccount.dispose);
    await imgAccount.setServerBaseUrl('http://server.test');
    final user = await imgAccount.register(
      identifier: 'img-refine@example.com',
      password: 'password123',
      code: '123456',
    );
    server.blobs[user.session!.userId] = <String, Uint8List>{};
    final repository = MaterialRepository(rig.raw, assets: rig.assets);
    final materialId = await createMaterial(repository);
    final service = MaterialService(
      materials: repository,
      transactions: rig.transactions,
      assets: rig.assets,
      account: imgAccount,
      receipts: ActionReceiptRepository(rig.raw),
      runtime: testRuntime(
        filesDir: () => rig.filesDir,
        dataEpoch: () => epoch,
      ),
    );

    final pending = service.refinePdfPage(
      materialId: materialId,
      pageNo: 1,
      expectedEpoch: 0,
    );
    if (replaceDatabase) {
      await expectLater(pending, throwsA(isA<UserFailure>()));
      expect(await rig.assets.verify(rig.raw, imageHash), isFalse);
      expect((await repository.page(materialId, 1))!.content, '第一页轻量正文');
    } else {
      final outcome = await pending;
      expect(outcome.page.imageHash, imageHash);
      expect(await rig.assets.verify(rig.raw, imageHash), isTrue);
    }
    expect(downloadedRangePath, isTrue);
    final temp = Directory(p.join(rig.filesDir, 'pdf_page_images'));
    if (await temp.exists()) expect(await temp.list().toList(), isEmpty);
  }

  test('页图下载后保存原件并清理临时文件', () => checkPageImage(replaceDatabase: false));
  test('页图下载期间换库时清理临时文件且不写入原件', () => checkPageImage(replaceDatabase: true));
}

class _ImageParseClient extends http.BaseClient {
  _ImageParseClient(
    this._inner, {
    required this.imageHash,
    required this.onBlobGet,
  });

  final http.Client _inner;
  final String imageHash;
  final http.StreamedResponse Function() onBlobGet;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.path.endsWith('/pdf/parse')) {
      return http.StreamedResponse(
        Stream.value(
          utf8.encode(
            jsonEncode({
              'cost_points': 2,
              'pages': [
                {'page_no': 1, 'content': '带图精细正文', 'image_hash': imageHash},
              ],
            }),
          ),
        ),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    if (request.method == 'GET' && request.url.path == '/v1/blobs/$imageHash') {
      return onBlobGet();
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
