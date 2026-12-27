import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/domain/models/model_usage.dart';
import 'package:zhixin/application/service_runtime.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/fake_server.dart';
import '../support/test_db.dart';

/// 模拟精细解析与可选的页图下载失败，
/// 其余请求仍交给 FakeServer，账号、附件与上传照常工作。
class _ParseClient extends http.BaseClient {
  _ParseClient(
    this._inner, {
    this.status = 200,
    this.reason,
    this.onImageDownload,
    this.onPdfRequest,
  });
  final void Function(http.BaseRequest request)? onPdfRequest;
  final String? reason;
  final void Function(int parseRequests)? onImageDownload;
  static final _imageHash = sha256.convert([7, 8, 9]).toString();

  final http.Client _inner;
  final int status;
  int parseRequests = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (onImageDownload != null &&
        request.url.path == '/v1/blobs/$_imageHash') {
      onImageDownload?.call(parseRequests);
      return http.StreamedResponse(const Stream.empty(), 404);
    }
    if (request.url.path == '/v1/materials/pdf/estimate') {
      onPdfRequest?.call(request);
      return http.StreamedResponse(
        Stream.value(
          utf8.encode(
            jsonEncode({'new_pages': 2, 'reused_pages': 1, 'max_points': 2.5}),
          ),
        ),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    if (request.url.path == '/v1/materials/pdf/parse') {
      onPdfRequest?.call(request);
      parseRequests++;
      final body = status == 200
          ? {
              'cost_points': 1,
              'pages': [
                {
                  'page_no': 1,
                  'content': '精细正文第 1 页',
                  if (onImageDownload != null) 'image_hash': _imageHash,
                },
                {'page_no': 2, 'content': '精细正文第 2 页'},
                {'page_no': 3, 'content': '精细正文第 3 页'},
              ],
            }
          : reason != null
          ? {
              'code': 'quota_exceeded',
              'extra': {'reason': reason},
            }
          : {'code': 'unavailable', 'detail': '上游暂时不可用'};
      return http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(body))),
        status,
        headers: {'content-type': 'application/json'},
      );
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

/// 打开一份三页 PDF 与登录后的材料服务，把页码范围任务交给用例；
/// 数据代次由 `dataEpoch` 现取，用例可以中途改它来模拟恢复数据包。
Future<void> _withPdfJob(
  Future<void> Function(
    MaterialService service,
    PdfRangeJob job,
    String materialId,
  )
  body, {
  int Function()? dataEpoch,
  int parseStatus = 200,
  ConfirmSpend? confirmSpend,
  void Function(http.BaseRequest request)? onPdfRequest,
  void Function(int parseRequests)? onImageDownload,
  String? reason,
}) async {
  final rig = await openTestRig();
  final server = FakeServer();
  final parse = _ParseClient(
    server.client,
    status: parseStatus,
    onPdfRequest: onPdfRequest,
    onImageDownload: onImageDownload,
    reason: reason,
  );
  final account = AccountService(
    store: AccountStore(MemorySecretStore()),
    devicePreferences: DevicePreferencesStore(filesDir: rig.filesDir),
    syncPreferences: SyncPreferencesStore(filesDir: rig.filesDir),
    clientFactory: (baseUrl) =>
        ServerClient(baseUrl: baseUrl, httpClient: parse),
  );
  final repository = MaterialRepository(rig.raw, assets: rig.assets);
  final service = MaterialService(
    confirmSpend: confirmSpend,
    materials: repository,
    transactions: rig.transactions,
    assets: rig.assets,
    account: account,
    runtime: ServiceRuntime(
      policySource: () => TimePolicy(clock: systemClock),
      filesDirSource: () => rig.filesDir,
      dataEpochSource: dataEpoch ?? () => 0,
    ),
  );
  addTearDown(() async {
    parse.close();
    account.dispose();
    await rig.close();
  });
  await account.setServerBaseUrl('http://server.test');
  final user = await account.register(
    identifier: 'first@example.com',
    password: 'password123',
    code: '123456',
  );
  server.blobs[user.session!.userId] = <String, Uint8List>{};
  final bytes = Uint8List.fromList([3, 4, 5]);
  final materialId = await repository.createWithPages(
    title: 'PDF',
    kind: MaterialSourceKind.pdf,
    sourceRef: 'doc.pdf',
    totalPages: 3,
    pages: [
      for (var pageNo = 1; pageNo <= 3; pageNo++)
        (
          pageNo: pageNo,
          content: '轻量正文第 $pageNo 页',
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

  final job = await service.pdfJob(materialId);
  await body(service, job, materialId);
}

void main() {
  test('按完整范围先估算可复用页与费用，拒绝时跳过解析，允许后整轮受上限约束', () async {
    for (final accepted in [false, true]) {
      final requests = <http.BaseRequest>[];
      final prompts = <SpendRequest>[];
      await _withPdfJob(
        (_, job, id) async {
          await job.run(1, 3);
          expect(prompts, hasLength(1));
          expect(prompts.single.newPages, 2);
          expect(prompts.single.reusedPages, 1);
          expect(prompts.single.needPaid, isFalse);
          expect(prompts.single.estimate, 2.5);
          expect(requests.first.url.path, endsWith('/estimate'));
          if (!accepted) {
            expect(requests, hasLength(1));
            expect(job.completed, 0);
            return;
          }
          expect(requests.length, greaterThan(1));
          expect(
            requests.map((r) => r.headers['X-Zhixin-Task-Id']).toSet(),
            hasLength(1),
          );
          expect(
            requests.map((r) => r.headers['X-Zhixin-Purpose']),
            everyElement('pdf'),
          );
          for (final r in requests.skip(1)) {
            expect(r.url.path, endsWith('/parse'));
            expect(r.headers['X-Zhixin-Max-Points'], '3');
            expect(r.headers['X-Zhixin-Allow-Paid'], isNull);
          }
        },
        confirmSpend: (request) async {
          prompts.add(request);
          return accepted;
        },
        onPdfRequest: requests.add,
      );
    }
  });

  test('下载页图时取消保留轻量正文，继续时复用已付费回执', () async {
    late PdfRangeJob active;
    final requests = <int>[];
    await _withPdfJob(
      (service, job, id) async {
        active = job;
        await job.run(1, 1);
        expect(job.notice, '已取消，可继续未完成页');
        expect(job.completed, 0);
        expect(job.pending, isTrue);
        expect((await service.materials.page(id, 1))!.content, '轻量正文第 1 页');

        await job.run(1, 1);
        expect(requests, [1, 1]);
        expect(job.completed, 1);
        expect(job.reused, 1);
        expect(job.cost, 0);
        expect((await service.materials.page(id, 1))!.content, '精细正文第 1 页');
      },
      onImageDownload: (count) {
        requests.add(count);
        if (requests.length == 1) active.cancel();
      },
    );
  });

  test('连续三页一次结算，进度仍按原页码记录', () async {
    await _withPdfJob((service, job, id) async {
      await job.run(1, 3);
      expect(job.notice, isNull);
      expect(job.completed, 3);
      expect(job.cost, 1);
      expect(job.reused, 0);
    });
  });
  test('页码范围越界或起止颠倒时不发请求，任务保持未开始', () async {
    await _withPdfJob((service, job, materialId) async {
      await expectLater(job.run(0, 2), throwsA(isA<UserFailure>()));
      await expectLater(job.run(2, 1), throwsA(isA<UserFailure>()));
      // 这份材料只有 3 页。
      await expectLater(job.run(2, 4), throwsA(isA<UserFailure>()));

      expect(job.running, isFalse);
      expect(job.from, 0);
      expect(job.to, 0);
      expect(job.notice, isNull);
    });
  });

  test('同一份材料已经有精细解析在跑时，页码范围任务只给一句正在解析', () async {
    await _withPdfJob((service, job, materialId) async {
      // 单页解析先占住材料，第二个任务不应再发一次计费请求。
      final single = service.refinePdfPage(
        materialId: materialId,
        pageNo: 1,
        expectedEpoch: 0,
      );

      await job.run(1, 1);

      expect(job.notice, '这份材料正在精细解析');
      expect(job.running, isFalse);
      expect(job.completed, 0);
      final refined = await single;
      expect(refined.page.content, '精细正文第 1 页');
    });
  });

  test('服务端拒绝时把服务端给的说明写进任务状态，页码范围保持待继续', () async {
    await _withPdfJob((service, job, materialId) async {
      await job.run(1, 3);

      expect(job.notice, '服务端暂时不可用，请稍后再试');
      expect(job.running, isFalse);
      expect(job.completed, 0);
      expect(job.pending, isTrue);
      expect(job.from, 1);
      expect(job.to, 3);
    }, parseStatus: 503);
  });

  for (final (reason, message, purchase) in [
    ('points', '购买积分余额不足', true),
    ('account', '今日免费额度已经用完', true),
    ('policy', '超出消费授权或限额', false),
    ('syncing', '积分余额正在同步，请稍后重试', false),
  ]) {
    test('PDF 额度提示与购买入口：$reason', () async {
      await _withPdfJob(
        (service, job, materialId) async {
          await job.run(1, 3);
          expect(job.notice, contains(message));
          expect(job.canPurchasePoints, purchase);
          expect(job.pending, isTrue);
        },
        parseStatus: 429,
        reason: reason,
      );
    });
  }

  test('数据代次变化后页码任务作废，说明里要求重新打开材料', () async {
    var epoch = 0;
    await _withPdfJob((service, job, materialId) async {
      epoch = 1;
      await job.run(1, 3);

      expect(job.notice, '账号或学习空间已变更，请重新打开材料');
      expect(job.running, isFalse);
      expect(job.completed, 0);
    }, dataEpoch: () => epoch);
  });

  test('收到 413 payload_too_large 时自动二分缩小批次重试', () async {
    final ranges = <(int, int)>[];
    final rig = await openTestRig();
    final server = FakeServer();
    final client = _CallbackParseClient(server.client, (from, to, _) async {
      ranges.add((from, to));
      if (to - from + 1 > 2) {
        return http.StreamedResponse(
          Stream.value(
            utf8.encode(
              jsonEncode({'code': 'payload_too_large', 'detail': 'too large'}),
            ),
          ),
          413,
          headers: const {'content-type': 'application/json'},
        );
      }
      return http.StreamedResponse(
        Stream.value(
          utf8.encode(
            jsonEncode({
              'cost_points': 1,
              'pages': [
                for (var n = from; n <= to; n++)
                  {'page_no': n, 'content': '精细第 $n 页'},
              ],
            }),
          ),
        ),
        200,
        headers: const {'content-type': 'application/json'},
      );
    });
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: rig.filesDir),
      syncPreferences: SyncPreferencesStore(filesDir: rig.filesDir),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client),
    );
    final repo = MaterialRepository(rig.raw, assets: rig.assets);
    final service = MaterialService(
      materials: repo,
      transactions: rig.transactions,
      assets: rig.assets,
      account: account,
      runtime: ServiceRuntime(
        policySource: () => TimePolicy(clock: systemClock),
        filesDirSource: () => rig.filesDir,
        dataEpochSource: () => 0,
      ),
    );
    addTearDown(() async {
      client.close();
      account.dispose();
      await rig.close();
    });
    await account.setServerBaseUrl('http://server.test');
    final user = await account.register(
      identifier: 'split@example.com',
      password: 'password123',
      code: '123456',
    );
    server.blobs[user.session!.userId] = <String, Uint8List>{};
    final bytes = Uint8List.fromList([9, 8, 7]);
    final id = await repo.createWithPages(
      title: 'Split',
      kind: MaterialSourceKind.pdf,
      sourceRef: 'split.pdf',
      totalPages: 6,
      pages: [
        for (var n = 1; n <= 6; n++)
          (
            pageNo: n,
            content: '轻量 $n',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
      ],
      sourceFile: (
        name: 'split.pdf',
        hash: AssetStore.hashBytes(bytes),
        bytes: bytes,
      ),
    );
    final job = await service.pdfJob(id);
    await job.run(1, 6);

    expect(job.notice, isNull);
    expect(job.completed, 6);
    expect(ranges.first, (1, 6));
    expect(ranges, contains((1, 3)));
    expect(ranges, contains((1, 2)));
  });

  test('接近 64 页上限时优先在章节边界切分批次', () async {
    final ranges = <(int, int)>[];
    final rig = await openTestRig();
    final server = FakeServer();
    final client = _CallbackParseClient(server.client, (from, to, _) async {
      ranges.add((from, to));
      return http.StreamedResponse(
        Stream.value(
          utf8.encode(
            jsonEncode({
              'cost_points': 1,
              'pages': [
                for (var n = from; n <= to; n++)
                  {'page_no': n, 'content': '章节正文 $n'},
              ],
            }),
          ),
        ),
        200,
        headers: const {'content-type': 'application/json'},
      );
    });
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: rig.filesDir),
      syncPreferences: SyncPreferencesStore(filesDir: rig.filesDir),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client),
    );
    final repo = MaterialRepository(rig.raw, assets: rig.assets);
    final service = MaterialService(
      materials: repo,
      transactions: rig.transactions,
      assets: rig.assets,
      account: account,
      runtime: ServiceRuntime(
        policySource: () => TimePolicy(clock: systemClock),
        filesDirSource: () => rig.filesDir,
        dataEpochSource: () => 0,
      ),
    );
    addTearDown(() async {
      client.close();
      account.dispose();
      await rig.close();
    });
    await account.setServerBaseUrl('http://server.test');
    final user = await account.register(
      identifier: 'chapter@example.com',
      password: 'password123',
      code: '123456',
    );
    server.blobs[user.session!.userId] = <String, Uint8List>{};
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    final id = await repo.createWithPages(
      title: 'Book',
      kind: MaterialSourceKind.pdf,
      sourceRef: 'book.pdf',
      totalPages: 80,
      outlineJson: jsonEncode([
        {'title': '第一章', 'page': 1},
        {'title': '第二章', 'page': 51},
      ]),
      pages: [
        for (var n = 1; n <= 80; n++)
          (
            pageNo: n,
            content: '轻量 $n',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
      ],
      sourceFile: (
        name: 'book.pdf',
        hash: AssetStore.hashBytes(bytes),
        bytes: bytes,
      ),
    );
    final job = await service.pdfJob(id);
    await job.run(1, 80);

    expect(job.notice, isNull);
    expect(job.completed, 80);
    expect(ranges, [(1, 50), (51, 80)]);
  });

  test('取消会立即中止在途解析请求并保留未完成范围', () async {
    final aborted = Completer<void>();
    final started = Completer<void>();
    final rig = await openTestRig();
    final server = FakeServer();
    final client = _CallbackParseClient(server.client, (
      from,
      to,
      request,
    ) async {
      started.complete();
      if (request is http.Abortable) {
        request.abortTrigger?.then((_) {
          if (!aborted.isCompleted) aborted.complete();
        });
        await request.abortTrigger;
        throw http.RequestAbortedException(request.url);
      }
      await Future<void>.delayed(const Duration(seconds: 5));
      throw StateError('should have aborted');
    });
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: rig.filesDir),
      syncPreferences: SyncPreferencesStore(filesDir: rig.filesDir),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client),
    );
    final repo = MaterialRepository(rig.raw, assets: rig.assets);
    final service = MaterialService(
      materials: repo,
      transactions: rig.transactions,
      assets: rig.assets,
      account: account,
      runtime: ServiceRuntime(
        policySource: () => TimePolicy(clock: systemClock),
        filesDirSource: () => rig.filesDir,
        dataEpochSource: () => 0,
      ),
    );
    addTearDown(() async {
      client.close();
      account.dispose();
      await rig.close();
    });
    await account.setServerBaseUrl('http://server.test');
    final user = await account.register(
      identifier: 'cancel@example.com',
      password: 'password123',
      code: '123456',
    );
    server.blobs[user.session!.userId] = <String, Uint8List>{};
    final bytes = Uint8List.fromList([5, 6, 7]);
    final id = await repo.createWithPages(
      title: 'Cancel',
      kind: MaterialSourceKind.pdf,
      sourceRef: 'cancel.pdf',
      totalPages: 3,
      pages: [
        for (var n = 1; n <= 3; n++)
          (
            pageNo: n,
            content: '轻量 $n',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
      ],
      sourceFile: (
        name: 'cancel.pdf',
        hash: AssetStore.hashBytes(bytes),
        bytes: bytes,
      ),
    );
    final job = await service.pdfJob(id);
    final run = job.run(1, 3);
    await started.future;
    job.cancel();
    await run;

    expect(aborted.isCompleted, isTrue);
    expect(job.notice, '已取消，可继续未完成页');
    expect(job.pending, isTrue);
  });

  test('损坏的进度 JSON 会重置并清理，不抛出原始解析异常', () async {
    final rig = await openTestRig();
    final server = FakeServer();
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: rig.filesDir),
      syncPreferences: SyncPreferencesStore(filesDir: rig.filesDir),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    final repo = MaterialRepository(rig.raw, assets: rig.assets);
    final service = MaterialService(
      materials: repo,
      transactions: rig.transactions,
      assets: rig.assets,
      account: account,
      runtime: ServiceRuntime(
        policySource: () => TimePolicy(clock: systemClock),
        filesDirSource: () => rig.filesDir,
        dataEpochSource: () => 0,
      ),
    );
    addTearDown(() async {
      account.dispose();
      await rig.close();
    });
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'corrupt-job@example.com',
      password: 'password123',
      code: '123456',
    );
    final bytes = Uint8List.fromList([2, 4, 6]);
    final id = await repo.createWithPages(
      title: 'CorruptJob',
      kind: MaterialSourceKind.pdf,
      sourceRef: 'corrupt.pdf',
      totalPages: 2,
      pages: const [
        (
          pageNo: 1,
          content: '轻量 1',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
        (
          pageNo: 2,
          content: '轻量 2',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
      sourceFile: (
        name: 'corrupt.pdf',
        hash: AssetStore.hashBytes(bytes),
        bytes: bytes,
      ),
    );
    // 先创建一次任务拿到进度文件路径，再写入损坏 JSON 验证重新打开时干净重置。
    final first = await service.pdfJob(id);
    expect(first.pending, isFalse);
    final jobsDir = Directory('${rig.filesDir}/pdf_jobs');
    await jobsDir.create(recursive: true);
    final userId = (await account.snapshot()).session!.userId;
    final hash = AssetStore.hashBytes(bytes);
    final key = sha256
        .convert(utf8.encode(jsonEncode([userId, id, hash])))
        .toString();
    final progressFile = File('${jobsDir.path}/$key.json');
    await progressFile.writeAsString('{corrupted json');

    final freshService = MaterialService(
      materials: repo,
      transactions: rig.transactions,
      assets: rig.assets,
      account: account,
      runtime: ServiceRuntime(
        policySource: () => TimePolicy(clock: systemClock),
        filesDirSource: () => rig.filesDir,
        dataEpochSource: () => 0,
      ),
    );
    final restored = await freshService.pdfJob(id);
    expect(restored.pending, isFalse);
    expect(restored.from, 0);
    expect(restored.completed, 0);
    expect(await progressFile.exists(), isFalse);
  });
}

class _CallbackParseClient extends http.BaseClient {
  _CallbackParseClient(this._inner, this._onParse);

  final http.Client _inner;
  final Future<http.StreamedResponse> Function(
    int from,
    int to,
    http.BaseRequest request,
  )
  _onParse;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.path == '/v1/materials/pdf/parse') {
      final raw = await request.finalize().toBytes();
      final decoded = jsonDecode(utf8.decode(raw)) as Map;
      return _onParse(
        (decoded['page_from'] as num).toInt(),
        (decoded['page_to'] as num).toInt(),
        request,
      );
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
