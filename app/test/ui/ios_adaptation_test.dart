import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoActionSheet, CupertinoDatePicker;
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/date_time_dialogs.dart';
import 'package:zhixin/ui/haptics.dart';
import 'package:zhixin/ui/theme.dart';
import 'package:zhixin/ui/workspace_widgets.dart';
import 'package:zhixin/ui/zhixin_dialog.dart';
import 'package:zhixin/ui/zhixin_header.dart';
import 'package:zhixin/ui/zhixin_list_actions.dart';
import 'package:zhixin/ui/zhixin_sheet.dart';

Widget _wrap(Widget child, {bool reduceMotion = false}) => MaterialApp(
  theme: zhixinTheme,
  builder: (context, home) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
    child: forui.FTheme(data: zhixinForuiTheme, child: home!),
  ),
  home: Scaffold(body: child),
);

void main() {
  test('弹簧物理曲线起点为 0、终点稳健收敛到 1', () {
    const motion = ZhixinMotion();
    for (final curve in [motion.springSnappy, motion.springGentle]) {
      expect(curve.transform(0.0), closeTo(0.0, 1e-6));
      expect(curve.transform(1.0), closeTo(1.0, 1e-2));
      expect(curve.transform(0.5), greaterThan(0.5));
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
          localizationsDelegates: const [...GlobalMaterialLocalizations.delegates],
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

  testWidgets('ZhixinSheet 支持多段高度 detents 与底层页面微缩放', (tester) async {
    await tester.pumpWidget(
      _wrap(
        ZhixinSheetBackdrop(
          child: Builder(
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
      ),
    );

    final scaleBefore = tester.widget<AnimatedScale>(
      find.byType(AnimatedScale),
    );
    expect(scaleBefore.scale, 1.0);

    await tester.tap(find.text('打开多段'));
    await tester.pumpAndSettle();

    expect(find.byType(DraggableScrollableSheet), findsOneWidget);
    expect(find.text('多段面板'), findsOneWidget);
    final scaleOpen = tester.widget<AnimatedScale>(find.byType(AnimatedScale));
    expect(scaleOpen.scale, lessThan(1.0));

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    final scaleAfter = tester.widget<AnimatedScale>(find.byType(AnimatedScale));
    expect(scaleAfter.scale, 1.0);
  });

  testWidgets('TabScaffold 滚动后顶栏浮现毛玻璃背景', (tester) async {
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

    expect(find.byType(BackdropFilter), findsNothing);

    await tester.drag(find.byType(ListView), const Offset(0, -120));
    await tester.pumpAndSettle();

    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets('ZhixinInteractiveRow 支持长按预览菜单与行内滑动快捷动作', (
    tester,
  ) async {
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

    await tester.longPress(find.text('测试条目'));
    await tester.pumpAndSettle();
    expect(find.text('副标题预览'), findsOneWidget);
    expect(find.text('编辑条目'), findsOneWidget);

    await tester.tap(find.text('编辑条目'));
    await tester.pumpAndSettle();
    expect(menuSelected, isTrue);
  });

  testWidgets('ZhixinHero 默认启用 Hero，减少动态效果时直达终态不包 Hero', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        ZhixinHero(
          tag: ZhixinHeroTags.materialTitle('m1'),
          child: const Text('材料标题'),
        ),
      ),
    );
    expect(find.byType(Hero), findsOneWidget);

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
}
