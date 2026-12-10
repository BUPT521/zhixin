import 'package:flutter/rendering.dart' show RenderBackdropFilter;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/theme.dart';
import 'package:zhixin/ui/zhixin_dialog.dart';
import 'package:zhixin/ui/zhixin_glass.dart';

/// 对话框的遮罩与卡片底面：遮罩只压暗，模糊只补在卡片范围里。
///
/// forui 默认的遮罩按动画进度每帧新建一个“整屏高斯模糊 + 染色”的滤镜，关闭的
/// 150 毫秒里逐帧重算，遮罩下面又常有自己做背板采样的玻璃，关闭时会掉帧。这里
/// 核对遮罩仍是纯色滤镜，卡片的模糊只覆盖自己这一块，用的还是现成的静态滤镜。
void main() {
  Widget host({bool highContrast = false}) => MaterialApp(
    theme: zhixinTheme,
    builder: (context, home) => MediaQuery(
      data: MediaQuery.of(context).copyWith(highContrast: highContrast),
      child: forui.FTheme(data: zhixinForuiTheme, child: home!),
    ),
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: forui.FButton(
            onPress: () => showZhixinAlert<void>(
              context: context,
              title: '清空全部记录',
              content: const Text('这条说明只是用例里的占位。'),
              cancelLabel: '取消',
              actions: [
                forui.FButton(
                  mainAxisSize: MainAxisSize.min,
                  onPress: () => Navigator.of(context).pop(),
                  child: const Text('清空'),
                ),
              ],
            ),
            child: const Text('打开对话框'),
          ),
        ),
      ),
    ),
  );

  testWidgets('对话框遮罩只压暗，背景模糊只留在卡片内', (tester) async {
    await tester.pumpWidget(host());

    await tester.tap(find.text('打开对话框'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));

    final dialog = find.byType(forui.FDialog);
    // 卡片内的模糊：与长按快捷菜单遮罩共用同一个静态滤镜。
    final cardFilters = tester.renderObjectList<RenderBackdropFilter>(
      find.descendant(of: dialog, matching: find.byType(BackdropFilter)),
    );
    expect(cardFilters, isNotEmpty, reason: '卡片要把背后的正文推开一层');
    for (final filter in cardFilters) {
      expect(filter.filterConfig.filter, same(ZhixinGlass.modalBackdropFilter));
    }

    // 遮罩在对话框之外，只染色，不做背景模糊。
    final cardObjects = cardFilters.toSet();
    final barrierFilters = tester
        .renderObjectList<RenderBackdropFilter>(find.byType(BackdropFilter))
        .where((filter) => !cardObjects.contains(filter))
        .toList();
    expect(barrierFilters, isNotEmpty, reason: '遮罩应当把背景压暗');
    for (final filter in barrierFilters) {
      expect(
        filter.filterConfig.filter.toString().contains('blur'),
        isFalse,
        reason: '对话框的遮罩不应做背景模糊：${filter.filterConfig.filter}',
      );
    }

    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('清空全部记录'), findsNothing);
  });

  testWidgets('减少透明度时对话框退回实色卡片，不再补背景模糊', (tester) async {
    await tester.pumpWidget(host(highContrast: true));

    await tester.tap(find.text('打开对话框'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));

    final dialog = find.byType(forui.FDialog);
    expect(
      find.descendant(of: dialog, matching: find.byType(BackdropFilter)),
      findsNothing,
      reason: '实色卡片不需要再采样背后的页面',
    );
    final decorations = tester
        .widgetList<DecoratedBox>(
          find.descendant(of: dialog, matching: find.byType(DecoratedBox)),
        )
        .map((box) => box.decoration)
        .whereType<ZhixinGlassDecoration>();
    expect(decorations, isNotEmpty);
    expect(decorations.first.reduceTransparency, isTrue);
  });
}
