import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/application/legal_document_service.dart';

void main() {
  test('旧版、其他文件和异常响应不能代替当前同意的正文，恢复后读同版和更新版本', () async {
    final payloads = <List<int>>[
      utf8.encode('# 用户须知\n\n本协议为第 2 版。'),
      utf8.encode('# 隐私政策\n\n本政策为第 3 版。'),
      utf8.encode('# 用户须知\n\n说明中只提到第 3 版。'),
      utf8.encode(''),
      utf8.encode('<html>网络登录页面</html>'),
      [255],
      utf8.encode('# 用户须知\n\n本协议为第 3 版。'),
      utf8.encode('# 隐私政策\n\n本政策为第 4 版。'),
    ];
    final service = LegalDocumentService(
      minimumVersion: 3,
      serverBaseUrl: () async => 'https://first.test',
      httpClient: MockClient(
        (_) async => http.Response.bytes(payloads.removeAt(0), 200),
      ),
      bundled: (kind) async => '随包的${kind.title}',
    );
    addTearDown(service.dispose);
    while (payloads.length > 2) {
      expect(await service.load(LegalDocumentKind.terms), '随包的用户须知');
      expect(service.usingBundled, isTrue);
    }
    expect(await service.load(LegalDocumentKind.terms), contains('本协议为第 3 版'));
    expect(service.usingBundled, isFalse);
    expect(
      await service.load(LegalDocumentKind.privacy),
      contains('本政策为第 4 版'),
    );
  });

  test('更换服务地址后不沿用其他实例的正文或链接', () async {
    var url = 'https://first.test';
    final service = LegalDocumentService(
      minimumVersion: 3,
      serverBaseUrl: () async => url,
      httpClient: MockClient(
        (r) async => http.Response.bytes(
          utf8.encode('# 用户须知\n\n${r.url.host} 本协议为第 3 版。'),
          200,
        ),
      ),
      bundled: (kind) async => '随包的${kind.title}',
    );
    addTearDown(service.dispose);
    expect(await service.load(LegalDocumentKind.terms), contains('first.test'));
    url = 'https://second.test/custom';
    expect(
      await service.load(LegalDocumentKind.terms),
      contains('second.test'),
    );
    expect(
      service.lastUri,
      Uri.parse('https://second.test/custom/legal/terms'),
    );
    url = '';
    expect(await service.load(LegalDocumentKind.terms), '随包的用户须知');
    expect(service.lastUri, isNull);
  });

  test('请求失败时回退随包内置正文，不留在打不开的一页', () async {
    final service = LegalDocumentService(
      minimumVersion: 3,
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
      minimumVersion: 3,
      serverBaseUrl: () async => '',
      bundled: (kind) async => '随包的${kind.title}',
    );
    addTearDown(service.dispose);

    expect(await service.load(LegalDocumentKind.privacy), '随包的隐私政策');
    expect(service.lastUri, isNull, reason: '地址不可用时不留可以打开的旧链接');
  });

  test('随包正文也读不出来时保留服务端的失败原因', () async {
    final service = LegalDocumentService(
      minimumVersion: 3,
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
      minimumVersion: 3,
      serverBaseUrl: () async => 'https://server.test',
      httpClient: MockClient((request) async {
        requests++;
        if (requests == 1) return http.Response('', 503);
        return http.Response.bytes(
          utf8.encode('# 用户须知\n\n服务端新版。本协议为第 4 版。'),
          200,
        );
      }),
      bundled: (kind) async => '# 用户须知\n\n随包正文。',
    );
    addTearDown(service.dispose);

    expect(await service.load(LegalDocumentKind.terms), contains('随包正文。'));
    expect(await service.load(LegalDocumentKind.terms), contains('服务端新版。'));
    expect(requests, 2, reason: '副本不进十分钟缓存，服务端恢复后立刻换回');
  });

  test('服务地址为空或格式不对时标记需要检查服务地址', () async {
    for (final raw in [
      '',
      'not a url',
      'file:///tmp/demo',
      'https:///demo',
      'https://name@server.test',
    ]) {
      final service = LegalDocumentService(
        minimumVersion: 3,
        serverBaseUrl: () async => raw,
      );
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
      minimumVersion: 3,
      serverBaseUrl: () async => 'https://server.test',
      httpClient: MockClient((request) async {
        requests++;
        if (requests == 1) return http.Response('', 503);
        return http.Response.bytes(
          utf8.encode('# 用户须知\n\n账号是可选的。本协议为第 3 版。'),
          200,
        );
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
