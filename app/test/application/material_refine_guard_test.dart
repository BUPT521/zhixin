import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/material_service.dart';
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
import '../support/service_runtime.dart';
import '../support/test_db.dart';

/// 解析请求只做计数；这里要确认的是切换身份之后不再发出计费请求。
class _CountingClient extends http.BaseClient {
  _CountingClient(this._inner);

  final http.Client _inner;
  int parseRequests = 0;
  final List<String> paths = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    paths.add('${request.method} ${request.url.path}');
    if (request.url.path.endsWith('/pdf/parse')) {
      parseRequests++;
      return http.StreamedResponse(
        Stream.value(
          utf8.encode(
            jsonEncode({
              'cost_points': 3,
              'pages': [
                {'page_no': 1, 'content': '精细正文第 1 页'},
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

/// 读取原件字节时切换账号，模拟计费解析前身份发生变化。
class _SwitchAccountOnRead extends MaterialRepository {
  _SwitchAccountOnRead(super.database, {required this.onRead, super.assets});

  final Future<void> Function() onRead;
  var switched = false;

  @override
  Future<File> fileForHash(String hash) async {
    if (!switched) {
      switched = true;
      await onRead();
    }
    return super.fileForHash(hash);
  }
}

void main() {
  test('读取原件途中切换账号时不再发起计费解析，也不写入旧材料', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final server = FakeServer();
    final counting = _CountingClient(server.client);
    addTearDown(counting.close);
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: rig.filesDir),
      syncPreferences: SyncPreferencesStore(filesDir: rig.filesDir),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: counting),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'first@example.com',
      password: 'password123',
      code: '123456',
    );
    final identityBefore = account.identityEpoch;

    final bytes = Uint8List.fromList([3, 4, 5]);
    final hash = AssetStore.hashBytes(bytes);
    late _SwitchAccountOnRead repository;
    repository = _SwitchAccountOnRead(
      rig.raw,
      assets: rig.assets,

      onRead: () => account.register(
        identifier: 'second@example.com',
        password: 'password123',
        code: '123456',
      ),
    );
    final materialId = await repository.createWithPages(
      title: 'PDF',
      kind: MaterialSourceKind.pdf,
      sourceRef: 'doc.pdf',
      totalPages: 1,
      pages: const [
        (
          pageNo: 1,
          content: '轻量正文第 1 页',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
      sourceFile: (name: 'doc.pdf', hash: hash, bytes: bytes),
    );
    final service = MaterialService(
      materials: repository,
      transactions: rig.transactions,
      assets: rig.assets,
      account: account,
      runtime: ServiceRuntime(
        policySource: () => TimePolicy(clock: systemClock),
        filesDirSource: () => rig.filesDir,
      ),
    );

    await expectLater(
      service.refinePdfPage(
        materialId: materialId,
        pageNo: 1,
        expectedEpoch: 0,
      ),
      throwsA(isA<UserFailure>()),
    );

    expect(repository.switched, isTrue);
    expect(account.identityEpoch, greaterThan(identityBefore));
    expect(
      counting.parseRequests,
      0,
      reason: '切换账号后不应把旧材料交给新账号计费；请求：${counting.paths}',
    );
    expect(
      (await repository.page(materialId, 1))!.content,
      '轻量正文第 1 页',
      reason: '旧材料不应写入新身份的结果',
    );
  });

  test('精细解析须核对确认时的原件和正文，重新确认后遇到 401 也只发一次计费请求', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final server = FakeServer();
    final counting = _CountingClient(server.client);
    addTearDown(counting.close);
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: rig.filesDir),
      syncPreferences: SyncPreferencesStore(filesDir: rig.filesDir),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: counting),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    final user = await account.register(
      identifier: 'first@example.com',
      password: 'password123',
      code: '123456',
    );

    final bytes = Uint8List.fromList([3, 4, 5]);
    final hash = AssetStore.hashBytes(bytes);
    final repository = MaterialRepository(rig.raw, assets: rig.assets);
    final materialId = await repository.createWithPages(
      title: 'PDF',
      kind: MaterialSourceKind.pdf,
      sourceRef: 'doc.pdf',
      totalPages: 1,
      pages: const [
        (
          pageNo: 1,
          content: '轻量正文第 1 页',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
      sourceFile: (name: 'doc.pdf', hash: hash, bytes: bytes),
    );
    final service = MaterialService(
      materials: repository,
      transactions: rig.transactions,
      assets: rig.assets,
      account: account,
      runtime: ServiceRuntime(
        policySource: () => TimePolicy(clock: systemClock),
        filesDirSource: () => rig.filesDir,
      ),
    );
    server.blobs[user.session!.userId] = <String, Uint8List>{};
    final beforeEdit = (await repository.page(materialId, 1))!;
    final beforeRequests = counting.paths.length;
    await service.correctPage(page: beforeEdit, corrected: '我已更正本页。');
    final afterEdit = (await repository.page(materialId, 1))!;
    for (final confirmed in [
      (hash: hash, page: beforeEdit),
      (hash: 'a' * 64, page: afterEdit),
    ]) {
      await expectLater(
        service.refinePdfPage(
          materialId: materialId,
          pageNo: 1,
          expectedEpoch: 0,
          confirmed: confirmed,
        ),
        throwsA(
          isA<UserFailure>().having(
            (error) => error.message,
            '提示重新确认',
            contains('核对后重新发起'),
          ),
        ),
      );
    }
    expect(
      counting.paths,
      hasLength(beforeRequests),
      reason: '原件或正文变化后，上传和解析都需要重新确认',
    );
    expect((await repository.page(materialId, 1))!.content, '我已更正本页。');

    // 下一次带令牌的请求返回 401：客户端应刷新一次后重试，而不是重复计费。
    server.expireAccess = true;

    final result = await service.refinePdfPage(
      materialId: materialId,
      pageNo: 1,
      expectedEpoch: 0,
      confirmed: (hash: hash, page: afterEdit),
    );

    expect(result.page.content, '精细正文第 1 页');
    expect(server.refreshRequests, hasLength(1));
    expect(
      counting.parseRequests,
      1,
      reason: '401 刷新后只重试同一次解析；请求：${counting.paths}',
    );
  });
}
