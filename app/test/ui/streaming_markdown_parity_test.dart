import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/markdown_text.dart';
import 'package:zhixin/ui/shared/streaming_markdown.dart';

Widget _app(String text, {required bool streaming}) => MediaQuery(
  data: const MediaQueryData(disableAnimations: true),
  child: MaterialApp(
    theme: zhixinTheme,
    builder: (context, child) => forui.FTheme(
      data: zhixinForuiTheme,
      child: child ?? const SizedBox.shrink(),
    ),
    home: Scaffold(body: MarkdownText(text, streaming: streaming)),
  ),
);

/// 正文画出来的文字与内嵌组件（公式是组件，纯价格是文字）。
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

/// 一次性解析整段正文。
Future<({String text, int widgets})> _once(
  WidgetTester tester,
  String text,
) async {
  await tester.pumpWidget(_app(text, streaming: false));
  await tester.pumpAndSettle();
  return _rendered(tester);
}

/// 逐字符输入，结束后等暂存的尾段放出来，再读最终结果。
Future<({String text, int widgets})> _streamed(
  WidgetTester tester,
  String text,
) async {
  await tester.pumpWidget(_app('', streaming: true));
  for (var i = 1; i <= text.length; i++) {
    await tester.pumpWidget(_app(text.substring(0, i), streaming: true));
    await tester.pump();
  }
  await tester.pump(const Duration(seconds: 2));
  await tester.pumpAndSettle();
  return _rendered(tester);
}

void main() {
  testWidgets('公式换行接双美元符、行内公式与价格在流式完成后与一次性解析一致', (tester) async {
    const text =
        '设 \$2x + 3\$ 的值为甲。\n'
        '换行后接双美元符：\n'
        '\$\$x + 1 = 2\$\$\n'
        '价格 \$5 元。';

    final once = await _once(tester, text);
    expect(once.text, contains('价格 \$5 元。'), reason: '价格里的美元符不当作公式');
    expect(once.text, isNot(contains('2x + 3')), reason: '行内公式已解析成公式');
    expect(once.text, isNot(contains('x + 1 = 2')), reason: '双美元符块已解析成公式');
    expect(once.widgets, 2, reason: '一处行内公式与一处块级公式');

    final streamed = await _streamed(tester, text);
    expect(streamed.text, once.text, reason: '逐字符输入与一次性解析同一份正文');
    expect(streamed.widgets, once.widgets);
  });

  testWidgets('连续反斜杠按奇偶区分换行与转义，价格里的美元符不被公式吞掉', (tester) async {
    const text =
        '奇数反斜杠换行：\\\n'
        '下半行。\n'
        '偶数反斜杠：\\\\\n'
        '再一行。\n'
        '三个反斜杠：\\\\\\\n'
        '第三行。\n'
        '转义反斜杠公式 \\\\\$2x + 3\$ 结束。\n'
        '单反斜杠价格 \\\$5 元。';

    final once = await _once(tester, text);
    // 奇数个反斜杠：最后一个是换行，不显示；偶数个两两合一个字面反斜杠。
    expect(once.text, contains('奇数反斜杠换行：\n下半行。'));
    expect(once.text, contains('偶数反斜杠：\\\n再一行。'));
    expect(once.text, contains('三个反斜杠：\\\n第三行。'));
    // 两个反斜杠是字面反斜杠，后面的美元符仍在做公式；一个反斜杠把价格里的美元符转义掉。
    expect(once.text, contains('转义反斜杠公式 \\'));
    expect(once.text, isNot(contains('2x + 3')));
    expect(once.text, contains('单反斜杠价格 \$5 元。'), reason: '价格仍是文字');
    expect(once.widgets, 1, reason: '只有转义反斜杠后面那处公式');

    final streamed = await _streamed(tester, text);
    expect(streamed.text, once.text, reason: '逐字符输入与一次性解析同一份正文');
    expect(streamed.widgets, once.widgets);
  });
}
