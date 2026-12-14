import 'package:flutter/rendering.dart' show RenderBackdropFilter;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/theme.dart';
import 'package:zhixin/ui/zhixin_dialog.dart';
import 'package:zhixin/ui/zhixin_glass.dart';

/// 对话框的遮罩与卡片底面：遮罩整屏模糊，卡片不再自己补一层模糊。
///
/// 遮罩的模糊与长按快捷菜单同一档，并且只从四档缓存里取；forui 默认的遮罩按动画
/// 进度每帧新建一个“整屏高斯模糊 + 染色”的滤镜，关闭的 150 毫秒里逐帧重算，遮罩
/// 下面又常有自己做背板采样的玻璃，关闭时会掉帧。卡片压在已经模糊的遮罩上，再补
/// 一次模糊只是重复采样，所以卡片里不再有第二层模糊。
void main() {
  test('深浅外观的磨砂底面只透出 2% 到 4% 的背景色', () {
    for (final theme in [zhixinForuiTheme, zhixinDarkForuiTheme]) {
      final colors = theme.colors;
      final sheet = ZhixinGlass.sheetDecoration(
        cardColor: colors.card,
        borderColor: colors.border,
        light: colors.brightness == Brightness.light,
        reduceTransparency: false,
      );
      final gradient = ZhixinGlass.frostedGradient(cardColor: colors.card);
      expect(sheet.gradient, gradient);
      expect(gradient.colors, [
        colors.card.withValues(alpha: 0.98),
        colors.card.withValues(alpha: 0.96),
      ]);
    }
  });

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

  test('遮罩模糊按四档复用现成的滤镜', () {
    expect(
      identical(
        ZhixinGlass.modalBarrierBlur(1),
        ZhixinGlass.modalBackdropFilter,
      ),
      isTrue,
      reason: '动画停稳时用的就是长按快捷菜单那一档模糊',
    );
    expect(
      identical(
        ZhixinGlass.modalBarrierBlur(0.3),
        ZhixinGlass.modalBarrierBlur(0.3),
      ),
      isTrue,
      reason: '同一档在两帧里取到同一个滤镜实例，不新建高斯核',
    );
    expect(
      identical(
        ZhixinGlass.modalBarrierBlur(0.5),
        ZhixinGlass.modalBackdropFilter,
      ),
      isFalse,
      reason: '进场途中停在四档里的前一档，不是整档',
    );
  });

  testWidgets('对话框遮罩整屏模糊，卡片内不再有第二层模糊', (tester) async {
    await tester.pumpWidget(host());

    await tester.tap(find.text('打开对话框'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));

    final dialog = find.byType(forui.FDialog);
    expect(
      find.descendant(of: dialog, matching: find.byType(BackdropFilter)),
      findsNothing,
      reason: '遮罩已经整屏模糊，卡片不再重复采样',
    );

    // 遮罩在对话框之外，按动画进度取四档里的模糊。
    final barrierFilters = tester
        .renderObjectList<RenderBackdropFilter>(find.byType(BackdropFilter))
        .toList();
    expect(barrierFilters, isNotEmpty, reason: '遮罩要把背后的页面推开一层');
    for (final filter in barrierFilters) {
      expect(
        filter.filterConfig.filter.toString(),
        contains('blur'),
        reason:
            '对话框的遮罩与长按菜单一致，应当做背景模糊：'
            '${filter.filterConfig.filter}',
      );
    }

    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('清空全部记录'), findsNothing);
  });

  testWidgets('减少透明度时遮罩只染色，卡片退回实色', (tester) async {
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
    final barrierFilters = tester
        .renderObjectList<RenderBackdropFilter>(find.byType(BackdropFilter))
        .toList();
    expect(barrierFilters, isNotEmpty, reason: '遮罩仍要把背景压暗');
    for (final filter in barrierFilters) {
      expect(
        filter.filterConfig.filter.toString().contains('blur'),
        isFalse,
        reason: '减少透明度时不做背景模糊：${filter.filterConfig.filter}',
      );
    }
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
