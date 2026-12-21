import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart'
    show
        CupertinoActionSheet,
        CupertinoButton,
        CupertinoDatePicker,
        CupertinoSwitch;
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/rendering.dart' show SemanticsAction;
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/startup_failure_page.dart';
import 'package:zhixin/ui/design/accent_picker.dart';
import 'package:zhixin/ui/design/date_time_dialogs.dart';
import 'package:zhixin/ui/features/discussion_composer.dart';
import 'package:zhixin/ui/features/discussion_header.dart';
import 'package:zhixin/ui/design/haptics.dart';
import 'package:zhixin/ui/shared/image_preview.dart';
import 'package:zhixin/ui/features/question_crop_page.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';
import 'package:zhixin/ui/design/zhixin_composer.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';
import 'package:zhixin/ui/design/zhixin_glass.dart';
import 'package:zhixin/ui/design/zhixin_header.dart';
import 'package:zhixin/ui/design/zhixin_list_actions.dart';
import 'package:zhixin/ui/design/zhixin_menu.dart';
import 'package:zhixin/ui/design/zhixin_select.dart';
import 'package:zhixin/ui/design/zhixin_sheet.dart';
import 'package:zhixin/ui/design/zhixin_switch.dart';
import 'package:zhixin/ui/design/zhixin_toast.dart';

Widget _wrap(
  Widget child, {
  bool reduceMotion = false,
  bool highContrast = false,
}) => MaterialApp(
  theme: zhixinTheme,
  builder: (context, home) => MediaQuery(
    data: MediaQuery.of(context)
        .copyWith(disableAnimations: reduceMotion, highContrast: highContrast),
    child: forui.FTheme(data: zhixinForuiTheme, child: home!),
  ),
  home: Scaffold(body: child),
);

void main() {
  test('弹簧物理曲线起点为 0、终点收敛到 1、零过冲且全程平滑分布', () {
    const motion = ZhixinMotion();
    for (final curve in [motion.springSnappy, motion.springGentle]) {
      expect(curve.transform(0.0), closeTo(0.0, 1e-6));
      expect(curve.transform(1.0), closeTo(1.0, 1e-6));
      expect(curve.transform(0.5), greaterThan(0.5));
      // 时间尺度归一化后，前 25% 进度不会瞬间冲顶导致后半程空转。
      expect(curve.transform(0.25), lessThan(0.85));

      var prev = 0.0;
      for (var i = 1; i <= 100; i++) {
        final v = curve.transform(i / 100);
        expect(v, greaterThanOrEqualTo(prev));
        expect(v, lessThanOrEqualTo(1.0));
        prev = v;
      }
    }
    for (final curve in [motion.slide, motion.release]) {
      expect(curve.transform(0.0), closeTo(0.0, 1e-6));
      expect(curve.transform(1.0), closeTo(1.0, 1e-6));
    }
  });

  test('ZhixinHaptics 在各平台调用均安全不抛异常', () {
    ZhixinHaptics.selection();
    ZhixinHaptics.light();
    ZhixinHaptics.medium();
    ZhixinHaptics.warning();
  });

  testWidgets('ZhixinSheet 默认使用毛玻璃容器，减少动态效果时退回实色', (tester) async {
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showZhixinSheet<void>(
              context: context,
              title: '测试面板',
              builder: (_) => const Text('面板正文'),
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(find.text('测试面板'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsOneWidget);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showZhixinSheet<void>(
              context: context,
              title: '无动效面板',
              builder: (_) => const Text('面板正文'),
            ),
            child: const Text('打开'),
          ),
        ),
        reduceMotion: true,
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(find.text('无动效面板'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('iOS 破坏性确认走 CupertinoActionSheet，Android 走 FDialog', (
    tester,
  ) async {
    bool? confirmed;

    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                confirmed = await confirmZhixin(
                  context: context,
                  title: '清空记录',
                  content: const Text('清空后无法撤销'),
                  confirmLabel: '清空',
                  destructive: true,
                );
              },
              child: const Text('触发'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('触发'));
      await tester.pumpAndSettle();

      expect(find.byType(CupertinoActionSheet), findsOneWidget);
      await tester.tap(find.text('清空'));
      await tester.pumpAndSettle();
      expect(confirmed, isTrue);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }

    confirmed = null;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                confirmed = await confirmZhixin(
                  context: context,
                  title: '清空记录',
                  content: const Text('清空后无法撤销'),
                  confirmLabel: '清空',
                  destructive: true,
                );
              },
              child: const Text('触发'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('触发'));
      await tester.pumpAndSettle();

      expect(find.byType(CupertinoActionSheet), findsNothing);
      expect(find.byType(forui.FDialog), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(confirmed, isFalse);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('iOS 日期与时间选择器使用 CupertinoDatePicker 滚轮面板', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    DateTime? pickedDate;
    TimeOfDay? pickedTime;
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: zhixinTheme,
          localizationsDelegates: const [
            ...GlobalMaterialLocalizations.delegates,
          ],
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          builder: (context, home) =>
              forui.FTheme(data: zhixinForuiTheme, child: home!),
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  TextButton(
                    onPressed: () async {
                      pickedDate = await showZhixinDatePicker(
                        context: context,
                        initialDate: DateTime(2026, 11, 1),
                        firstDate: DateTime(2026, 11, 12),
                        lastDate: DateTime(2026, 11, 30),
                      );
                    },
                    child: const Text('选日期'),
                  ),
                  TextButton(
                    onPressed: () async {
                      pickedTime = await showZhixinTimePicker(
                        context: context,
                        initialTime: const TimeOfDay(hour: 19, minute: 30),
                        helpText: '开始时间',
                      );
                    },
                    child: const Text('选时间'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('选日期'));
      await tester.pumpAndSettle();
      expect(find.byType(CupertinoDatePicker), findsOneWidget);
      expect(find.byType(CupertinoButton), findsNWidgets(2));
      expect(
        find.descendant(
          of: find.byType(ZhixinSheet),
          matching: find.byType(TextButton),
        ),
        findsNothing,
      );
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(pickedDate, DateTime(2026, 11, 12));

      await tester.tap(find.text('选时间'));
      await tester.pumpAndSettle();
      expect(find.byType(CupertinoDatePicker), findsOneWidget);
      expect(find.text('开始时间'), findsOneWidget);
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(pickedTime, const TimeOfDay(hour: 19, minute: 30));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('ZhixinSheet 支持多段高度 detents，打开时底层页面不缩放', (tester) async {
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showZhixinSheet<void>(
              context: context,
              title: '多段面板',
              detents: const [0.5, 0.9],
              builder: (_) => const SizedBox(height: 600, child: Text('长内容')),
            ),
            child: const Text('打开多段'),
          ),
        ),
      ),
    );

    final pageRect = tester.getRect(find.text('打开多段'));

    await tester.tap(find.text('打开多段'));
    await tester.pumpAndSettle();

    expect(find.byType(DraggableScrollableSheet), findsOneWidget);
    expect(find.text('多段面板'), findsOneWidget);
    // 底层页面原地不动：没有缩放、没有圆角裁切。
    expect(tester.getRect(find.text('打开多段')), pageRect);

    // 从顶部拖拽条向下拖过最低档时面板跟着下沉；未过阈值松手弹簧归位。
    final handleDrag = await tester.startGesture(
      tester.getRect(find.byType(ZhixinSheet)).topCenter + const Offset(0, 12),
    );
    await handleDrag.moveBy(const Offset(0, 24));
    await handleDrag.moveBy(const Offset(0, 24));
    await tester.pump();
    expect(tester.getRect(find.byType(ZhixinSheet)).top, greaterThan(0));
    await handleDrag.up();
    await tester.pumpAndSettle();
    expect(find.text('多段面板'), findsOneWidget);
    expect(tester.getRect(find.text('打开多段')), pageRect);

    // 点遮罩关闭，底层页面始终停在原位。
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('多段面板'), findsNothing);
    expect(tester.getRect(find.text('打开多段')), pageRect);
  });

  testWidgets('TabScaffold 滚动后顶栏浮现渐变羽化且动作保持独立液态玻璃按钮', (tester) async {
    await tester.pumpWidget(
      _wrap(
        TabScaffold(
          header: ZhixinHeader(
            nested: false,
            title: const Text('现在'),
            actions: [
              ZhixinHeaderAction(
                icon: FLucideIcons.search,
                tooltip: '搜索',
                onPressed: () {},
              ),
            ],
          ),
          child: ListView.builder(
            itemCount: 40,
            itemBuilder: (_, i) => SizedBox(height: 60, child: Text('第 $i 项')),
          ),
        ),
      ),
    );

    final feather = find.byKey(const ValueKey('zhixin-header-feather'));
    expect(feather, findsNothing);
    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(
      tester.widget<BackdropFilter>(find.byType(BackdropFilter)).filter,
      // 动作胶囊的实际高度是 kHeaderActionHeight，毛玻璃按这个短边取（ADR-0107）。
      same(ZhixinGlass.filterFor(light: true, shortSide: kHeaderActionHeight)),
    );

    await tester.drag(find.byType(ListView), const Offset(0, -120));
    await tester.pumpAndSettle();

    expect(feather, findsOneWidget);
    // 滚动后只叠加无发丝线的轻量顶部渐变羽化，不再新增全宽毛玻璃横带。
    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets('ZhixinInteractiveRow 支持长按预览菜单与行内滑动快捷动作', (tester) async {
    var swipedLeading = false;
    var menuSelected = false;

    await tester.pumpWidget(
      _wrap(
        ListView(
          children: [
            ZhixinInteractiveRow(
              rowKey: const ValueKey('row-1'),
              previewTitle: '测试条目',
              previewSubtitle: '副标题预览',
              leadingSwipe: ZhixinSwipeAction(
                label: '完成',
                icon: FLucideIcons.circleCheck,
                onTriggered: () => swipedLeading = true,
              ),
              contextActions: [
                ZhixinContextAction(
                  label: '编辑条目',
                  icon: FLucideIcons.pencil,
                  onSelected: () => menuSelected = true,
                ),
              ],
              child: const ListTile(title: Text('测试条目')),
            ),
          ],
        ),
      ),
    );

    await tester.drag(find.text('测试条目'), const Offset(320, 0));
    await tester.pumpAndSettle();
    expect(swipedLeading, isTrue);

    // 越过 22% 阈值继续向右拖时施加橡皮筋阻尼，不会 1:1 把整行拖出屏幕。
    final longSwipe = await tester.startGesture(
      tester.getCenter(find.text('测试条目')),
    );
    await longSwipe.moveBy(const Offset(30, 0));
    await longSwipe.moveBy(const Offset(470, 0));
    await tester.pump();
    final dampedDx = tester.getTopLeft(find.text('测试条目')).dx;
    expect(dampedDx, greaterThan(170));
    expect(dampedDx, lessThan(260));
    await longSwipe.up();
    await tester.pumpAndSettle();

    // 长按不再有蓄力微缩：按住期间行保持原尺寸，松手之后才弹出预览菜单。
    final holdRect = tester.getRect(find.text('测试条目'));
    final hold = await tester.startGesture(tester.getCenter(find.text('测试条目')));
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pump(const Duration(milliseconds: 140));
    expect(
      find.descendant(
        of: find.byType(ZhixinInteractiveRow),
        matching: find.byType(AnimatedScale),
      ),
      findsNothing,
    );
    expect(tester.getRect(find.text('测试条目')), holdRect);
    await hold.up();
    await tester.pumpAndSettle();

    await tester.longPress(find.text('测试条目'));
    await tester.pumpAndSettle();
    expect(find.text('副标题预览'), findsOneWidget);
    expect(find.text('编辑条目'), findsOneWidget);

    await tester.tap(find.text('编辑条目'));
    await tester.pumpAndSettle();
    expect(menuSelected, isTrue);
  });

  testWidgets('ZhixinHero 默认启用 Hero，减少动态效果时直达终态不包 Hero', (tester) async {
    await tester.pumpWidget(
      _wrap(
        ZhixinHero(
          tag: ZhixinHeroTags.materialTitle('m1'),
          child: const Text('材料标题'),
        ),
      ),
    );
    expect(find.byType(Hero), findsOneWidget);
    final hero = tester.widget<Hero>(find.byType(Hero));
    expect(hero.transitionOnUserGestures, isTrue);

    await tester.pumpWidget(
      _wrap(
        ZhixinHero(
          tag: ZhixinHeroTags.materialTitle('m1'),
          child: const Text('材料标题'),
        ),
        reduceMotion: true,
      ),
    );
    expect(find.byType(Hero), findsNothing);
    expect(find.text('材料标题'), findsOneWidget);
  });

  testWidgets('高对比度（降低透明度）时 ZhixinSheet 退回实色容器', (tester) async {
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showZhixinSheet<void>(
              context: context,
              title: '高对比度面板',
              builder: (_) => const Text('面板正文'),
            ),
            child: const Text('打开'),
          ),
        ),
        highContrast: true,
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(find.text('高对比度面板'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('主栏顶栏滚动收成紧凑栏，子滚动不触发且支持重置', (tester) async {
    await tester.pumpWidget(
      _wrap(
        TabScaffold(
          header: const ZhixinHeader(nested: false, title: Text('现在')),
          child: Builder(
            builder: (innerContext) => ListView.builder(
              itemCount: 40,
              itemBuilder: (_, i) => i == 0
                  ? const SizedBox(
                      height: 80,
                      child: SingleChildScrollView(
                        child: SizedBox(
                          height: 240,
                          child: Align(
                            alignment: Alignment.topCenter,
                            child: Text('内部输入区'),
                          ),
                        ),
                      ),
                    )
                  : GestureDetector(
                      onTap: () => ZhixinHeaderScrollScope.reset(innerContext),
                      child: SizedBox(height: 60, child: Text('第 $i 项')),
                    ),
            ),
          ),
        ),
      ),
    );

    final feather = find.byKey(const ValueKey('zhixin-header-feather'));

    // 内部嵌套滚动不应驱动顶栏渐变羽化。
    await tester.drag(find.text('内部输入区'), const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(feather, findsNothing);
    expect(find.byType(BackdropFilter), findsNothing);

    final initialLeft = tester.getTopLeft(find.text('现在')).dx;

    // 主列表滚动后顶栏收起，标题居中并浮现渐变羽化，不画全宽毛玻璃。
    await tester.drag(find.byType(ListView), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(feather, findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
    final collapsedCenter = tester.getCenter(find.text('现在')).dx;
    expect(collapsedCenter, greaterThan(initialLeft));

    // 重置后恢复顶部展开状态。
    await tester.tap(find.text('第 5 项'));
    await tester.pumpAndSettle();
    expect(feather, findsNothing);

    // 同步到非零滚动偏移时平滑进入收起态。
    final targetContext = tester.element(find.text('第 5 项'));
    ZhixinHeaderScrollScope.sync(targetContext, 80.0);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(feather, findsOneWidget);
  });

  testWidgets('showImagePreview 使用 PageRoute 承载 Hero 大图预览', (tester) async {
    final dir = Directory.systemTemp.createTempSync('zhixin-preview-hero-');
    addTearDown(() {
      PaintingBinding.instance.imageCache.clear();
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 偶发异步图片解码未释放句柄时跳过临时目录清理。
      }
    });
    final file = File(p.join(dir.path, 'shot.png'))
      ..writeAsBytesSync(const [
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
        0x00,
        0x00,
        0x00,
        0x0D,
        0x49,
        0x48,
        0x44,
        0x52,
        0x00,
        0x00,
        0x00,
        0x01,
        0x00,
        0x00,
        0x00,
        0x01,
        0x08,
        0x06,
        0x00,
        0x00,
        0x00,
        0x1F,
        0x15,
        0xC4,
        0x89,
        0x00,
        0x00,
        0x00,
        0x0A,
        0x49,
        0x44,
        0x41,
        0x54,
        0x78,
        0x9C,
        0x63,
        0x00,
        0x01,
        0x00,
        0x00,
        0x05,
        0x00,
        0x01,
        0x0D,
        0x0A,
        0x2D,
        0xB4,
        0x00,
        0x00,
        0x00,
        0x00,
        0x49,
        0x45,
        0x4E,
        0x44,
        0xAE,
        0x42,
        0x60,
        0x82,
      ]);

    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showImagePreview(context, file.path),
            child: ZhixinHero(
              tag: ZhixinHeroTags.image(file.path),
              child: const SizedBox(width: 40, height: 40),
            ),
          ),
        ),
      ),
    );

    final hostContext = tester.element(find.byType(TextButton));
    await tester.runAsync(() async {
      final media = MediaQuery.of(hostContext);
      final decodeWidth = (media.size.width * media.devicePixelRatio * 2)
          .round();
      await precacheImage(
        ResizeImage(FileImage(file), width: decodeWidth),
        hostContext,
      );
      await tester.tap(find.byType(TextButton));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();

    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(InteractiveViewer),
        matching: find.byType(Hero),
      ),
      findsOneWidget,
    );

    // 双击图片平滑放大到 2.5 倍，再次双击平滑还原到 1.0 倍。
    final viewer = find.byType(InteractiveViewer);
    final imageFinder = find.descendant(
      of: viewer,
      matching: find.byType(Hero),
    );
    expect(tester.getSize(imageFinder).width, greaterThan(0));
    final imageCenter = tester.getCenter(imageFinder);
    await tester.tapAt(imageCenter);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(imageCenter);
    await tester.pumpAndSettle();
    final zoomedScale = tester
        .widget<InteractiveViewer>(viewer)
        .transformationController!
        .value
        .getMaxScaleOnAxis();
    expect(zoomedScale, closeTo(2.5, 0.05));

    await tester.tapAt(imageCenter);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(imageCenter);
    await tester.pumpAndSettle();
    final resetScale = tester
        .widget<InteractiveViewer>(viewer)
        .transformationController!
        .value
        .getMaxScaleOnAxis();
    expect(resetScale, closeTo(1.0, 0.05));

    // 未放大时轻拖未过阈值松手回弹，不关闭预览。
    await tester.timedDrag(
      viewer,
      const Offset(0, 40),
      const Duration(milliseconds: 400),
    );
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);

    // 向下拖过阈值松手关闭大图预览。
    await tester.drag(viewer, const Offset(0, 180));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);

    // 再次打开后单击黑色留白立即开始退出（不等 300ms 双击延迟）。
    await tester.runAsync(() async {
      await tester.tap(find.byType(TextButton));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pump();
    expect(find.byType(InteractiveViewer), findsNothing);
  });

  testWidgets('ScrollToTopScope 仅回顶当前可见栏，不干扰非当前栏位置', (tester) async {
    final controller = ScrollToTopController();
    var tabIndex = 0;
    late StateSetter setHostState;
    await tester.pumpWidget(
      _wrap(
        ScrollToTopScope(
          controller: controller,
          child: StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return TabSlideStack(
                index: tabIndex,
                children: [
                  TabScaffold(
                    header: const ZhixinHeader(
                      nested: false,
                      title: Text('第一栏'),
                    ),
                    child: ListView.builder(
                      key: const ValueKey('scroll-top-tab-0'),
                      itemCount: 40,
                      itemBuilder: (_, i) =>
                          SizedBox(height: 60, child: Text('甲 $i')),
                    ),
                  ),
                  TabScaffold(
                    header: const ZhixinHeader(
                      nested: false,
                      title: Text('第二栏'),
                    ),
                    child: ListView.builder(
                      key: const ValueKey('scroll-top-tab-1'),
                      itemCount: 40,
                      itemBuilder: (_, i) =>
                          SizedBox(height: 60, child: Text('乙 $i')),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );

    final list0 = find.byKey(const ValueKey('scroll-top-tab-0'));
    await tester.drag(list0, const Offset(0, -300));
    await tester.pumpAndSettle();
    final offset0 = tester
        .state<ScrollableState>(
          find.descendant(of: list0, matching: find.byType(Scrollable)),
        )
        .position
        .pixels;
    expect(offset0, greaterThan(0));

    setHostState(() => tabIndex = 1);
    await tester.pumpAndSettle();

    final list1 = find.byKey(const ValueKey('scroll-top-tab-1'));
    await tester.drag(list1, const Offset(0, -300));
    await tester.pumpAndSettle();

    // 触发当前栏回顶：第二栏回顶且返回 true，再次触发已在顶部返回 false。
    expect(controller.scrollActiveToTop(), isTrue);
    await tester.pumpAndSettle();
    expect(
      tester
          .state<ScrollableState>(
            find.descendant(of: list1, matching: find.byType(Scrollable)),
          )
          .position
          .pixels,
      0.0,
    );
    expect(controller.scrollActiveToTop(), isFalse);

    // 切回第一栏时滚动位置保持不变。
    setHostState(() => tabIndex = 0);
    await tester.pumpAndSettle();
    expect(
      tester
          .state<ScrollableState>(
            find.descendant(of: list0, matching: find.byType(Scrollable)),
          )
          .position
          .pixels,
      offset0,
    );
  });

  testWidgets('ZhixinHeader 滚动区间复用固定模糊核，跨阈值不重挂标题子树', (tester) async {
    await tester.pumpWidget(
      _wrap(
        TabScaffold(
          header: ZhixinHeader(
            nested: false,
            title: const Text('现在'),
            actions: [
              ZhixinHeaderAction(
                icon: FLucideIcons.search,
                tooltip: '搜索',
                onPressed: () {},
              ),
              ZhixinHeaderAction(
                icon: FLucideIcons.settings,
                tooltip: '设置',
                onPressed: () {},
              ),
            ],
          ),
          child: ListView.builder(
            itemCount: 40,
            itemBuilder: (_, i) => SizedBox(height: 60, child: Text('第 $i 项')),
          ),
        ),
      ),
    );

    final headerElementBefore = tester.element(
      find.byKey(const ValueKey('zhixin-header-content')),
    );
    await tester.drag(find.byType(ListView), const Offset(0, -15));
    await tester.pump();
    final headerElementMid = tester.element(
      find.byKey(const ValueKey('zhixin-header-content')),
    );
    expect(headerElementMid, same(headerElementBefore));
    expect(find.byKey(const ValueKey('zhixin-header-feather')), findsOneWidget);
    final filterMid = tester
        .widget<BackdropFilter>(find.byType(BackdropFilter))
        .filter;
    expect(
      filterMid,
      same(ZhixinGlass.filterFor(light: true, shortSide: kHeaderActionHeight)),
    );

    await tester.drag(find.byType(ListView), const Offset(0, -60));
    await tester.pumpAndSettle();
    final headerElementEnd = tester.element(
      find.byKey(const ValueKey('zhixin-header-content')),
    );
    expect(headerElementEnd, same(headerElementBefore));
    final filterEnd = tester
        .widget<BackdropFilter>(find.byType(BackdropFilter))
        .filter;
    expect(filterEnd, same(filterMid));
  });

  testWidgets('ZhixinHeader 滚动折叠期间不重建二级页顶栏与主栏动作胶囊', (tester) async {
    var nestedBuilds = 0;
    await tester.pumpWidget(
      _wrap(
        DetailScaffold(
          header: ZhixinHeader(
            showBack: true,
            title: Builder(
              builder: (_) {
                nestedBuilds++;
                return const Text('详情');
              },
            ),
          ),
          child: ListView.builder(
            itemCount: 30,
            itemBuilder: (_, i) => SizedBox(height: 60, child: Text('详情项 $i')),
          ),
        ),
      ),
    );
    expect(nestedBuilds, 1);
    await tester.drag(find.byType(ListView), const Offset(0, -10));
    await tester.pump();
    await tester.drag(find.byType(ListView), const Offset(0, -25));
    await tester.pumpAndSettle();
    expect(nestedBuilds, 1);

    var rootActionBuilds = 0;
    await tester.pumpWidget(
      _wrap(
        TabScaffold(
          header: ZhixinHeader(
            nested: false,
            title: const Text('现在'),
            actions: [
              ZhixinHeaderButton(
                label: '筛选',
                prefix: Builder(
                  builder: (_) {
                    rootActionBuilds++;
                    return const Icon(FLucideIcons.search, size: 15);
                  },
                ),
                onPressed: () {},
              ),
            ],
          ),
          child: ListView.builder(
            itemCount: 30,
            itemBuilder: (_, i) => SizedBox(height: 60, child: Text('主栏项 $i')),
          ),
        ),
      ),
    );
    expect(rootActionBuilds, 1);
    await tester.drag(find.byType(ListView), const Offset(0, -10));
    await tester.pump();
    await tester.drag(find.byType(ListView), const Offset(0, -25));
    await tester.pumpAndSettle();
    expect(rootActionBuilds, 1);
  });

  testWidgets('TabSlideStack 各栏独立持有 PrimaryScrollController 且仅当前栏响应状态栏回顶', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    var tabIndex = 0;
    late StateSetter setHostState;
    try {
      await tester.pumpWidget(
        _wrap(
          StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return TabSlideStack(
                index: tabIndex,
                children: [
                  TabScaffold(
                    header: const ZhixinHeader(
                      nested: false,
                      title: Text('第一栏'),
                    ),
                    child: ListView.builder(
                      key: const ValueKey('tab-0-list'),
                      itemCount: 40,
                      itemBuilder: (_, i) =>
                          SizedBox(height: 60, child: Text('栏一第 $i 项')),
                    ),
                  ),
                  TabScaffold(
                    header: const ZhixinHeader(
                      nested: false,
                      title: Text('第二栏'),
                    ),
                    child: ListView.builder(
                      key: const ValueKey('tab-1-list'),
                      itemCount: 40,
                      itemBuilder: (_, i) =>
                          SizedBox(height: 60, child: Text('栏二第 $i 项')),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );

      final list0 = find.byKey(const ValueKey('tab-0-list'));
      await tester.drag(list0, const Offset(0, -300));
      await tester.pumpAndSettle();
      final offset0BeforeSwitch = tester
          .state<ScrollableState>(
            find.descendant(of: list0, matching: find.byType(Scrollable)),
          )
          .position
          .pixels;
      expect(offset0BeforeSwitch, greaterThan(0));

      setHostState(() => tabIndex = 1);
      await tester.pumpAndSettle();

      final list1 = find.byKey(const ValueKey('tab-1-list'));
      await tester.drag(list1, const Offset(0, -300));
      await tester.pumpAndSettle();
      final offset1BeforeTap = tester
          .state<ScrollableState>(
            find.descendant(of: list1, matching: find.byType(Scrollable)),
          )
          .position
          .pixels;
      expect(offset1BeforeTap, greaterThan(0));

      // 模拟 iOS 点击状态栏：仅当前可见的第二栏滚回顶部，非当前栏第一栏保持原位。
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.statusBar.name,
        SystemChannels.statusBar.codec.encodeMethodCall(
          const MethodCall('handleScrollToTop'),
        ),
        (_) {},
      );
      await tester.pumpAndSettle();

      final offset1AfterTap = tester
          .state<ScrollableState>(
            find.descendant(of: list1, matching: find.byType(Scrollable)),
          )
          .position
          .pixels;
      expect(offset1AfterTap, 0.0);

      setHostState(() => tabIndex = 0);
      await tester.pumpAndSettle();

      final offset0AfterSwitchBack = tester
          .state<ScrollableState>(
            find.descendant(of: list0, matching: find.byType(Scrollable)),
          )
          .position
          .pixels;
      expect(offset0AfterSwitchBack, offset0BeforeSwitch);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('DetailScaffold 传入自建 ScrollController 时同样支持 iOS 状态栏回顶', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final controller = ScrollController();
    addTearDown(controller.dispose);
    try {
      await tester.pumpWidget(
        _wrap(
          DetailScaffold(
            primaryScrollController: controller,
            header: const ZhixinHeader(title: Text('详情'), showBack: true),
            child: ListView.builder(
              controller: controller,
              itemCount: 40,
              itemBuilder: (_, i) =>
                  SizedBox(height: 60, child: Text('详情第 $i 项')),
            ),
          ),
        ),
      );

      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(0));

      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.statusBar.name,
        SystemChannels.statusBar.codec.encodeMethodCall(
          const MethodCall('handleScrollToTop'),
        ),
        (_) {},
      );
      await tester.pumpAndSettle();

      expect(controller.offset, 0.0);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('TabScaffold 传入自建 ScrollController 时主栏同样支持 iOS 状态栏回顶', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final controller = ScrollController();
    addTearDown(controller.dispose);
    try {
      await tester.pumpWidget(
        _wrap(
          TabScaffold(
            primaryScrollController: controller,
            header: const ZhixinHeader(nested: false, title: Text('现在')),
            child: ListView.builder(
              controller: controller,
              itemCount: 40,
              itemBuilder: (_, i) =>
                  SizedBox(height: 60, child: Text('主栏第 $i 项')),
            ),
          ),
        ),
      );

      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(0));

      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.statusBar.name,
        SystemChannels.statusBar.codec.encodeMethodCall(
          const MethodCall('handleScrollToTop'),
        ),
        (_) {},
      );
      await tester.pumpAndSettle();

      expect(controller.offset, 0.0);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('主栏标题保持 w600 与 0 字距，左缘对齐内容区，滚动时列表从顶栏下穿底', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _wrap(
        TabScaffold(
          header: const ZhixinHeader(nested: false, title: Text('现在')),
          child: ListView.builder(
            itemCount: 40,
            itemBuilder: (_, i) => SizedBox(height: 60, child: Text('第 $i 项')),
          ),
        ),
      ),
    );

    final titleFinder = find.text('现在');
    final initialTitleStyle = DefaultTextStyle.of(tester.element(titleFinder))
        .style;
    expect(initialTitleStyle.fontWeight, FontWeight.w600);
    expect(initialTitleStyle.letterSpacing, 0);
    expect(
      tester.getTopLeft(titleFinder).dx,
      closeTo(ZhixinSpace.pageInset, 0.5),
    );

    // 首项应落于悬浮顶栏下方，但列表本身铺满整个页面以穿过毛玻璃顶栏。
    final headerRect = tester.getRect(find.byType(ZhixinHeader));
    final listRect = tester.getRect(find.byType(ListView));
    expect(listRect.top, 0.0);
    expect(
      tester.getTopLeft(find.text('第 0 项')).dy,
      greaterThanOrEqualTo(headerRect.bottom - 0.5),
    );

    // 滚动到折叠过程及终点时字重保持 w600、字距保持 0，无跳变。
    await tester.drag(find.byType(ListView), const Offset(0, -20));
    await tester.pump();
    final midTitleStyle = DefaultTextStyle.of(tester.element(titleFinder))
        .style;
    expect(midTitleStyle.fontWeight, FontWeight.w600);
    expect(midTitleStyle.letterSpacing, 0);

    await tester.drag(find.byType(ListView), const Offset(0, -100));
    await tester.pumpAndSettle();
    final collapsedTitleStyle = DefaultTextStyle.of(tester.element(titleFinder))
        .style;
    expect(collapsedTitleStyle.fontWeight, FontWeight.w600);
    expect(collapsedTitleStyle.letterSpacing, 0);
  });

  testWidgets('开关两端都是同一个自绘控件，拨动之后把新值交给调用方', (tester) async {
    for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
      debugDefaultTargetPlatformOverride = platform;
      try {
        var value = false;
        await tester.pumpWidget(
          _wrap(
            StatefulBuilder(
              builder: (context, setState) => ZhixinSwitch(
                value: value,
                onChange: (next) => setState(() => value = next),
                label: const Text('开关'),
              ),
            ),
          ),
        );
        expect(find.byType(ZhixinSwitchControl), findsOneWidget);
        expect(find.byType(Switch), findsNothing);
        expect(find.byType(CupertinoSwitch), findsNothing);

        await tester.tap(find.byType(ZhixinSwitchControl));
        await tester.pumpAndSettle();
        expect(value, isTrue);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }
  });

  testWidgets('长按预览菜单使用主题圆角超椭圆与 w600 破坏性字重', (tester) async {
    await tester.pumpWidget(
      _wrap(
        ListView(
          children: [
            ZhixinInteractiveRow(
              rowKey: const ValueKey('row-menu'),
              previewTitle: '测试条目',
              contextActions: [
                ZhixinContextAction(
                  label: '删除',
                  destructive: true,
                  onSelected: () {},
                ),
              ],
              child: const ListTile(title: Text('测试条目')),
            ),
          ],
        ),
      ),
    );

    await tester.longPress(find.text('测试条目'));
    await tester.pumpAndSettle();

    // 背景毛玻璃独立占满全屏，不放进菜单卡片的 ScaleTransition 里缩放。
    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byType(BackdropFilter),
        matching: find.byType(ScaleTransition),
      ),
      findsNothing,
    );

    final deleteText = tester.widget<Text>(find.text('删除'));
    expect(deleteText.style?.fontWeight, FontWeight.w600);
    final materials = tester.widgetList<Material>(
      find.descendant(of: find.byType(Dialog), matching: find.byType(Material)),
    );
    // 无 Dialog 外壳时直接从长按菜单根查找 Material。
    final allMaterials = tester
        .widgetList<Material>(find.byType(Material))
        .where((m) => m.shape is RoundedSuperellipseBorder)
        .toList();
    expect(allMaterials, isNotEmpty);
    expect(materials, isEmpty);
  });

  testWidgets('对话框与长按菜单用同一种磨砂卡片底面', (tester) async {
    ZhixinGlassDecoration cardDecoration() => tester
        .widgetList<DecoratedBox>(find.byType(DecoratedBox))
        .map((box) => box.decoration)
        .whereType<ZhixinGlassDecoration>()
        .single;

    await tester.pumpWidget(
      _wrap(
        ListView(
          children: [
            ZhixinInteractiveRow(
              rowKey: const ValueKey('row-menu-card'),
              previewTitle: '测试条目',
              contextActions: [
                ZhixinContextAction(
                  label: '删除',
                  destructive: true,
                  onSelected: () {},
                ),
              ],
              child: const ListTile(title: Text('测试条目')),
            ),
          ],
        ),
      ),
    );
    await tester.longPress(find.text('测试条目'));
    await tester.pumpAndSettle();
    final menu = cardDecoration();
    expect(menu.frosted, isTrue);
    expect(menu.cardColor, zhixinForuiTheme.colors.card);

    // 换一棵树打开对话框，两处的底面逐项对照。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      _wrap(
        Builder(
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
    await tester.tap(find.text('打开对话框'));
    await tester.pumpAndSettle();

    final dialog = cardDecoration();
    expect(dialog.cardColor, menu.cardColor);
    expect(dialog.solidBorderColor, menu.solidBorderColor);
    expect(dialog.light, menu.light);
    expect(dialog.reduceTransparency, menu.reduceTransparency);
    expect(dialog.subtleShadow, menu.subtleShadow);
    expect(dialog.frosted, menu.frosted);
    // 两处只有一档圆角：长按卡片与对话框都取强调圆角。
    final radius = zhixinForuiTheme.extension<ZhixinTheme>().radius;
    expect(menu.borderRadius, radius.feature);
    expect(dialog.borderRadius, radius.feature);
  });

  testWidgets('ComposerFrame 不叠加离屏 BackdropFilter', (tester) async {
    await tester.pumpWidget(_wrap(const ComposerFrame(child: Text('输入区'))));
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.byType(ClipRSuperellipse), findsNothing);
  });

  testWidgets('HairlineDivider 对齐 1 个物理像素，GroupCard 带重绘边界', (tester) async {
    await tester.pumpWidget(
      _wrap(
        MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 2.75),
          child: GroupCard(
            children: [
              GroupRow(title: '第一行', onPress: () {}),
              GroupRow(title: '第二行', onPress: () {}),
            ],
          ),
        ),
      ),
    );

    final divider = tester.widget<Divider>(find.byType(Divider));
    expect(divider.height, closeTo(1.0 / 2.75, 1e-6));
    expect(divider.thickness, closeTo(1.0 / 2.75, 1e-6));
    expect(
      find.descendant(
        of: find.byType(GroupCard),
        matching: find.byType(RepaintBoundary),
      ),
      findsWidgets,
    );
  });

  testWidgets('TabSlideStack 静止态复用祖先 BackdropGroup，横滑时隔离并像素对齐位移', (
    tester,
  ) async {
    final hostKey = BackdropKey();
    BackdropKey? seenKey;

    Widget buildStack(int index) => _wrap(
      MediaQuery(
        data: const MediaQueryData(size: Size(393, 800), devicePixelRatio: 3.0),
        child: BackdropGroup(
          backdropKey: hostKey,
          child: TabSlideStack(
            index: index,
            children: [
              Builder(
                builder: (context) {
                  seenKey = BackdropGroup.of(context)?.backdropKey;
                  return const Text('第一栏');
                },
              ),
              const Text('第二栏'),
            ],
          ),
        ),
      ),
    );

    await tester.pumpWidget(buildStack(0));
    expect(seenKey, hostKey);

    await tester.pumpWidget(buildStack(1));
    await tester.pump(const Duration(milliseconds: 80));
    expect(seenKey, isNotNull);
    expect(seenKey, isNot(hostKey));

    final transform = tester.widget<Transform>(
      find
          .ancestor(of: find.text('第二栏'), matching: find.byType(Transform))
          .first,
    );
    final dx = transform.transform.getTranslation().x;
    expect((dx * 3.0 - (dx * 3.0).roundToDouble()).abs(), lessThan(1e-6));

    await tester.pumpAndSettle();
    await tester.pumpWidget(buildStack(0));
    await tester.pumpAndSettle();
    expect(seenKey, hostKey);
  });

  testWidgets('ZhixinHeader 渲染独立圆形返回与成组动作胶囊并在高对比度下退回实色', (tester) async {
    Widget buildHeader({bool highContrast = false}) => _wrap(
      highContrast: highContrast,
      DetailScaffold(
        header: ZhixinHeader(
          showBack: true,
          onBack: () {},
          title: const Text('详情'),
          actions: [
            ZhixinHeaderAction(
              icon: FLucideIcons.search,
              tooltip: '搜索',
              onPressed: () {},
            ),
            ZhixinHeaderAction(
              icon: FLucideIcons.ellipsis,
              tooltip: '更多',
              onPressed: () {},
            ),
          ],
        ),
        child: const SizedBox.expand(),
      ),
    );

    await tester.pumpWidget(buildHeader());
    final glasses = find.descendant(
      of: find.byType(ZhixinHeader),
      matching: find.byType(ZhixinLiquidGlass),
    );
    // 左侧独立圆形返回 + 右侧成组动作共用一枚胶囊：共 2 块玻璃。
    expect(glasses, findsNWidgets(2));
    expect(find.byType(BackdropFilter), findsNWidgets(2));

    final backCircle = find.ancestor(
      of: find.byKey(const ValueKey('zhixin-header-back')),
      matching: find.byType(ZhixinLiquidGlass),
    );
    expect(tester.getSize(backCircle), const Size(44, 44));

    await tester.pumpWidget(buildHeader(highContrast: true));
    expect(glasses, findsNWidgets(2));
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('ZhixinHeaderAction 生效时在玻璃内衬出同心主色胶囊与前景色图标，切换不移动邻近图标', (
    tester,
  ) async {
    Widget buildCapsule({
      required bool active,
      bool highContrast = false,
      bool reduceMotion = false,
      VoidCallback? onFilter,
    }) => _wrap(
      highContrast: highContrast,
      reduceMotion: reduceMotion,
      DetailScaffold(
        header: ZhixinHeader(
          title: const Text('记录'),
          actions: [
            ZhixinHeaderAction(
              key: const ValueKey('test-search'),
              icon: FLucideIcons.search,
              tooltip: '搜索',
              onPressed: () {},
            ),
            ZhixinHeaderAction(
              key: const ValueKey('test-filter'),
              icon: FLucideIcons.listFilter,
              tooltip: '筛选',
              active: active,
              onPressed: onFilter,
            ),
          ],
        ),
        child: const SizedBox.expand(),
      ),
    );

    final lightColors = zhixinForuiTheme.extension<ZhixinTheme>().colors;

    await tester.pumpWidget(buildCapsule(active: false, onFilter: () {}));
    final capsuleFinder = find.descendant(
      of: find.byType(ZhixinHeader),
      matching: find.byType(ZhixinLiquidGlass),
    );
    final capsuleRectBefore = tester.getRect(capsuleFinder);
    final searchRectBefore = tester.getRect(
      find.byKey(const ValueKey('test-search')),
    );

    Finder activePillFinder() => find.descendant(
      of: find.byKey(const ValueKey('test-filter')),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.decoration is ShapeDecoration &&
            (widget.decoration as ShapeDecoration).shape
                is RoundedSuperellipseBorder,
      ),
    );

    expect(activePillFinder(), findsNothing);
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('test-filter')),
              matching: find.byType(Icon),
            ),
          )
          .color,
      isNull,
    );

    await tester.pumpWidget(buildCapsule(active: true, onFilter: () {}));
    await tester.pumpAndSettle();

    // 激活前后胶囊宽度与相邻图标位置不变。
    expect(tester.getRect(capsuleFinder), capsuleRectBefore);
    expect(
      tester.getRect(find.byKey(const ValueKey('test-search'))),
      searchRectBefore,
    );

    final pillRect = tester.getRect(activePillFinder());
    expect(pillRect.size, const Size(44, 36));
    expect(pillRect.top - capsuleRectBefore.top, 4.0);
    expect(capsuleRectBefore.bottom - pillRect.bottom, 4.0);
    expect(capsuleRectBefore.right - pillRect.right, 4.0);

    final pillDecoration =
        tester.widget<DecoratedBox>(activePillFinder()).decoration
            as ShapeDecoration;
    expect(pillDecoration.color, lightColors.primary);
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('test-filter')),
              matching: find.byType(Icon),
            ),
          )
          .color,
      lightColors.onPrimary,
    );

    // 减少动态效果时切换立即到位，不经过中间帧。
    await tester.pumpWidget(
      buildCapsule(active: false, reduceMotion: true, onFilter: () {}),
    );
    await tester.pumpWidget(
      buildCapsule(active: true, reduceMotion: true, onFilter: () {}),
    );
    final reducedDecoration =
        tester.widget<DecoratedBox>(activePillFinder()).decoration
            as ShapeDecoration;
    expect(reducedDecoration.color, lightColors.primary);

    // 高对比度下退回实色底座，主色胶囊与前景色图标保持高对比度。
    await tester.pumpWidget(
      buildCapsule(active: true, highContrast: true, onFilter: () {}),
    );
    expect(find.byType(BackdropFilter), findsNothing);
    expect(activePillFinder(), findsOneWidget);

    // 禁用态仍能安全渲染并按禁用态调整色彩。
    await tester.pumpWidget(buildCapsule(active: true, onFilter: null));
    await tester.pumpAndSettle();
    expect(activePillFinder(), findsOneWidget);

    // 单枚筛选动作放在独立圆形玻璃底座内时，四边各缩 4px 形成 36x36 同心圆。
    await tester.pumpWidget(
      _wrap(
        DetailScaffold(
          header: ZhixinHeader(
            title: const Text('查找记录'),
            showBack: true,
            actions: [
              ZhixinHeaderAction(
                key: const ValueKey('test-single-filter'),
                icon: FLucideIcons.listFilter,
                tooltip: '筛选',
                active: true,
                onPressed: () {},
              ),
            ],
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );
    final singleGlass = find.ancestor(
      of: find.byKey(const ValueKey('test-single-filter')),
      matching: find.byType(ZhixinLiquidGlass),
    );
    final singleGlassRect = tester.getRect(singleGlass);
    expect(singleGlassRect.size, const Size(44, 44));
    final singlePillRect = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('test-single-filter')),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox && widget.decoration is ShapeDecoration,
        ),
      ),
    );
    expect(singlePillRect.size, const Size(36, 36));
    expect(singlePillRect.center, singleGlassRect.center);

    // 深色外观使用深色主色与压在主色上的前景色。
    final darkColors = zhixinDarkForuiTheme.extension<ZhixinTheme>().colors;
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinDarkTheme,
        builder: (context, home) =>
            forui.FTheme(data: zhixinDarkForuiTheme, child: home!),
        home: Scaffold(
          body: DetailScaffold(
            header: ZhixinHeader(
              title: const Text('查找记录'),
              actions: [
                ZhixinHeaderAction(
                  key: const ValueKey('test-dark-filter'),
                  icon: FLucideIcons.listFilter,
                  tooltip: '筛选',
                  active: true,
                  onPressed: () {},
                ),
              ],
            ),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
    final darkPill = tester.widget<DecoratedBox>(
      find.descendant(
        of: find.byKey(const ValueKey('test-dark-filter')),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox && widget.decoration is ShapeDecoration,
        ),
      ),
    );
    expect((darkPill.decoration as ShapeDecoration).color, darkColors.primary);
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('test-dark-filter')),
              matching: find.byType(Icon),
            ),
          )
          .color,
      darkColors.onPrimary,
    );
  });

  testWidgets('showToast 与 showActionToast 使用悬浮液态玻璃胶囊并保持 48 高，高对比度下退回实色', (
    tester,
  ) async {
    var undone = false;
    late BuildContext captured;

    Widget buildHost({bool highContrast = false}) => _wrap(
      highContrast: highContrast,
      forui.FToaster(
        style: zhixinToasterStyle,
        child: Builder(
          builder: (context) {
            captured = context;
            return const SizedBox.expand();
          },
        ),
      ),
    );

    await tester.pumpWidget(buildHost());

    showToast(captured, '已保存');
    await tester.pump();
    await tester.pumpAndSettle();

    final toastGlass = find.ancestor(
      of: find.byType(forui.FToast),
      matching: find.byType(ZhixinLiquidGlass),
    );
    expect(toastGlass, findsOneWidget);
    expect(
      find.descendant(of: toastGlass, matching: find.byType(BackdropFilter)),
      findsOneWidget,
    );
    expect(tester.getSize(toastGlass).height, 48);

    showActionToast(
      captured,
      '已忽略',
      label: '撤销',
      onPressed: () => undone = true,
    );
    await tester.pump();
    await tester.pumpAndSettle();

    final actionGlass = find.ancestor(
      of: find.text('已忽略'),
      matching: find.byType(ZhixinLiquidGlass),
    );
    expect(tester.getSize(actionGlass).height, 48);

    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(undone, isTrue);

    await tester.pumpWidget(buildHost(highContrast: true));
    showToast(captured, '高对比度提示');
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('高对比度提示'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('ZhixinMenu 浮层使用液态玻璃且高对比度下退回实色', (tester) async {
    Future<void> pumpMenuHost({bool highContrast = false}) => tester.pumpWidget(
      _wrap(
        highContrast: highContrast,
        Row(
          children: [
            moreMenu(
              items: [
                ZhixinMenuItem(label: '编辑', onSelected: () {}),
                ZhixinMenuItem(label: '删除', onSelected: () {}),
              ],
            ),
          ],
        ),
      ),
    );

    await pumpMenuHost();
    await tester.tap(find.byIcon(FLucideIcons.ellipsis));
    await tester.pumpAndSettle();
    expect(find.text('编辑'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsOneWidget);

    await pumpMenuHost(highContrast: true);
    await tester.tap(find.byIcon(FLucideIcons.ellipsis));
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('首页与讨论页的悬浮输入条都用纯色胶囊，消息流从背后滚过', (tester) async {
    await tester.pumpWidget(
      _wrap(
        highContrast: false,
        Column(
          children: [
            const ComposerFrame(child: Text('首页输入')),
            Expanded(
              child: BackdropGroup(
                child: Stack(
                  children: [
                    ListView.builder(
                      itemCount: 30,
                      itemBuilder: (_, i) =>
                          SizedBox(height: 56, child: Text('消息 $i')),
                    ),
                    const Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: ComposerFrame(child: Text('讨论输入')),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );

    for (final label in ['首页输入', '讨论输入']) {
      final frame = find.ancestor(
        of: find.text(label),
        matching: find.byType(ComposerFrame),
      );
      expect(
        find.descendant(of: frame, matching: find.byType(BackdropFilter)),
        findsNothing,
      );
      expect(
        find.descendant(of: frame, matching: find.byType(ZhixinLiquidGlass)),
        findsNothing,
      );
    }

    await tester.drag(find.byType(ListView), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('平板宽屏下主栏顶栏与内容区统一对齐到 PageWidth', (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _wrap(
        TabScaffold(
          header: const ZhixinHeader(nested: false, title: Text('现在')),
          child: ListView(
            padding: const EdgeInsets.only(top: 120),
            children: const [
              PageWidth(
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: ZhixinSpace.pageInset,
                  ),
                  child: SizedBox(width: double.infinity, child: Text('内容首行')),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final titleDx = tester.getTopLeft(find.text('现在')).dx;
    final bodyDx = tester.getTopLeft(find.text('内容首行')).dx;
    expect(titleDx, closeTo(bodyDx, 0.5));
    expect(titleDx, closeTo((1024 - 768) / 2 + ZhixinSpace.pageInset, 0.5));
  });

  testWidgets('iOS AccessibilityFeatures.reduceMotion 独立关闭动效与透底玻璃', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    var reduceMotionValue = false;
    Duration heroDuration = const Duration(seconds: 1);
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        home: forui.FTheme(
          data: zhixinForuiTheme,
          child: Scaffold(
            body: Builder(
              builder: (context) {
                reduceMotionValue = context.reduceMotion;
                heroDuration = context.motionOf(context.zhixin.motion.standard);
                return Column(
                  children: [
                    ZhixinHero(tag: 'hero-rm', child: const Text('英雄元素')),
                    TextButton(
                      onPressed: () => showZhixinSheet<void>(
                        context: context,
                        title: '无动效面板',
                        builder: (_) => const Text('面板内容'),
                      ),
                      child: const Text('打开面板'),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );

    expect(reduceMotionValue, isTrue);
    expect(heroDuration, Duration.zero);

    await tester.tap(find.text('打开面板'));
    await tester.pumpAndSettle();
    expect(find.text('面板内容'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('菜单项的按下底色铺满整行，圆角交给外框裁切', (tester) async {
    late forui.FPopoverMenuStyle menu;
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) {
            menu = ZhixinGlass.popoverMenuStyle(context);
            return const SizedBox();
          },
        ),
      ),
    );

    final tile = menu.tileGroupStyle.tileStyles.resolve({});
    // 整行铺满：选项自己不内缩，按下与选中都是整条色带。
    expect(tile.padding.resolve(TextDirection.ltr), EdgeInsets.zero);
    expect(tile.backgroundColor.resolve({}), Colors.transparent);

    ShapeBorder? shapeOf(Set<forui.FTappableVariant> variants) {
      final decoration = tile.contentDecoration.resolve(variants);
      expect(decoration, isA<ShapeDecoration>());
      return (decoration as ShapeDecoration).shape;
    }

    final base = shapeOf(const {});
    expect(base, isA<RoundedSuperellipseBorder>());
    expect(
      (base! as RoundedSuperellipseBorder).borderRadius,
      BorderRadius.zero,
    );

    // 按下与悬停沿用同一种形状；Forui 的原值是零圆角矩形，只换颜色会退回方角。
    for (final variant in [
      forui.FTappableVariant.pressed,
      forui.FTappableVariant.hovered,
      forui.FTappableVariant.focused,
    ]) {
      expect(shapeOf({variant}), base);
      final decoration =
          tile.contentDecoration.resolve({variant}) as ShapeDecoration;
      expect(decoration.color, isNot(Colors.transparent));
    }
  });

  testWidgets('ZhixinSelect 下拉菜单复用液态玻璃样式并在高对比度下退回实色', (tester) async {
    Widget buildSelect({bool highContrast = false}) => _wrap(
      Center(
        child: ZhixinSelect<String>(
          value: 'a',
          options: const {'a': '高等数学', 'b': '线性代数'},
          onChange: (_) {},
        ),
      ),
      highContrast: highContrast,
    );

    await tester.pumpWidget(buildSelect());
    await tester.tap(find.text('高等数学'));
    await tester.pumpAndSettle();
    expect(find.text('线性代数'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsOneWidget);

    await tester.tap(find.text('线性代数'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(buildSelect(highContrast: true));
    await tester.tap(find.text('高等数学'));
    await tester.pumpAndSettle();
    expect(find.text('线性代数'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('DiscussionScrollToBottomButton 使用液态玻璃且不外包 Opacity', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(DiscussionScrollToBottomButton(visible: false, onPressed: () {})),
    );
    expect(find.byType(ZhixinLiquidGlass), findsNothing);
    expect(find.byType(BackdropFilter), findsNothing);

    await tester.pumpWidget(
      _wrap(DiscussionScrollToBottomButton(visible: true, onPressed: () {})),
    );
    await tester.pumpAndSettle();

    final scrollBtn = find.byType(DiscussionScrollToBottomButton);
    final buttonGlass = find.byType(ZhixinLiquidGlass);
    expect(buttonGlass, findsOneWidget);
    expect(
      find.descendant(of: buttonGlass, matching: find.byType(BackdropFilter)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: scrollBtn, matching: find.byType(Opacity)),
      findsNothing,
    );
    expect(
      find.descendant(of: scrollBtn, matching: find.byType(FadeTransition)),
      findsNothing,
    );
  });

  testWidgets(
    'QuestionCropPage 与大字号 ZhixinHeaderButton 适配 DetailScaffold 与安全区',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final dir = Directory.systemTemp.createTempSync('crop_adapt_test_');
      addTearDown(() async {
        try {
          if (dir.existsSync()) await dir.delete(recursive: true);
        } on FileSystemException {
          // Windows 上偶发占用交由系统清理，不影响用例结果。
        }
      });
      final file = File(p.join(dir.path, 'q.jpg'));
      file.writeAsBytesSync(img.encodeJpg(img.Image(width: 24, height: 24)));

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
            builder: (context, home) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: const EdgeInsets.only(top: 44, bottom: 34),
                textScaler: const TextScaler.linear(2.0),
              ),
              child: forui.FTheme(data: zhixinForuiTheme, child: home!),
            ),
            home: QuestionCropPage(sourcePath: file.path, outputDir: dir.path),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();

      expect(find.byType(DetailScaffold), findsOneWidget);
      expect(find.byType(BackdropGroup), findsOneWidget);
      expect(
        tester.getTopLeft(find.textContaining('拖动四角')).dy,
        greaterThanOrEqualTo(
          tester.getRect(find.byType(ZhixinHeader)).bottom - 0.5,
        ),
      );
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        _wrap(
          MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2.0)),
            child: Center(
              child: ZhixinHeaderButton(label: '归属', onPressed: () {}),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('完整讨论顶栏组合在 390px 窄屏与 2.0x 大字号下不溢出且不压住列表首行', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        builder: (context, home) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: const EdgeInsets.only(top: 44, bottom: 34),
            textScaler: const TextScaler.linear(2.0),
          ),
          child: forui.FTheme(data: zhixinForuiTheme, child: home!),
        ),
        home: DetailScaffold(
          header: DiscussionHeader(
            startNew: true,
            heroConversationId: null,
            record: null,
            hasMessages: true,
            sending: false,
            answering: false,
            onStartAnswering: () {},
            onShowSource: () {},
            onStartStudyPlan: () {},
          ),
          child: Builder(
            builder: (context) => ListView(
              padding: context.zhixin.space.scrollInsets(context),
              children: const [Text('讨论列表首行')],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(find.text('讨论列表首行')).dy,
      greaterThanOrEqualTo(
        tester.getRect(find.byType(ZhixinHeader)).bottom - 0.5,
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('AccentPicker 色块读屏暴露点击语义与选中状态', (tester) async {
    ZhixinAccent? picked;
    await tester.pumpWidget(
      _wrap(
        Center(
          child: AccentPicker(
            selected: ZhixinAccent.blue,
            onSelected: (accent) => picked = accent,
          ),
        ),
      ),
    );

    final handle = tester.ensureSemantics();
    final mossSemantics = tester.getSemantics(find.bySemanticsLabel('苔绿主题色'));
    expect(
      mossSemantics.getSemanticsData().hasAction(SemanticsAction.tap),
      isTrue,
    );
    handle.dispose();

    // 按住色块时缩一档，松开之后照常点选。
    final swatch = find.bySemanticsLabel('苔绿主题色');
    final gesture = await tester.startGesture(tester.getCenter(swatch));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    expect(
      tester
          .widget<ScaleTransition>(
            find
                .descendant(of: swatch, matching: find.byType(ScaleTransition))
                .first,
          )
          .scale
          .value,
      lessThan(1),
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(picked, ZhixinAccent.moss);
  });

  testWidgets('StartupFailurePage 受刘海安全区与平板 PageWidth 约束', (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        builder: (context, home) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(padding: const EdgeInsets.only(top: 44, bottom: 34)),
          child: forui.FTheme(data: zhixinForuiTheme, child: home!),
        ),
        home: StartupFailurePage(
          error: StateError('disk full'),
          stack: StackTrace.current,
          retrying: false,
          onRetry: () async {},
          diagnostics: 'diag',
          networkAllowed: true,
        ),
      ),
    );

    final titlePos = tester.getTopLeft(find.text('本地数据库没有打开'));
    expect(titlePos.dy, greaterThanOrEqualTo(44.0));
    expect(titlePos.dx, greaterThanOrEqualTo((1024 - 768) / 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'DetailScaffold(safeBottom: false) 将底部安全区保留给 DiscussionComposer',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final controller = TextEditingController();
      addTearDown(controller.dispose);
      double observedBottomSafe = -1;

      await tester.pumpWidget(
        MaterialApp(
          theme: zhixinTheme,
          localizationsDelegates: const [
            ...GlobalMaterialLocalizations.delegates,
            forui.FLocalizations.delegate,
          ],
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          builder: (context, home) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(padding: const EdgeInsets.only(top: 44, bottom: 34)),
            child: forui.FTheme(data: zhixinForuiTheme, child: home!),
          ),
          home: DetailScaffold(
            safeBottom: false,
            child: Stack(
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Builder(
                    builder: (context) {
                      observedBottomSafe = MediaQuery.paddingOf(context).bottom;
                      return DiscussionComposer(
                        controller: controller,
                        broughtSourcesCount: 0,
                        pickedPhotos: const [],
                        pickingPhotos: false,
                        sending: false,
                        onClearBroughtSources: () {},
                        onPickPhotos: () {},
                        onRemovePhoto: (_) {},
                        onSend: () {},
                        onStop: () {},
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      expect(observedBottomSafe, 34.0);
      final composerRect = tester.getRect(find.byType(DiscussionComposer));
      expect(composerRect.bottom, 844.0);
      expect(composerRect.height, greaterThan(34.0 + 44.0));
    },
  );

  testWidgets('主栏顶栏动作胶囊拥有独立 RepaintBoundary，且热身管线可执行', (tester) async {
    await tester.pumpWidget(
      _wrap(
        TabScaffold(
          header: ZhixinHeader(
            nested: false,
            title: const Text('现在'),
            actions: [
              ZhixinHeaderAction(
                icon: FLucideIcons.brain,
                tooltip: '记忆',
                onPressed: () {},
              ),
            ],
          ),
          child: ListView(children: const [SizedBox(height: 400)]),
        ),
      ),
    );

    final actionBoundary = find.ancestor(
      of: find.byType(ZhixinHeaderAction),
      matching: find.byType(RepaintBoundary),
    );
    expect(actionBoundary, findsWidgets);
    expect(
      find.ancestor(
        of: actionBoundary.first,
        matching: find.byType(ValueListenableBuilder<double>),
      ),
      findsOneWidget,
    );

    await ZhixinGlass.warmup();
  });

  testWidgets('行内滑动与松手回弹不重建子条目，也不叠加 Opacity 离屏层', (tester) async {
    var childBuilds = 0;
    await tester.pumpWidget(
      _wrap(
        ListView(
          children: [
            ZhixinInteractiveRow(
              rowKey: const ValueKey('swipe-row-test'),
              leadingSwipe: ZhixinSwipeAction(
                label: '完成',
                icon: FLucideIcons.circleCheck,
                onTriggered: () {},
              ),
              child: Builder(
                builder: (_) {
                  childBuilds++;
                  return const ListTile(title: Text('滑动条目'));
                },
              ),
            ),
          ],
        ),
      ),
    );
    expect(childBuilds, 1);

    final drag = await tester.startGesture(tester.getCenter(find.text('滑动条目')));
    await drag.moveBy(const Offset(60, 0));
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(ZhixinInteractiveRow),
        matching: find.byType(Opacity),
      ),
      findsNothing,
    );
    await drag.up();
    await tester.pump(const Duration(milliseconds: 32));
    await tester.pumpAndSettle();
    expect(childBuilds, 1);
  });
}
