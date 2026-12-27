import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_toast.dart';

/// 短提示宿主对底部控制层的登记：登记方式变化时重新挂号，控制层换到另一个
/// 宿主时旧宿主不再占用避让高度；没有 MediaQuery 时宿主只把子树原样交出。
/// 宿主内部把避让高度写进 `FToaster` 外层 `SafeArea` 读到的底部内边距。
Set<double> _hostBottomPaddings(WidgetTester tester, int index) => tester
    .widgetList<MediaQuery>(
      find.descendant(
        of: find.byType(ZhixinToaster).at(index),
        matching: find.byType(MediaQuery),
      ),
    )
    .map((media) => media.data.padding.bottom)
    .toSet();

Widget _host({required Widget body, double keyboard = 0}) => MaterialApp(
  theme: zhixinTheme,
  locale: const Locale('zh', 'CN'),
  supportedLocales: const [Locale('zh', 'CN')],
  localizationsDelegates: const [
    ...GlobalMaterialLocalizations.delegates,
    forui.FLocalizations.delegate,
  ],
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      padding: EdgeInsets.zero,
      viewInsets: EdgeInsets.only(bottom: keyboard),
    ),
    child: forui.FTheme(
      data: zhixinForuiTheme,
      child: ZhixinToaster(child: child!),
    ),
  ),
  home: Scaffold(body: body),
);

void main() {
  testWidgets('没有 MediaQuery 时提示宿主只把子树原样交出', (tester) async {
    await tester.pumpWidget(
      forui.FTheme(
        data: zhixinForuiTheme,
        child: ZhixinToaster(child: const Text('页面内容')),
      ),
    );

    expect(find.text('页面内容'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('控制层的登记方式改成不随键盘上抬时重新挂号，避让高度跟着变', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late StateSetter setHost;
    var ridesAboveKeyboard = true;
    await tester.pumpWidget(
      _host(
        keyboard: 300,
        body: StatefulBuilder(
          builder: (context, setState) {
            setHost = setState;
            return Stack(
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: ZhixinToastClearance(
                    ridesAboveKeyboard: ridesAboveKeyboard,
                    child: const SizedBox(height: 120, width: double.infinity),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
    // 高度登记与避让高度发布都排在帧后，多推两帧让宿主算出底部内边距。
    await tester.pump();
    await tester.pump();

    final riding = _hostBottomPaddings(
      tester,
      0,
    ).reduce((a, b) => a > b ? a : b);
    expect(riding, 132 + 300 - 16, reason: '随键盘上抬：键盘 300 加上控制层 132');

    setHost(() => ridesAboveKeyboard = false);
    await tester.pump();
    await tester.pump();
    final resting = _hostBottomPaddings(
      tester,
      0,
    ).reduce((a, b) => a > b ? a : b);
    expect(resting, 300, reason: '不再随键盘上抬：取控制层高度与键盘让位两者较大的那个，再减掉固定底边距');
    expect(resting, lessThan(riding));
  });

  testWidgets('底栏与输入条同时登记时，按两者相对键盘的实际位置避让', (tester) async {
    const bars = Stack(
      children: [
        ZhixinToastClearance(
          child: SizedBox(height: 80, width: double.infinity),
        ),
        ZhixinToastClearance(
          ridesAboveKeyboard: true,
          extraClearanceAboveSafe: 8,
          child: SizedBox(height: 59, width: double.infinity),
        ),
        ZhixinToastClearance(
          active: false,
          ridesAboveKeyboard: true,
          child: SizedBox(height: 120, width: double.infinity),
        ),
      ],
    );
    Future<double> paddingAt(double keyboard) async {
      await tester.pumpWidget(_host(keyboard: keyboard, body: bars));
      await tester.pump();
      await tester.pump();
      return _hostBottomPaddings(tester, 0).reduce((a, b) => a > b ? a : b);
    }

    // 两处都在控件上方留 12 点，宿主另给 16 点固定底边距。
    expect(await paddingAt(0), 80 + 12 - 16);
    expect(await paddingAt(8), 80 + 12 - 16);
    expect(await paddingAt(283), 283 + 8 + 59 + 12 - 16);
    expect(await paddingAt(0), 80 + 12 - 16);
    expect(tester.takeException(), isNull);
  });

  testWidgets('控制层换到另一个宿主之后，旧宿主不再占用避让高度', (tester) async {
    final clearanceKey = GlobalKey();
    Widget clearance() => ZhixinToastClearance(
      key: clearanceKey,
      child: const SizedBox(height: 120, width: double.infinity),
    );

    Widget twoHosts({required bool inFirst}) => MaterialApp(
      theme: zhixinTheme,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(padding: EdgeInsets.zero),
        child: forui.FTheme(data: zhixinForuiTheme, child: child!),
      ),
      home: Scaffold(
        body: Column(
          children: [
            SizedBox(
              height: 200,
              child: ZhixinToaster(
                child: inFirst ? clearance() : const SizedBox.expand(),
              ),
            ),
            SizedBox(
              height: 200,
              child: ZhixinToaster(
                child: inFirst ? const SizedBox.expand() : clearance(),
              ),
            ),
          ],
        ),
      ),
    );

    await tester.pumpWidget(twoHosts(inFirst: true));
    await tester.pump();
    await tester.pump();
    expect(
      _hostBottomPaddings(tester, 0),
      contains(196),
      reason: '登记在第一个宿主上：让出这一块 200 高再加 12 的间隔，减掉固定底边距',
    );

    // 同一个控制层从第一个宿主挪到第二个：旧宿主把它摘掉，新的接上。
    await tester.pumpWidget(twoHosts(inFirst: false));
    await tester.pump();
    await tester.pump();
    expect(
      _hostBottomPaddings(tester, 0),
      isNot(contains(196)),
      reason: '旧宿主不再保留这份避让高度',
    );
    expect(_hostBottomPaddings(tester, 1), contains(196));
    expect(tester.takeException(), isNull);
  });
}
