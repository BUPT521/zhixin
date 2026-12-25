import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' hide Material;
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/features/legal_links.dart';
import 'package:zhixin/ui/features/plan_rows.dart';
import 'package:zhixin/ui/features/quick_create.dart';

import '../support/ui_harness.dart';

/// 零散入口：正文里的法律文档文字链、底栏加号的新建菜单，以及材料进度行。
void main() {
  group('正文里的文字链', () {
    testWidgets('两份文档各是一个可点的文字链，收尾句按需要给', (tester) async {
      final colors = zhixinForuiTheme.extension<ZhixinTheme>().colors;
      var terms = 0;
      var privacy = 0;
      await tester.pumpWidget(
        pageHost(
          LegalInlineLinks(
            prefix: '登录即表示同意',
            suffix: '。',
            onOpenTerms: () => terms++,
            onOpenPrivacy: () => privacy++,
          ),
          scaffold: true,
        ),
      );

      expect(find.text('登录即表示同意'), findsOneWidget);
      expect(find.text('与'), findsOneWidget);
      expect(find.text('。'), findsOneWidget);
      expect(
        tester
            .widget<Wrap>(
              find.descendant(
                of: find.byType(LegalInlineLinks),
                matching: find.byType(Wrap),
              ),
            )
            .alignment,
        WrapAlignment.center,
        reason: '表单底部整段居中',
      );
      final link = tester.widget<Text>(find.text('《用户须知》'));
      expect(link.style?.color, colors.primary);
      expect(link.style?.decoration, TextDecoration.underline);

      await tester.tap(find.text('《用户须知》'));
      await tester.tap(find.text('《隐私政策》'));
      await tester.pumpAndSettle();
      expect(terms, 1);
      expect(privacy, 1);

      // 对话框里靠左排，收尾句为空时不显示。
      await tester.pumpWidget(
        pageHost(
          const LegalInlineLinks(
            prefix: '继续即表示同意',
            textAlign: TextAlign.start,
            onOpenTerms: _noop,
            onOpenPrivacy: _noop,
          ),
          scaffold: true,
        ),
      );
      expect(
        tester
            .widget<Wrap>(
              find.descendant(
                of: find.byType(LegalInlineLinks),
                matching: find.byType(Wrap),
              ),
            )
            .alignment,
        WrapAlignment.start,
      );
      expect(find.text('。'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('新建菜单', () {
    /// 菜单从按钮所在的上下文打开；每次点开都把选中的类型记进 [results]。
    Widget host(List<QuickCreateKind?> results) => pageHost(
      Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: forui.FButton(
              onPress: () async {
                results.add(await showQuickCreateSheet(context));
              },
              child: const Text('打开新建菜单'),
            ),
          ),
        ),
      ),
    );

    testWidgets('列出三类内容，选中之后返回对应的类型', (tester) async {
      final results = <QuickCreateKind?>[];
      await tester.pumpWidget(host(results));

      for (final (key, kind) in [
        ('quick-create-material', QuickCreateKind.material),
        ('quick-create-discussion', QuickCreateKind.discussion),
        ('quick-create-question', QuickCreateKind.question),
      ]) {
        await tester.tap(find.text('打开新建菜单'));
        await tester.pumpAndSettle();
        expect(find.text('新建'), findsOneWidget);
        expect(find.text('新建材料'), findsOneWidget);
        expect(find.text('新建讨论'), findsOneWidget);
        expect(find.text('新建题目'), findsOneWidget);
        await tester.tap(find.byKey(ValueKey(key)));
        await tester.pumpAndSettle();
        expect(results.last, kind, reason: '$key 选中之后返回对应类型');
      }
      expect(results, hasLength(3));
      expect(tester.takeException(), isNull);
    });

    testWidgets('点空白处收起菜单，返回空表示没有选', (tester) async {
      final results = <QuickCreateKind?>[];
      await tester.pumpWidget(host(results));
      await tester.tap(find.text('打开新建菜单'));
      await tester.pumpAndSettle();
      expect(find.text('新建材料'), findsOneWidget);

      await tester.tapAt(const Offset(8, 8));
      await tester.pumpAndSettle();
      expect(find.text('新建材料'), findsNothing);
      expect(results, [null]);
      expect(tester.takeException(), isNull);
    });
  });

  group('材料进度行', () {
    Material material({
      String id = 'material-1',
      MaterialSourceKind sourceKind = MaterialSourceKind.pdf,
      int lastReadPage = 2,
      int totalPages = 5,
      int pageCount = 0,
    }) => Material(
      id: id,
      title: '线性代数讲义',
      sourceKind: sourceKind,
      lastReadPage: lastReadPage,
      totalPages: totalPages,
      pageCount: pageCount,
    );

    testWidgets('写类型与页数、当前页码与细进度线，点整行进材料', (tester) async {
      var opened = 0;
      await tester.pumpWidget(
        pageHost(
          MaterialProgressRow(
            material: material(),
            onTap: () => opened++,
            trailing: const Icon(FLucideIcons.ellipsis),
          ),
          scaffold: true,
        ),
      );
      expect(find.text('线性代数讲义'), findsOneWidget);
      expect(find.text('PDF 文档'), findsOneWidget);
      expect(find.text('第 2 / 5 页'), findsOneWidget);
      expect(find.byIcon(FLucideIcons.ellipsis), findsOneWidget);
      final progress = tester.widget<FractionallySizedBox>(
        find.byType(FractionallySizedBox),
      );
      expect(progress.widthFactor, 0.4);
      expect(tester.getSize(find.byWidget(progress.child!)).height, 4);
      expect(
        tester.getSize(find.byWidget(progress.child!)).width,
        closeTo(tester.getSize(find.byWidget(progress)).width * 0.4, 0.01),
      );

      await tester.tap(find.text('线性代数讲义'));
      await tester.pumpAndSettle();
      expect(opened, 1);
      await tester.tap(find.text('第 2 / 5 页'));
      await tester.pumpAndSettle();
      expect(opened, 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Word 文档按片段计，页码越界与未开始时都收在范围内', (tester) async {
      await tester.pumpWidget(
        pageHost(
          MaterialProgressRow(
            material: material(
              sourceKind: MaterialSourceKind.docx,
              lastReadPage: 9,
              totalPages: 4,
            ),
            onTap: _noop,
          ),
          scaffold: true,
        ),
      );
      expect(find.text('Word 文档'), findsOneWidget);
      expect(find.text('第 4 / 4 个片段'), findsOneWidget);
      expect(
        tester
            .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
            .widthFactor,
        1.0,
      );

      await tester.pumpWidget(
        pageHost(
          MaterialProgressRow(
            material: material(lastReadPage: 0),
            onTap: _noop,
          ),
          scaffold: true,
        ),
      );
      expect(find.text('第 1 / 5 页'), findsOneWidget);
      expect(
        tester
            .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
            .widthFactor,
        0.0,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('还没有任何一页时只写一句说明，不画进度线也不写页码', (tester) async {
      await tester.pumpWidget(
        pageHost(
          MaterialProgressRow(
            material: material(lastReadPage: 1, totalPages: 0),
            onTap: _noop,
          ),
          scaffold: true,
        ),
      );
      expect(find.text('PDF 文档 · 还没有原文'), findsOneWidget);
      expect(find.textContaining('第 1 /'), findsNothing);
      expect(find.byType(FractionallySizedBox), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}

void _noop() {}
