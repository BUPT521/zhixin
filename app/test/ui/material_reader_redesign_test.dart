import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart' hide Material, MaterialPage;
import 'package:pdfrx/pdfrx.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_header.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';
import 'package:zhixin/ui/features/material_page_widgets.dart';
import 'package:zhixin/ui/features/material_pdf_view.dart';
import 'package:zhixin/ui/features/materials_page.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  setUpAll(() async {
    await pdfrxInitialize();
  });

  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 480,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('等待界面出现超时：$finder');
  }

  Future<GlobalKey<NavigatorState>> pumpShell(
    WidgetTester tester, {
    Size size = const Size(390, 1200),
  }) async {
    final navigator = GlobalKey<NavigatorState>();
    scope = await pumpAppScope(tester, size: size, navigator: navigator);
    return navigator;
  }

  Future<void> pushDetail(
    WidgetTester tester,
    GlobalKey<NavigatorState> navigator,
    String materialId, {
    int? pageFrom,
    bool dark = false,
    String? citationQuote,
    bool? citationVerified,
  }) async {
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) {
            final page = MaterialDetailPage(
              materialId: materialId,
              pageFrom: pageFrom,
              citationQuote: citationQuote,
              citationVerified: citationVerified,
            );
            if (!dark) return page;
            return Theme(
              data: zhixinDarkTheme,
              child: forui.FTheme(data: zhixinDarkForuiTheme, child: page),
            );
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  test('parseMaterialAssetHash 只接受合法的本机附件协议', () {
    final hash = 'a' * 64;
    expect(parseMaterialAssetHash('asset:$hash'), hash);
    expect(parseMaterialAssetHash('zhixin-asset:$hash'), hash);
    expect(parseMaterialAssetHash('  asset:$hash  '), hash);
    expect(parseMaterialAssetHash('asset:${'A' * 64}'), isNull);
    expect(parseMaterialAssetHash('asset:../$hash'), isNull);
    expect(parseMaterialAssetHash('https://example.com/$hash'), isNull);
    expect(parseMaterialAssetHash('file:///tmp/$hash'), isNull);
    expect(parseMaterialAssetHash('imgs/figure_0.jpg'), isNull);
  });

  testWidgets('PDF 阅读页明确区分无文字、文字较少和正常文字三种状态', (tester) async {
    final navigator = await pumpShell(tester);
    late String pdfId;
    const normalContent =
        '## 第一节 导数定义\n\n'
        '若函数在点 x₀ 的某邻域内有定义，且极限存在，则称函数在该点可导。这段文字包含足够字数以达到正常文字状态。\n\n'
        '<table><thead><tr><th>函数</th><th>导数</th></tr></thead>'
        '<tbody><tr><td>x²</td><td>2x</td></tr></tbody></table>\n\n'
        '<div align="center"><img src="imgs/img_in_image_box_1.jpg" width="40%" /></div>\n\n'
        '![外链配图](https://example.com/chart.png)\n\n'
        r'$$f^{\prime}(x) = 2x$$';
    await tester.runAsync(() async {
      pdfId = await scope!.library.material.importMaterial(
        title: '高数讲义',
        kind: MaterialSourceKind.pdf,
        pages: const [
          (
            pageNo: 1,
            content: '',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
          (
            pageNo: 2,
            content: '图 1-2 函数示意图',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
          (
            pageNo: 3,
            content: normalContent,
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
        ],
      );
    });

    // 状态 1：无文字。
    await pushDetail(tester, navigator, pdfId, pageFrom: 1);
    await pumpUntil(
      tester,
      find.byKey(const ValueKey('material-pdf-page-state-empty')),
    );
    expect(find.text('无文字'), findsNothing);
    expect(find.text('本页没有提取到文字。'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('material-refine-page-button')),
      findsOneWidget,
    );

    // 状态 2：文字较少（与无文字分开，保留已提取文字）。
    tester
        .widget<MaterialPageScrubber>(find.byType(MaterialPageScrubber))
        .onCommitPage(2);
    await pumpUntil(
      tester,
      find.byKey(const ValueKey('material-pdf-page-state-sparse')),
    );
    expect(
      find.byKey(const ValueKey('material-pdf-page-state-empty')),
      findsNothing,
    );
    expect(find.text('提取的文字较少，正文可能不完整。'), findsOneWidget);
    expect(find.text('文字较少'), findsNothing);
    expect(
      find.textContaining('图 1-2 函数示意图', findRichText: true),
      findsOneWidget,
    );

    // 状态 3：正常文字（不弹顶部提醒条，使用 Markdown 渲染表格、公式与图片占位）。
    tester
        .widget<MaterialPageScrubber>(find.byType(MaterialPageScrubber))
        .onCommitPage(3);
    await pumpUntil(
      tester,
      find.byKey(const ValueKey('material-page-markdown-3')),
    );
    expect(find.text('精细解析这一页'), findsNothing);
    expect(find.textContaining('排版、表格或公式有误'), findsNothing);
    expect(
      find.byKey(const ValueKey('material-pdf-page-state-empty')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('material-pdf-page-state-sparse')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('material-pdf-status-tag')), findsNothing);
    expect(
      find.byKey(const ValueKey('material-page-markdown-3')),
      findsOneWidget,
    );
    expect(find.textContaining('第一节 导数定义', findRichText: true), findsOneWidget);
    expect(find.textContaining('## ', findRichText: true), findsNothing);
    expect(find.textContaining('<table', findRichText: true), findsNothing);
    expect(find.textContaining('<img', findRichText: true), findsNothing);
    expect(find.textContaining('2x', findRichText: true), findsWidgets);
    expect(find.text('插图暂时无法显示'), findsWidgets);
    expect(find.text('img_in_image_box_1.jpg'), findsNothing);
    expect(find.text('打开外部图片 · example.com'), findsOneWidget);
    // 公式字体异步加载完成时会触发一次系统字体重排帧，先等异步完成再推进帧。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('本机有 PDF 原件时，空页默认展示原件，有文字页支持切换原件与正文', (tester) async {
    final navigator = await pumpShell(tester);
    late String pdfId;
    await tester.runAsync(() async {
      final bytes = await File('test/fixtures/light_parse_sample.pdf')
          .readAsBytes();
      final hash = sha256.convert(bytes).toString();
      pdfId = await scope!.testing.materials.createWithPages(
        title: '带原件的 PDF',
        kind: MaterialSourceKind.pdf,
        sourceFile: (name: 'sample.pdf', hash: hash, bytes: bytes),
        totalPages: 2,
        pages: const [
          (
            pageNo: 1,
            content: '第一页已有少量提取文字',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
          (
            pageNo: 2,
            content: '',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
        ],
      );
    });

    // 无文字页默认进入原件视图。
    await pushDetail(tester, navigator, pdfId, pageFrom: 2);
    await pumpUntil(
      tester,
      find.byKey(const ValueKey('material-pdf-mode-switcher')),
    );
    expect(find.byType(MaterialPdfPageView), findsOneWidget);
    expect(find.text('点按原件可全屏缩放阅读'), findsNothing);
    await pumpUntil(
      tester,
      find.byKey(const ValueKey('material-pdf-expand-badge')),
      rounds: 80,
    );
    expect(
      find.byKey(const ValueKey('material-pdf-expand-badge')),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('PDF 原件第 2 页，点按全屏缩放阅读'), findsOneWidget);

    expect(
      find.byKey(const ValueKey('material-pdf-page-state-empty')),
      findsNothing,
    );
    // 切到正文后仍可一键切回原件。
    await tester.tap(find.text('正文'));
    await pumpUntil(tester, find.text('本页没有提取到文字。'));
    expect(find.text('精细解析这一页'), findsOneWidget);
    expect(find.byType(MaterialPdfPageView), findsNothing);
    await tester.tap(find.text('原件'));
    await pumpUntil(tester, find.byType(MaterialPdfPageView));
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏大字号深色模式下 PDF 稀疏态与 Markdown 插图卡片不溢出', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final navigator = await pumpShell(tester, size: const Size(360, 800));
    late String pdfId;
    await tester.runAsync(() async {
      pdfId = await scope!.library.material.importMaterial(
        title: '公式与插图材料',
        kind: MaterialSourceKind.pdf,
        pages: [
          (
            pageNo: 1,
            content:
                '![插图](imgs/very_long_diagram_filename_example.png)\n\n'
                '![附件](asset:${'b' * 64})',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
        ],
      );
    });
    await pushDetail(tester, navigator, pdfId, dark: true);
    await pumpUntil(
      tester,
      find.byKey(const ValueKey('material-pdf-page-state-sparse')),
    );
    expect(find.text('插图暂时无法显示'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('笔记材料也复用 Markdown 与公式渲染', (tester) async {
    final navigator = await pumpShell(tester);
    late String noteId;
    await tester.runAsync(() async {
      final result = await scope!.library.material.writeNote(
        title: '公式笔记',
        content: '## 结论\n\n重点是 **导数定义** 与 \$f(x)=x^2\$。',
      );
      noteId = result.materialId;
    });
    await pushDetail(tester, navigator, noteId);
    await pumpUntil(
      tester,
      find.byKey(const ValueKey('material-page-markdown-1')),
    );
    expect(find.textContaining('导数定义', findRichText: true), findsOneWidget);
    expect(find.textContaining('**', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Markdown 材料查找与引用高亮保留排版，仅命中不可展开区域时退回纯文本', (tester) async {
    final navigator = await pumpShell(tester);
    late String pdfId;
    const content =
        '## 第一节 导数定义\n\n'
        '若函数在点 x₀ 的某邻域内有定义，且差商极限存在，则称函数在该点可导。\n\n'
        '<table><thead><tr><th>函数</th><th>导数</th></tr></thead>'
        '<tbody><tr><td>x²</td><td>2x</td></tr></tbody></table>\n\n'
        '```dart\nfinal onlyInCode = 42;\n// 邻域内\n```\n\n'
        r'$$f^{\prime}(x) = 2x$$';
    await tester.runAsync(() async {
      pdfId = await scope!.library.material.importMaterial(
        title: '高亮排版讲义',
        kind: MaterialSourceKind.pdf,
        pages: const [
          (
            pageNo: 1,
            content: content,
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
        ],
      );
    });

    // 引用命中正文时保留 Markdown 渲染，不泄露原始标记与私用区控制符。
    await pushDetail(
      tester,
      navigator,
      pdfId,
      pageFrom: 1,
      citationQuote: '差商极限存在',
      citationVerified: true,
    );
    await pumpUntil(
      tester,
      find.byKey(const ValueKey('material-page-markdown-1')),
    );
    expect(find.textContaining('## ', findRichText: true), findsNothing);
    expect(find.textContaining('<table', findRichText: true), findsNothing);
    expect(find.byKey(const ValueKey('material-page-content-1')), findsNothing);
    final colors = tester
        .element(find.byType(MaterialDetailPage))
        .zhixin
        .colors;
    bool hasSpanColor(Color color, {bool underlined = false}) {
      for (final rich in tester.widgetList<RichText>(
        find.descendant(
          of: find.byKey(const ValueKey('material-page-markdown-1')),
          matching: find.byType(RichText),
        ),
      )) {
        var matched = false;
        rich.text.visitChildren((span) {
          final text = span is TextSpan ? (span.text ?? '') : '';
          expect(text.runes.any((r) => r >= 0xE030 && r <= 0xE035), isFalse);
          if (span.style?.backgroundColor == color &&
              (!underlined ||
                  span.style?.decoration == TextDecoration.underline)) {
            matched = true;
          }
          return true;
        });
        if (matched) return true;
      }
      return false;
    }

    expect(hasSpanColor(colors.primarySoft, underlined: true), isTrue);

    // 页内查找命中正文时同样保留 Markdown，并用提醒色标出当前命中。
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is ZhixinHeaderAction && widget.tooltip == '页内查找',
      ),
    );
    await pumpUntil(tester, find.byKey(const ValueKey('material-find-entry')));
    final findField = find.descendant(
      of: find.byKey(const ValueKey('material-find-entry')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(findField, '邻域内');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await pumpUntil(tester, find.text('第 1 处 / 共 2 处'));
    expect(
      find.byKey(const ValueKey('material-page-markdown-1')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('material-page-content-1')), findsNothing);
    expect(hasSpanColor(colors.attentionContainer), isTrue);

    // 等 ExpandReveal 展开动画落定后再点“下一处”。
    await tester.pumpAndSettle();
    // 切到第 2 处（位于围栏代码块内）时退回纯文本高亮，确保当前命中仍清晰可见。
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is ZhixinIconButton && widget.tooltip == '下一处',
      ),
    );
    await pumpUntil(tester, find.text('第 2 处 / 共 2 处'));
    await pumpUntil(
      tester,
      find.byKey(const ValueKey('material-page-content-1')),
    );
    expect(
      find.byKey(const ValueKey('material-page-markdown-1')),
      findsNothing,
    );
    final codeMatchPlain = tester.widget<Text>(
      find.byKey(const ValueKey('material-page-content-1')),
    );
    expect(
      (codeMatchPlain.textSpan as TextSpan).children!.any(
        (span) =>
            span is TextSpan &&
            span.text == '邻域内' &&
            span.style?.backgroundColor == colors.attentionContainer,
      ),
      isTrue,
    );

    // 查找词只出现在围栏代码块内时，退回纯文本高亮，确保命中仍可见。
    await tester.enterText(findField, 'onlyInCode');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await pumpUntil(
      tester,
      find.byKey(const ValueKey('material-page-content-1')),
    );
    expect(
      find.byKey(const ValueKey('material-page-markdown-1')),
      findsNothing,
    );
    final plain = tester.widget<Text>(
      find.byKey(const ValueKey('material-page-content-1')),
    );
    expect(
      (plain.textSpan as TextSpan).children!.any(
        (span) =>
            span is TextSpan &&
            span.text == 'onlyInCode' &&
            span.style?.backgroundColor == colors.attentionContainer,
      ),
      isTrue,
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
