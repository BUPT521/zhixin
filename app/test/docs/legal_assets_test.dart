import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/application/legal_document_service.dart';
import 'package:zhixin/platform/legal_assets.dart';
import 'package:zhixin/platform/onboarding_store.dart';

/// 客户端随包内置的《用户须知》与《隐私政策》是服务端正文的逐字节副本。
///
/// 正文以 `server/internal/server/` 的两份 Markdown 为准，`tool/sync_legal_assets.dart`
/// 生成 `assets/legal/` 下的副本，断网时客户端回退显示它（ADR-0154 决定 4）。
/// 服务端改了正文而没有重新生成副本，或者副本被手改，都会在这里失败；先改服务端
/// 正文，再运行 `dart run tool/sync_legal_assets.dart`，两边放进同一次提交。
void main() {
  const documents = {'terms.md': '用户须知', 'privacy.md': '隐私政策'};

  for (final entry in documents.entries) {
    test('assets/legal/${entry.key} 与 ${entry.value} 服务端正文逐字节一致', () {
      final source = File('../server/internal/server/${entry.key}');
      final asset = File('assets/legal/${entry.key}');
      expect(source.existsSync(), isTrue, reason: '找不到服务端正文 ${source.path}');
      expect(
        asset.existsSync(),
        isTrue,
        reason: '缺少随包副本 ${asset.path}，运行 dart run tool/sync_legal_assets.dart',
      );
      expect(
        asset.readAsStringSync(),
        source.readAsStringSync(),
        reason:
            '${entry.value}的随包副本与服务端正文不一致；'
            '运行 dart run tool/sync_legal_assets.dart 重新生成',
      );
      expect(asset.readAsStringSync(), contains('第 $kTermsVersion 版'));
    });
  }

  test('当前服务端的两份正文都能通过应用内的标题和版本核对', () async {
    final service = LegalDocumentService(
      minimumVersion: kTermsVersion,
      serverBaseUrl: () async => 'https://server.test',
      httpClient: MockClient((request) async {
        final name = request.url.pathSegments.last;
        final bytes = File('../server/internal/server/$name.md')
            .readAsBytesSync();
        return http.Response.bytes(bytes, 200);
      }),
    );
    addTearDown(service.dispose);
    for (final kind in LegalDocumentKind.values) {
      final text = await service.load(kind);
      expect(text, File(kind.assetPath).readAsStringSync());
      expect(service.usingBundled, isFalse);
    }
  });

  test('两份副本都在 pubspec.yaml 的 assets 声明目录里', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(
      pubspec,
      contains('assets/legal/'),
      reason: '新增的 assets/legal/ 没有声明，安装包里不会带这两份正文',
    );
  });

  testWidgets('两份随包正文能通过 rootBundle 读出来', (tester) async {
    for (final kind in LegalDocumentKind.values) {
      final text = await loadBundledLegalDocument(kind);
      expect(text, isNotNull, reason: '${kind.title} 的随包副本读不出来');
      expect(text!.trim(), isNotEmpty);
    }
  });
}
