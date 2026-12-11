import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/legal_document_service.dart';
import 'package:zhixin/ui/legal_document.dart';
import 'package:zhixin/ui/markdown_text.dart';

import '../support/ui_harness.dart';

/// 直接返回正文或抛出读取失败的来源；第二个用例用它模拟“先失败、重新加载之后成功”。
class _FakeSource implements LegalDocumentSource {
  _FakeSource(this.responses);

  final List<Object> responses;
  int calls = 0;
  Uri? _last;

  @override
  Uri? get lastUri => _last;

  @override
  Future<String> load(LegalDocumentKind kind) async {
    final response = responses[calls.clamp(0, responses.length - 1)];
    calls += 1;
    _last = Uri.parse('http://server.test/legal/terms');
    if (response is LegalDocumentUnavailable) throw response;
    return response as String;
  }
}

void main() {
  testWidgets('正文读不到时给出重新加载，再试一次成功之后显示正文', (tester) async {
    final source = _FakeSource([
      const LegalDocumentUnavailable('请求超时'),
      '# 用户须知\n\n账号是可选的。',
    ]);
    await tester.pumpWidget(
      pageHost(LegalDocumentPage.terms(source: source, allowAgree: false)),
    );
    await tester.pumpAndSettle();

    expect(find.text('这一页暂时打不开'), findsOneWidget);
    expect(find.text('重新加载'), findsOneWidget);
    expect(find.textContaining('请求超时'), findsOneWidget);
    expect(
      find.textContaining('server.test/legal/terms'),
      findsOneWidget,
      reason: '失败页给出这次读取的地址，可以复制到浏览器',
    );

    await tester.tap(find.text('重新加载'));
    await tester.pumpAndSettle();

    expect(source.calls, 2);
    expect(find.text('这一页暂时打不开'), findsNothing);
    expect(find.byType(MarkdownText), findsOneWidget);
  });

  testWidgets('正文读到之后直接显示，不再出现加载中的骨架', (tester) async {
    final source = _FakeSource(['# 隐私政策\n\n知新本地优先。']);
    await tester.pumpWidget(
      pageHost(LegalDocumentPage.privacy(source: source)),
    );
    await tester.pumpAndSettle();

    expect(source.calls, 1);
    expect(find.byType(MarkdownText), findsOneWidget);
    expect(find.text('重新加载'), findsNothing);
  });

  testWidgets('正文开头与页名相同的一级标题不再显示', (tester) async {
    final source = _FakeSource(['# 用户须知\n\n最后更新：2026-11-26\n\n账号是可选的。']);
    await tester.pumpWidget(
      pageHost(LegalDocumentPage.terms(source: source, allowAgree: false)),
    );
    await tester.pumpAndSettle();

    final body = tester.widget<MarkdownText>(find.byType(MarkdownText)).text;
    expect(body, isNot(startsWith('# 用户须知')), reason: '顶栏已经写过这一页的标题');
    expect(body, contains('最后更新：2026-11-26'), reason: '标题下面的正文照常显示');
    expect(body, contains('账号是可选的。'));
  });

  testWidgets('一级标题与页名不同时保留', (tester) async {
    final source = _FakeSource(['# 隐私政策（2027 版）\n\n知新本地优先。']);
    await tester.pumpWidget(
      pageHost(LegalDocumentPage.privacy(source: source)),
    );
    await tester.pumpAndSettle();

    final body = tester.widget<MarkdownText>(find.byType(MarkdownText)).text;
    expect(body, startsWith('# 隐私政策（2027 版）'), reason: '文字不同就不是同一个标题');
  });
}
