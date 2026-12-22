// 法律正文页在读到正文之前的几条例外：来源抛出意外错误、交给系统浏览器时抛出
// 平台异常、同意状态写不进去。连同正文开头有空行时的同名一级标题，都只在这一页
// 上说明，不把已经显示的正文换成空白。

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/application/legal_document_service.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/theme_preference_controller.dart';
import 'package:zhixin/ui/features/legal_document.dart';
import 'package:zhixin/ui/shared/markdown_text.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 直接返回正文或抛出的来源；[lastUri] 在第一次读取之后给出，失败页据此决定
/// 要不要提供“用浏览器打开”。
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
    if (response is Exception || response is Error) throw response;
    return response as String;
  }
}

void main() {
  registerWorkspaceTests();

  late GlobalKey<NavigatorState> navigator;

  setUp(() {
    useFakeSecureStorage();
    navigator = GlobalKey<NavigatorState>();
  });

  Future<void> pumpDocument(
    WidgetTester tester,
    LegalDocumentSource source,
  ) async {
    scope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(390, 1600),
      home: LegalDocumentPage.terms(source: source, allowAgree: false),
    );
    await waitFor(tester, find.text('这一页暂时打不开'), rounds: 150);
  }

  testWidgets('来源抛出意外错误时给出统一说明，可以重新加载再试', (tester) async {
    final source = _FakeSource([
      StateError('测试注入：读取实现抛出了意外错误'),
      '# 用户须知\n\n账号是可选的。',
    ]);
    await pumpDocument(tester, source);

    expect(find.text('这一页暂时打不开'), findsOneWidget);
    expect(find.textContaining('打开用户须知没有完成'), findsOneWidget);
    expect(find.textContaining('没有显示任何正文，应用内的数据没有改动'), findsOneWidget);
    expect(find.textContaining('可以检查网络后重新加载'), findsOneWidget);
    expect(find.byType(MarkdownText), findsNothing, reason: '失败时不显示旧正文');

    await tester.tap(find.text('重新加载'));
    await tester.pumpAndSettle();
    await waitFor(tester, find.byType(MarkdownText), rounds: 150);
    expect(source.calls, 2);
    expect(find.text('这一页暂时打不开'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('系统浏览器抛出平台异常时用短提示说明并给出下一步', (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/url_launcher'),
      (call) async {
        if (call.method == 'launch') {
          throw PlatformException(code: '测试注入：系统浏览器打不开');
        }
        return null;
      },
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'),
        null,
      ),
    );
    final source = _FakeSource([const LegalDocumentUnavailable('请求超时')]);
    await pumpDocument(tester, source);

    await tester.tap(find.text('用浏览器打开'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('用浏览器打开用户须知没有完成'), findsOneWidget);
    expect(find.textContaining('当前页面没有改动'), findsOneWidget);
    expect(find.textContaining('可以复制地址到浏览器打开'), findsOneWidget);
    // 短提示收起之前把计时器走完，不留给用例收尾检查。
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  testWidgets('保存同意状态失败时留在文档页说明，可以再点一次', (tester) async {
    final networkAllowed = ValueNotifier(false);
    addTearDown(networkAllowed.dispose);
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final themeMode = ThemePreferenceController.mode();
    final themeAccent = ThemePreferenceController.accent();
    addTearDown(themeMode.dispose);
    addTearDown(themeAccent.dispose);
    final source = _FakeSource(['# 用户须知\n\n账号是可选的。']);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: zhixinTheme,
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: const [
            ...GlobalMaterialLocalizations.delegates,
            forui.FLocalizations.delegate,
          ],
          builder: (context, child) => forui.FTheme(
            data: zhixinForuiTheme,
            child: forui.FToaster(
              child: AppScope(
                themeMode: themeMode,
                themeAccent: themeAccent,
                networkAllowed: networkAllowed,
                // 同意状态写不进设备文件：页面要留在原地说明，而不是当作已经同意。
                onAgreeTerms: () async => throw StateError('测试注入：写盘失败'),
                child: child!,
              ),
            ),
          ),
          home: LegalDocumentPage.terms(source: source),
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('同意并恢复联网'), rounds: 150);
    expect(find.textContaining('你现在只在本机使用'), findsOneWidget);

    await tester.ensureVisible(find.text('同意并恢复联网'));
    await tester.tap(find.text('同意并恢复联网'));
    await tester.pumpAndSettle();

    expect(find.textContaining('保存用户须知的同意状态没有完成'), findsOneWidget);
    expect(find.textContaining('仍然只在本机使用'), findsOneWidget);
    expect(find.textContaining('可以再点一次同意'), findsOneWidget);
    final retry = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '同意并恢复联网'),
    );
    expect(retry.onPress, isNotNull, reason: '写盘失败之后还能再点一次同意');
    expect(
      find.textContaining('你现在只在本机使用'),
      findsOneWidget,
      reason: '没有当作已经同意',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('正文开头有空行时照样只去掉与页名相同的那一行标题', (tester) async {
    final source = _FakeSource(['\n\n# 用户须知\n\n最后更新：2026-11-26\n\n账号是可选的。']);
    await tester.pumpWidget(
      pageHost(LegalDocumentPage.terms(source: source, allowAgree: false)),
    );
    await tester.pumpAndSettle();

    final body = tester.widget<MarkdownText>(find.byType(MarkdownText)).text;
    expect(body, isNot(startsWith('# 用户须知')), reason: '顶栏已经写过这一页的标题');
    expect(body, contains('最后更新：2026-11-26'));
    expect(body, contains('账号是可选的。'));
    expect(tester.takeException(), isNull);
  });
}
