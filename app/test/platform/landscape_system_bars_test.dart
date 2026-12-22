import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/platform/landscape_system_bars.dart';

/// 手机横屏收起顶部状态栏、回到竖屏与平板再放出来，以及横屏顶部补的 4 点安全区。
///
/// 系统栏本身由平台通道生效，这里记录发给 `SystemChrome` 的调用核对模式与保留
/// 的浮层；窗口尺寸与回到前台用测试视图与生命周期回调模拟。
void main() {
  test('窗口横向且短边小于 600 逻辑像素时才收起状态栏', () {
    expect(LandscapeSystemBars.shouldHide(const Size(800, 360)), isTrue);
    expect(LandscapeSystemBars.shouldHide(const Size(900, 599)), isTrue);
    expect(LandscapeSystemBars.shouldHide(const Size(600, 360)), isTrue);

    // 600 点是平板的门槛：正好 600 与更大的短边都不收。
    expect(LandscapeSystemBars.shouldHide(const Size(960, 600)), isFalse);
    expect(LandscapeSystemBars.shouldHide(const Size(1280, 800)), isFalse);
    expect(LandscapeSystemBars.shouldHide(const Size(1000, 900)), isFalse);

    // 竖屏与方窗口即使短边很小也保持全面屏。
    expect(LandscapeSystemBars.shouldHide(const Size(360, 800)), isFalse);
    expect(LandscapeSystemBars.shouldHide(const Size(500, 500)), isFalse);
    expect(LandscapeSystemBars.shouldHide(Size.zero), isFalse);
  });

  testWidgets('横屏短窗口在顶部补 4 点安全区，竖屏、平板与已有顶部安全区时不补', (tester) async {
    Future<MediaQueryData> pump(
      Size size, {
      EdgeInsets padding = EdgeInsets.zero,
      EdgeInsets viewPadding = EdgeInsets.zero,
    }) async {
      late MediaQueryData captured;
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(
            size: size,
            padding: padding,
            viewPadding: viewPadding,
          ),
          child: LandscapeTopInset(
            child: Builder(
              builder: (context) {
                captured = MediaQuery.of(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      return captured;
    }

    // 手机横屏且系统顶部安全区为零：补到 4 点，底部手势条那一段不动。
    final phone = await pump(
      const Size(800, 360),
      padding: const EdgeInsets.only(bottom: 21),
      viewPadding: const EdgeInsets.only(bottom: 21),
    );
    expect(phone.padding.top, LandscapeSystemBars.topInset);
    expect(phone.viewPadding.top, LandscapeSystemBars.topInset);
    expect(phone.padding.bottom, 21);
    expect(phone.viewPadding.bottom, 21);

    // 竖屏不收起状态栏，系统给多少就是多少。
    final portrait = await pump(
      const Size(360, 800),
      padding: const EdgeInsets.only(top: 24),
      viewPadding: const EdgeInsets.only(top: 24),
    );
    expect(portrait.padding.top, 24);
    expect(portrait.viewPadding.top, 24);

    // 平板横屏同样不收状态栏。
    final tablet = await pump(const Size(1280, 800));
    expect(tablet.padding.top, 0);

    // 刘海或状态栏仍在时保留系统给的顶部安全区，不覆盖成 4 点。
    final notched = await pump(
      const Size(800, 360),
      padding: const EdgeInsets.only(top: 24),
      viewPadding: const EdgeInsets.only(top: 24),
    );
    expect(notched.padding.top, 24);
    expect(notched.viewPadding.top, 24);
  });

  testWidgets('窗口尺寸与回到前台驱动系统栏切换，同一状态不重复发送', (tester) async {
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      // 手动模式与全面屏走两个不同的方法：前者只带回保留的浮层列表。
      switch (call.method) {
        case 'SystemChrome.setEnabledSystemUIOverlays':
          calls.add('manual|${(call.arguments as List).join(',')}');
        case 'SystemChrome.setEnabledSystemUIMode':
          calls.add('mode|${call.arguments}');
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 360);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const SizedBox.shrink());
    await LandscapeSystemBars.install();
    await tester.pump();

    // 首次安装按当前窗口立即生效：手机横屏只留底部浮层。
    expect(calls, ['manual|SystemUiOverlay.bottom']);

    // 转到平板横屏：状态栏放回来，恢复全面屏。
    tester.view.physicalSize = const Size(1280, 800);
    await tester.pump();
    expect(calls.last, 'mode|SystemUiMode.edgeToEdge');

    // 平板上再换一个尺寸：短边仍然达到 600，判定不变就不发请求。
    final beforeTabletResize = calls.length;
    tester.view.physicalSize = const Size(1200, 800);
    await tester.pump();
    expect(calls.length, beforeTabletResize);

    // 转回手机横屏：重新收起顶部。
    tester.view.physicalSize = const Size(800, 360);
    await tester.pump();
    expect(calls.last, 'manual|SystemUiOverlay.bottom');

    // 转回竖屏：放回状态栏。
    tester.view.physicalSize = const Size(360, 800);
    await tester.pump();
    expect(calls.last, 'mode|SystemUiMode.edgeToEdge');

    // 进入后台不改；回到前台补救一次，即使状态没变也重发一次。
    final beforeBackground = calls.length;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(calls.length, beforeBackground);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(calls.length, beforeBackground + 1);
    expect(calls.last, 'mode|SystemUiMode.edgeToEdge');

    // 窗口宽高为空时不发请求：算不出短边，保持上一次的系统栏状态。
    final beforeInvalid = calls.length;
    tester.view.physicalSize = Size.zero;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(calls.length, beforeInvalid, reason: '宽高为空时不应操作系统栏');

    tester.view.physicalSize = const Size(360, 800);
    await tester.pump();
    expect(calls.length, beforeInvalid, reason: '恢复竖屏尺寸仍与上次判定相同，不重发');
  });
}
