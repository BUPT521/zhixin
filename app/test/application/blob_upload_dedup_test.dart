import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/domain/models/server_models.dart';

import '../support/fake_server.dart';

// 首个上传尚未释放时，等待方读取取消信号，开始同时等待上传完成与用户取消。
class _WaitingToken extends RequestCancelToken {
  final waiting = Completer<void>();

  @override
  Future<void> get whenCancelled {
    if (!waiting.isCompleted) waiting.complete();
    return super.whenCancelled;
  }
}

void main() {
  late FakeServer server;
  late Directory dir;
  late AccountService account;
  late File file;
  late String hash;
  var exists = false;
  var uploadCalls = 0;
  var existsCalls = 0;
  var activeUploads = 0;
  var peakUploads = 0;
  Completer<void>? firstUploadStarted;
  Completer<void>? releaseFirstUpload;

  setUp(() async {
    server = FakeServer();
    dir = await Directory.systemTemp.createTemp('zhixin_blob_dedup_test');
    file = File(p.join(dir.path, 'sample.bin'));
    await file.writeAsBytes(const [1, 2, 3, 4]);
    hash = 'a' * 64;
    exists = false;
    uploadCalls = 0;
    existsCalls = 0;
    activeUploads = 0;
    peakUploads = 0;
    firstUploadStarted = null;
    releaseFirstUpload = null;

    final backend = server.client;
    addTearDown(backend.close);
    final client = MockClient.streaming((request, bodyStream) async {
      if (request.url.path == '/v1/blobs/exists') {
        existsCalls++;
        await bodyStream.drain<void>();
        return http.StreamedResponse(
          Stream.value(
            utf8.encode(
              jsonEncode({
                'existing': exists ? [hash] : <String>[],
              }),
            ),
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (request.method == 'PUT' && request.url.path == '/v1/blobs/$hash') {
        uploadCalls++;
        activeUploads++;
        if (activeUploads > peakUploads) peakUploads = activeUploads;
        if (uploadCalls == 1 &&
            firstUploadStarted != null &&
            !firstUploadStarted!.isCompleted) {
          firstUploadStarted!.complete();
        }
        try {
          if (uploadCalls == 1 && releaseFirstUpload != null) {
            await releaseFirstUpload!.future;
          }
          await bodyStream.drain<void>();
          exists = true;
          return http.StreamedResponse(const Stream.empty(), 201);
        } finally {
          activeUploads--;
        }
      }
      final forwarded = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = await bodyStream.toBytes();
      return backend.send(forwarded);
    });

    account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client),
    );
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'dedup@example.test',
      password: 'password123',
      code: '123456',
    );
  });

  tearDown(() async {
    account.dispose();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('同哈希并发上传串行执行，等待方复核 exists 后跳过重复上传', () async {
    firstUploadStarted = Completer<void>();
    releaseFirstUpload = Completer<void>();

    final first = account.ensureBlobUploaded(
      hash,
      file,
      checkExistsFirst: false,
    );
    await firstUploadStarted!.future;

    // 关闭主动预查，只有实际等待过前一个上传才会触发复核。
    final second = account.ensureBlobUploaded(
      hash,
      file,
      checkExistsFirst: false,
      beforeSend: () => expect(activeUploads, 0),
    );
    expect(uploadCalls, 1);
    expect(existsCalls, 0);

    releaseFirstUpload!.complete();
    await Future.wait([first, second]);

    expect(uploadCalls, 1);
    expect(peakUploads, 1);
    expect(existsCalls, 1);
  });

  test('等待方取消时不影响首个上传，且后续调用仍等待首个上传完成', () async {
    firstUploadStarted = Completer<void>();
    releaseFirstUpload = Completer<void>();

    final first = account.ensureBlobUploaded(
      hash,
      file,
      checkExistsFirst: false,
    );
    await firstUploadStarted!.future;

    final cancel = _WaitingToken();
    final second = account.ensureBlobUploaded(hash, file, cancelToken: cancel);
    final third = account.ensureBlobUploaded(
      hash,
      file,
      checkExistsFirst: false,
    );
    await cancel.waiting.future;
    expect(existsCalls, 0);
    cancel.cancel();

    await expectLater(
      second,
      throwsA(
        isA<ServerProblem>().having((e) => e.isCancelled, 'isCancelled', true),
      ),
    );
    expect(uploadCalls, 1);
    expect(peakUploads, 1);
    expect(activeUploads, 1);
    expect(existsCalls, 0);

    releaseFirstUpload!.complete();
    await Future.wait([first, third]);

    expect(uploadCalls, 1);
    expect(peakUploads, 1);
    expect(existsCalls, 1);
  });
}
