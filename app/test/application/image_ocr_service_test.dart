import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/ai/llm_protocol.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/image_ocr_service.dart';
import 'package:zhixin/application/service_runtime.dart';
import 'package:zhixin/data/cloud/server_client.dart';

class _Account implements AccountService {
  _Account(this.client);

  final ServerClient client;

  @override
  int identityEpoch = 0;

  @override
  bool networkAllowed = true;

  @override
  bool disposed = false;

  @override
  Future<T> call<T>(Future<T> Function(ServerClient, String) action) =>
      action(client, 'session');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('只为临时失败的录入显示重试，空白图片与额度不足不提示重试', () async {
    final dir = await Directory.systemTemp.createTemp('ocr-failure-');
    final image = await File('${dir.path}/input').writeAsBytes([1]);
    addTearDown(() => dir.delete(recursive: true));
    for (final status in [502, 429, 200]) {
      var retry = false;
      final service = ImageOcrService(
        account: _Account(
          ServerClient(
            baseUrl: 'http://server.test',
            httpClient: MockClient(
              (_) async => http.Response(
                status == 200
                    ? '{"pages":[],"cost_points":0}'
                    : '{"code":"failed","detail":"failed"}',
                status,
                headers: {'content-type': 'application/json'},
              ),
            ),
          ),
        ),
        runtime: ServiceRuntime(
          policySource: () => throw UnimplementedError(),
          filesDirSource: () => '',
          dataEpochSource: () => 0,
        ),
        allowImages: () async => true,
      );
      expect(
        await service.file(
          image.path,
          cancelled: Completer<void>().future,
          onRetryableFailure: () => retry = true,
        ),
        isEmpty,
      );
      expect(retry, status == 502);
    }
  });

  test('选图与模型附件复用识别原文，切换账号或空间后不复用，撤销授权不读缓存', () async {
    final requests = <http.Request>[];
    final bytes = Uint8List.fromList([1, 2, 3]);
    var space = 0;
    var allow = true;
    final cancelled = Completer<void>();
    final account = _Account(
      ServerClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient((request) async {
          requests.add(request);
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'pages': [
                  {'page_no': 1, 'content': ' 识别原文 '},
                ],
                'cost_points': 1,
              }),
            ),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      ),
    );
    final service = ImageOcrService(
      account: account,
      runtime: ServiceRuntime(
        policySource: () => throw UnimplementedError(),
        filesDirSource: () => '',
        dataEpochSource: () => space,
      ),
      allowImages: () async => allow,
    );
    final dir = await Directory.systemTemp.createTemp('zhixin_image_test');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/photo.jpg').writeAsBytes(bytes);
    expect(await service.file(file.path, cancelled: cancelled.future), '识别原文');
    final request = requests.single;
    expect(request.url.path, '/v1/materials/image/parse');
    expect(request.headers['Authorization'], 'Bearer session');
    expect(jsonDecode(request.body), {'image': base64Encode(bytes)});
    Future<String> ask() => service.attachment(
      LlmImage(bytes: bytes),
      () async {},
      cancelled.future,
    );
    expect(await ask(), '识别原文');
    expect(requests, hasLength(1));
    allow = false;
    expect(await ask(), isEmpty);
    allow = true;
    account.networkAllowed = false;
    expect(await ask(), isEmpty);
    account.networkAllowed = true;
    space++;
    expect(await ask(), '识别原文');
    account.identityEpoch++;
    expect(await ask(), '识别原文');
    expect(requests, hasLength(3));
    space++;
    expect(
      await service.attachment(LlmImage(bytes: bytes), () async {
        space++;
      }, cancelled.future),
      isEmpty,
    );
    cancelled.complete();
    expect(await ask(), isEmpty);
    expect(requests, hasLength(3));
  });
}
