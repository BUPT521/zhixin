import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart'
    show
        CodeTextSpan,
        GptMarkdownConfig,
        InlineDirective,
        LinkTextSpan,
        TappableTextSpan;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/markdown_extensions.dart';
import 'package:zhixin/ui/shared/streaming_markdown.dart';

/// 正文组件的最小宿主：缩进与主题由调用方决定，方便换配置观察缓存是否失效。
Widget _host(Widget child) => MaterialApp(
  theme: zhixinTheme,
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

Widget _body(
  String text, {
  bool streaming = true,
  bool useDollarSignsForLatex = true,
  Duration fadeDuration = const Duration(milliseconds: 220),
  bool withStyle = true,
  bool html = true,
  bool withInlinePatterns = true,
  List<InlineDirective>? directives,
  void Function(String url, String title)? onLinkTap,
}) {
  final config = GptMarkdownConfig(
    style: withStyle ? zhixinTheme.textTheme.bodyMedium : null,
    html: html,
    htmlTags: html ? zhixinHtmlTags : null,
    inlinePatterns: withInlinePatterns ? zhixinInlinePatterns : null,
    inlineDirectives: directives,
    onLinkTap: onLinkTap,
    onLatexTap: (_) {},
    inlineSourceTagBuilder: (details) =>
        TappableTextSpan(text: details.id, style: details.style),
  );
  return _host(
    StreamingMarkdownBody(
      text: text,
      streaming: streaming,
      fadeDuration: fadeDuration,
      useDollarSignsForLatex: useDollarSignsForLatex,
      config: config,
    ),
  );
}

Finder _formula() => find.byWidgetPredicate(
  (widget) =>
      widget is MouseRegion && widget.cursor == SystemMouseCursors.click,
);

/// 正文里每个文字片段的透明度；渐显中的字不到 1，落定后为 1。
List<double> _alphas(WidgetTester tester) {
  final result = <double>[];
  for (final rich in tester.widgetList<RichText>(
    find.descendant(
      of: find.byType(StreamingMarkdownBody),
      matching: find.byWidgetPredicate((widget) => widget is RichText),
    ),
  )) {
    void walk(InlineSpan span) {
      if (span is TextSpan) {
        final text = span.text;
        if (text != null && text.isNotEmpty) {
          result.add(span.style?.color?.a ?? 1);
        }
        for (final child in span.children ?? const <InlineSpan>[]) {
          walk(child);
        }
      }
    }

    walk(rich.text);
  }
  return result;
}

String _plain(WidgetTester tester) {
  final buffer = StringBuffer();
  for (final rich in tester.widgetList<RichText>(
    find.descendant(
      of: find.byType(StreamingMarkdownBody),
      matching: find.byWidgetPredicate((widget) => widget is RichText),
    ),
  )) {
    buffer.write(rich.text.toPlainText(includeSemanticsLabels: false));
  }
  return buffer.toString();
}

void main() {
  setUp(streamingMarkdownDiagnostics.reset);

  testWidgets('渐显中的行内代码、链接与可点片段都按原类型重建，点按与样式不丢', (tester) async {
    const prefix = '先看';
    const tail = ' `代码` 与 [官网](https://example.com/doc) 以及参考[1]。';
    await tester.pumpWidget(_body(prefix));
    await tester.pump();
    await tester.pumpWidget(_body('$prefix$tail'));

    var codeSpans = 0;
    var linkSpans = 0;
    var tappableSpans = 0;
    for (var frame = 0; frame < 400; frame++) {
      await tester.pump(const Duration(milliseconds: 1));
      for (final rich in tester.widgetList<RichText>(
        find.descendant(
          of: find.byType(StreamingMarkdownBody),
          matching: find.byWidgetPredicate((widget) => widget is RichText),
        ),
      )) {
        void walk(InlineSpan span) {
          if (span is CodeTextSpan && span.children != null) codeSpans += 1;
          if (span is LinkTextSpan && span.children != null) linkSpans += 1;
          if (span is TappableTextSpan &&
              span is! LinkTextSpan &&
              span.children != null) {
            tappableSpans += 1;
          }
          if (span is TextSpan && span.children != null) {
            for (final child in span.children!) {
              walk(child);
            }
          }
        }

        walk(rich.text);
      }
    }

    expect(codeSpans, greaterThan(0), reason: '行内代码在渐显时仍是代码片段');
    expect(linkSpans, greaterThan(0), reason: '链接在渐显时仍带地址');
    expect(tappableSpans, greaterThan(0), reason: '引用角标在渐显时仍可点');

    await tester.pump(const Duration(seconds: 2));
    final rich = tester
        .widgetList<RichText>(
          find.descendant(
            of: find.byType(StreamingMarkdownBody),
            matching: find.byWidgetPredicate((widget) => widget is RichText),
          ),
        )
        .first;
    final alphas = <double>[];
    void walkAlpha(InlineSpan span) {
      if (span is TextSpan) {
        if (span.text != null && span.text!.isNotEmpty) {
          alphas.add(span.style?.color?.a ?? 1);
        }
        for (final child in span.children ?? const <InlineSpan>[]) {
          walkAlpha(child);
        }
      }
    }

    walkAlpha(rich.text);
    expect(alphas.every((alpha) => alpha >= 1), isTrue, reason: '渐显结束后完全可见');
    expect(tester.takeException(), isNull);
  });

  testWidgets('中文渐显逐帧扫过代理对与中英混排，不拆代理对也不越过句读标点', (tester) async {
    // 先挂一段已落定的正文，再整段追加，让每个字都有自己的渐显时间点；
    // 按 1 毫秒一帧扫过去，正好覆盖到每一个落定位置。
    const prefix = '已经读完。';
    const tail = '“好。“word。😀，English words。结尾';
    await tester.pumpWidget(_body(prefix));
    await tester.pump();
    await tester.pumpWidget(_body('$prefix$tail'));
    for (var frame = 0; frame < 600; frame++) {
      await tester.pump(const Duration(milliseconds: 1));
      expect(tester.takeException(), isNull, reason: '第 $frame 帧渐显');
    }
    expect(_plain(tester), contains('😀'));
    expect(_plain(tester), contains('English words。'));
    expect(_plain(tester), contains('“'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('自定义行内指令先屏蔽再还原，渐显能看到指令内部的文字', (tester) async {
    // 指令的正文不是 Markdown，解析前先整个换成替身；渐显要进到替身还原后
    // 的 span 里，指令前后与内部文字的排版都不受影响。
    final directive = InlineDirective(
      open: '\u{E200}',
      close: '\u{E201}',
      builder: (context, payload, style) => TextSpan(
        text: '前缀$payload',
        style: style,
        children: [TextSpan(text: '后缀', style: style)],
      ),
    );
    Widget build(String text) => _body(text, directives: [directive]);

    await tester.pumpWidget(build('先看'));
    await tester.pump();
    await tester.pumpWidget(build('先看\u{E200}中\u{E201}结束'));
    for (var frame = 0; frame < 300; frame++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    await tester.pump(const Duration(seconds: 1));

    expect(find.textContaining('前缀中', findRichText: true), findsOneWidget);
    expect(find.textContaining('后缀', findRichText: true), findsOneWidget);
    expect(find.textContaining('结束', findRichText: true), findsOneWidget);
    expect(find.textContaining('\u{E200}', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('正文没有 Material 祖先时自己补一层透明的 Material', (tester) async {
    final config = GptMarkdownConfig(
      style: const TextStyle(fontSize: 14, color: Color(0xFF111111)),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: DefaultTextStyle(
            style: const TextStyle(fontSize: 14, color: Color(0xFF111111)),
            child: StreamingMarkdownBody(
              text: '没有 Material 祖先的正文。',
              streaming: false,
              config: config,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('没有 Material 祖先的正文。', findRichText: true),
      findsOneWidget,
    );
    expect(find.byType(Material), findsOneWidget, reason: '正文自己补的透明 Material');
    expect(tester.takeException(), isNull);
  });

  testWidgets('淡入时长设为零时不再排渐显，一次落定全部文字', (tester) async {
    await tester.pumpWidget(
      _body('先看', fadeDuration: Duration.zero, withStyle: false),
    );
    await tester.pump();
    await tester.pumpWidget(
      _body('先看后面这些字', fadeDuration: Duration.zero, withStyle: false),
    );
    await tester.pump(const Duration(milliseconds: 16));
    expect(_alphas(tester).every((alpha) => alpha >= 1), isTrue);
    expect(find.textContaining('后面这些字', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('正文没有显式样式时沿用外层默认文字颜色，渐显不出错', (tester) async {
    await tester.pumpWidget(_body('先看', withStyle: false));
    await tester.pump();
    await tester.pumpWidget(_body('先看没有样式的正文也在渐显', withStyle: false));
    await tester.pump(const Duration(milliseconds: 60));
    final alphas = _alphas(tester);
    expect(
      alphas.any((alpha) => alpha > 0 && alpha < 1),
      isTrue,
      reason: '仍在渐显',
    );
    await tester.pump(const Duration(seconds: 1));
    expect(_alphas(tester).every((alpha) => alpha >= 1), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('正文里的链接点按把地址与标题交给当前这一版配置', (tester) async {
    final tapped = <(String, String)>[];
    await tester.pumpWidget(
      _body(
        '[官网](https://example.com/doc)',
        streaming: false,
        onLinkTap: (url, title) => tapped.add((url, title)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('官网', findRichText: true));
    await tester.pumpAndSettle();
    expect(tapped, [('https://example.com/doc', '官网')]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('美元公式开关变化时整篇重新解析，旧公式按文字显示', (tester) async {
    await tester.pumpWidget(_body(r'看 $x$ 结束', useDollarSignsForLatex: true));
    await tester.pumpAndSettle();
    expect(_formula(), findsOneWidget);
    expect(streamingMarkdownDiagnostics.parses, 1);

    await tester.pumpWidget(_body(r'看 $x$ 结束', useDollarSignsForLatex: false));
    await tester.pumpAndSettle();
    expect(_formula(), findsNothing);
    expect(find.textContaining(r'$x$', findRichText: true), findsOneWidget);
    expect(streamingMarkdownDiagnostics.parses, 2, reason: '解析文档随开关作废');
    expect(tester.takeException(), isNull);
  });

  testWidgets('行内扩展规则变化时整篇重新解析，旧的高亮退回原文', (tester) async {
    await tester.pumpWidget(_body('看 ==重点内容== 结束', streaming: false));
    await tester.pumpAndSettle();
    expect(find.textContaining('==', findRichText: true), findsNothing);
    expect(streamingMarkdownDiagnostics.parses, 1);

    await tester.pumpWidget(
      _body('看 ==重点内容== 结束', streaming: false, withInlinePatterns: false),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('==重点内容==', findRichText: true), findsOneWidget);
    expect(streamingMarkdownDiagnostics.parses, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('淡入时长变化后按新的时长收尾，剩余文字更快落定', (tester) async {
    await tester.pumpWidget(_body('先看'));
    await tester.pump();
    await tester.pumpWidget(_body('先看后面还有一长串文字要渐显'));
    await tester.pump(const Duration(milliseconds: 80));
    expect(_alphas(tester).any((alpha) => alpha > 0 && alpha < 1), isTrue);

    await tester.pumpWidget(
      _body('先看后面还有一长串文字要渐显', fadeDuration: const Duration(milliseconds: 40)),
    );
    await tester.pump(const Duration(milliseconds: 60));
    expect(_alphas(tester).every((alpha) => alpha >= 1), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('完成态长回答逐帧补齐时中途卸载，补齐帧一并取消', (tester) async {
    final long = List.generate(
      16,
      (i) => '第 $i 段${'逐帧补齐的文字' * 20}',
    ).join('\n\n');
    await tester.pumpWidget(_body(long, streaming: false));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.takeException(), isNull);
  });

  testWidgets('大分片按段分帧期间卸载，不留待执行的下一帧', (tester) async {
    await tester.pumpWidget(_body('开头'));
    await tester.pump();
    final burst = List.generate(20, (i) => '第 $i 段${'连续正文' * 40}').join('\n\n');
    await tester.pumpWidget(_body('开头\n\n$burst'));
    // 不等到下一帧就卸载：分帧回调挂在状态上，销毁时要一并取消。
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('共享解析缓存超过上限后只保留最近的整段，重复的最近段不再解析', (tester) async {
    String paragraphs(int from, int to) =>
        [for (var i = from; i <= to; i++) '第 $i 段'].join('\n\n');
    // 512 段以内整篇进共享缓存；第 513 段落地时挤掉最旧的一段。
    await tester.pumpWidget(_body(paragraphs(0, 512), streaming: false));
    await tester.pumpAndSettle();
    final parsesAfterFirst = streamingMarkdownDiagnostics.parses;
    expect(parsesAfterFirst, 513);
    expect(streamingMarkdownDiagnostics.sharedDocumentHits, 0);

    // 新挂载只写最近保留的 1..512 段：全部命中共享缓存，一次也不重新解析。
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_body(paragraphs(1, 512), streaming: false));
    await tester.pumpAndSettle();
    expect(streamingMarkdownDiagnostics.parses, parsesAfterFirst);
    expect(streamingMarkdownDiagnostics.sharedDocumentHits, 512);
    expect(tester.takeException(), isNull);
  });

  testWidgets('整段淡入在透明度达到 1 及收尾时保留 FadeTransition 与段子树身份', (tester) async {
    await tester.pumpWidget(_body('开头'));
    await tester.pump();
    final burst = List.generate(
      8,
      (i) => '第 $i 段${'用于触发整段淡入的正文。' * 24}',
    ).join('\n\n');
    final fullText = '开头\n\n$burst';
    await tester.pumpWidget(_body(fullText));
    await tester.pump(const Duration(milliseconds: 16));

    final seg1Text = find.textContaining('第 0 段', findRichText: true);
    expect(seg1Text, findsOneWidget);
    final fadeFinder = find
        .ancestor(of: seg1Text, matching: find.byType(FadeTransition))
        .first;
    expect(fadeFinder, findsOneWidget);
    expect(
      tester.widget<FadeTransition>(fadeFinder).opacity.value,
      lessThan(1.0),
    );
    final renderObject = tester.renderObject(seg1Text);

    await tester.pump(const Duration(seconds: 2));
    expect(fadeFinder, findsOneWidget);
    expect(
      tester.widget<FadeTransition>(fadeFinder).opacity,
      same(kAlwaysCompleteAnimation),
    );
    expect(tester.renderObject(seg1Text), same(renderObject));

    await tester.pumpWidget(_body(fullText, streaming: false));
    await tester.pump();
    expect(fadeFinder, findsOneWidget);
    expect(
      tester.widget<FadeTransition>(fadeFinder).opacity,
      same(kAlwaysCompleteAnimation),
    );
    expect(tester.renderObject(seg1Text), same(renderObject));
    expect(tester.takeException(), isNull);
  });
}
