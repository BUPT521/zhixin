import 'package:zhixin/ui/design/zhixin_header.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/application/legal_document_service.dart';
import 'package:zhixin/platform/onboarding_store.dart';
import 'package:zhixin/ui/features/legal_document.dart';
import 'package:zhixin/ui/shared/markdown_text.dart';
import 'package:zhixin/ui/design/theme.dart';

import '../support/ui_harness.dart';

/// 直接返回正文或抛出读取失败的来源；第二个用例用它模拟“先失败、重新加载之后成功”。
class _FakeSource implements LegalDocumentSource {
  _FakeSource(this.responses, {this.resolvesUri = true});

  final List<Object> responses;
  final bool resolvesUri;
  int calls = 0;
  Uri? _last;

  @override
  Uri? get lastUri => _last;

  @override
  Future<String> load(LegalDocumentKind kind) async {
    final response = responses[calls.clamp(0, responses.length - 1)];
    calls += 1;
    _last = resolvesUri ? Uri.parse('http://server.test/legal/terms') : null;
    if (response is LegalDocumentUnavailable) throw response;
    return response as String;
  }
}

/// 失败页在顶部说明之外还需要短提示宿主，模拟“浏览器打不开”时要看到提示。
Widget _toasterHost(Widget child) => MaterialApp(
  theme: zhixinTheme,
  locale: const Locale('zh', 'CN'),
  supportedLocales: const [Locale('zh', 'CN')],
  localizationsDelegates: const [
    ...GlobalMaterialLocalizations.delegates,
    forui.FLocalizations.delegate,
  ],
  builder: (context, child) => forui.FTheme(
    data: zhixinForuiTheme,
    child: forui.FToaster(child: child!),
  ),
  home: child,
);

void main() {
  testWidgets('无法联网时正文页标明内置来源和版本，并保留完整内容', (tester) async {
    final source = LegalDocumentService(
      minimumVersion: kTermsVersion,
      serverBaseUrl: () async => '',
      bundled: (kind) async => '# ${kind.title}\n\n离线也能核对原件传输范围。',
    );
    addTearDown(source.dispose);
    await tester.pumpWidget(
      pageHost(LegalDocumentPage.privacy(source: source)),
    );
    await tester.pumpAndSettle();
    expect(find.text('当前显示应用内置的第 $kTermsVersion 版。'), findsOneWidget);
    final body = tester.widget<MarkdownText>(find.byType(MarkdownText)).text;
    expect(body, contains('离线也能核对原件传输范围。'));
    expect(find.text('重新加载'), findsNothing);
  });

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
    expect(find.textContaining('请重新加载，或用浏览器打开'), findsOneWidget);
    expect(find.text('用浏览器打开'), findsOneWidget);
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

  testWidgets('重新加载仍然失败时留在失败页，不显示旧正文', (tester) async {
    final source = _FakeSource([
      const LegalDocumentUnavailable('请求超时'),
      const LegalDocumentUnavailable('请求超时'),
    ]);
    await tester.pumpWidget(
      pageHost(LegalDocumentPage.terms(source: source, allowAgree: false)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('重新加载'));
    await tester.pumpAndSettle();

    expect(source.calls, 2);
    expect(find.text('这一页暂时打不开'), findsOneWidget);
    expect(find.textContaining('请求超时'), findsOneWidget);
    expect(find.text('重新加载'), findsOneWidget);
    expect(find.byType(MarkdownText), findsNothing);
  });

  testWidgets('服务地址不可用时提示先检查服务地址，不提供浏览器打开', (tester) async {
    final source = _FakeSource([
      const LegalDocumentUnavailable('服务地址还没有配置', needsServerAddress: true),
    ], resolvesUri: false);
    await tester.pumpWidget(
      pageHost(LegalDocumentPage.terms(source: source, allowAgree: false)),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('服务地址还没有配置'), findsOneWidget);
    expect(find.textContaining('请检查服务地址后重新加载'), findsOneWidget);
    expect(find.text('重新加载'), findsOneWidget);
    expect(find.text('用浏览器打开'), findsNothing);
  });

  testWidgets('系统浏览器打不开时给出复制地址的下一步', (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/url_launcher'),
      (call) async => call.method == 'launch' ? false : null,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'),
        null,
      ),
    );
    final source = _FakeSource([const LegalDocumentUnavailable('请求超时')]);
    await tester.pumpWidget(
      _toasterHost(LegalDocumentPage.terms(source: source, allowAgree: false)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('用浏览器打开'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('没有可打开网页的应用，请复制地址到浏览器打开。'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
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
  testWidgets('法律正文初始不被页头遮挡且可滚动', (tester) async {
    final source = _FakeSource([
      '# 用户须知\n\n${List.filled(40, '测试正文').join('\n\n')}',
    ]);
    await tester.pumpWidget(
      pageHost(LegalDocumentPage.terms(source: source, allowAgree: false)),
    );
    await tester.pumpAndSettle();
    final header = find.byType(ZhixinHeader);
    final body = find.byType(MarkdownText);
    expect(
      tester.getTopLeft(body).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(header).dy),
    );
    final initialY = tester.getTopLeft(body).dy;
    await tester.drag(find.byType(ListView).first, const Offset(0, -160));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(body).dy, lessThan(initialY));
  });
  testWidgets('法律页面加载失败卡片不被页头遮挡', (tester) async {
    final source = _FakeSource([const LegalDocumentUnavailable('请求超时')]);
    await tester.pumpWidget(
      pageHost(LegalDocumentPage.terms(source: source, allowAgree: false)),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byType(forui.FCard)).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.byType(ZhixinHeader)).dy),
    );
  });
}
