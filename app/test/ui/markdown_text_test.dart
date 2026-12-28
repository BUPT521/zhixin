import 'dart:typed_data' show ByteData;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:gpt_markdown/gpt_markdown.dart'
    show
        BlockQuoteStyle,
        GptMarkdownBlockEntrance,
        GptMarkdownConfig,
        GptMarkdownStyleSheet,
        GptMarkdownThemeData,
        LinkTextSpan;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ui/shared/markdown_text.dart';
import 'package:zhixin/ui/shared/streaming_reply.dart';
import 'package:zhixin/ui/shared/streaming_markdown.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/scroll_behavior.dart';

Widget app(
  String text, {
  bool streaming = false,
  AnswerPhase? phase,
  bool settling = false,
  FadeBudget? fadeBudget,
  bool disableAnimations = false,
  bool dark = false,
  bool large = false,
  bool scrollable = false,
  MediaQueryData? mediaQuery,
  bool progressive = false,
}) => MediaQuery(
  data: mediaQuery ?? MediaQueryData(disableAnimations: disableAnimations),
  child: MaterialApp(
    theme: dark ? zhixinDarkTheme : zhixinTheme,
    // 与应用入口一致，将 FTheme 挂在 MaterialApp.builder 下，让弹出的底部面板
    // 与按钮共享 Forui 主题和无障碍焦点范围。
    builder: (context, child) => forui.FTheme(
      data: dark ? zhixinDarkForuiTheme : zhixinForuiTheme,
      child: child ?? const SizedBox.shrink(),
    ),
    home: Scaffold(
      body: scrollable
          ? SingleChildScrollView(
              child: MarkdownText(
                text,
                streaming: streaming,
                large: large,
                phase: phase,
                settling: settling,
                fadeBudget: fadeBudget,
                progressive: progressive,
              ),
            )
          : MarkdownText(
              text,
              streaming: streaming,
              large: large,
              phase: phase,
              settling: settling,
              fadeBudget: fadeBudget,
              progressive: progressive,
            ),
    ),
  ),
);

/// 长回答用例的段数：每段独立成形，追加时稳定前缀应当整段复用。
const int _longParagraphCount = 24;

String _longParagraph(int index) =>
    '第 $index 段已经完成，这段文字用来确认长回答的稳定前缀在后续追加时保持原样。';

String _longAnswer() =>
    List.generate(_longParagraphCount, _longParagraph).join('\n\n');

List<RichText> _bodyRichTexts(WidgetTester tester) => tester
    .widgetList<RichText>(
      find.descendant(
        of: find.byType(StreamingMarkdownBody),
        // 带链接的段落走 BidiRichText（RichText 子类），按类型判断才能一并收集。
        matching: find.byWidgetPredicate((widget) => widget is RichText),
      ),
    )
    .toList();

RichText _richTextFor(WidgetTester tester, String text) =>
    tester.widget<RichText>(find.text(text, findRichText: true));

Set<Color> _effectiveTextColors(InlineSpan root) {
  final colors = <Color>{};
  void visit(InlineSpan span, Color? inherited) {
    final color = span.style?.color ?? inherited;
    if (span is TextSpan) {
      final text = span.text;
      if (text != null && text.isNotEmpty && color != null) colors.add(color);
      final children = span.children;
      if (children != null) {
        for (final child in children) {
          visit(child, color);
        }
      }
    }
  }

  visit(root, null);
  return colors;
}

Set<double> _effectiveFontSizes(InlineSpan root) {
  final sizes = <double>{};
  void visit(InlineSpan span, double? inherited) {
    final size = span.style?.fontSize ?? inherited;
    if (span is TextSpan) {
      final text = span.text;
      if (text != null && text.isNotEmpty && size != null) sizes.add(size);
      final children = span.children;
      if (children != null) {
        for (final child in children) {
          visit(child, size);
        }
      }
    }
  }

  visit(root, null);
  return sizes;
}

int _linkSpanCount(InlineSpan span) {
  var count = span is LinkTextSpan ? 1 : 0;
  if (span is TextSpan && span.children != null) {
    for (final child in span.children!) {
      count += _linkSpanCount(child);
    }
  }
  return count;
}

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
  testWidgets('正文只溢出 1% 时不显示长条，重新排版后沿用滚动位置', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    Future<void> layout(double width) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 500,
              height: 52,
              child: ZhixinScrollHint(
                color: Colors.black,
                controller: controller,
                child: SingleChildScrollView(
                  controller: controller,
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(width: width),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    RawScrollbar bar() => tester.widget(find.byType(RawScrollbar));
    await layout(505);
    expect(controller.position.maxScrollExtent, 5);
    expect(bar().thumbVisibility, isFalse);
    expect(bar().thumbColor, Colors.transparent);
    final position = controller.position;
    controller.jumpTo(5);
    await layout(675);
    expect(controller.position, same(position));
    expect(controller.offset, 5);
    expect(bar().thumbVisibility, isTrue);
    expect(bar().thumbColor, Colors.black);
    await layout(504);
    expect(controller.position, same(position));
    expect(bar().thumbVisibility, isFalse);
    expect(controller.offset, 4);
  });

  testWidgets('多层引用按实际内边距为末项保留可读宽度', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 240,
            child: StreamingMarkdownBody(
              text: '${'> ' * 10}末项',
              streaming: false,
              config: GptMarkdownConfig(
                styleSheet: const GptMarkdownStyleSheet(
                  blockQuote: BlockQuoteStyle(
                    padding: EdgeInsets.symmetric(horizontal: 14),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final last = find.textContaining('末项', findRichText: true).last;
    expect(tester.getSize(last).width, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  test('任务清单预处理只改写顶格项，跳过嵌套项与代码围栏', () {
    const source =
        '- [ ] 待办\n'
        '* [x] 已完成\n'
        '+ [X] 也是已完成\n'
        '  - [x] 嵌套项\n'
        '> - [x] 引用项\n'
        '- [x]紧贴文字\n'
        '```\n'
        '- [x] 代码里的清单\n'
        '```\n'
        '````markdown\n'
        '```\n'
        '- [ ] 长围栏里的清单\n'
        '```\n'
        '````\n'
        '~~~\n'
        '- [x] 波浪围栏里的清单\n'
        '~~~\n'
        '```a`b```\n'
        '- [x] 行内代码后的清单\n'
        '[x] 直接勾选';
    const expected =
        '[ ] 待办\n'
        '[x] 已完成\n'
        '[X] 也是已完成\n'
        '  - [x] 嵌套项\n'
        '> - [x] 引用项\n'
        '- [x]紧贴文字\n'
        '```\n'
        '- [x] 代码里的清单\n'
        '```\n'
        '````markdown\n'
        '```\n'
        '- [ ] 长围栏里的清单\n'
        '```\n'
        '````\n'
        '~~~\n'
        '- [x] 波浪围栏里的清单\n'
        '~~~\n'
        '```a`b```\n'
        '[x] 行内代码后的清单\n'
        '[x] 直接勾选';
    expect(liftTopLevelTaskItems(source), expected);
    expect(liftTopLevelTaskItems(expected), expected);
    expect(liftTopLevelTaskItems('没有任务项的正文'), '没有任务项的正文');
  });

  testWidgets('顶格任务清单去掉多余圆点，嵌套项保留列表缩进', (tester) async {
    await tester.pumpWidget(
      app('- [x] 已完成\n- [ ] 待完成\n\n- 普通项\n  - [x] 嵌套已完成'),
    );
    await tester.pumpAndSettle();

    final checked = find.byWidgetPredicate(
      (widget) => widget is Semantics && widget.properties.label == '已完成',
    );
    final unchecked = find.byWidgetPredicate(
      (widget) => widget is Semantics && widget.properties.label == '未完成',
    );
    expect(checked, findsNWidgets(2));
    expect(unchecked, findsOneWidget);
    final topLevelLeft = tester.getTopLeft(checked.first).dx;
    final nestedLeft = tester.getTopLeft(checked.last).dx;
    expect(topLevelLeft, lessThan(8));
    expect(nestedLeft, greaterThan(topLevelLeft + 8));
    expect(tester.takeException(), isNull);
  });

  testWidgets('自定义容器块撑满正文宽度，与引用块左右对齐', (tester) async {
    await tester.pumpWidget(app(':::tip\n容器正文\n:::\n\n> 引用正文'));
    await tester.pumpAndSettle();

    final containerCard = find
        .ancestor(
          of: find.textContaining('容器正文', findRichText: true),
          matching: find.byType(ClipRRect),
        )
        .last;
    final quoteCard = find
        .ancestor(
          of: find.textContaining('引用正文', findRichText: true),
          matching: find.byType(ClipRRect),
        )
        .first;
    expect(tester.getSize(containerCard).width, 800);
    expect(tester.getSize(quoteCard).width, 800);
    expect(tester.takeException(), isNull);
  });

  testWidgets('固定高度的正文从流式到完成态都能竖向滚动到底部', (tester) async {
    await tester.binding.setSurfaceSize(const Size(240, 160));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final text = '${_longAnswer()}\n\n——验收船长';
    await tester.pumpWidget(app(text, streaming: true));
    await tester.pump(const Duration(milliseconds: 240));
    expect(tester.takeException(), isNull);
    expect(find.byType(ErrorWidget), findsNothing);
    final vertical = find.byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
    );
    await tester.drag(vertical, const Offset(0, -100));
    await tester.pump();
    final position = tester.state<ScrollableState>(vertical).position;
    expect(position.pixels, greaterThan(0));
    await tester.pumpWidget(app(text));
    await tester.pumpAndSettle();
    expect(tester.state<ScrollableState>(vertical).position, same(position));
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    expect(
      find.textContaining('验收船长', findRichText: true).hitTestable(),
      findsOneWidget,
    );
  });

  for (final source in ['[x] 选项', '(x) 选项', '```dart\nprint(1);\n```']) {
    testWidgets('独立控件在窄屏和字号变化后不溢出 ${source.split('\n').first}', (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (final (width, scale) in [(320.0, 1.0), (120.0, 3.0), (80.0, 1.0)]) {
        await tester.binding.setSurfaceSize(Size(width, 240));
        await tester.pumpWidget(
          app(
            source,
            scrollable: true,
            large: true,
            mediaQuery: MediaQueryData(textScaler: TextScaler.linear(scale)),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(ErrorWidget), findsNothing);
      }
    });
  }

  for (final source in [
    '> > > ```dart\n> > > print(1);\n> > > ```',
    '> > > - [x] 文字',
    '1. 一\n   1. 二\n      1. 三\n         1. 四\n            1. 末项',
  ]) {
    testWidgets('大字号窄屏嵌套内容保留可读宽度 ${source.split('\n').first}', (tester) async {
      await tester.binding.setSurfaceSize(const Size(220, 320));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      Widget message(String text, {required bool streaming}) => app(
        text,
        large: true,
        streaming: streaming,
        scrollable: true,
        mediaQuery: const MediaQueryData(textScaler: TextScaler.linear(2)),
      );
      var end = -1;
      for (final line in source.split('\n')) {
        end += 1 + line.length;
        await tester.pumpWidget(
          message(source.substring(0, end), streaming: true),
        );
        await tester.pump(const Duration(milliseconds: 120));
        expect(tester.takeException(), isNull);
        expect(find.byType(ErrorWidget), findsNothing);
      }
      await tester.pumpWidget(message(source, streaming: false));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final horizontal = find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.right,
          )
          .first;
      final position = tester.state<ScrollableState>(horizontal).position;
      expect(position.maxScrollExtent, greaterThan(0));
      // 从引用边缘拖动，避开代码正文自己的水平滚动区。
      await tester.dragFrom(
        tester.getTopLeft(horizontal) + const Offset(10, 10),
        const Offset(-500, 0),
      );
      await tester.pumpAndSettle();
      expect(position.pixels, position.maxScrollExtent);
      if (source.contains('末项')) {
        final last = find.textContaining('末项', findRichText: true).last;
        expect(tester.getSize(last).width, greaterThan(0));
        expect(tester.getRect(last).right, lessThanOrEqualTo(220));
      }
    });
  }

  testWidgets('横拖代码后复制仍包含整行，复制按钮保持原位', (tester) async {
    final code = 'final value = ${List.filled(150, 'x').join('+')};';
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(app('```dart\n$code\n```', scrollable: true));
    await tester.pumpAndSettle();
    final copy = find.byIcon(Icons.content_copy_rounded);
    final before = tester.getCenter(copy);
    await tester.drag(
      find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.right,
      ),
      const Offset(-120, 0),
    );
    await tester.pumpAndSettle();
    expect(tester.getCenter(copy), before);
    await tester.tap(copy);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(copied?.trim(), code);
  });

  final formula = List.filled(35, 'x').join('+');
  final columns = List.generate(12, (i) => 'column$i').join('|');
  final wideBlocks = {
    '代码块': '```dart\nfinal value = $formula;\n```',
    '块级公式': '\$\$$formula\$\$',
    '行内公式': '公式 \$$formula\$ 结束',
    '表格': '|$columns|\n|${'---|' * 12}\n|$columns|',
  };
  testWidgets('短公式不画滚动条，溢出后显示，窗口变宽时隐藏', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final bar = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.foregroundPainter is ScrollbarPainter,
    );
    void paintBar(Canvas canvas) {
      final painter = tester.widget<CustomPaint>(bar).foregroundPainter!;
      painter.paint(canvas, tester.getSize(bar));
    }

    await tester.binding.setSurfaceSize(const Size(160, 480));
    await tester.pumpWidget(app(r'$x$', scrollable: true));
    await tester.pumpAndSettle();
    expect(paintBar, paintsNothing);
    await tester.pumpWidget(app(wideBlocks['行内公式']!, scrollable: true));
    await tester.pumpAndSettle();
    expect(paintBar, paints..rrect());
    await tester.binding.setSurfaceSize(const Size(3000, 480));
    await tester.pumpAndSettle();
    expect(paintBar, paintsNothing);
  });

  testWidgets('桌面宽表只保留原有可拖动滚动条', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme.copyWith(platform: TargetPlatform.windows),
        home: forui.FTheme(
          data: zhixinForuiTheme,
          child: Scaffold(body: MarkdownText(wideBlocks['表格']!)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final horizontal = find.byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.right,
    );
    expect(
      find.ancestor(of: horizontal, matching: find.byType(Scrollbar)),
      findsWidgets,
    );
    expect(
      find.descendant(of: horizontal, matching: find.byType(RawScrollbar)),
      findsNothing,
    );
  });

  testWidgets('有底部安全区时横向提示条仍紧贴表格下沿', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: app(
          wideBlocks['表格']!,
          scrollable: true,
          mediaQuery: const MediaQueryData(
            padding: EdgeInsets.only(bottom: 24),
            viewPadding: EdgeInsets.only(bottom: 24),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final table = tester.getRect(find.byType(Table));
    final raster = await _raster(tester, boundaryKey);
    final x = table.left + 8;
    expect(
      _distance(raster.at(x, table.bottom + 1), raster.at(x, table.bottom + 8)),
      greaterThan(30),
    );
  });

  testWidgets('深色表格的表头底色收进外框圆角里', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: app(wideBlocks['表格']!, dark: true, scrollable: true),
      ),
    );
    await tester.pumpAndSettle();
    final table = tester.getRect(find.byType(Table));
    final raster = await _raster(tester, boundaryKey);
    // 表格下面隔开一段取页面底色，避开表格外框正下方的横向提示条。
    final page = raster.at(table.left + 1, table.bottom + 30);
    // 圆角外面的一点应当是页面底色：表头底色按矩形铺时会从这里露出方角。
    expect(
      _distance(raster.at(table.left + 1, table.top + 1), page),
      lessThan(12),
    );
    // 表头底色本身还在，只是被裁进了外框的圆角。
    expect(
      _distance(raster.at(table.left + 10, table.top + 3), page),
      greaterThan(30),
    );
  });

  for (final block in wideBlocks.entries) {
    testWidgets('窄屏${block.key}支持触摸和鼠标横拖，竖拖仍滚动对话', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 480));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        app(
          '${block.value}\n\n${_longAnswer()}',
          scrollable: true,
          large: true,
        ),
      );
      await tester.pumpAndSettle();
      final horizontal = find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.right,
      );
      final x = tester.state<ScrollableState>(horizontal).position;
      final y = tester
          .state<ScrollableState>(
            find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            ),
          )
          .position;
      expect(x.maxScrollExtent, greaterThan(0));
      final bar = tester.widget<RawScrollbar>(
        find.descendant(of: horizontal, matching: find.byType(RawScrollbar)),
      );
      expect(bar.controller?.position, same(x));
      expect(bar.thumbVisibility, isTrue);
      expect(bar.interactive, isFalse);
      await tester.drag(horizontal, const Offset(-100, 0));
      await tester.pumpAndSettle();
      expect(x.pixels, greaterThan(0));
      expect(y.pixels, 0);
      x.jumpTo(0);
      await tester.pump();
      await tester.drag(
        horizontal,
        const Offset(-100, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(x.pixels, greaterThan(0));
      await tester.drag(horizontal, const Offset(0, -100));
      await tester.pumpAndSettle();
      expect(y.pixels, greaterThan(0));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        app(
          '${block.value}\n\n继续生成',
          streaming: true,
          disableAnimations: true,
          scrollable: true,
          large: true,
        ),
      );
      await tester.pump();
      await tester.drag(horizontal, const Offset(-100, 0));
      await tester.pump();
      final offset = tester.state<ScrollableState>(horizontal).position.pixels;
      for (final streaming in [true, false]) {
        await tester.pumpWidget(
          app(
            '${block.value}\n\n继续生成后续内容',
            streaming: streaming,
            disableAnimations: true,
            scrollable: true,
            large: true,
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester.state<ScrollableState>(horizontal).position.pixels,
          closeTo(offset, 0.1),
        );
      }
      expect(
        tester.state<ScrollableState>(horizontal).position.pixels,
        greaterThan(0),
      );
    });
  }

  testWidgets('末批突发和收尾期间追加的文字都在各自窗口内完全可见', (tester) async {
    var calls = 0;
    final buffer = StreamingReplyBuffer(onSettled: () => calls++)..begin(null);
    addTearDown(buffer.dispose);
    Future<void> draw() => tester.pumpWidget(
      app(
        buffer.text.value,
        streaming: true,
        settling: buffer.settling.value,
        fadeBudget: buffer.fadeBudget,
      ),
    );
    buffer.showPartial('开始');
    await tester.pump();
    await draw();
    final initial = _effectiveTextColors(_bodyRichTexts(tester).single.text);
    final burst = '开始${'突发文字' * 12}';
    buffer.showPartial(burst);
    buffer.requestSettle();
    await draw();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      _effectiveTextColors(_bodyRichTexts(tester).single.text),
      isNot(initial),
    );
    await tester.pump(const Duration(milliseconds: 110));
    expect(_effectiveTextColors(_bodyRichTexts(tester).single.text), initial);
    expect(calls, 0);

    final complete = '$burst${'迟到文字' * 12}';
    buffer.showPartial(complete);
    await tester.pump();
    await draw();
    await tester.pump(const Duration(milliseconds: 210));
    final body = _bodyRichTexts(tester).single.text;
    expect(body.toPlainText(), complete);
    expect(_effectiveTextColors(body), initial);
    expect(calls, 0);
    await tester.pump(const Duration(milliseconds: 10));
    expect(calls, 1);
  });

  setUp(streamingMarkdownDiagnostics.reset);

  final burst = List.generate(20, (i) => '第 $i 段${'连续正文' * 25}').join('\n\n');

  testWidgets('大分片按完整段落分帧，连续追加复用前缀并在截止帧显示全部内容', (tester) async {
    await tester.pumpWidget(app('已有正文', streaming: true, scrollable: true));
    streamingMarkdownDiagnostics.reset();
    final next = '已有正文\n\n$burst';
    await tester.pumpWidget(app(next, streaming: true, scrollable: true));
    expect(
      streamingMarkdownDiagnostics.segmentsPrepared,
      inInclusiveRange(1, 3),
    );
    final first = _bodyRichTexts(tester).first;
    expect(_bodyRichTexts(tester).length, lessThan(21));
    await tester.pumpWidget(
      app('$next\n\n新尾段', streaming: true, scrollable: true),
    );
    await tester.pump(const Duration(milliseconds: 121));
    expect(_bodyRichTexts(tester).first, same(first));
    expect(_bodyRichTexts(tester).last.text.toPlainText(), '新尾段');
    expect(streamingMarkdownDiagnostics.parses, 21);
    await tester.pump(const Duration(milliseconds: 600));
    expect(
      _bodyRichTexts(tester).map((paragraph) => paragraph.text.toPlainText()),
      ['已有正文', ...burst.split('\n\n'), '新尾段'],
    );
  });

  testWidgets('分帧期间收尾立即交付全部段落，替换和卸载不回填旧回答', (tester) async {
    Widget draw(String text, {bool settle = false}) => app(
      text,
      streaming: true,
      settling: settle,
      scrollable: true,
      fadeBudget: (_) => Duration.zero,
    );
    await tester.pumpWidget(draw('开始'));
    await tester.pumpWidget(draw('开始\n\n$burst'));
    expect(_bodyRichTexts(tester).length, lessThan(21));
    await tester.pumpWidget(draw('开始\n\n$burst', settle: true));
    expect(_bodyRichTexts(tester), hasLength(21));
    await tester.pumpWidget(draw('新回答'));
    await tester.pumpWidget(draw('新回答\n\n$burst'));
    await tester.pumpWidget(draw('独立回答'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(_bodyRichTexts(tester).single.text.toPlainText(), '独立回答');
    await tester.pumpWidget(draw('独立回答\n\n$burst'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('流式追加复用已落定段的监听组件，跨分片代理对仍能补全', (tester) async {
    const prefix = '这段保持不变。\n\n';
    await tester.pumpWidget(app('$prefix末尾', streaming: true));
    final first = find
        .descendant(
          of: find.byType(StreamingMarkdownBody),
          matching: find.byType(ValueListenableBuilder<int>),
        )
        .first;
    final stable = tester.widget(first);
    await tester.pumpWidget(app('$prefix末尾\uD83D', streaming: true));
    expect(tester.widget(first), same(stable));
    expect(_bodyRichTexts(tester).last.text.toPlainText(), '末尾');
    await tester.pumpWidget(app('$prefix末尾😀', streaming: true));
    expect(tester.widget(first), same(stable));
    expect(_bodyRichTexts(tester).last.text.toPlainText(), '末尾😀');
    await tester.pumpWidget(app('$prefix末尾😀\uDC00续写', streaming: true));
    expect(_bodyRichTexts(tester).last.text.toPlainText(), '末尾😀\uFFFD续写');
  });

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

  testWidgets('流式渐显遇到以连续句末标点开头的新片段不会越界', (tester) async {
    const answer =
        '同学，3+8 等于 **11**。\n\n'
        '理由：从 3 开始往后数 8 个数，就把这 8 个数逐个数了一轮，结果正好是 11。\n\n'
        '——验收船长';
    await tester.pumpWidget(app('同学，3+8 等于 ', streaming: true));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpWidget(app(answer, streaming: true));
    for (var frame = 0; frame < 160; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.takeException(), isNull, reason: '第 $frame 帧渐显');
    }
    final pieces = _bodyRichTexts(tester)
        .expand((rich) => _collectSpanAlphas(rich.text))
        .toList();
    final answerText = pieces.map((piece) => piece.$1).join();
    expect(answerText, contains('11'));
    expect(answerText, contains('验收船长'));
    expect(pieces.every((piece) => piece.$2 > 0.99), isTrue);
  });

  testWidgets('块入场无需逐字重绘，最后一帧恢复正文读屏并保留代码组件', (tester) async {
    await tester.pumpWidget(app('开头', streaming: true));
    await tester.pumpWidget(
      app('开头\n\n```dart\nfinal x = 1;\n```\n\n最后一段。', streaming: true),
    );
    final code = find.textContaining('final x = 1;', findRichText: true);
    final original = tester.element(code);
    bool excluded() => tester
        .widget<ExcludeSemantics>(
          find
              .descendant(
                of: find.byType(StreamingMarkdownBody),
                matching: find.byType(ExcludeSemantics),
              )
              .first,
        )
        .excluding;
    expect(excluded(), isTrue);
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(excluded(), isFalse);
    expect(streamingMarkdownDiagnostics.notificationsBySegment[1], isNull);
    expect(
      streamingMarkdownDiagnostics.notificationsBySegment[2],
      greaterThan(0),
    );
    expect(tester.element(code), same(original));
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
    // 减少动态效果时仍用同一个正文组件，只是每次更新直接落定，不排渐显、
    // 不请求后续帧。
    final body = tester.widget<StreamingMarkdownBody>(
      find.byType(StreamingMarkdownBody),
    );
    expect(body.animate, isFalse);
    expect(find.text('先看第一段。', findRichText: true), findsOneWidget);
    await tester.pumpWidget(
      app('先看第一段。然后第二段。', streaming: true, disableAnimations: true),
    );
    expect(find.text('先看第一段。然后第二段。', findRichText: true), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('同一位置的流式正文落定为完成态时沿用已排好的段落，只补出暂存的尾部', (tester) async {
    const settled = '第一段已经完成。\n\n第二段也完成了。';
    await tester.pumpWidget(app('$settled\n\n收尾 **还没闭合', streaming: true));
    await tester.pump(const Duration(milliseconds: 400));
    // 生成中未闭合的粗体先暂存，不把星号露出来。
    expect(find.textContaining('还没闭合', findRichText: true), findsNothing);
    final selection = tester.state(find.byType(SelectionArea));
    final state = tester.state(find.byType(StreamingMarkdownBody));
    final first = tester.renderObject(
      find.text('第一段已经完成。', findRichText: true),
    );
    final second = tester.renderObject(
      find.text('第二段也完成了。', findRichText: true),
    );

    streamingMarkdownDiagnostics.reset();
    await tester.pumpWidget(app('$settled\n\n收尾 **还没闭合'));

    expect(tester.state(find.byType(SelectionArea)), same(selection));
    expect(tester.state(find.byType(StreamingMarkdownBody)), same(state));
    expect(find.byType(StreamingHint), findsNothing);
    expect(
      tester.renderObject(find.text('第一段已经完成。', findRichText: true)),
      same(first),
    );
    expect(
      tester.renderObject(find.text('第二段也完成了。', findRichText: true)),
      same(second),
    );
    // 完成态按原文展示，暂存的尾段这时才解析一次；前面的段不再解析与渲染。
    expect(find.text('收尾 **还没闭合', findRichText: true), findsOneWidget);
    expect(streamingMarkdownDiagnostics.parses, 1);
    expect(streamingMarkdownDiagnostics.renders, 1);
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('完成态正文再次挂载时沿用共享的分段与解析结果', (tester) async {
    final text = _longAnswer();
    await tester.pumpWidget(app(text, scrollable: true));
    expect(streamingMarkdownDiagnostics.parses, _longParagraphCount);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(app(text, scrollable: true));
    expect(streamingMarkdownDiagnostics.parses, _longParagraphCount);
    expect(
      streamingMarkdownDiagnostics.sharedDocumentHits,
      _longParagraphCount,
    );
    expect(find.text(_longParagraph(0), findRichText: true), findsOneWidget);
  });

  testWidgets('完成态长回答可以先排最后几段，再逐帧向上补齐', (tester) async {
    final text = List.generate(
      60,
      (index) => '${_longParagraph(index)}这里再补一句，让每段长一些。',
    ).join('\n\n');
    String paragraph(int index) => '${_longParagraph(index)}这里再补一句，让每段长一些。';

    await tester.pumpWidget(app(text, progressive: true, scrollable: true));
    expect(find.text(paragraph(59), findRichText: true), findsOneWidget);
    expect(find.text(paragraph(0), findRichText: true), findsNothing);
    final last = tester.renderObject(
      find.text(paragraph(59), findRichText: true),
    );

    var frames = 0;
    while (find.text(paragraph(0), findRichText: true).evaluate().isEmpty) {
      await tester.pump();
      frames++;
      expect(frames, lessThan(10));
    }
    expect(frames, greaterThan(1));
    // 向上补齐的段插在前面，已经排好的末段保持原来的组件与排版。
    expect(
      tester.renderObject(find.text(paragraph(59), findRichText: true)),
      same(last),
    );
    expect(find.text(paragraph(30), findRichText: true), findsOneWidget);
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('长回答逐片追加只重算尾段，稳定前缀的解析、渲染与组件继续复用', (tester) async {
    final prefix = _longAnswer();
    await tester.pumpWidget(
      app('$prefix\n\n尾段还在写', streaming: true, scrollable: true),
    );
    final prefixIndexes = [
      0,
      _longParagraphCount ~/ 2,
      _longParagraphCount - 1,
    ];
    final settled = [
      for (final index in prefixIndexes)
        tester.widget(find.text(_longParagraph(index), findRichText: true)),
    ];
    streamingMarkdownDiagnostics.reset();

    // 第一片只改写尾段：只解析、渲染、计数这一个段，24 个稳定段全部沿用。
    var current = '$prefix\n\n尾段还在写，这一片只改写最后一个段。';
    await tester.pumpWidget(app(current, streaming: true, scrollable: true));
    expect(streamingMarkdownDiagnostics.parses, 1);
    expect(streamingMarkdownDiagnostics.renders, 1);
    expect(streamingMarkdownDiagnostics.countsComputed, 1);
    expect(streamingMarkdownDiagnostics.segmentsPrepared, 1);
    expect(streamingMarkdownDiagnostics.segmentsReused, _longParagraphCount);

    // 之后每片新增一段，仍只重算新增的那一个尾段。
    var expectedReused = _longParagraphCount;
    for (var i = 0; i < 8; i++) {
      final existing = _longParagraphCount + 1 + i;
      final before = (
        streamingMarkdownDiagnostics.parses,
        streamingMarkdownDiagnostics.renders,
        streamingMarkdownDiagnostics.countsComputed,
        streamingMarkdownDiagnostics.segmentsPrepared,
        streamingMarkdownDiagnostics.segmentsReused,
      );
      current = '$current\n\n新增段落 $i：这一段追加在长回答末尾，用来确认每次分片只重算尾段。';
      await tester.pumpWidget(app(current, streaming: true, scrollable: true));
      expect(streamingMarkdownDiagnostics.parses - before.$1, 1);
      expect(streamingMarkdownDiagnostics.renders - before.$2, 1);
      expect(streamingMarkdownDiagnostics.countsComputed - before.$3, 1);
      expect(streamingMarkdownDiagnostics.segmentsPrepared - before.$4, 1);
      expectedReused += existing;
      expect(streamingMarkdownDiagnostics.segmentsReused - before.$5, existing);
      expect(
        tester.widget(find.text(_longParagraph(0), findRichText: true)),
        same(settled[0]),
      );
    }
    // 9 片追加合计只对 9 个尾段做解析、渲染与字符计数，其余稳定段都沿用。
    expect(streamingMarkdownDiagnostics.parses, 9);
    expect(streamingMarkdownDiagnostics.renders, 9);
    expect(streamingMarkdownDiagnostics.countsComputed, 9);
    expect(streamingMarkdownDiagnostics.segmentsPrepared, 9);
    expect(streamingMarkdownDiagnostics.segmentsReused, expectedReused);
    for (var i = 0; i < prefixIndexes.length; i++) {
      expect(
        tester.widget(
          find.text(_longParagraph(prefixIndexes[i]), findRichText: true),
        ),
        same(settled[i]),
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('链接定义到达后只让查到该标签的段重新解析，无关段继续复用', (tester) async {
    const head = '开头的段落与引用无关。';
    const reference = '先看这里的[说明][ref]。';
    const tail = '结尾的段落同样与定义无关。';
    const definition = '[ref]: https://example.com/a';
    const after = '定义之后的段落。';
    await tester.pumpWidget(
      app('$head\n\n$reference\n\n$tail', streaming: true, scrollable: true),
    );
    expect(_linkSpanCount(_bodyRichTexts(tester)[1].text), 0);
    final beforeHead = tester.widget(find.text(head, findRichText: true));
    final beforeTail = tester.widget(find.text(tail, findRichText: true));
    streamingMarkdownDiagnostics.reset();

    await tester.pumpWidget(
      app(
        '$head\n\n$reference\n\n$tail\n\n$definition\n\n$after',
        streaming: true,
        scrollable: true,
      ),
    );
    // 引用段、新定义段与定义后的新段重新解析、渲染并计数；引用段前的开头段
    // 直接复用，与定义无关的结尾段只沿用缓存，不重新解析也不重新渲染。
    expect(streamingMarkdownDiagnostics.parses, 3);
    expect(streamingMarkdownDiagnostics.renders, 3);
    expect(streamingMarkdownDiagnostics.countsComputed, 3);
    expect(streamingMarkdownDiagnostics.segmentsPrepared, 4);
    expect(streamingMarkdownDiagnostics.segmentsReused, 1);
    expect(_linkSpanCount(_bodyRichTexts(tester)[1].text), 1);
    expect(
      tester.widget(find.text(head, findRichText: true)),
      same(beforeHead),
    );
    expect(
      tester.widget(find.text(tail, findRichText: true)),
      same(beforeTail),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('主题变化只重算渲染缓存，解析文档与字符计数保留', (tester) async {
    final text = _longAnswer();
    await tester.pumpWidget(app(text, streaming: true, scrollable: true));
    expect(
      _effectiveTextColors(_richTextFor(tester, _longParagraph(0)).text),
      contains(zhixinTheme.colorScheme.onSurface),
    );
    streamingMarkdownDiagnostics.reset();

    await tester.pumpWidget(
      app(text, streaming: true, dark: true, scrollable: true),
    );
    // 主题切换经 Forui 的动画主题过渡完成后再核对，避免停在切换首帧。
    await tester.pump(const Duration(milliseconds: 300));
    expect(streamingMarkdownDiagnostics.parses, 0);
    expect(streamingMarkdownDiagnostics.renders, _longParagraphCount);
    expect(streamingMarkdownDiagnostics.countsComputed, 0);
    expect(streamingMarkdownDiagnostics.segmentsPrepared, _longParagraphCount);
    expect(streamingMarkdownDiagnostics.segmentsReused, 0);
    final colors = _effectiveTextColors(
      _richTextFor(tester, _longParagraph(0)).text,
    );
    expect(colors, contains(zhixinDarkTheme.colorScheme.onSurface));
    expect(colors, isNot(contains(zhixinTheme.colorScheme.onSurface)));
    expect(tester.takeException(), isNull);
  });

  testWidgets('字号变化只重算渲染缓存，解析文档与字符计数保留', (tester) async {
    final text = _longAnswer();
    final medium = zhixinTheme.textTheme.bodyMedium!.fontSize!;
    final large = zhixinTheme.textTheme.bodyLarge!.fontSize!;
    await tester.pumpWidget(app(text, streaming: true, scrollable: true));
    expect(
      _effectiveFontSizes(_richTextFor(tester, _longParagraph(0)).text),
      contains(medium),
    );
    streamingMarkdownDiagnostics.reset();

    await tester.pumpWidget(
      app(text, streaming: true, large: true, scrollable: true),
    );
    expect(streamingMarkdownDiagnostics.parses, 0);
    expect(streamingMarkdownDiagnostics.renders, _longParagraphCount);
    expect(streamingMarkdownDiagnostics.countsComputed, 0);
    expect(streamingMarkdownDiagnostics.segmentsPrepared, _longParagraphCount);
    final sizes = _effectiveFontSizes(
      _richTextFor(tester, _longParagraph(0)).text,
    );
    expect(sizes, contains(large));
    expect(sizes, isNot(contains(medium)));
    expect(tester.takeException(), isNull);
  });

  testWidgets('文本缩放变化只重算渲染缓存，解析文档与字符计数保留', (tester) async {
    final text = _longAnswer();
    await tester.pumpWidget(app(text, streaming: true, scrollable: true));
    streamingMarkdownDiagnostics.reset();

    await tester.pumpWidget(
      app(
        text,
        streaming: true,
        scrollable: true,
        mediaQuery: MediaQueryData(textScaler: const TextScaler.linear(1.6)),
      ),
    );
    expect(streamingMarkdownDiagnostics.parses, 0);
    expect(streamingMarkdownDiagnostics.renders, _longParagraphCount);
    expect(streamingMarkdownDiagnostics.countsComputed, 0);
    expect(streamingMarkdownDiagnostics.segmentsPrepared, _longParagraphCount);
    expect(streamingMarkdownDiagnostics.segmentsReused, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无关的 MediaQuery 变化不清缓存，稳定前缀的组件与解析结果保持原样', (tester) async {
    final prefix = _longAnswer();
    await tester.pumpWidget(
      app('$prefix\n\n尾段还在写', streaming: true, scrollable: true),
    );
    // 追加尾段让渐显开始；此后键盘、安全区与无障碍导航变化都不应清缓存。
    final extended = '$prefix\n\n尾段还在写，继续补充到下一句。';
    await tester.pumpWidget(app(extended, streaming: true, scrollable: true));
    final beforeFirst = tester.widget(
      find.text(_longParagraph(0), findRichText: true),
    );
    final beforeMiddle = tester.widget(
      find.text(_longParagraph(_longParagraphCount ~/ 2), findRichText: true),
    );
    streamingMarkdownDiagnostics.reset();

    await tester.pumpWidget(
      app(
        extended,
        streaming: true,
        scrollable: true,
        mediaQuery: const MediaQueryData(
          viewInsets: EdgeInsets.only(bottom: 320),
          padding: EdgeInsets.only(top: 24),
          viewPadding: EdgeInsets.only(top: 24),
        ),
      ),
    );
    expect(streamingMarkdownDiagnostics.parses, 0);
    expect(streamingMarkdownDiagnostics.renders, 0);
    expect(streamingMarkdownDiagnostics.countsComputed, 0);
    expect(streamingMarkdownDiagnostics.segmentsPrepared, 0);
    expect(streamingMarkdownDiagnostics.segmentsReused, 0);
    expect(
      tester.widget(find.text(_longParagraph(0), findRichText: true)),
      same(beforeFirst),
    );
    expect(
      tester.widget(
        find.text(_longParagraph(_longParagraphCount ~/ 2), findRichText: true),
      ),
      same(beforeMiddle),
    );

    await tester.pumpWidget(
      app(
        extended,
        streaming: true,
        scrollable: true,
        mediaQuery: const MediaQueryData(accessibleNavigation: true),
      ),
    );
    expect(streamingMarkdownDiagnostics.parses, 0);
    expect(streamingMarkdownDiagnostics.renders, 0);
    expect(streamingMarkdownDiagnostics.countsComputed, 0);
    expect(streamingMarkdownDiagnostics.segmentsPrepared, 0);
    expect(
      tester.widget(find.text(_longParagraph(0), findRichText: true)),
      same(beforeFirst),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('渐显逐帧只通知处于渐显窗口的段，尚未到渐显头的段不重建', (tester) async {
    const prefixCount = 6;
    final prefix = List.generate(
      prefixCount,
      (i) => '已完成第 $i 段，内容足够稳定，不会被后面的追加改动。',
    ).join('\n\n');
    await tester.pumpWidget(app(prefix, streaming: true, scrollable: true));
    streamingMarkdownDiagnostics.reset();

    // 一片突发追加 6 段，渐显在 180 毫秒内摊开；首帧渐显头只走到第一段新内容。
    final burst = List.generate(
      6,
      (i) =>
          '新增第 $i 段：这一段文字一次性随最后一个分片到达，用来确认渐显窗口之外的段不会逐帧重建，'
          '也不会提前做无谓的排版。',
    ).join('\n\n');
    await tester.pumpWidget(
      app('$prefix\n\n$burst', streaming: true, scrollable: true),
    );
    expect(streamingMarkdownDiagnostics.frameNotifications, 0);

    await tester.pump(const Duration(milliseconds: 16));
    expect(streamingMarkdownDiagnostics.frameNotifications, 1);
    expect(streamingMarkdownDiagnostics.notificationsBySegment[prefixCount], 1);
    for (var i = prefixCount + 1; i < prefixCount + 6; i++) {
      expect(
        streamingMarkdownDiagnostics.notificationsBySegment[i] ?? 0,
        0,
        reason: '第 $i 段还在渐显窗口之外，不应逐帧重建',
      );
    }
    expect(tester.takeException(), isNull);

    // 渐显头推进后，后面的新增段才被通知并落定。
    await tester.pump(const Duration(milliseconds: 600));
    for (var i = prefixCount + 1; i < prefixCount + 6; i++) {
      expect(
        streamingMarkdownDiagnostics.notificationsBySegment[i] ?? 0,
        greaterThan(0),
        reason: '第 $i 段进入渐显窗口后应开始重建',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('引用块带圆角裁切与左竖条，且提示块仍以中文标题正常渲染', (tester) async {
    await tester.pumpWidget(
      app('> 引文内容\n\n> [!NOTE]\n> 补充信息\n\n> [!WARNING]\n> 提前确认'),
    );
    expect(find.textContaining('引文内容', findRichText: true), findsOneWidget);
    expect(find.textContaining('说明', findRichText: true), findsOneWidget);
    expect(find.textContaining('补充信息', findRichText: true), findsOneWidget);
    expect(find.textContaining('注意', findRichText: true), findsOneWidget);
    expect(find.textContaining('提前确认', findRichText: true), findsOneWidget);
    expect(find.byType(ClipRRect), findsAtLeastNWidgets(1));
    final hasDirectionalBorder = tester
        .widgetList<DecoratedBox>(find.byType(DecoratedBox))
        .any((box) {
          final decoration = box.decoration;
          return decoration is BoxDecoration &&
              decoration.border is BorderDirectional;
        });
    expect(hasDirectionalBorder, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('安全白名单 HTML 支持高亮、上下标、下划线、按键与表格，禁用 img 和 svg', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      app(
        '<mark>重点</mark>、x<sup>2</sup>、H<sub>2</sub>O、<u>下划线</u>、<kbd>Ctrl</kbd>\n\n'
        '<img src="https://example.com/a.png">\n\n'
        '<svg><circle r="10"/></svg>\n\n'
        '<table>'
        '<caption>合并表格</caption>'
        '<thead><tr><th colspan="2">标题</th></tr></thead>'
        '<tbody><tr><td>左</td><td>右</td></tr></tbody>'
        '<tfoot><tr><td colspan="2">表尾</td></tr></tfoot>'
        '</table>',
        scrollable: true,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(Image), findsNothing);
    expect(find.textContaining('重点', findRichText: true), findsOneWidget);
    expect(find.textContaining('Ctrl', findRichText: true), findsOneWidget);
    expect(find.textContaining('下划线', findRichText: true), findsOneWidget);
    expect(find.textContaining('合并表格', findRichText: true), findsOneWidget);
    expect(find.textContaining('左', findRichText: true), findsOneWidget);
    expect(find.textContaining('表尾', findRichText: true), findsOneWidget);
    // img 被置为 null 后仅作为纯文本保留，不构建图片组件。
    expect(
      find.textContaining(
        '<img src="https://example.com/a.png">',
        findRichText: true,
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('行内扩展支持高亮和上下标，且不误伤代码、公式、删除线与脚注', (tester) async {
    await tester.pumpWidget(
      app(
        '这是==核心结论==，还有 x^2^、H~2~O、~~删除~~、`==代码==`、a === b、'
        '公式 \$a == b\$ 与 \$x^2 + y^2\$，以及脚注[^1]。\n\n'
        '[^1]: 脚注原文说明',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('核心结论', findRichText: true), findsOneWidget);
    expect(find.textContaining('==核心结论==', findRichText: true), findsNothing);
    expect(find.textContaining('==代码==', findRichText: true), findsOneWidget);
    expect(find.textContaining('a === b', findRichText: true), findsOneWidget);
    expect(find.textContaining('删除', findRichText: true), findsOneWidget);
    expect(find.textContaining('脚注原文说明', findRichText: true), findsOneWidget);
    // 高亮文字带有主题提醒浅底。
    final highlightColor = zhixinTheme
        .extension<GptMarkdownThemeData>()!
        .styleSheet
        .highlight!
        .backgroundColor!;
    final hasHighlightBg = _bodyRichTexts(tester).any((rich) {
      var matched = false;
      void visit(InlineSpan span) {
        if (span is TextSpan) {
          if ((span.text?.contains('核心结论') ?? false) &&
              span.style?.backgroundColor == highlightColor) {
            matched = true;
          }
          span.children?.forEach(visit);
        }
      }

      visit(rich.text);
      return matched;
    });
    expect(hasHighlightBg, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('HTML details 与自定义 ::: 容器支持折叠、嵌套、大字号且内部外链图片仍被拦截', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      app(
        '<details><summary>点开看提示</summary>\n\n隐藏的提示文字\n</details>\n\n'
        ':::details 查看解析\n\n'
        ':::tip 内层技巧\n\n先画辅助线\n\n:::\n\n'
        '![图](https://example.com/inside.png)\n\n'
        ':::\n\n'
        ':::example\n\n例题正文\n:::',
        scrollable: true,
        mediaQuery: const MediaQueryData(textScaler: TextScaler.linear(2)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('点开看提示'), findsOneWidget);
    expect(find.text('查看解析'), findsOneWidget);
    expect(find.text('例题'), findsOneWidget);
    expect(find.textContaining('例题正文', findRichText: true), findsOneWidget);
    expect(find.byType(Image), findsNothing);

    await tester.tap(find.text('点开看提示'));
    await tester.pumpAndSettle();
    expect(find.textContaining('隐藏的提示文字', findRichText: true), findsOneWidget);

    await tester.tap(find.text('查看解析'));
    await tester.pumpAndSettle();
    expect(find.text('内层技巧'), findsOneWidget);
    expect(find.textContaining('先画辅助线', findRichText: true), findsOneWidget);
    expect(find.textContaining('外链图片'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击引用角标、脚注与公式可打开详情面板', (tester) async {
    await tester.pumpWidget(
      app(
        '参考[1]与脚注[^1]。\n\n'
        '\$\$E=mc^2\$\$\n\n'
        '[1]: https://example.com/doc\n\n'
        '[^1]: 这是脚注详情正文',
        scrollable: true,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == '引用 1',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('引用 [1]'), findsOneWidget);
    expect(find.text('https://example.com/doc'), findsOneWidget);
    expect(find.text('打开链接'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == '脚注 1',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('脚注 [1]'), findsOneWidget);
    expect(find.text('复制内容'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // 块级公式支持点击公式或周围留白打开详情与复制面板。
    final formula = find.byWidgetPredicate(
      (w) => w is MouseRegion && w.cursor == SystemMouseCursors.click,
    );
    await tester.tapAt(tester.getTopLeft(formula.first) + const Offset(4, 10));
    await tester.pumpAndSettle();
    expect(find.text('公式'), findsOneWidget);
    expect(find.text('E=mc^2'), findsOneWidget);
    expect(find.text('复制 LaTeX'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets('容器内代码围栏中的 ::: 不截断容器，且长围栏与短围栏按长度配对', (tester) async {
    await tester.pumpWidget(
      app(
        '::::details 查看 **示例**\n\n'
        '```markdown\n'
        ':::tip\n'
        '示例内容\n'
        ':::\n'
        '```\n\n'
        ':::tip 内层\n\n'
        '真正的内层提示[^1]\n\n'
        ':::\n\n'
        '围栏后的正文\n\n'
        '::::\n\n'
        '[^1]: 详见[参考](https://example.com/guide)与 **粗体说明**',
        scrollable: true,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('查看 示例', findRichText: true), findsOneWidget);
    expect(find.textContaining('**示例**', findRichText: true), findsNothing);

    await tester.tap(find.textContaining('查看', findRichText: true).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('示例内容', findRichText: true), findsOneWidget);
    expect(find.textContaining('围栏后的正文', findRichText: true), findsOneWidget);
    expect(find.textContaining('真正的内层提示', findRichText: true), findsOneWidget);

    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == '脚注 1',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('脚注 [1]'), findsOneWidget);
    expect(find.textContaining('粗体说明', findRichText: true), findsOneWidget);
    expect(find.textContaining('参考', findRichText: true), findsOneWidget);
    expect(find.textContaining('**粗体说明**', findRichText: true), findsNothing);
    expect(
      find.textContaining('https://example.com/guide', findRichText: true),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('流式未闭合 == 先暂存，闭合后支持嵌套加粗并在深色主题正常渲染', (tester) async {
    await tester.pumpWidget(app('先看', streaming: true, dark: true));
    await tester.pumpWidget(app('先看 ==未闭合', streaming: true, dark: true));
    expect(find.textContaining('未闭合', findRichText: true), findsNothing);

    await tester.pumpWidget(
      app('先看 ==**加粗重点**== 完成。', streaming: true, dark: true),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('加粗重点', findRichText: true), findsOneWidget);
    expect(find.textContaining('**加粗重点**', findRichText: true), findsNothing);
    expect(find.textContaining('==', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

/// 一张按 1 倍画出来的位图，按逻辑坐标取像素。
class _Raster {
  const _Raster(this.width, this.bytes);

  final int width;
  final ByteData bytes;

  (int, int, int) at(double x, double y) {
    final index = (y.round() * width + x.round()) * 4;
    return (
      bytes.getUint8(index),
      bytes.getUint8(index + 1),
      bytes.getUint8(index + 2),
    );
  }
}

int _distance((int, int, int) a, (int, int, int) b) =>
    (a.$1 - b.$1).abs() + (a.$2 - b.$2).abs() + (a.$3 - b.$3).abs();

/// 把整棵界面画成位图，用来核对只在像素上才看得出来的裁切与描边。
Future<_Raster> _raster(WidgetTester tester, GlobalKey boundaryKey) async {
  final boundary =
      boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  late _Raster raster;
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    raster = _Raster(image.width, data!);
    image.dispose();
  });
  return raster;
}
