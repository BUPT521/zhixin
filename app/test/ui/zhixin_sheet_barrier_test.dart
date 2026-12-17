import 'package:flutter/rendering.dart' show RenderBackdropFilter;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_sheet.dart';

/// 半屏面板的遮罩与对话框同一套：遮罩色取 Forui 的 barrier，背后整屏模糊，
/// 面板自己不再补一层，减少透明度时只染色。
void main() {
  Widget host({bool highContrast = false}) => forui.FTheme(
    data: zhixinForuiTheme,
    child: MaterialApp(
      theme: zhixinTheme,
      builder: (context, home) => MediaQuery(
        data: MediaQuery.of(context).copyWith(highContrast: highContrast),
        child: home!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => showZhixinSheet<void>(
                context: context,
                title: '分享到知新',
                builder: (_) => const Text('面板正文'),
              ),
              child: const Text('打开面板'),
            ),
          ),
        ),
      ),
    ),
  );

  testWidgets('面板遮罩整屏模糊，面板内不再补第二层模糊', (tester) async {
    await tester.pumpWidget(host());
    await tester.tap(find.text('打开面板'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));

    final sheet = find.byType(ZhixinSheet);
    expect(
      find.descendant(of: sheet, matching: find.byType(BackdropFilter)),
      findsNothing,
      reason: '遮罩已经整屏模糊，面板不再重复采样',
    );

    final filters = tester
        .renderObjectList<RenderBackdropFilter>(find.byType(BackdropFilter))
        .toList();
    expect(filters, isNotEmpty, reason: '遮罩要把背后的页面推开一层');
    expect(
      tester.getSize(find.byType(BackdropFilter)),
      const Size(800, 600),
      reason: '模糊层铺满整屏，与对话框的遮罩同一范围',
    );
    for (final filter in filters) {
      expect(
        filter.filterConfig.filter.toString(),
        contains('blur'),
        reason: '面板的遮罩与对话框一致，应当做背景模糊：${filter.filterConfig.filter}',
      );
    }

    await tester.pumpAndSettle();
    final barrier = tester.widget<AnimatedModalBarrier>(
      find.byType(AnimatedModalBarrier),
    );
    expect(
      barrier.color.value,
      forui.FTheme.of(tester.element(sheet)).colors.barrier,
      reason: '遮罩色与对话框同取 Forui 的 barrier',
    );
  });

  testWidgets('减少透明度时面板遮罩只染色，面板退回实色', (tester) async {
    await tester.pumpWidget(host(highContrast: true));
    await tester.tap(find.text('打开面板'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));

    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.text('面板正文'), findsOneWidget);
  });
}
