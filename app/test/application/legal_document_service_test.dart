import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/application/legal_document_service.dart';

void main() {
  test('服务地址为空或格式不对时标记需要检查服务地址', () async {
    for (final raw in ['', 'not a url']) {
      final service = LegalDocumentService(serverBaseUrl: () async => raw);
      await expectLater(
        service.load(LegalDocumentKind.terms),
        throwsA(
          isA<LegalDocumentUnavailable>().having(
            (error) => error.needsServerAddress,
            'needsServerAddress',
            isTrue,
          ),
        ),
      );
      expect(service.lastUri, isNull, reason: '地址不可用时不留可以打开的旧链接');
    }
  });

  test('读取失败说明原因且不缓存，重新加载成功后才返回正文', () async {
    var requests = 0;
    final service = LegalDocumentService(
      serverBaseUrl: () async => 'https://server.test',
      httpClient: MockClient((request) async {
        requests++;
        if (requests == 1) return http.Response('', 503);
        return http.Response.bytes(utf8.encode('# 用户须知\n\n账号是可选的。'), 200);
      }),
    );
    addTearDown(service.dispose);

    await expectLater(
      service.load(LegalDocumentKind.terms),
      throwsA(
        isA<LegalDocumentUnavailable>().having(
          (error) => error.message,
          'message',
          '服务端返回 503',
        ),
      ),
    );
    expect(service.lastUri, Uri.parse('https://server.test/legal/terms'));

    final text = await service.load(LegalDocumentKind.terms);
    expect(text, contains('账号是可选的。'));
    // 成功之后十分钟内命中缓存，不再请求；失败时没有把旧正文当成成功结果。
    expect(await service.load(LegalDocumentKind.terms), text);
    expect(requests, 2);
  });
}
