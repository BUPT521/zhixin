import 'package:flutter/services.dart'
    show MethodCall, MethodChannel, PlatformException, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/markdown_text.dart';

/// url_launcher 的平台通道：不给实现时 `launchUrl` 会报错，用例按需要让它
/// 返回成功、失败或抛异常。
const MethodChannel _urlLauncherChannel = MethodChannel(
  'plugins.flutter.io/url_launcher',
);

TestDefaultBinaryMessenger get _messenger =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

Widget _app(
  String text, {
  bool dark = false,
  bool toast = true,
  bool reduceMotion = false,
  Widget? body,
}) => MediaQuery(
  data: MediaQueryData(disableAnimations: reduceMotion),
  child: MaterialApp(
    theme: dark ? zhixinDarkTheme : zhixinTheme,
    builder: (context, child) => forui.FTheme(
      data: dark ? zhixinDarkForuiTheme : zhixinForuiTheme,
      child: toast
          ? forui.FToaster(child: child ?? const SizedBox.shrink())
          : child ?? const SizedBox.shrink(),
    ),
    home: Scaffold(
      body: SingleChildScrollView(child: body ?? MarkdownText(text)),
    ),
  ),
);

Finder _sourceTag(int number) => find.byWidgetPredicate(
  (widget) => widget is Semantics && widget.properties.label == '引用 $number',
);

Finder _footnoteChip(int number) => find.byWidgetPredicate(
  (widget) => widget is Semantics && widget.properties.label == '脚注 $number',
);

/// 公式画成组件后带可点的鼠标指针；面板里的行内公式也用它找。
Finder _formula() => find.byWidgetPredicate(
  (widget) =>
      widget is MouseRegion && widget.cursor == SystemMouseCursors.click,
);

void main() {
  testWidgets('各种扩展容器按类型给出自己的标题与图标', (tester) async {
    const kinds = [
      'note',
      'tip',
      'important',
      'warning',
      'caution',
      'example',
      'definition',
      'theorem',
      'summary',
    ];
    final text = kinds
        .map((kind) => ':::$kind $kind 标题\n\n内容 $kind\n\n:::')
        .join('\n\n');
    await tester.pumpWidget(_app(text));
    await tester.pumpAndSettle();
    for (final kind in kinds) {
      expect(find.text('$kind 标题'), findsOneWidget, reason: '$kind 的标题');
      expect(
        find.textContaining('内容 $kind', findRichText: true),
        findsOneWidget,
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('HTML 的 details 没有 summary 时用默认标题，点开后才显示内容', (tester) async {
    await tester.pumpWidget(_app('<details>\n隐藏的说明文字\n</details>'));
    await tester.pumpAndSettle();
    expect(find.text('展开详情'), findsOneWidget);
    expect(
      find.textContaining('隐藏的说明文字', findRichText: true).hitTestable(),
      findsNothing,
    );

    await tester.tap(find.text('展开详情'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('隐藏的说明文字', findRichText: true).hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('容器嵌套五层时最内层按原文显示，不再递归解析 Markdown', (tester) async {
    const text =
        ':::note 一\n'
        ':::tip 二\n'
        ':::warning 三\n'
        ':::caution 四\n'
        ':::example 五\n'
        '**内层粗体**\n'
        ':::\n'
        ':::\n'
        ':::\n'
        ':::\n'
        ':::';
    await tester.pumpWidget(_app(text));
    await tester.pumpAndSettle();
    // 超过上限后最内层只画原文：Markdown 标记不再被解析成粗体。
    expect(find.textContaining('**内层粗体**', findRichText: true), findsOneWidget);
    expect(find.textContaining('内层粗体', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('容器随深浅主题重建时照常显示，嵌套层级不丢', (tester) async {
    const text = ':::note 外层\n\n:::tip 内层\n\n内容\n\n:::\n\n:::';
    await tester.pumpWidget(_app(text));
    await tester.pumpAndSettle();
    expect(find.text('外层'), findsOneWidget);
    expect(find.text('内层'), findsOneWidget);

    await tester.pumpWidget(_app(text, dark: true));
    await tester.pumpAndSettle();
    expect(find.text('外层'), findsOneWidget);
    expect(find.text('内层'), findsOneWidget);
    expect(find.textContaining('内容', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('引用角标缺链接时提示，http 与 mailto 链接都提供打开入口', (tester) async {
    await tester.pumpWidget(
      _app(
        '参考[1]与[2]与[3]。\n\n'
        '[2]: http://example.com/a\n\n'
        '[3]: mailto:hi@example.com',
      ),
    );
    await tester.pumpAndSettle();

    // 没有链接定义的角标只说明没带链接。
    await tester.tap(_sourceTag(1));
    await tester.pumpAndSettle();
    expect(find.text('引用 [1] 未附带链接'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 1));

    for (final (index, url) in [
      (2, 'http://example.com/a'),
      (3, 'mailto:hi@example.com'),
    ]) {
      await tester.tap(_sourceTag(index));
      await tester.pumpAndSettle();
      expect(find.text('引用 [$index]'), findsOneWidget);
      expect(find.text(url), findsOneWidget);
      expect(find.text('复制链接'), findsOneWidget);
      expect(find.text('打开链接'), findsOneWidget, reason: 'http 与 mailto 都提供打开');
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('引用面板复制链接后关闭并提示，打开链接交给系统', (tester) async {
    final copied = <String>[];
    var attempts = 0;
    var launched = <String>[];
    _messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        if (++attempts == 1) {
          throw PlatformException(code: 'clipboard_unavailable');
        }
        copied.add(call.arguments['text'] as String);
      }
      return null;
    });
    _messenger.setMockMethodCallHandler(_urlLauncherChannel, (call) async {
      if (call.method == 'launch') {
        launched.add(call.arguments['url'] as String);
        return true;
      }
      return null;
    });
    addTearDown(() {
      _messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      _messenger.setMockMethodCallHandler(_urlLauncherChannel, null);
    });

    await tester.pumpWidget(_app('参考[1]。\n\n[1]: https://example.com/doc'));
    await tester.pumpAndSettle();

    await tester.tap(_sourceTag(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制链接'));
    await tester.pumpAndSettle();
    expect(find.text('复制失败，请重试'), findsOneWidget);
    expect(find.text('引用 [1]'), findsOneWidget);
    expect(copied, isEmpty);
    await tester.tap(find.text('复制链接'));
    await tester.pumpAndSettle();
    expect(copied, ['https://example.com/doc']);
    expect(find.text('已复制链接'), findsOneWidget);
    expect(find.text('引用 [1]'), findsNothing, reason: '复制后面板关闭');

    await tester.tap(_sourceTag(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开链接'));
    await tester.pumpAndSettle();
    expect(launched, ['https://example.com/doc']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('脚注面板复制内容，面板里的公式与链接仍可点开', (tester) async {
    final copied = <String>[];
    var launched = <String>[];
    _messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add(call.arguments['text'] as String);
      }
      return null;
    });
    _messenger.setMockMethodCallHandler(_urlLauncherChannel, (call) async {
      if (call.method == 'launch') {
        launched.add(call.arguments['url'] as String);
        return true;
      }
      return null;
    });
    addTearDown(() {
      _messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      _messenger.setMockMethodCallHandler(_urlLauncherChannel, null);
    });

    await tester.pumpWidget(
      _app(
        '参考[^1]。\n\n'
        '[^1]: 见 [1] 与 \$x\$ 与 [帮助](https://example.com/help)',
      ),
    );
    await tester.pumpAndSettle();

    // 脚注里的公式在面板里也能点开公式详情。
    await tester.tap(_footnoteChip(1));
    await tester.pumpAndSettle();
    expect(find.text('脚注 [1]'), findsOneWidget);
    expect(_sourceTag(1), findsWidgets, reason: '脚注正文里的引用角标照常画');
    await tester.tap(_formula().last);
    await tester.pumpAndSettle();
    expect(find.text('行内公式'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    // 脚注里的链接照常交给系统打开。
    await tester.tap(_footnoteChip(1));
    await tester.pumpAndSettle();
    final link = tester.getRect(
      find.textContaining('帮助', findRichText: true).last,
    );
    await tester.tapAt(Offset(link.right - 8, link.center.dy));
    await tester.pumpAndSettle();
    expect(launched, ['https://example.com/help']);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    // 复制脚注内容：保留定义里的原始 Markdown。
    await tester.tap(_footnoteChip(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制内容'));
    await tester.pumpAndSettle();
    expect(copied, ['见 [1] 与 \$x\$ 与 [帮助](https://example.com/help)']);
    expect(find.text('已复制脚注内容'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('脚注定义只有空白时点开提示没有内容', (tester) async {
    await tester.pumpWidget(_app('[^1]:   \n\n参考[^1]。'));
    await tester.pumpAndSettle();
    expect(_footnoteChip(1), findsOneWidget);
    await tester.tap(_footnoteChip(1));
    await tester.pumpAndSettle();
    expect(find.text('未找到脚注 [1] 的内容'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('公式面板复制 LaTeX 与点中的局部，关闭后提示已复制', (tester) async {
    final copied = <String>[];
    _messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => _messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(_app(r'$$a + \frac{b}{c}$$'));
    await tester.pumpAndSettle();
    final math = tester.getRect(_formula().first);

    await tester.tapAt(math.center);
    await tester.pumpAndSettle();
    expect(find.text('块级公式'), findsOneWidget);
    // 点在分式上时按钮给出“复制部分”，复制整式则给“复制 LaTeX”。
    expect(find.text('复制部分'), findsOneWidget);
    await tester.tap(find.text('复制部分'));
    await tester.pumpAndSettle();
    expect(copied, hasLength(1));
    expect(copied.single, isNotEmpty);
    expect(copied.single, isNot(r'a + \frac{b}{c}'), reason: '复制的是点中的局部');
    expect(find.text('已复制选中部分'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 1));

    await tester.tapAt(math.center);
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制 LaTeX'));
    await tester.pumpAndSettle();
    expect(copied.last, r'a + \frac{b}{c}');
    expect(find.text('已复制 LaTeX'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('外链图片点按交给系统打开，不构建网络图片', (tester) async {
    var launched = <String>[];
    _messenger.setMockMethodCallHandler(_urlLauncherChannel, (call) async {
      if (call.method == 'launch') {
        launched.add(call.arguments['url'] as String);
        return true;
      }
      return null;
    });
    addTearDown(
      () => _messenger.setMockMethodCallHandler(_urlLauncherChannel, null),
    );

    await tester.pumpWidget(_app('看图 ![截图](https://example.com/a.png) 结束'));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNothing);
    await tester.tap(find.textContaining('外链图片', findRichText: true));
    await tester.pumpAndSettle();
    expect(launched, ['https://example.com/a.png']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('链接格式不支持时只提示，没有可用应用或平台报错时也提示', (tester) async {
    await tester.pumpWidget(_app('[示例](ftp://example.com/a)'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('示例', findRichText: true));
    await tester.pumpAndSettle();
    expect(find.text('这个链接的格式不支持打开'), findsOneWidget);

    Future<void> tapLinkWith(
      Future<Object?> Function(MethodCall call) handler,
    ) async {
      _messenger.setMockMethodCallHandler(_urlLauncherChannel, handler);
      await tester.pumpWidget(_app('[官网](https://example.com/doc)'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('官网', findRichText: true));
      await tester.pumpAndSettle();
      expect(find.text('没有可以打开这个链接的应用'), findsWidgets);
      _messenger.setMockMethodCallHandler(_urlLauncherChannel, null);
    }

    // 系统说没有应用可以打开。
    await tapLinkWith((call) async => call.method == 'launch' ? false : null);
    // 平台通道直接报错，同样给一句可读的提示。
    await tapLinkWith((call) async {
      if (call.method == 'launch') {
        throw PlatformException(code: 'LaunchFailed', message: 'no app');
      }
      return null;
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('生成首字前的等待提示按阶段文字排版', (tester) async {
    await tester.pumpWidget(
      _app('', body: const StreamingWaitingIndicator(label: '正在唤醒伙伴')),
    );
    await tester.pump();
    expect(find.text('正在唤醒伙伴'), findsOneWidget);
    expect(find.byType(StreamingHint), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
