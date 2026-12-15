import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:gpt_markdown/gpt_markdown.dart' show GptMarkdownBlockEntrance;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ui/markdown_text.dart';
import 'package:zhixin/ui/streaming_markdown.dart';
import 'package:zhixin/ui/theme.dart';

Widget app(
  String text, {
  bool streaming = false,
  AnswerPhase? phase,
  bool settling = false,
  bool disableAnimations = false,
}) => MediaQuery(
  data: MediaQueryData(disableAnimations: disableAnimations),
  child: MaterialApp(
    theme: zhixinTheme,
    // 正文的字号与颜色现在从 Forui 主题的应用扩展读取；Markdown 内部仍要
    // Material 的 ThemeData 取 GptMarkdownThemeData，所以两层都装上。
    home: forui.FTheme(
      data: zhixinForuiTheme,
      child: Scaffold(
        body: MarkdownText(
          text,
          streaming: streaming,
          phase: phase,
          settling: settling,
        ),
      ),
    ),
  ),
);

List<(String text, double alpha)> _collectSpanAlphas(
  InlineSpan root, {
  Color? inheritedColor,
}) {
  final result = <(String, double)>[];
  void visit(InlineSpan span, Color? currentColor) {
    if (span is! TextSpan) return;
    final color = span.style?.color ?? currentColor;
    final text = span.text;
    if (text != null && text.isNotEmpty) {
      result.add((text, color?.a ?? 1.0));
    }
    final children = span.children;
    if (children != null) {
      for (final child in children) {
        visit(child, color);
      }
    }
  }

  visit(root, inheritedColor);
  return result;
}

void main() {
  testWidgets('回答里的外链图片不构建网络图片，只留可点击的提示', (tester) async {
    await tester.pumpWidget(app('看图 ![截图](https://example.com/a.png) 和这段文字'));

    expect(find.byType(Image), findsNothing);
    expect(find.textContaining('外链图片'), findsOneWidget);
    expect(find.textContaining('和这段文字'), findsOneWidget);
  });

  testWidgets('非 http 图片也不构建图片，提示不提供打开', (tester) async {
    await tester.pumpWidget(app('看图 ![截图](data:image/png;base64,AAAA)'));

    expect(find.byType(Image), findsNothing);
    expect(find.textContaining('图片未加载'), findsOneWidget);
  });

  testWidgets('追加流式正文时复用前面的段落、代码块和列表', (tester) async {
    const prefix =
        '已完成的段落\n\n'
        '```dart\n第一行代码\n\n第二行代码\n```\n\n'
        '1. 列表首行\n\n   同一项的补充段落\n\n';
    await tester.pumpWidget(app('$prefix还在写', streaming: true));
    final completedParagraph = find.text('已完成的段落', findRichText: true);
    final code = find.textContaining('第一行代码\n\n第二行代码', findRichText: true);
    final listItem = find.textContaining('同一项的补充段落', findRichText: true);
    final before = [
      completedParagraph,
      code,
      listItem,
    ].map(tester.widget).toList();

    await tester.pumpWidget(app('$prefix还在写的尾段', streaming: true));
    expect(find.text('还在写的尾段', findRichText: true), findsOneWidget);
    for (final (index, block) in [completedParagraph, code, listItem].indexed) {
      expect(tester.widget(block), same(before[index]));
    }
    expect(find.byType(StreamingHint), findsOneWidget);

    await tester.pumpWidget(app('$prefix还在写的尾段'));
    expect(find.byType(SelectionArea), findsOneWidget);
    expect(find.byType(StreamingHint), findsNothing);
    expect(code, findsOneWidget);
    expect(listItem, findsOneWidget);
  });

  testWidgets('流式中文与混排正文逐字柔和渐显，标点不拆散、西文整词保留且已有正文不重闪', (tester) async {
    await tester.pumpWidget(app('已读懂。', streaming: true));
    await tester.pump(const Duration(milliseconds: 300));

    await tester.pumpWidget(app('已读懂。然后再仔细看 Flutter 接口。', streaming: true));
    await tester.pump(const Duration(milliseconds: 80));

    final rich = tester.widget<RichText>(
      find.descendant(
        of: find.byType(StreamingMarkdownBody),
        matching: find.byType(RichText),
      ),
    );
    final pieces = _collectSpanAlphas(rich.text);
    final settledAlpha = pieces
        .where((entry) => '已读懂。'.contains(entry.$1))
        .map((entry) => entry.$2)
        .reduce((a, b) => a < b ? a : b);
    expect(settledAlpha, closeTo(1.0, 0.01));

    // 中文按渐进批次推进，前置新字透明度高于末字，且句号等尾随标点与前字同组不独立折行。
    final trailing = pieces
        .where((entry) => !'已读懂。'.contains(entry.$1))
        .toList();
    expect(trailing.length, greaterThanOrEqualTo(3));
    expect(trailing.first.$2, greaterThan(trailing.last.$2));
    expect(trailing.any((entry) => entry.$1.startsWith('。')), isFalse);
    expect(trailing.any((entry) => entry.$1.contains('Flutter')), isTrue);

    await tester.pump(const Duration(milliseconds: 500));
    final settledRich = tester.widget<RichText>(
      find.descendant(
        of: find.byType(StreamingMarkdownBody),
        matching: find.byType(RichText),
      ),
    );
    final afterPieces = _collectSpanAlphas(settledRich.text);
    expect(afterPieces.every((entry) => entry.$2 > 0.99), isTrue);
  });

  testWidgets('未闭合行内公式与代码围栏头先暂存，闭合后再渲染', (tester) async {
    await tester.pumpWidget(app('先看', streaming: true));
    await tester.pumpWidget(app(r'先看 $a_', streaming: true));
    expect(find.textContaining(r'$a_', findRichText: true), findsNothing);

    await tester.pumpWidget(app(r'先看 $a_1$ 的结果。', streaming: true));
    expect(find.textContaining('的结果。', findRichText: true), findsOneWidget);

    await tester.pumpWidget(app('前文\n\n```', streaming: true));
    expect(find.textContaining('```', findRichText: true), findsNothing);

    await tester.pumpWidget(
      app('前文\n\n```dart\nfinal x = 1;\n```', streaming: true),
    );
    expect(find.byType(GptMarkdownBlockEntrance), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('流式查阅资料展示阶段文案并在收尾淡出，减少动态效果直接落定', (tester) async {
    await tester.pumpWidget(
      app('先看第一段。', streaming: true, phase: AnswerPhase.reading),
    );
    expect(find.text('正在查阅资料'), findsOneWidget);

    await tester.pumpWidget(
      app(
        '先看第一段。',
        streaming: true,
        phase: AnswerPhase.writing,
        settling: true,
      ),
    );
    await tester.pump(const Duration(milliseconds: 160));
    expect(find.text('正在查阅资料'), findsNothing);

    await tester.pumpWidget(
      app('先看第一段。', streaming: true, disableAnimations: true),
    );
    expect(find.byType(StreamingMarkdownBody), findsNothing);
    expect(find.text('先看第一段。', findRichText: true), findsOneWidget);
  });
}
