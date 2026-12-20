import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/platform/landscape_system_bars.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';
import 'package:zhixin/ui/design/zhixin_sheet.dart';

/// 手机横屏（三百来点高）的几处排法：收状态栏的判断、补回的顶部留白、
/// 对话框把按钮并到标题行、多段面板直接停在近全屏。
void main() {
  group('LandscapeSystemBars.shouldHide', () {
    test('手机横屏收起状态栏，竖屏与平板横屏不收', () {
      expect(LandscapeSystemBars.shouldHide(const Size(792, 363)), isTrue);
      expect(LandscapeSystemBars.shouldHide(const Size(363, 792)), isFalse);
      expect(LandscapeSystemBars.shouldHide(const Size(1280, 800)), isFalse);
      expect(LandscapeSystemBars.shouldHide(const Size(800, 1280)), isFalse);
    });
  });

  Future<void> setSize(WidgetTester tester, Size size) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
  }

  testWidgets('收起状态栏后顶部补一小段留白，竖屏照系统的值', (tester) async {
    double? top;
    Widget probe() => LandscapeTopInset(
      child: Builder(
        builder: (context) {
          top = MediaQuery.paddingOf(context).top;
          return const SizedBox.shrink();
        },
      ),
    );

    await setSize(tester, const Size(792, 363));
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(size: Size(792, 363)),
        child: probe(),
      ),
    );
    expect(top, LandscapeSystemBars.topInset);

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(363, 792),
          padding: EdgeInsets.only(top: 40),
          viewPadding: EdgeInsets.only(top: 40),
        ),
        child: probe(),
      ),
    );
    expect(top, 40);
  });

  Widget app(Future<void> Function(BuildContext) open) => forui.FTheme(
    data: zhixinForuiTheme,
    child: MaterialApp(
      theme: zhixinTheme,
      home: Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () => open(context),
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );

  testWidgets('矮而宽的窗口里对话框按钮与标题同一行', (tester) async {
    await setSize(tester, const Size(792, 363));
    await tester.pumpWidget(
      app(
        (context) => showZhixinAlert<void>(
          context: context,
          title: '导入材料',
          content: const Text('正文'),
          cancelLabel: '取消',
          actions: [confirmZhixinButton(context, label: '保存')],
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    final titleY = tester.getCenter(find.text('导入材料')).dy;
    final saveY = tester.getCenter(find.text('保存')).dy;
    expect((titleY - saveY).abs(), lessThan(12));
    expect(
      tester.getTopLeft(find.text('正文')).dy,
      greaterThan(tester.getBottomLeft(find.text('保存')).dy - 4),
    );
  });

  testWidgets('竖屏对话框按钮仍在正文下方', (tester) async {
    await setSize(tester, const Size(390, 844));
    await tester.pumpWidget(
      app(
        (context) => showZhixinAlert<void>(
          context: context,
          title: '导入材料',
          content: const Text('正文'),
          cancelLabel: '取消',
          actions: [confirmZhixinButton(context, label: '保存')],
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(find.text('保存')).dy,
      greaterThan(tester.getBottomLeft(find.text('正文')).dy),
    );
  });

  testWidgets('手机横屏里多段面板直接停在近全屏', (tester) async {
    await setSize(tester, const Size(792, 363));
    await tester.pumpWidget(
      app(
        (context) => showZhixinSheet<void>(
          context: context,
          title: '导入材料',
          detents: const [0.45, 0.7],
          builder: (context) => const SizedBox(height: 600),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    final sheet = tester.widget<DraggableScrollableSheet>(
      find.byType(DraggableScrollableSheet),
    );
    expect(sheet.initialChildSize, closeTo(0.92, 0.001));
    expect(sheet.maxChildSize, closeTo(0.92, 0.001));
  });
}
