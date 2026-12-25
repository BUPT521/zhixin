import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart' hide Material, MaterialPage;
import 'package:pdfrx/pdfrx.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/ui/design/theme.dart';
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
  }) async {
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) {
            final page = MaterialDetailPage(
              materialId: materialId,
              pageFrom: pageFrom,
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
    expect(find.text('无文字'), findsOneWidget);
    expect(find.text('这一页还没有原文。'), findsOneWidget);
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
    expect(find.text('文字较少'), findsOneWidget);
    expect(find.text('本页文字较少（9 字）'), findsOneWidget);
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
      find.byKey(const ValueKey('material-pdf-page-state-normal')),
    );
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
    expect(find.text('文档插图'), findsOneWidget);
    expect(find.text('img_in_image_box_1.jpg'), findsOneWidget);
    expect(find.text('外链图片：点击打开'), findsOneWidget);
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

    // 切到正文后仍可一键切回原件。
    await tester.tap(find.text('正文'));
    await pumpUntil(tester, find.text('切换回“原件”可直接浏览这一页的 PDF 内容。'));
    expect(find.byType(MaterialPdfPageView), findsNothing);
    await tester.tap(find.text('查看原件'));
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
    expect(find.text('文档插图'), findsOneWidget);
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
}
