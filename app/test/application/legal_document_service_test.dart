import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/application/legal_document_service.dart';

void main() {
  test('请求失败时回退随包内置正文，不留在打不开的一页', () async {
    final service = LegalDocumentService(
      serverBaseUrl: () async => 'https://server.test',
      httpClient: MockClient((request) async => http.Response('', 503)),
      bundled: (kind) async =>
          kind == LegalDocumentKind.terms ? '# 用户须知\n\n随包正文。' : null,
    );
    addTearDown(service.dispose);

    final text = await service.load(LegalDocumentKind.terms);

    expect(text, contains('随包正文。'));
    expect(service.lastUri, Uri.parse('https://server.test/legal/terms'));
  });

  test('没有配置服务地址时也回退随包正文', () async {
    final service = LegalDocumentService(
      serverBaseUrl: () async => '',
      bundled: (kind) async => '随包的${kind.title}',
    );
    addTearDown(service.dispose);

    expect(await service.load(LegalDocumentKind.privacy), '随包的隐私政策');
    expect(service.lastUri, isNull, reason: '地址不可用时不留可以打开的旧链接');
  });

  test('随包正文也读不出来时保留服务端的失败原因', () async {
    final service = LegalDocumentService(
      serverBaseUrl: () async => 'https://server.test',
      httpClient: MockClient((request) async => http.Response('', 503)),
      bundled: (kind) async => null,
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
  });

  test('服务端恢复之后重新读取用服务端正文，副本只是回退', () async {
    var requests = 0;
    final service = LegalDocumentService(
      serverBaseUrl: () async => 'https://server.test',
      httpClient: MockClient((request) async {
        requests++;
        if (requests == 1) return http.Response('', 503);
        return http.Response.bytes(utf8.encode('# 用户须知\n\n服务端新版。'), 200);
      }),
      bundled: (kind) async => '# 用户须知\n\n随包正文。',
    );
    addTearDown(service.dispose);

    expect(await service.load(LegalDocumentKind.terms), contains('随包正文。'));
    expect(await service.load(LegalDocumentKind.terms), contains('服务端新版。'));
    expect(requests, 2, reason: '副本不进十分钟缓存，服务端恢复后立刻换回');
  });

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
