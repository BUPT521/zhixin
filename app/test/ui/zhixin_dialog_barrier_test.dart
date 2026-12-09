import 'package:flutter/rendering.dart' show RenderBackdropFilter;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/theme.dart';
import 'package:zhixin/ui/zhixin_dialog.dart';

/// 对话框的遮罩：只压暗，不做背景模糊。
///
/// forui 默认的遮罩按动画进度每帧新建一个“整屏高斯模糊 + 染色”的滤镜，关闭的
/// 150 毫秒里逐帧重算，遮罩下面又常有自己做背板采样的玻璃，关闭时会掉帧。这里
/// 核对遮罩的滤镜是纯色滤镜，放大到浮层上也没有模糊。
void main() {
  testWidgets('对话框遮罩的滤镜不带模糊', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        home: forui.FTheme(
          data: zhixinForuiTheme,
          child: Scaffold(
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
        ),
      ),
    );

    await tester.tap(find.text('打开对话框'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));

    final backdrops = tester.renderObjectList<RenderBackdropFilter>(
      find.byType(BackdropFilter),
    );
    expect(backdrops, isNotEmpty, reason: '遮罩应当把背景压暗');
    for (final backdrop in backdrops) {
      expect(
        backdrop.filterConfig.filter.toString().contains('blur'),
        isFalse,
        reason: '对话框的遮罩不应做背景模糊：${backdrop.filterConfig.filter}',
      );
    }

    // 差值大于零说明遮罩确实盖住了背景，不是一层空滤镜。
    expect(backdrops.first.filterConfig.filter, isNotNull);

    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('清空全部记录'), findsNothing);
  });
}
