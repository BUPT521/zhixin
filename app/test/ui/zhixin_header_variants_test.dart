import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_header.dart';

/// 顶栏的几处排布分支：主栏顶栏在拿不到滚动进度时仍要贴左、各平台按自己的
/// 顶栏变体解析样式、滚动渐变羽化随进度源更换重新挂号，以及减少透明度时
/// 只画一层实色。
Widget _host(Widget child, {bool highContrast = false, double textScale = 1}) =>
    MaterialApp(
      theme: zhixinTheme,
      builder: (context, home) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          highContrast: highContrast,
          textScaler: TextScaler.linear(textScale),
        ),
        child: forui.FTheme(data: zhixinForuiTheme, child: home!),
      ),
      home: Scaffold(body: child),
    );

const _contentKey = ValueKey('zhixin-header-content');
const _featherKey = ValueKey('zhixin-header-feather');

Finder _feather() => find.byKey(_featherKey);

void main() {
  testWidgets('滚过首行留白后，标题和系统栏上不再透出正文，只留底部渐变', (tester) async {
    final progress = ValueNotifier<double>(0.25);
    addTearDown(progress.dispose);
    const key = ValueKey('header-contrast');
    await tester.pumpWidget(
      _host(
        RepaintBoundary(
          key: key,
          child: SizedBox(
            width: 300,
            height: 100,
            child: ColoredBox(
              color: const Color(0xFF000000),
              child: HeaderScrollFeather(
                progress: progress,
                surface: const Color(0xFFFFFFFF),
                reduceTransparency: false,
              ),
            ),
          ),
        ),
      ),
    );
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(key),
    );
    final pixels = await tester.runAsync(() async {
      final image = await boundary.toImage();
      try {
        return await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      } finally {
        image.dispose();
      }
    });
    int red(int y) => pixels!.getUint8((300 * y + 150) * 4);
    expect(red(5), 255);
    expect(red(70), 255);
    expect(red(92), 255);
    expect(red(99), lessThan(160));
  });

  testWidgets('顶栏空白处不触发滚到下方的标签等操作', (tester) async {
    final progress = ValueNotifier<double>(1);
    addTearDown(progress.dispose);
    var taps = 0;
    for (final nested in [true, false]) {
      await tester.pumpWidget(
        _host(
          Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => taps++,
                ),
              ),
              ZhixinHeaderScrollScope(
                progress: progress,
                child: ZhixinHeader(nested: nested, title: const Text('标题')),
              ),
            ],
          ),
        ),
      );
      final rect = tester.getRect(_feather());
      await tester.tapAt(rect.centerLeft + const Offset(120, 0));
      expect(taps, 0);
    }
  });

  testWidgets('主栏顶栏没有滚动进度时标题仍贴左，并让过一行图标的位置', (tester) async {
    await tester.pumpWidget(
      _host(const ZhixinHeader(nested: false, title: Text('现在'))),
    );

    expect(find.byKey(_contentKey), findsOneWidget);
    expect(find.text('现在'), findsOneWidget);
    expect(_feather(), findsNothing, reason: '没有滚动进度就不画渐变羽化');

    final offset = tester
        .widget<Transform>(
          find
              .ancestor(of: find.text('现在'), matching: find.byType(Transform))
              .first,
        )
        .transform
        .getTranslation();
    expect(offset.x, closeTo(-6, 0.001), reason: '标题左移一档，文字左缘对齐内容区的 24');
    expect(offset.y, 0);
  });

  testWidgets('主栏顶栏在四个桌面平台上都按各自的顶栏变体排得出标题', (tester) async {
    final progress = ValueNotifier<double>(0);
    addTearDown(progress.dispose);

    for (final platform in const [
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
      TargetPlatform.fuchsia,
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      await tester.pumpWidget(
        _host(
          ZhixinHeaderScrollScope(
            progress: progress,
            child: ZhixinHeader(
              nested: false,
              title: const Text('现在'),
              actions: [
                ZhixinHeaderAction(
                  icon: FLucideIcons.search,
                  tooltip: '查找',
                  onPressed: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.text('现在'),
        findsOneWidget,
        reason: '${platform.name} 上顶栏照常排出标题',
      );
      expect(
        find.byKey(_contentKey),
        findsOneWidget,
        reason: '${platform.name} 上走的是滚动中的那一套顶栏',
      );
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('滚动进度源换掉之后渐变羽化只跟新的这一份走', (tester) async {
    final first = ValueNotifier<double>(0.5);
    final second = ValueNotifier<double>(0);
    addTearDown(first.dispose);
    addTearDown(second.dispose);

    Widget header(ValueNotifier<double> progress) => _host(
      ZhixinHeaderScrollScope(
        progress: progress,
        child: const ZhixinHeader(title: Text('详情')),
      ),
    );

    await tester.pumpWidget(header(first));
    expect(_feather(), findsOneWidget);

    // 进度源换成归零的那一份：羽化随之收起。
    await tester.pumpWidget(header(second));
    await tester.pump();
    expect(_feather(), findsNothing);

    // 旧进度源不再被监听，变化不把羽化叫回来。
    first.value = 0.9;
    await tester.pump();
    expect(_feather(), findsNothing, reason: '旧进度源已经摘掉监听');

    // 新进度源推起来时羽化出现。
    second.value = 0.4;
    await tester.pump();
    expect(_feather(), findsOneWidget);
  });

  testWidgets('高对比度时顶栏羽化只铺一层实色，不再叠渐变', (tester) async {
    final progress = ValueNotifier<double>(0.2);
    addTearDown(progress.dispose);

    await tester.pumpWidget(
      _host(
        ZhixinHeaderScrollScope(
          progress: progress,
          child: const ZhixinHeader(title: Text('详情')),
        ),
        highContrast: true,
      ),
    );
    await tester.pump();

    expect(_feather(), findsOneWidget);
    // 画布照常画：减少透明度时换成一层随进度加浓的实色矩形。
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.takeException(), isNull);
  });

  testWidgets('顶栏顶部留白在放大字号时随标题高度顺延', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      _host(
        Builder(
          builder: (inner) {
            context = inner;
            return const ZhixinHeader(title: Text('详情'));
          },
        ),
      ),
    );

    const nestedHeader = ZhixinHeader(title: Text('详情'));
    const rootHeader = ZhixinHeader(nested: false, title: Text('现在'));
    expect(ZhixinHeader.clearanceFor(nestedHeader), 56);
    expect(ZhixinHeader.clearanceFor(rootHeader), 56);
    // 常规字号下顶栏内容高度低于基准留白，按基准留。
    expect(
      ZhixinHeader.clearanceForContext(context, nestedHeader),
      closeTo(56, 0.001),
    );

    // 两倍字号：标题一行撑到 22 × 2 × 1.3，留白比基准高出 16。
    await tester.pumpWidget(
      _host(
        Builder(
          builder: (inner) {
            context = inner;
            return const ZhixinHeader(title: Text('详情'));
          },
        ),
        textScale: 2,
      ),
    );
    expect(
      ZhixinHeader.clearanceForContext(context, rootHeader),
      closeTo(22 * 2 * 1.3 + 16, 0.001),
    );
    expect(
      ZhixinHeader.clearanceForContext(context, nestedHeader),
      closeTo(20 * 2 * 1.3 + 16, 0.001),
      reason: '二级页标题比主栏小一档，留白按各自字号算',
    );
  });

  testWidgets('主栏羽化与顶栏动作各自隔离在绘制边界内，切换激活态不重建动作节点', (tester) async {
    final progress = ValueNotifier<double>(0.5);
    addTearDown(progress.dispose);

    Widget buildAction({required bool active}) => _host(
      ZhixinHeaderScrollScope(
        progress: progress,
        child: ZhixinHeader(
          nested: false,
          title: const Text('记录'),
          actions: [
            ZhixinHeaderAction(
              icon: FLucideIcons.search,
              tooltip: '查找',
              active: active,
              onPressed: () {},
            ),
          ],
        ),
      ),
    );

    await tester.pumpWidget(buildAction(active: false));
    expect(
      find.ancestor(
        of: find.byType(HeaderScrollFeather),
        matching: find.byType(RepaintBoundary),
      ),
      findsWidgets,
    );
    expect(
      find.descendant(
        of: find.byType(ZhixinHeaderAction),
        matching: find.byType(RepaintBoundary),
      ),
      findsOneWidget,
    );

    final actionElement = tester.element(find.byType(forui.FHeaderAction));
    await tester.pumpWidget(buildAction(active: true));
    expect(
      identical(
        actionElement,
        tester.element(find.byType(forui.FHeaderAction)),
      ),
      isTrue,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
