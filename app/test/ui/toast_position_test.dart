import 'dart:io';

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/ui/features/question_crop_page.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/design/zhixin_toast.dart';

/// 短提示的位置与停留时间：Forui 默认把触屏设备的提示放在顶部、统一停 5 秒，
/// 应用改成落在下方，并随底栏、输入胶囊或软键盘自动调整避让高度。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 按应用根的装法搭出页面，点一下按钮弹出一条提示。
  Future<void> pumpToast(
    WidgetTester tester, {
    TargetPlatform? platform,
    String message = '本周没有可顺延的搭子预约',
    bool action = false,
    String? displayed,
    VoidCallback? onAction,
    double width = 390,
    double textScale = 1,
    double bottomPadding = 0,
    double bottomViewInset = 0,
    Widget? bottomOverlay,
  }) async {
    tester.view.physicalSize = Size(width, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: platform == null
            ? zhixinTheme
            : zhixinTheme.copyWith(platform: platform),
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: const [
          ...GlobalMaterialLocalizations.delegates,
          forui.FLocalizations.delegate,
        ],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            padding: EdgeInsets.only(bottom: bottomPadding),
            viewInsets: EdgeInsets.only(bottom: bottomViewInset),
          ),
          child: forui.FTheme(
            data: zhixinForuiTheme,
            child: ZhixinToaster(child: child!),
          ),
        ),
        home: Scaffold(
          body: Stack(
            children: [
              Center(
                child: Builder(
                  builder: (context) => forui.FButton(
                    onPress: () {
                      if (action) {
                        showActionToast(
                          context,
                          message,
                          label: '撤销',
                          onPressed: onAction ?? () {},
                        );
                      } else {
                        showToast(context, message);
                      }
                    },
                    child: const Text('顺延'),
                  ),
                ),
              ),
              if (bottomOverlay != null)
                Positioned(left: 0, right: 0, bottom: 0, child: bottomOverlay),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.text('顺延'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(displayed ?? message), findsOneWidget);
  }

  int lineCount(WidgetTester tester, String text) {
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: find.text(text), matching: find.byType(RichText)),
    );
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: text.length),
    );
    return boxes.map((box) => box.top).toSet().length;
  }

  testWidgets('短提示合并多余换行，一行能读完时不折行', (tester) async {
    const displayed = '已保存 可在材料中查看';
    await pumpToast(
      tester,
      message: '  已保存\r\n  \n可在材料中查看  ',
      displayed: displayed,
    );
    expect(lineCount(tester, displayed), 1);
  });

  for (final action in [false, true]) {
    testWidgets('${action ? "带操作" : "普通"}提示去掉末尾句号，文件名和小数点不变', (tester) async {
      const displayed = '已导入 A.pdf，消耗 2.5 积分';
      await pumpToast(
        tester,
        action: action,
        message: action ? '$displayed。' : ' $displayed. ',
        displayed: displayed,
      );
      expect(tester.getSemantics(find.text(displayed)).label, displayed);
    });

    testWidgets('长说明不进入${action ? "带操作" : "普通"}提示，详情保留全文和操作', (tester) async {
      const message = '部分记录尚未同步，本机已有的改动仍然保留，请检查网络连接后重试。';
      var tapped = false;
      await pumpToast(
        tester,
        width: 320,
        textScale: 1.6,
        message: message,
        action: action,
        onAction: () => tapped = true,
      );
      expect(find.byType(forui.FToast), findsNothing);
      expect(find.text('操作详情'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      expect(find.text(message), findsOneWidget);
      await tester.tap(find.text(action ? '撤销' : '关闭'));
      await tester.pumpAndSettle();
      expect(tapped, action);
      expect(find.text(message), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('无底栏详情页短提示贴近底部安全区，有悬浮底栏时自动抬升避让', (tester) async {
    const height = 844.0;
    await pumpToast(tester, bottomPadding: 34);

    final detailToast = tester.getRect(find.byType(forui.FToast));
    expect(detailToast.center.dy, greaterThan(height / 2));
    expect(detailToast.bottom, lessThanOrEqualTo(height - 34));
    expect(detailToast.bottom, greaterThanOrEqualTo(height - 80));
    expect(detailToast.center.dx, closeTo(390 / 2, 1));

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    await pumpToast(
      tester,
      bottomPadding: 34,
      bottomOverlay: ZhixinBottomBar(
        index: 0,
        items: const [
          ZhixinBottomBarItem(icon: FLucideIcons.house, label: '现在'),
          ZhixinBottomBarItem(icon: FLucideIcons.history, label: '记录'),
          ZhixinBottomBarItem(icon: FLucideIcons.calendarClock, label: '安排'),
        ],
        onChange: (_) {},
      ),
    );

    final homeToast = tester.getRect(find.byType(forui.FToast));
    final barRect = tester.getRect(find.byType(ZhixinBottomBar));
    expect(
      homeToast.bottom,
      lessThanOrEqualTo(barRect.top + 0.5),
      reason: '首页提示必须避让悬浮底栏',
    );
  });

  testWidgets('短提示随底部输入条增高或软键盘弹出自动避让', (tester) async {
    const height = 844.0;
    final composerHeight = ValueNotifier<double>(56);
    addTearDown(composerHeight.dispose);

    await pumpToast(
      tester,
      bottomOverlay: ZhixinToastClearance(
        ridesAboveKeyboard: true,
        child: ValueListenableBuilder<double>(
          valueListenable: composerHeight,
          builder: (_, h, _) => SizedBox(height: h),
        ),
      ),
    );

    final initialToast = tester.getRect(find.byType(forui.FToast));
    expect(initialToast.bottom, lessThanOrEqualTo(height - 56));

    composerHeight.value = 140;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final raisedToast = tester.getRect(find.byType(forui.FToast));
    expect(
      raisedToast.bottom,
      lessThanOrEqualTo(height - 140),
      reason: '输入区拉高后提示同步上移',
    );

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    await pumpToast(
      tester,
      bottomViewInset: 260,
      bottomOverlay: const ZhixinToastClearance(
        ridesAboveKeyboard: true,
        child: SizedBox(height: 64),
      ),
    );
    final keyboardToast = tester.getRect(find.byType(forui.FToast));
    expect(
      keyboardToast.bottom,
      lessThanOrEqualTo(height - 260 - 64),
      reason: '贴键盘输入区打开键盘时要同时让出键盘和输入区高度',
    );
  });

  testWidgets('键盘 viewInsets 变化只重排短提示，不重建页面与 FToaster', (tester) async {
    const screenHeight = 844.0;
    tester.view.physicalSize = const Size(390, screenHeight);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);

    var pageBuilds = 0;
    var rootBuilds = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: const [
          ...GlobalMaterialLocalizations.delegates,
          forui.FLocalizations.delegate,
        ],
        builder: (context, child) => forui.FTheme(
          data: zhixinForuiTheme,
          child: ZhixinToaster(
            child: _BuildCounter(onBuild: () => rootBuilds++, child: child!),
          ),
        ),
        home: _BuildCounter(
          onBuild: () => pageBuilds++,
          child: Center(
            child: Builder(
              builder: (context) => forui.FButton(
                onPress: () => showToast(context, '键盘上方的短提示'),
                child: const Text('顺延'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('顺延'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('键盘上方的短提示'), findsOneWidget);

    final restingToast = tester.getRect(find.byType(forui.FToast));
    expect(restingToast.bottom, closeTo(screenHeight - 16, 0.5));
    final pageBuildsAtRest = pageBuilds;
    final rootBuildsAtRest = rootBuilds;

    // 键盘分 10 步抬起，每步只换 viewInsets，如同系统键盘的动画帧。根部提示的
    // 避让走 `FToaster` 内部的 `SafeArea`，提示层只重排，`ZhixinToaster` 与
    // `FToaster` 都不该重建。
    final rebuiltToasters = <Element>[];
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is ZhixinToaster || element.widget is forui.FToaster) {
        rebuiltToasters.add(element);
      }
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    for (var step = 1; step <= 10; step++) {
      final keyboard = 26.0 * step;
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await tester.pump();
      expect(
        tester.getRect(find.byType(forui.FToast)).bottom,
        closeTo(screenHeight - keyboard - 16, 0.5),
        reason: '第 $step 步键盘高度变化后提示仍按原公式上移',
      );
    }

    // 提示底边按原公式贴在键盘上方：屏幕底 - 键盘高 - 基础间距 16。
    final raisedToast = tester.getRect(find.byType(forui.FToast));
    expect(raisedToast.bottom, closeTo(screenHeight - 260 - 16, 0.5));
    expect(raisedToast.bottom, lessThan(restingToast.bottom));

    // 页面仍然拿到根部数据：键盘高度照常可见，提示避让用的底部内边距不下传。
    final pageContext = tester.element(find.text('顺延'));
    expect(MediaQuery.paddingOf(pageContext).bottom, 0);
    expect(MediaQuery.viewInsetsOf(pageContext).bottom, 260);
    expect(
      rebuiltToasters,
      isEmpty,
      reason: '键盘高度变化只让提示层重排，不重建 ZhixinToaster 与 FToaster',
    );
    expect(pageBuilds, pageBuildsAtRest, reason: '键盘高度变化只让短提示自身重新定位，页面子树不重建');
    expect(
      rootBuilds,
      rootBuildsAtRest,
      reason: '键盘高度变化不连带重建 ZhixinToaster 的根子节点',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('带操作的短提示与纯文字的一样高', (tester) async {
    await pumpToast(tester);
    final text = tester.getRect(find.byType(forui.FToast));

    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 400));

    await pumpToast(tester, action: true, message: '已删除事项');
    final action = tester.getRect(find.byType(forui.FToast));

    expect(action.height, closeTo(text.height, 0.5), reason: '两条提示要一样高');
  });

  testWidgets('手机上的短提示 3 秒收起', (tester) async {
    await pumpToast(tester);

    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(forui.FToast), findsOneWidget, reason: '2 秒时还在');

    // 收起本身有 300 毫秒的退场动画，多推一帧再判断。
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(forui.FToast), findsNothing);
  });

  testWidgets('桌面上的短提示仍是 5 秒', (tester) async {
    await pumpToast(tester, platform: TargetPlatform.windows);

    await tester.pump(const Duration(milliseconds: 3500));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(forui.FToast), findsOneWidget, reason: '桌面在 3.5 秒时还留着');

    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(forui.FToast), findsNothing);
  });

  testWidgets('QuestionCropPage 底部操作区登记 ZhixinToastClearance 时短提示自动避让', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final dir = Directory.systemTemp.createTempSync('crop_toast_clear_');
    addTearDown(() async {
      try {
        if (dir.existsSync()) await dir.delete(recursive: true);
      } on FileSystemException {
        // Windows 偶发占用交由系统清理。
      }
    });
    final file = File(p.join(dir.path, 'q.jpg'))
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 24, height: 24)));

    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: zhixinTheme,
          localizationsDelegates: const [
            ...GlobalMaterialLocalizations.delegates,
            forui.FLocalizations.delegate,
          ],
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(padding: const EdgeInsets.only(top: 44, bottom: 34)),
            child: forui.FTheme(
              data: zhixinForuiTheme,
              child: ZhixinToaster(child: child!),
            ),
          ),
          home: QuestionCropPage(sourcePath: file.path, outputDir: dir.path),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();

    final footerContext = tester.element(
      find.byKey(const ValueKey('question-crop-footer')),
    );
    showToast(footerContext, '裁剪失败，请重试');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    final toastRect = tester.getRect(find.byType(forui.FToast));
    final footerRect = tester.getRect(
      find.byKey(const ValueKey('question-crop-footer')),
    );
    expect(toastRect.bottom, lessThanOrEqualTo(footerRect.top + 0.5));
  });

  testWidgets(
    'SchedulerPhase.idle 首帧挂载 ZhixinToastClearance 时不在构建期同步触发 setState',
    (tester) async {
      tester.binding.attachRootWidget(
        tester.binding.wrapWithDefaultView(
          MaterialApp(
            theme: zhixinTheme,
            localizationsDelegates: const [
              ...GlobalMaterialLocalizations.delegates,
              forui.FLocalizations.delegate,
            ],
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('zh', 'CN')],
            builder: (context, child) => forui.FTheme(
              data: zhixinForuiTheme,
              child: ZhixinToaster(child: child!),
            ),
            home: const Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: ZhixinToastClearance(
                  child: SizedBox(height: 56, width: 120),
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
}

/// 构建计数：包在要被观察的子树外面，每重建一次就记一次。
class _BuildCounter extends StatelessWidget {
  const _BuildCounter({required this.onBuild, required this.child});

  final VoidCallback onBuild;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    onBuild();
    return child;
  }
}
