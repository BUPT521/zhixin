import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/features/material_markdown_highlight.dart';
import 'package:zhixin/ui/shared/markdown_extensions.dart';
import 'package:zhixin/ui/shared/markdown_text.dart';

const String _currentOpen = '\uE030';
const String _currentClose = '\uE031';
const String _otherOpen = '\uE032';
const String _otherClose = '\uE033';
const String _citationOpen = '\uE034';
const String _citationClose = '\uE035';
final RegExp _anySentinel = RegExp(r'[\uE030-\uE035]');

Widget _app(
  String markdown, {
  bool dark = false,
  ZhixinAccent accent = ZhixinAccent.blue,
}) {
  final brightness = dark ? Brightness.dark : Brightness.light;
  final materialThemes = materialThemesFor(accent);
  final foruiThemes = foruiThemesFor(accent);
  return MaterialApp(
    theme: materialThemes[brightness],
    builder: (context, child) => forui.FTheme(
      data: foruiThemes[brightness]!,
      child: child ?? const SizedBox.shrink(),
    ),
    home: Scaffold(
      body: SingleChildScrollView(
        child: MarkdownText(
          markdown,
          htmlTags: zhixinMaterialHtmlTags,
          inlinePatterns: zhixinMaterialHighlightPatterns,
        ),
      ),
    ),
  );
}

List<({String text, TextStyle? style})> _collectTextSpans(WidgetTester tester) {
  final result = <({String text, TextStyle? style})>[];
  void visit(InlineSpan span, TextStyle? inherited) {
    final effective = inherited?.merge(span.style) ?? span.style;
    if (span is TextSpan) {
      final text = span.text;
      if (text != null && text.isNotEmpty) {
        result.add((text: text, style: effective));
      }
      final children = span.children;
      if (children != null) {
        for (final child in children) {
          visit(child, effective);
        }
      }
    }
  }

  for (final rich in tester.widgetList<RichText>(
    find.byWidgetPredicate((w) => w is RichText),
  )) {
    visit(rich.text, null);
  }
  return result;
}

void main() {
  group('annotateMaterialMarkdown', () {
    test('无查询与引文时原样返回且不做标注', () {
      const source = '## 标题\n\n导数定义。';
      final result = annotateMaterialMarkdown(source);
      expect(result.markdown, source);
      expect(result.findMatchCount, 0);
      expect(result.citationHighlighted, isFalse);
    });

    test('支持精确引文与忽略空白归一化引文匹配', () {
      const source = '函数在点 x0 处\n  连续且可导。';
      final exact = annotateMaterialMarkdown(
        source,
        citationQuote: '函数在点 x0 处',
      );
      expect(exact.citationHighlighted, isTrue);
      expect(
        exact.markdown,
        '$_citationOpen函数在点 x0 处$_citationClose\n  连续且可导。',
      );

      final normalized = annotateMaterialMarkdown(
        source,
        citationQuote: 'x0处连续且可导',
      );
      expect(normalized.citationHighlighted, isTrue);
      expect(
        normalized.markdown,
        '函数在点 ${_citationOpen}x0 处$_citationClose\n  $_citationOpen连续且可导$_citationClose。',
      );
    });

    test('按 currentMatchOffset 区分当前查找命中与其余命中', () {
      const source = '导数定义与导数应用，以及导数几何意义。';
      final first = source.indexOf('导数');
      final second = source.indexOf('导数', first + 2);
      final result = annotateMaterialMarkdown(
        source,
        findQuery: '导数',
        currentMatchOffset: second,
      );
      expect(result.findMatchCount, 3);
      expect(result.currentMatchHighlighted, isTrue);
      expect(
        result.markdown,
        '$_otherOpen导数$_otherClose定义与$_currentOpen导数$_currentClose应用，以及$_otherOpen导数$_otherClose几何意义。',
      );
    });

    test('当前命中位于不可展开区域而同页另有安全命中时，currentMatchHighlighted 为 false', () {
      const source = '正文导数\n\n```\n代码导数\n```';
      final codeOffset = source.lastIndexOf('导数');
      final result = annotateMaterialMarkdown(
        source,
        findQuery: '导数',
        currentMatchOffset: codeOffset,
      );
      expect(result.findMatchCount, 1);
      expect(result.currentMatchHighlighted, isFalse);
      expect(result.markdown, '正文$_otherOpen导数$_otherClose\n\n```\n代码导数\n```');
    });

    test('重叠时优先级为当前命中 > 其余命中 > 引文', () {
      const source = '函数导数与导数公式';
      final first = source.indexOf('导数');
      final result = annotateMaterialMarkdown(
        source,
        findQuery: '导数',
        currentMatchOffset: first,
        citationQuote: '函数导数与导数公式',
      );
      expect(result.findMatchCount, 2);
      expect(result.citationHighlighted, isTrue);
      expect(
        result.markdown,
        '$_citationOpen函数$_citationClose'
        '$_currentOpen导数$_currentClose'
        '$_citationOpen与$_citationClose'
        '$_otherOpen导数$_otherClose'
        '$_citationOpen公式$_citationClose',
      );

      final shadowed = annotateMaterialMarkdown(
        '导数',
        findQuery: '导数',
        currentMatchOffset: 0,
        citationQuote: '导数',
      );
      expect(shadowed.findMatchCount, 1);
      expect(shadowed.citationHighlighted, isFalse);
      expect(shadowed.markdown, '$_currentOpen导数$_currentClose');
    });

    test('跳过代码、公式、HTML 属性、链接地址及行首语法标记', () {
      const source =
          '# 导数标题\n\n'
          '> 导数引用\n\n'
          '- 导数列表项\n\n'
          ':::tip 导数提示\n'
          '容器里的导数\n'
          ':::\n\n'
          '正文中的 `导数` 与 `` `导数` `` 和普通导数。\n\n'
          '```dart\nfinal x = "导数";\n```\n\n'
          '~~~\n波浪围栏里的导数\n~~~\n\n'
          r'$$\text{导数} = f^\prime(x)$$'
          '\n\n'
          r'\[\text{导数}\]'
          '\n\n'
          r'行内公式 $\text{导数}$ 与 \(\text{导数}\)。'
          '\n\n'
          '<img src="https://example.com/导数.png" alt="导数" />\n\n'
          '[导数链接](https://example.com/导数) 与 ![导数图](https://example.com/导数2.png)\n';

      final result = annotateMaterialMarkdown(source, findQuery: '导数');
      // 安全出现位置：标题、引用、列表、容器标题、容器正文、普通正文、链接文字。
      expect(result.findMatchCount, 7);
      expect(result.markdown, contains('# $_otherOpen导数$_otherClose标题'));
      expect(result.markdown, contains('> $_otherOpen导数$_otherClose引用'));
      expect(result.markdown, contains('- $_otherOpen导数$_otherClose列表项'));
      expect(result.markdown, contains(':::tip $_otherOpen导数$_otherClose提示'));
      expect(result.markdown, contains('容器里的$_otherOpen导数$_otherClose'));
      expect(result.markdown, contains('`导数`'));
      expect(result.markdown, contains('`` `导数` ``'));
      expect(result.markdown, contains('final x = "导数";'));
      expect(result.markdown, contains('波浪围栏里的导数'));
      expect(result.markdown, contains(r'$$\text{导数} = f^\prime(x)$$'));
      expect(result.markdown, contains(r'\[\text{导数}\]'));
      expect(result.markdown, contains(r'$\text{导数}$'));
      expect(result.markdown, contains(r'\(\text{导数}\)'));
      expect(
        result.markdown,
        contains('<img src="https://example.com/导数.png" alt="导数" />'),
      );
      expect(
        result.markdown,
        contains('[$_otherOpen导数$_otherClose链接](https://example.com/导数)'),
      );
      expect(result.markdown, contains('![导数图](https://example.com/导数2.png)'));

      final onlyCode = annotateMaterialMarkdown(
        '```\n导数\n``` 与 `导数`',
        findQuery: '导数',
        citationQuote: '导数',
      );
      expect(onlyCode.findMatchCount, 0);
      expect(onlyCode.citationHighlighted, isFalse);
      expect(onlyCode.markdown, '```\n导数\n``` 与 `导数`');
    });

    test('正文中间的 HTML 代码和预格式文本不插入查找或引文标记', () {
      const hidden = '<code class="lang">导数</code> 和 <PRE>导数</PRE>';
      const source = '示例：$hidden，正文导数';
      final result = annotateMaterialMarkdown(
        source,
        findQuery: '导数',
        currentMatchOffset: source.indexOf('导数'),
        citationQuote: '导数</code>',
      );
      expect(result.findMatchCount, 1);
      expect(result.currentMatchHighlighted, isFalse);
      expect(result.citationHighlighted, isFalse);
      expect(result.markdown, '示例：$hidden，正文$_otherOpen导数$_otherClose');
    });

    test('长页密集命中时保留当前命中与相邻引文', () {
      final text = '甲乙' * 12000;
      final result = annotateMaterialMarkdown(
        text,
        findQuery: '甲',
        currentMatchOffset: 12000,
        citationQuote: '乙甲乙',
      );
      expect(result.findMatchCount, 12000);
      expect(result.currentMatchHighlighted, isTrue);
      expect(result.markdown.replaceAll(_anySentinel, ''), text);
      expect(result.markdown, contains('$_currentOpen甲$_currentClose'));
      expect(
        result.markdown,
        contains(
          '$_citationOpen乙$_citationClose$_otherOpen甲$_otherClose$_citationOpen乙$_citationClose',
        ),
      );
    });

    test('HTML 表格只高亮单元格文字，保留标签完整', () {
      const source =
          '<table><thead><tr><th>导数</th></tr></thead>'
          '<tbody><tr><td data-key="导数">求导数</td></tr></tbody></table>';
      final result = annotateMaterialMarkdown(source, findQuery: '导数');
      expect(result.findMatchCount, 2);
      expect(
        result.markdown,
        '<table><thead><tr><th>$_otherOpen导数$_otherClose</th></tr></thead>'
        '<tbody><tr><td data-key="导数">求$_otherOpen导数$_otherClose</td></tr></tbody></table>',
      );
    });

    test('多行与跨强调定界符的引文按安全片段拆分', () {
      const multiline = '第一行导数\n第二行积分';
      final multiResult = annotateMaterialMarkdown(
        multiline,
        citationQuote: multiline,
      );
      expect(multiResult.citationHighlighted, isTrue);
      expect(
        multiResult.markdown,
        '$_citationOpen第一行导数$_citationClose\n$_citationOpen第二行积分$_citationClose',
      );

      const acrossBold = '**重要的导数**概念';
      final boldResult = annotateMaterialMarkdown(
        acrossBold,
        citationQuote: '导数**概念',
      );
      expect(boldResult.citationHighlighted, isTrue);
      expect(
        boldResult.markdown,
        '**重要的$_citationOpen导数$_citationClose**$_citationOpen概念$_citationClose',
      );

      final unmatchedWithoutStars = annotateMaterialMarkdown(
        acrossBold,
        citationQuote: '导数概念',
      );
      expect(unmatchedWithoutStars.citationHighlighted, isFalse);
      expect(unmatchedWithoutStars.markdown, acrossBold);
    });

    test('管道表格保留分隔行与竖线，仅高亮单元格正文', () {
      const source = '| 概念 | 导数 |\n| --- | --- |\n| x² | 求导数 |';
      final result = annotateMaterialMarkdown(source, findQuery: '导数');
      expect(result.findMatchCount, 2);
      expect(
        result.markdown,
        '| 概念 | $_otherOpen导数$_otherClose |\n'
        '| --- | --- |\n'
        '| x² | 求$_otherOpen导数$_otherClose |',
      );
    });

    test('剔除输入里预先存在的控制字符并折算 currentMatchOffset', () {
      const source = '甲$_currentOpen导数$_currentClose乙导数';
      final rawSecond = source.lastIndexOf('导数');
      final result = annotateMaterialMarkdown(
        source,
        findQuery: '导数',
        currentMatchOffset: rawSecond,
      );
      expect(result.findMatchCount, 2);
      expect(
        result.markdown,
        '甲$_otherOpen导数$_otherClose乙$_currentOpen导数$_currentClose',
      );

      final spoof = annotateMaterialMarkdown(
        '伪造$_citationOpen内容$_citationClose',
      );
      expect(spoof.markdown, '伪造内容');
      expect(_anySentinel.hasMatch(spoof.markdown), isFalse);
    });
  });

  group('MarkdownText 材料高亮渲染', () {
    const sample =
        '## 第一节 导数定义\n\n'
        '这是**重要的导数**概念，包含 ==导数重点== 与引用文字。\n\n'
        '<table><thead><tr><th>概念</th><th>导数</th></tr></thead>'
        '<tbody><tr><td>x²</td><td>2x 导数</td></tr></tbody></table>\n\n'
        r'$$f^{\prime}(x) = 2x$$';

    for (final dark in [false, true]) {
      testWidgets('${dark ? '深色' : '浅色'}主题下保留 Markdown 结构、正确着重且不泄露控制字符', (
        tester,
      ) async {
        final brightness = dark ? Brightness.dark : Brightness.light;
        final themes = materialThemesFor(ZhixinAccent.blue);
        final foruiThemes = foruiThemesFor(ZhixinAccent.blue);
        final theme = foruiThemes[brightness]!.extension<ZhixinTheme>();
        final colors = theme.colors;
        final currentOffset = sample.indexOf('导数', sample.indexOf('重要的'));
        final result = annotateMaterialMarkdown(
          sample,
          findQuery: '导数',
          currentMatchOffset: currentOffset,
          citationQuote: '引用文字',
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: themes[brightness],
            builder: (context, child) => forui.FTheme(
              data: foruiThemes[brightness]!,
              child: child ?? const SizedBox.shrink(),
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                child: MarkdownText(
                  result.markdown,
                  htmlTags: zhixinMaterialHtmlTags,
                  inlinePatterns: zhixinMaterialHighlightPatterns,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final spans = _collectTextSpans(tester);
        final joined = spans.map((s) => s.text).join();

        expect(_anySentinel.hasMatch(joined), isFalse);
        expect(joined, isNot(contains('## ')));
        expect(joined, isNot(contains('<table>')));
        expect(joined, isNot(contains(r'$$')));
        expect(joined, isNot(contains('==')));

        expect(
          spans.any(
            (s) =>
                s.text == '导数' &&
                s.style?.backgroundColor == colors.attentionContainer &&
                s.style?.color == colors.onAttentionContainer,
          ),
          isTrue,
        );
        expect(
          spans.any(
            (s) =>
                s.text == '导数' &&
                s.style?.backgroundColor == colors.primaryContainer &&
                s.style?.color == colors.onSurface,
          ),
          isTrue,
        );
        expect(
          spans.any(
            (s) =>
                s.text == '引用文字' &&
                s.style?.backgroundColor == colors.primarySoft &&
                s.style?.decoration == TextDecoration.underline &&
                s.style?.decorationColor == colors.primary &&
                s.style?.decorationThickness == 1.5,
          ),
          isTrue,
        );
        // `==导数重点==` 中的查找词同样能渲染出来且不残留控制字符。
        expect(spans.any((s) => s.text == '重点'), isTrue);
      });
    }

    testWidgets('不传 inlinePatterns 时默认保持对话渲染兼容且不报错', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: zhixinTheme,
          builder: (context, child) => forui.FTheme(
            data: zhixinForuiTheme,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const Scaffold(body: MarkdownText('普通 **加粗** 与 ==重点==')),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final joined = _collectTextSpans(tester).map((s) => s.text).join();
      expect(joined, contains('加粗'));
      expect(joined, contains('重点'));
      expect(joined, isNot(contains('==')));
    });

    testWidgets('切换主题色后高亮色板跟随当前主题更新', (tester) async {
      final result = annotateMaterialMarkdown(
        '导数与引用',
        findQuery: '导数',
        currentMatchOffset: 0,
        citationQuote: '引用',
      );
      final roseColors = foruiThemesFor(
        ZhixinAccent.rose,
      )[Brightness.light]!.extension<ZhixinTheme>().colors;
      await tester.pumpWidget(_app(result.markdown, accent: ZhixinAccent.rose));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final spans = _collectTextSpans(tester);
      expect(
        spans.any(
          (s) =>
              s.text == '引用' &&
              s.style?.backgroundColor == roseColors.primarySoft &&
              s.style?.decorationColor == roseColors.primary,
        ),
        isTrue,
      );
    });
  });
}
