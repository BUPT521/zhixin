import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

void main() {
  testWidgets('整页等待的圈按 36 显示，颜色取主色', (tester) async {
    await tester.pumpWidget(
      forui.FTheme(
        data: zhixinForuiTheme,
        child: const MaterialApp(home: Scaffold(body: PageLoading())),
      ),
    );

    // Forui 的默认尺寸取正文字号，手机上只有 18；整页等待这一处显式放大，
    // 页面换成别家组件时尺寸也不能悄悄回到字号。
    final iconTheme = tester.widget<IconTheme>(
      find
          .descendant(
            of: find.byType(forui.FCircularProgress),
            matching: find.byType(IconTheme),
          )
          .first,
    );
    expect(iconTheme.data.size, PageLoading.diameter);
    expect(PageLoading.diameter, greaterThanOrEqualTo(32));
    expect(iconTheme.data.color, zhixinForuiTheme.colors.primary);
  });

  testWidgets('启动等待页停在启动图的底色与幼苗上，不再转圈', (tester) async {
    await tester.pumpWidget(
      forui.FTheme(
        data: zhixinForuiTheme,
        child: const MaterialApp(home: Scaffold(body: StartupSplash())),
      ),
    );

    // 位置与尺寸都按原生启动图算：同一株幼苗画在页面底色正中。
    expect(
      tester.widget<ZhixinMark>(find.byType(ZhixinMark)).size,
      StartupSplash.markHeight,
    );
    expect(
      tester
          .widget<ColoredBox>(
            find
                .descendant(
                  of: find.byType(StartupSplash),
                  matching: find.byType(ColoredBox),
                )
                .first,
          )
          .color,
      zhixinForuiTheme.extension<ZhixinTheme>().colors.surface,
    );
    // 启动不再露出转圈：原先这一处用 PageLoading。
    expect(find.byType(forui.FCircularProgress), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('骨架卡片里按高度摆出标题、标签、正文与页脚的灰条', (tester) async {
    Future<int> barsIn(double rowHeight) async {
      await tester.pumpWidget(
        forui.FTheme(
          data: zhixinForuiTheme,
          child: MaterialApp(
            home: Scaffold(body: ListSkeleton(rows: 1, rowHeight: rowHeight)),
          ),
        ),
      );
      final bars = find.descendant(
        of: find.descendant(
          of: find.byType(ListSkeleton),
          matching: find.byType(ExcludeSemantics),
        ),
        matching: find.byType(DecoratedBox),
      );
      for (final bar in bars.evaluate()) {
        // 灰条都在卡片里面，不会把固定高度的卡片撑开。
        final box = bar.renderObject! as RenderBox;
        expect(box.size.height, lessThanOrEqualTo(rowHeight));
      }
      expect(tester.takeException(), isNull);
      return bars.evaluate().length;
    }

    // 矮卡片摆得下标题、标签与一行正文；卡片越高正文排得越多，高卡片末尾再收
    // 一条更短的页脚。
    final short = await barsIn(64);
    final medium = await barsIn(88);
    final tall = await barsIn(168);
    expect(short, greaterThanOrEqualTo(3));
    expect(medium, greaterThan(short));
    expect(tall, greaterThan(medium));
    // 读屏仍只读到一句“正在读取”，灰条不进语义树。
    expect(find.bySemanticsLabel('正在读取'), findsOneWidget);
  });

  testWidgets('灰条取骨架色，深浅两套外观下都与卡片分得开', (tester) async {
    double contrast(Color a, Color b) {
      final first = a.computeLuminance();
      final second = b.computeLuminance();
      return (first > second ? first + 0.05 : second + 0.05) /
          (first > second ? second + 0.05 : first + 0.05);
    }

    for (final data in [zhixinForuiTheme, zhixinDarkForuiTheme]) {
      // 两套外观各建一棵新树：Forui 主题按实例缓存，换树才能保证读到这一套的色。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        forui.FTheme(
          data: data,
          child: const MaterialApp(home: Scaffold(body: ListSkeleton(rows: 1))),
        ),
      );
      final colors = data.extension<ZhixinTheme>().colors;
      final bar =
          tester
                  .widget<DecoratedBox>(
                    find
                        .descendant(
                          of: find.byType(ExcludeSemantics),
                          matching: find.byType(DecoratedBox),
                        )
                        .first,
                  )
                  .decoration
              as BoxDecoration;
      expect(bar.color, colors.skeleton);
      // 深色下原来与卡片几乎同色，整块骨架看上去是一排空卡片。
      expect(contrast(colors.skeleton, colors.card), greaterThan(1.2));
      // 浅色下也不重到像一块实心色块。
      expect(contrast(colors.skeleton, colors.card), lessThan(1.6));
    }
  });
}
