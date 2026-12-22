import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:gpt_markdown/gpt_markdown.dart' show GptMarkdownConfig;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/markdown_extensions.dart';
import 'package:zhixin/ui/shared/markdown_text.dart';
import 'package:zhixin/ui/shared/streaming_markdown.dart';

Widget _app(String text, {bool streaming = true, bool dark = false}) =>
    MediaQuery(
      data: const MediaQueryData(disableAnimations: false),
      child: MaterialApp(
        theme: dark ? zhixinDarkTheme : zhixinTheme,
        builder: (context, child) => forui.FTheme(
          data: dark ? zhixinDarkForuiTheme : zhixinForuiTheme,
          child: child ?? const SizedBox.shrink(),
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: MarkdownText(text, streaming: streaming),
          ),
        ),
      ),
    );

/// 直接观察流式正文的分段与暂存，绕开 MarkdownText 预设的配置。
Widget _body(
  String text, {
  bool streaming = true,
  bool useDollarSignsForLatex = true,
}) => MediaQuery(
  data: const MediaQueryData(disableAnimations: true),
  child: MaterialApp(
    theme: zhixinTheme,
    home: Scaffold(
      body: StreamingMarkdownBody(
        text: text,
        streaming: streaming,
        useDollarSignsForLatex: useDollarSignsForLatex,
        config: GptMarkdownConfig(
          style: zhixinTheme.textTheme.bodyMedium,
          html: true,
          htmlTags: zhixinHtmlTags,
          inlinePatterns: zhixinInlinePatterns,
        ),
      ),
    ),
  ),
);

/// 正文画出来的文字与内嵌组件数；公式与占位组件都算内嵌组件。
({String text, int widgets}) _rendered(WidgetTester tester) {
  final buffer = StringBuffer();
  var widgets = 0;
  for (final rich in tester.widgetList<RichText>(
    find.descendant(
      of: find.byType(StreamingMarkdownBody),
      matching: find.byWidgetPredicate((widget) => widget is RichText),
    ),
  )) {
    buffer.write(rich.text.toPlainText(includeSemanticsLabels: false));
    void walk(InlineSpan span) {
      if (span is WidgetSpan) widgets += 1;
      if (span is TextSpan && span.children != null) {
        for (final child in span.children!) {
          walk(child);
        }
      }
    }

    walk(rich.text);
  }
  return (text: buffer.toString(), widgets: widgets);
}

/// 公式画成组件时带可点的鼠标指针；正文与链接不带这层外壳。
Finder _formula() => find.byWidgetPredicate(
  (widget) =>
      widget is MouseRegion && widget.cursor == SystemMouseCursors.click,
);

Finder _footnoteChip(int number) => find.byWidgetPredicate(
  (widget) => widget is Semantics && widget.properties.label == '脚注 $number',
);

void main() {
  testWidgets('流式表格表头先暂存，分隔行到达后才整块展开', (tester) async {
    await tester.pumpWidget(_app('前言\n\n| 列一 | 列二 |'));
    await tester.pump();
    expect(find.textContaining('列一', findRichText: true), findsNothing);

    // 表头直接跟在上一行的后面（中间没有空行）：暂存位置按整篇偏移算。
    await tester.pumpWidget(_app('前言\n| 列一 | 列二 |'));
    await tester.pump();
    expect(find.textContaining('列一', findRichText: true), findsNothing);

    const table = '前言\n\n| 列一 | 列二 |\n| --- | --- |\n| 甲 | 乙 |';
    await tester.pumpWidget(_app(table));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('列一', findRichText: true), findsOneWidget);

    await tester.pumpWidget(_app(table, streaming: false));
    await tester.pumpAndSettle();
    expect(find.textContaining('甲', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('单行表头与只到一半的分隔行都先暂存，补全后一起出现', (tester) async {
    await tester.pumpWidget(_app('| 单独表头 |'));
    await tester.pump();
    expect(find.textContaining('单独表头', findRichText: true), findsNothing);

    // 表头后只有半截分隔行：分隔行本身也以竖线开头，同样先不画。
    await tester.pumpWidget(_app('| 列一 | 列二 |\n| ---'));
    await tester.pump();
    expect(find.textContaining('列一', findRichText: true), findsNothing);

    await tester.pumpWidget(
      _app('| 列一 | 列二 |\n| --- | --- |\n| 甲 | 乙 |', streaming: false),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('列一', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('流式块级公式缺少可画内容时先暂存，闭合后按公式渲染', (tester) async {
    await tester.pumpWidget(
      _app(
        '前言\n\n'
        r'\[',
      ),
    );
    await tester.pump();
    expect(find.textContaining(r'\[', findRichText: true), findsNothing);

    await tester.pumpWidget(
      _app(
        '前言\n\n'
        r'\[x + 1\]',
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(_formula(), findsOneWidget);
    expect(_rendered(tester).text, isNot(contains('x + 1')), reason: '公式不按文字画');
    expect(tester.takeException(), isNull);
  });

  testWidgets('未闭合的行内公式、圆括号公式与双美元块都按暂存处理，不闪裸符号', (tester) async {
    await tester.pumpWidget(
      _app(
        '先看 '
        r'$a_',
      ),
    );
    await tester.pump();
    expect(find.textContaining(r'$a_', findRichText: true), findsNothing);

    await tester.pumpWidget(
      _app(
        '先看 '
        r'$a_1$ 的结果。',
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('的结果。', findRichText: true), findsOneWidget);
    expect(_formula(), findsOneWidget);

    // 圆括号公式未闭合时先补成可画的整式，不把反斜杠和括号露出来。
    await tester.pumpWidget(
      _app(
        '再看 '
        r'\(b + 2',
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(_formula(), findsOneWidget);
    final inline = _rendered(tester);
    expect(inline.text, isNot(contains('b + 2')));
    expect(inline.text, isNot(contains(r'\(')));

    // 双美元块也一样：只有开头时先补闭合再画。
    await tester.pumpWidget(
      _app(
        '最后\n\n'
        r'$$y + 3',
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(_formula(), findsOneWidget);
    expect(_rendered(tester).text, isNot(contains('y + 3')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('双美元块缺收尾美元符时先去掉尾美元再补闭合', (tester) async {
    // 结尾的单个 $ 会被当作补全后公式的末尾，先剥掉它再补 `\]`，面板里
    // 不会出现多余的美元符。
    await tester.pumpWidget(
      _app(
        '前言\n\n'
        r'$$x$',
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(_formula(), findsOneWidget);
    expect(_rendered(tester).text, isNot(contains(r'$$x$')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('围栏只剩收尾的反引号行时先暂存，补成闭合围栏后仍是代码块', (tester) async {
    await tester.pumpWidget(_app('前文\n\n```dart\nfinal x = 1;\n``'));
    await tester.pump();
    expect(find.textContaining('``', findRichText: true), findsNothing);
    expect(
      find.textContaining('final x = 1;', findRichText: true),
      findsOneWidget,
    );

    await tester.pumpWidget(_app('前文\n\n```dart\nfinal x = 1;\n```'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.textContaining('final x = 1;', findRichText: true),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('围栏内的双美元符不转成块级公式，行内代码原样跳过', (tester) async {
    const text =
        '说明 `code` 在前。\n\n'
        '```tex\n'
        r'$$\sum x$$'
        '\n'
        '```\n\n'
        '结束。';
    await tester.pumpWidget(_app(text, streaming: false));
    await tester.pumpAndSettle();
    expect(
      find.textContaining(r'$$\sum x$$', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining('结束。', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('转义的收尾双美元符不闭合块级公式，正文按原文显示', (tester) async {
    // 第二个 `$$` 前面有反斜杠，是转义后的字面美元符；整段不当作块级公式。
    await tester.pumpWidget(
      _app(
        '公式\n\n'
        r'$$x\$$',
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(_formula(), findsNothing);
    expect(find.textContaining(r'$$', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('换行符统一成 LF，CRLF 与单独的 CR 都按同一段正文排版', (tester) async {
    const crlf = '第一行。\r\n第二行。\r第三行。';
    await tester.pumpWidget(_app(crlf, streaming: false));
    await tester.pumpAndSettle();
    final text = _rendered(tester).text;
    expect(text, contains('第一行。'));
    expect(text, contains('第二行。'));
    expect(text, contains('第三行。'));
    expect(text, isNot(contains('\r')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有收尾反引号的行内代码先按原文显示，不吞掉前面的正文', (tester) async {
    // 流式里的反引号找不到同长度的收尾时，配对直接放弃，前面已经到达的
    // 正文照常画出来。
    await tester.pumpWidget(_app('前文 `代码片段 后面'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('前文', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('反引号长度不配对时跳过这一对，后面的代码段照常画', (tester) async {
    // 开头的单个反引号遇到两个反引号不算闭合，继续找下一个单个反引号。
    await tester.pumpWidget(_app(r'看 `甲``乙` 结束'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('结束', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('跨空行的未闭合反引号代码段不把整篇当代码，后续段落照常排版', (tester) async {
    // 列表项第二段允许空行，整段落在同一个分片里；分片里的反引号代码段
    // 跨过空行时放弃配对，后文够长、暂存到期后按原文放行。
    const head = '1. 第一项 `未闭合\n\n   第二段';
    await tester.pumpWidget(_app(head));
    await tester.pump();
    expect(find.textContaining('第二段', findRichText: true), findsNothing);

    // 反引号后面的正文超过暂存上限，不必等闭合也不会一直被藏起来。
    await tester.pumpWidget(_app('$head${'后面再补一段足够长的说明，让暂存的字符数越过上限。' * 2}'));
    await tester.pump(const Duration(milliseconds: 1600));
    expect(find.textContaining('第二段', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未闭合公式里带转义美元符时先跳过转义再补闭合', (tester) async {
    // `\$` 是公式里的字面美元符，找闭合美元符时要跳过它后面的一个字符，
    // 否则会把转义掉的美元符当成闭合位置。
    await tester.pumpWidget(
      _app(
        '看 '
        r'$a \$ b',
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(_formula(), findsOneWidget);
    expect(_rendered(tester).text, isNot(contains(r'$a')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('价格里的单个美元符不当公式开头，正文照常显示', (tester) async {
    // 美元符后面是数字时按价格处理，不补公式闭合，也不把后文吞掉。
    await tester.pumpWidget(_app(r'价格 $5 元'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_formula(), findsNothing);
    expect(find.textContaining(r'$5 元', findRichText: true), findsOneWidget);

    // 数字在美元符前面（5$）同样按价格处理。
    await tester.pumpWidget(_app(r'价格 5$ 元'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_formula(), findsNothing);
    expect(find.textContaining(r'5$ 元', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('双美元块里夹着围栏时整块不转成公式，按原文排版', (tester) async {
    // 跨围栏的 `$$` 段落不当作块级公式改写，围栏里的内容也不会被公式吞掉。
    await tester.pumpWidget(
      _app('公式\n\n\$\$\na\n```y\nb\n```\n\$\$', streaming: false),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('公式', findRichText: true), findsWidgets);
    expect(_formula(), findsNothing, reason: '跨围栏的块不转成公式');
    expect(tester.takeException(), isNull);
  });

  testWidgets('正文里出现公式替身字符时按原文保留，不当作已屏蔽的公式还原', (tester) async {
    // 行内公式被临时替身的字符如果出现在原文里，编号越界时原样保留。
    await tester.pumpWidget(
      _app(
        '甲\u{E020}9\u{E021}乙 与 '
        r'$x$ 结束',
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(_formula(), findsOneWidget);
    expect(find.textContaining('甲', findRichText: true), findsOneWidget);
    expect(find.textContaining('结束', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('流式高亮先跳过代码段与转义，只暂存真正未闭合的那一个', (tester) async {
    // 代码段里的 `==` 是代码、`\==` 是转义的字面等号，都不该让后文停住；
    // 末尾未闭合的 `==` 先暂存，超时后再按原文放行。
    const text = r'看 `代码` 与 $a$ 以及 \== 之后 ==未闭合';
    await tester.pumpWidget(_app(text));
    await tester.pump();
    expect(find.textContaining('未闭合', findRichText: true), findsNothing);

    await tester.pump(const Duration(milliseconds: 1600));
    expect(find.textContaining('==未闭合', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('美元符不当公式时，行内公式里的 == 也不会被当成高亮起点', (tester) async {
    // 关闭美元公式后 `$a == b$` 是一段普通文字；高亮扫描要跳过这段，只暂存
    // 末尾真正未闭合的 `==`。
    const text = r'看 $a \$ b == c$ 之后 ==未闭合';
    await tester.pumpWidget(_body(text, useDollarSignsForLatex: false));
    await tester.pump();
    expect(find.textContaining('未闭合', findRichText: true), findsNothing);

    await tester.pump(const Duration(milliseconds: 1600));
    expect(find.textContaining('==未闭合', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('暂存超过时限后放行未闭合高亮，正文不一直卡着', (tester) async {
    await tester.pumpWidget(_app('先看 ==未闭合重点'));
    await tester.pump();
    expect(find.textContaining('未闭合重点', findRichText: true), findsNothing);

    // 暂存 1500ms 后放行：未闭合的 `==` 按原文显示，读者不会一直看不到后半句。
    await tester.pump(const Duration(milliseconds: 1600));
    expect(find.textContaining('==未闭合重点', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('脚注定义的多行正文与空行一起保留，详情面板按原文分段', (tester) async {
    const text =
        '参考[^1]。\n\n'
        '[^1]: 第一行\n'
        '    第二行\n'
        '\n'
        '\n'
        '    第三段\n\n'
        '收尾段落。';
    await tester.pumpWidget(_app(text, streaming: false, dark: true));
    await tester.pumpAndSettle();
    expect(_footnoteChip(1), findsOneWidget);
    await tester.tap(_footnoteChip(1));
    await tester.pumpAndSettle();
    expect(find.text('脚注 [1]'), findsOneWidget);
    // 续行与空行分段都要进详情：只取定义行会丢掉第二行与第三段。
    expect(find.textContaining('第一行', findRichText: true), findsWidgets);
    expect(find.textContaining('第二行', findRichText: true), findsWidgets);
    expect(find.textContaining('第三段', findRichText: true), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('脚注定义被删掉后编号与详情一起撤下，引用退回原文', (tester) async {
    await tester.pumpWidget(_app('参考[^1]。\n\n[^1]: 这是脚注正文'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_footnoteChip(1), findsOneWidget);

    await tester.pumpWidget(_app('参考[^1]。'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_footnoteChip(1), findsNothing);
    expect(find.textContaining('[^1]', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
