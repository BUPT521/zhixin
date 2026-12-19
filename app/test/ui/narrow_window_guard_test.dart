import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/narrow_window_guard.dart';

void main() {
  Future<void> pumpAt(
    WidgetTester tester,
    double width, {
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: const NarrowWindowGuard(child: Text('主界面内容')),
      ),
    );
  }

  testWidgets('极窄自由窗口只显示拉宽提示，不渲染会被挤压的主界面', (tester) async {
    await pumpAt(tester, 220);

    expect(find.text('窗口太窄'), findsOneWidget);
    expect(find.text('请拖宽窗口或切换到全屏后再使用知新。'), findsOneWidget);
    expect(find.byIcon(Icons.open_in_full_rounded), findsOneWidget);
    expect(find.text('主界面内容'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄窗提示跟随深色主题并使用可读的前景色', (tester) async {
    await pumpAt(tester, 220, brightness: Brightness.dark);

    final title = tester.widget<Text>(find.text('窗口太窄'));
    final background = tester.widget<ColoredBox>(find.byType(ColoredBox).last);
    final darkScheme = ThemeData(brightness: Brightness.dark).colorScheme;
    expect(background.color, darkScheme.surface);
    expect(title.style?.color, darkScheme.onSurface);
    expect(tester.takeException(), isNull);
  });

  testWidgets('达到最小可读宽度后恢复主界面', (tester) async {
    await pumpAt(tester, NarrowWindowGuard.minimumReadableWidth);

    expect(find.text('主界面内容'), findsOneWidget);
    expect(find.text('窗口太窄'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
