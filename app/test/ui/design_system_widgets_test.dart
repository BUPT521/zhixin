import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';
import 'package:zhixin/ui/design/zhixin_composer.dart';
import 'package:zhixin/ui/design/zhixin_form.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';

/// 统一后的公共控件：自动分页、筛选菜单与表单字段。
Widget _host(Widget child) => forui.FTheme(
  data: zhixinForuiTheme,
  child: MaterialApp(
    home: Scaffold(body: Center(child: child)),
  ),
);

/// 一段文字当前的透明度。
double _opacityOf(WidgetTester tester, Finder finder) => tester
    .widget<FadeTransition>(
      find.ancestor(of: finder, matching: find.byType(FadeTransition)).first,
    )
    .opacity
    .value;

void main() {
  group('自动分页', () {
    testWidgets('滚到离底部一屏以内时读下一页，读完之前不重复触发', (tester) async {
      var loads = 0;
      var enabled = true;
      await tester.pumpWidget(
        _host(
          SizedBox(
            height: 320,
            child: StatefulBuilder(
              builder: (context, setState) => AutoLoadMore(
                enabled: enabled,
                onLoadMore: () {
                  loads++;
                  setState(() => enabled = false);
                },
                child: ListView(
                  children: [
                    for (var row = 0; row < 40; row++)
                      SizedBox(height: 40, child: Text('第 $row 条')),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      expect(loads, 0, reason: '还没滚动时不该预取');

      await tester.drag(find.byType(ListView), const Offset(0, -4000));
      await tester.pump();
      await tester.pump();
      expect(loads, 1);

      // 正在读时 enabled 为假，继续滚动不会再发一次。
      await tester.drag(find.byType(ListView), const Offset(0, -400));
      await tester.pump();
      expect(loads, 1);
    });

    testWidgets('没有下一页时滚到底部也不触发', (tester) async {
      var loads = 0;
      await tester.pumpWidget(
        _host(
          SizedBox(
            height: 320,
            child: AutoLoadMore(
              enabled: false,
              onLoadMore: () => loads++,
              child: ListView(
                children: [
                  for (var row = 0; row < 40; row++)
                    SizedBox(height: 40, child: Text('第 $row 条')),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.drag(find.byType(ListView), const Offset(0, -4000));
      await tester.pump();
      expect(loads, 0);
    });
  });

  group('表单字段', () {
    testWidgets('日期字段有字段标题与日历图标，错误写在按钮下方', (tester) async {
      var pressed = 0;
      await tester.pumpWidget(
        _host(
          ZhixinDateField(
            label: '截止日期（可选）',
            text: '选择日期',
            onPressed: () => pressed++,
            error: '先选一个日期',
          ),
        ),
      );
      expect(find.text('截止日期（可选）'), findsOneWidget);
      expect(find.text('选择日期'), findsOneWidget);
      expect(find.byIcon(FLucideIcons.calendarDays), findsOneWidget);
      expect(find.text('先选一个日期'), findsOneWidget);

      await tester.tap(find.text('选择日期'));
      await tester.pumpAndSettle();
      expect(pressed, 1);
    });

    testWidgets('非文本字段的错误行由统一的字段容器给出', (tester) async {
      await tester.pumpWidget(
        _host(
          const ZhixinFormField(
            label: '类别',
            error: '类别不能为空',
            child: Text('某个选择框'),
          ),
        ),
      );
      expect(find.text('类别'), findsOneWidget);
      expect(find.text('某个选择框'), findsOneWidget);
      expect(find.text('类别不能为空'), findsOneWidget);
    });
  });

  group('分组行', () {
    testWidgets('标题可以换成带共享元素转场的控件，文字样式沿用这一行', (tester) async {
      await tester.pumpWidget(
        _host(
          GroupCard(
            children: [
              GroupRow(
                icon: FLucideIcons.route,
                title: '系统学习',
                titleWidget: ZhixinHeroStub(child: const Text('期末复习')),
                subtitle: '3 步 · 进行中',
                onPress: () {},
              ),
            ],
          ),
        ),
      );
      expect(find.text('系统学习'), findsNothing);
      expect(find.text('期末复习'), findsOneWidget);
      expect(find.text('3 步 · 进行中'), findsOneWidget);
    });

    testWidgets('分组卡片深浅两套都不画外框，靠填充色与页面分层', (tester) async {
      for (final theme in [zhixinForuiTheme, zhixinDarkForuiTheme]) {
        await tester.pumpWidget(
          forui.FTheme(
            data: theme,
            child: MaterialApp(
              home: Scaffold(
                body: GroupCard(
                  children: [
                    GroupRow(title: '第一行', onPress: () {}),
                    GroupRow(title: '第二行', onPress: () {}),
                  ],
                ),
              ),
            ),
          ),
        );
        final decoration =
            tester
                    .widget<DecoratedBox>(
                      find
                          .descendant(
                            of: find.byType(GroupCard),
                            matching: find.byType(DecoratedBox),
                          )
                          .first,
                    )
                    .decoration
                as ShapeDecoration;
        expect(
          (decoration.shape as RoundedSuperellipseBorder).side,
          BorderSide.none,
        );
      }
    });

    testWidgets('行首可以换成大图标，说明可以换成状态标签与摘要', (tester) async {
      await tester.pumpWidget(
        _host(
          GroupCard(
            children: [
              GroupRow(
                leading: const LeadingIcon(FLucideIcons.notebookPen),
                title: '期末复习',
                titleWidget: const Text('期末复习'),
                subtitleWidget: const TagRow(
                  children: [StatusTag('题目'), StatusTag('对')],
                ),
                onPress: () {},
              ),
            ],
          ),
        ),
      );
      expect(find.byType(LeadingIcon), findsOneWidget);
      expect(find.text('期末复习'), findsOneWidget);
      expect(find.text('题目'), findsOneWidget);
      expect(find.byType(HairlineDivider), findsNothing, reason: '只有一行时不画分隔线');
    });

    testWidgets('等数据出现的行收在 GroupReveal 里，收起时不画分隔线', (tester) async {
      Widget build(bool signedIn) => _host(
        GroupCard(
          children: [
            GroupReveal(
              visible: signedIn,
              child: GroupRow(title: '云端备份', onPress: () {}),
            ),
            GroupRow(title: '数据版本', onPress: () {}),
          ],
        ),
      );

      // 收起时这一行不建、不占位置，也不在“数据版本”上方留下一条线。
      await tester.pumpWidget(build(false));
      expect(find.text('云端备份'), findsNothing);
      expect(find.byType(HairlineDivider), findsNothing);
      expect(find.text('数据版本'), findsOneWidget);

      // 出现时按高度展开，分隔线跟着这一行走。
      await tester.pumpWidget(build(true));
      await tester.pumpAndSettle();
      expect(find.text('云端备份'), findsOneWidget);
      expect(find.byType(HairlineDivider), findsOneWidget);
    });

    testWidgets('只读行可以省略行首图标与行尾箭头', (tester) async {
      await tester.pumpWidget(
        _host(
          GroupCard(
            children: [
              GroupRow(
                leading: const SizedBox(width: 20, child: Text('1')),
                title: '阅读条件概率的定义',
                subtitle: '第 1 页',
                onPress: null,
                mutedWhenDisabled: false,
                chevron: false,
              ),
            ],
          ),
        ),
      );
      expect(find.text('阅读条件概率的定义'), findsOneWidget);
      expect(find.byIcon(FLucideIcons.chevronRight), findsNothing);
    });

    testWidgets('浮层菜单行沿用分组行的字号与留白，选中时画对勾', (tester) async {
      await tester.pumpWidget(
        _host(
          forui.FTileGroup(
            children: [
              GroupMenuRow(title: '拍摄照片', onPress: () {}),
              GroupMenuRow(
                title: '从相册选择',
                subtitle: '最近的照片',
                selected: true,
                onPress: () {},
              ),
            ],
          ),
        ),
      );
      expect(find.text('拍摄照片'), findsOneWidget);
      expect(find.text('最近的照片'), findsOneWidget);
      expect(find.byIcon(FLucideIcons.check), findsOneWidget);
      final tiles = tester.widgetList<forui.FTile>(find.byType(forui.FTile));
      expect(tiles.length, 2);
      expect(tiles.last.selected, isTrue);
    });

    testWidgets('浮层菜单按最宽的一项定宽，长选项不会被挤窄', (tester) async {
      await tester.pumpWidget(
        _host(
          forui.FPopoverMenu.tiles(
            builder: (context, controller, _) => forui.FButton(
              onPress: controller.toggle,
              child: const Text('打开菜单'),
            ),
            menuBuilder: (context, controller, _) => [
              forui.FTileGroup(
                children: [
                  GroupMenuRow(title: '拍摄照片', onPress: () {}),
                  GroupMenuRow(title: '从相册选择一张最近的照片', onPress: () {}),
                ],
              ),
            ],
          ),
        ),
      );
      await tester.tap(find.text('打开菜单'));
      await tester.pumpAndSettle();
      final row = find.ancestor(
        of: find.text('从相册选择一张最近的照片'),
        matching: find.byType(GroupMenuRow),
      );
      expect(tester.getSize(row).width, greaterThan(180));
    });
  });

  group('提问输入条', () {
    testWidgets('首页输入条不随聚焦换描边', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _host(
          ComposerFrame(
            child: ComposerBar(
              controller: controller,
              hint: '输入问题…',
              onSend: () {},
            ),
          ),
        ),
      );
      final theme = tester.element(find.byType(ComposerFrame)).zhixin;
      RoundedSuperellipseBorder frameShape() {
        final decoration =
            tester
                    .widget<AnimatedContainer>(
                      find
                          .descendant(
                            of: find.byType(ComposerFrame),
                            matching: find.byType(AnimatedContainer),
                          )
                          .first,
                    )
                    .decoration
                as ShapeDecoration;
        return decoration.shape as RoundedSuperellipseBorder;
      }

      expect(frameShape().side.color, theme.colors.card);
      await tester.tap(find.byType(forui.FTextField));
      await tester.pumpAndSettle();
      expect(
        frameShape().side.color,
        theme.colors.card,
        reason: '聚焦不换描边，光标本身已经说明正在输入',
      );
    });

    testWidgets('首页与讨论页共用一条输入行：占位说明、图片入口、发送与停止', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      var sent = 0;
      var stopped = 0;
      var picked = 0;
      Widget bar({bool sending = false}) => _host(
        ComposerFrame(
          child: ComposerBar(
            controller: controller,
            hint: '输入问题…',
            onSend: sending ? null : () => sent++,
            sending: sending,
            onStop: () => stopped++,
            onPickImage: () => picked++,
          ),
        ),
      );

      await tester.pumpWidget(bar());
      expect(find.text('输入问题…'), findsOneWidget);
      await tester.tap(find.byIcon(FLucideIcons.plus));
      await tester.pumpAndSettle();
      expect(picked, 1);
      await tester.tap(find.byIcon(FLucideIcons.arrowUp));
      await tester.pumpAndSettle();
      expect(sent, 1);

      await tester.pumpWidget(bar(sending: true));
      expect(find.byIcon(FLucideIcons.square), findsOneWidget);
      await tester.tap(find.byIcon(FLucideIcons.square));
      await tester.pumpAndSettle();
      expect(stopped, 1);
      expect(sent, 1);
    });

    testWidgets('单行输入条与表单等高、图标与文字同一中线、发送按钮为正圆且深色用输入表面', (tester) async {
      final controller = TextEditingController(text: '示例问题');
      addTearDown(controller.dispose);

      Widget buildBar(forui.FThemeData theme) => forui.FTheme(
        data: theme,
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: ComposerFrame(
                child: ComposerBar(
                  controller: controller,
                  hint: '输入问题…',
                  onSend: () {},
                  onPickImage: () {},
                ),
              ),
            ),
          ),
        ),
      );

      await tester.pumpWidget(buildBar(zhixinForuiTheme));
      final frameRect = tester.getRect(find.byType(ComposerFrame));
      expect(frameRect.height, closeTo(ZhixinSpace.fieldHeight, 0.5));

      final imageCenter = tester.getCenter(find.byIcon(FLucideIcons.plus));
      final sendCenter = tester.getCenter(find.byIcon(FLucideIcons.arrowUp));
      final textCenter = tester.getCenter(find.byType(EditableText));
      expect(imageCenter.dy, closeTo(frameRect.center.dy, 1.0));
      expect(sendCenter.dy, closeTo(frameRect.center.dy, 1.0));
      expect(textCenter.dy, closeTo(frameRect.center.dy, 1.5));

      final sendButton = tester.getRect(find.bySemanticsLabel('发送'));
      expect(sendButton.width, 44);
      expect(sendButton.height, 44);
      final disk = find.descendant(
        of: find.bySemanticsLabel('发送'),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox &&
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).shape == BoxShape.circle,
        ),
      );
      expect(tester.getSize(disk), const Size.square(36));
      expect(tester.getCenter(disk), sendButton.center);

      await tester.pumpWidget(buildBar(zhixinDarkForuiTheme));
      await tester.pumpAndSettle();
      final darkTheme = tester.element(find.byType(ComposerFrame)).zhixin;
      final decoration =
          tester
                  .widget<AnimatedContainer>(
                    find
                        .descendant(
                          of: find.byType(ComposerFrame),
                          matching: find.byType(AnimatedContainer),
                        )
                        .first,
                  )
                  .decoration
              as ShapeDecoration;
      expect(decoration.color, darkTheme.colors.field);
      expect(decoration.shadows, isNull);
    });

    testWidgets('空态与发送态切换仅在空/非空翻转时重建右侧按钮并隔离外框重绘', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _host(
          ComposerFrame(
            child: ComposerBar(
              controller: controller,
              hint: '输入问题…',
              onSend: () {},
              onEmptyAction: () {},
              emptyActionKey: const ValueKey('test-empty'),
              sendKey: const ValueKey('test-send'),
            ),
          ),
        ),
      );
      // ComposerFrame 与 ComposerBar 之间存在独立的 RepaintBoundary，避免按钮状态变化时重绘外框。
      final boundaryFinder = find.descendant(
        of: find.byType(ComposerFrame),
        matching: find.byWidgetPredicate(
          (widget) => widget is RepaintBoundary && widget.child is ComposerBar,
        ),
      );
      expect(boundaryFinder, findsOneWidget);

      // 纯空白与仅移动光标不切换按钮状态。
      controller.text = '   ';
      await tester.pump();
      expect(find.byKey(const ValueKey('test-empty')), findsOneWidget);
      expect(find.byKey(const ValueKey('test-send')), findsNothing);

      controller.selection = const TextSelection.collapsed(offset: 1);
      await tester.pump();
      expect(find.byKey(const ValueKey('test-empty')), findsOneWidget);

      // 首字非空（英文/汉字/前导空白后正文）切换到发送态。
      controller.text = '你好';
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('test-send')), findsOneWidget);
      expect(find.byKey(const ValueKey('test-empty')), findsNothing);

      // 连续输入与光标移动不得标记右侧按钮或外框重建。
      final sendElement = tester.element(
        find.byKey(const ValueKey('test-send')),
      );
      final frameElement = tester.element(find.byType(ComposerFrame));
      final trailingElement = sendElement;
      final rebuilt = <Element>[];
      final previousCallback = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        if (identical(element, trailingElement) ||
            identical(element, frameElement)) {
          rebuilt.add(element);
        }
        previousCallback?.call(element, builtOnce);
      };
      addTearDown(() => debugOnRebuildDirtyWidget = previousCallback);

      controller.text = '你好世界';
      expect(sendElement.dirty, isFalse);
      controller.selection = const TextSelection.collapsed(offset: 2);
      expect(sendElement.dirty, isFalse);
      controller.text = 'hello world';
      expect(sendElement.dirty, isFalse);
      await tester.pump();
      expect(find.byKey(const ValueKey('test-send')), findsOneWidget);
      expect(rebuilt, isEmpty);

      // 回到全角空白后切回空态动作。
      controller.text = '\u3000';
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('test-empty')), findsOneWidget);
      expect(find.byKey(const ValueKey('test-send')), findsNothing);

      // 前导空白加非空白字符仍视为可发送。
      controller.text = '  x';
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('test-send')), findsOneWidget);
    });
  });

  group('密码字段', () {
    testWidgets('默认隐藏输入内容，右侧按钮可切换明文', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _host(
          ZhixinPasswordField(
            controller: controller,
            label: '密码',
            hint: '至少 8 位',
          ),
        ),
      );
      expect(find.text('密码'), findsOneWidget);
      expect(find.text('至少 8 位'), findsOneWidget);
      var editable = tester.widget<EditableText>(find.byType(EditableText));
      expect(editable.obscureText, isTrue);

      await tester.tap(find.byType(forui.FButton));
      await tester.pumpAndSettle();
      editable = tester.widget<EditableText>(find.byType(EditableText));
      expect(editable.obscureText, isFalse, reason: '切换之后显示明文');
    });

    testWidgets('错误文字由字段本身给出，写在输入框下方', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _host(
          ZhixinPasswordField(
            controller: controller,
            label: '当前密码',
            error: '请输入当前密码。',
          ),
        ),
      );
      // Forui 的字段错误态在下一帧由内部状态控制器更新，展开动画之后再断言。
      await tester.pumpAndSettle();
      expect(find.text('请输入当前密码。'), findsOneWidget);
    });
  });

  group('搜索框', () {
    testWidgets('底面取卡片色，两端是半圆胶囊，聚焦与错误之外不画描边', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _host(ZhixinSearchField(controller: controller, hint: '搜索记录')),
      );

      final context = tester.element(find.byType(ZhixinSearchField));
      final theme = context.zhixin;
      expect(tester.getSize(find.byType(InputDecorator)).height, 48);
      await tester.enterText(find.byType(EditableText), '查找');
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(InputDecorator)).height, 48);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).style.fontSize,
        15,
      );
      final field = tester.widget<forui.FTextField>(
        find.byType(forui.FTextField),
      );
      final style = field.style(forui.FTheme.of(context).textFieldStyles.md);
      // 搜索框落在页面底色上，底面取卡片色才浮得出来；表单里的输入框取的是
      // 主题给的那一档填充面，两者不是同一个颜色。
      expect(style.color.base, theme.colors.card);
      expect(style.color.base, isNot(theme.colors.field));
      final idle = style.border.base as OutlineInputBorder;
      expect(idle.borderSide.color, style.color.base);
      expect(idle.borderRadius, theme.radius.field);
      expect(theme.radius.field.topLeft.x, ZhixinSpace.fieldHeight / 2);
      expect(
        (style.border.resolve({
          forui.FTextFieldVariant.focused,
        }) as OutlineInputBorder).borderSide.color,
        style.color.base,
        reason: '聚焦不换描边',
      );
      expect(
        (style.border.resolve({
          forui.FTextFieldVariant.error,
        }) as OutlineInputBorder).borderSide.color,
        theme.colors.error,
      );
    });
  });

  group('忙碌与局部空态', () {
    testWidgets('分节进度在同一间距内停满最短时间，标题与按钮位置不变', (tester) async {
      Widget page(bool busy) => _host(
        Column(
          children: [
            const Text('标题'),
            BusyLine(visible: busy),
            const Text('提交'),
          ],
        ),
      );
      await tester.pumpWidget(page(false));
      final before = tester.getRect(find.text('提交'));
      expect(find.byType(forui.FProgress), findsNothing);
      await tester.pumpWidget(page(true));
      expect(find.byType(forui.FProgress), findsOneWidget);
      expect(tester.getRect(find.text('提交')), before);
      await tester.pumpWidget(page(false));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(forui.FProgress), findsOneWidget);
      expect(tester.getRect(find.text('提交')), before);
      await tester.pump(const ZhixinMotion().loadingHold);
      expect(find.byType(forui.FProgress), findsNothing);
      expect(tester.getRect(find.text('提交')), before);
    });

    testWidgets('分页按钮、等待与恢复等高，等待期间不会重复提交', (tester) async {
      var calls = 0;
      Widget page(bool loading) => _host(
        LoadMoreFooter(
          label: '读取更多题目',
          loading: loading,
          onPressed: () => calls++,
        ),
      );
      final footer = find.byType(LoadMoreFooter);
      await tester.pumpWidget(page(false));
      final before = tester.getRect(footer);
      await tester.pumpWidget(page(true));
      expect(tester.getRect(footer), before);
      await tester.tap(
        find.byType(forui.FCircularProgress),
        warnIfMissed: false,
      );
      expect(calls, 0);
      await tester.pumpWidget(page(false));
      await tester.pump(const ZhixinMotion().loadingHold);
      expect(tester.getRect(footer), before);
      await tester.tap(find.text('读取更多题目'));
      await tester.pumpAndSettle();
      expect(calls, 1);
    });

    testWidgets('短错误复用多行说明的高度，读屏只播报当前错误', (tester) async {
      const helper = '验证码十分钟内有效，未收到时请检查垃圾邮件。';
      const message = '请输入六位数字';
      Widget page(String? error) => _host(
        SizedBox(
          width: 146,
          child: Column(
            children: [
              FormMessage(error: error, helper: helper),
              const Text('确认'),
            ],
          ),
        ),
      );
      await tester.pumpWidget(page(null));
      final before = tester.getRect(find.text('确认'));
      await tester.pumpWidget(page(message));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.text('确认')), before);
      expect(find.bySemanticsLabel(helper), findsNothing);
      expect(find.bySemanticsLabel(message), findsOneWidget);
    });

    testWidgets('短错误不移动输入框，窄屏大字时长错误完整换行且只读一次', (tester) async {
      Widget page(String? error, {double scale = 1}) => _host(
        MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: SizedBox(
            width: 230,
            child: forui.FTextField(
              label: ZhixinFieldLabel('名称', error: error),
              error: fieldErrorMarker(error),
            ),
          ),
        ),
      );
      await tester.pumpWidget(page(null));
      final before = tester.getRect(find.byType(EditableText));
      await tester.pumpWidget(page('请填写名称'));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byType(EditableText)), before);
      const long = '这个名称已经使用，请填写其他名称后再保存';
      await tester.pumpWidget(page(long, scale: 1.8));
      await tester.pumpAndSettle();
      expect(find.text(long), findsOneWidget);
      expect(
        tester.getBottomLeft(find.text(long)).dy,
        lessThan(tester.getTopLeft(find.byType(EditableText)).dy),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(page(null));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byType(EditableText)), before);
    });

    testWidgets('状态标签换说法时淡入，标签宽度跟着新文字走', (tester) async {
      await tester.pumpWidget(
        _host(const StatusTag('空闲', tone: TagTone.muted)),
      );
      final narrow = tester.getSize(find.byType(StatusTag)).width;

      await tester.pumpWidget(
        _host(const StatusTag('同步中', tone: TagTone.accent)),
      );
      await tester.pump(const Duration(milliseconds: 40));

      expect(find.text('空闲'), findsNothing, reason: '旧的状态不留在布局里');
      expect(find.text('同步中'), findsOneWidget);
      expect(_opacityOf(tester, find.text('同步中')), lessThan(1));
      expect(
        tester.getSize(find.byType(StatusTag)).width,
        greaterThan(narrow),
        reason: '标签宽度从旧文字的宽度过渡到新文字',
      );

      await tester.pumpAndSettle();
      expect(_opacityOf(tester, find.text('同步中')), 1);
    });

    testWidgets('文字不变的状态标签不挂切换动画', (tester) async {
      await tester.pumpWidget(
        _host(const StatusTag('空闲', tone: TagTone.muted, animated: false)),
      );
      expect(find.byType(AnimatedSwitcher), findsNothing);
      expect(find.byType(AnimatedSize), findsNothing);
      expect(find.text('空闲'), findsOneWidget);
    });

    testWidgets('局部空态只写一句说明，不套卡片', (tester) async {
      await tester.pumpWidget(
        _host(
          const EmptyHint(
            message: '提交答案后，这里会显示作答记录。',
            icon: FLucideIcons.history,
          ),
        ),
      );
      expect(find.text('提交答案后，这里会显示作答记录。'), findsOneWidget);
      expect(find.byType(forui.FCard), findsNothing);
    });
  });

  group('列表按下即时高亮', () {
    testWidgets('主题关闭水波纹，GroupRow 落指立即高亮且滑动时撤回', (tester) async {
      expect(zhixinTheme.splashFactory, NoSplash.splashFactory);
      var tapped = 0;
      await tester.pumpWidget(
        _host(
          ListView(
            children: [
              GroupCard(
                children: [GroupRow(title: '设置', onPress: () => tapped++)],
              ),
            ],
          ),
        ),
      );

      final containerFinder = find.descendant(
        of: find.byType(GroupRow),
        matching: find.byType(AnimatedContainer),
      );
      Color? bg() =>
          (tester.widget<AnimatedContainer>(containerFinder).decoration
                  as BoxDecoration?)
              ?.color;

      expect(bg(), Colors.transparent);

      // 落指第 0 帧即显高亮，不等水波纹 100ms 延迟。
      final tap = await tester.startGesture(tester.getCenter(find.text('设置')));
      await tester.pump();
      expect(bg(), isNot(Colors.transparent));
      await tap.up();
      await tester.pumpAndSettle();
      expect(tapped, 1);
      expect(bg(), Colors.transparent);

      // 开始纵向滑动超过阈值时立即撤回高亮，不触发点击。
      final drag = await tester.startGesture(tester.getCenter(find.text('设置')));
      await tester.pump();
      expect(bg(), isNot(Colors.transparent));
      await drag.moveBy(const Offset(0, -30));
      await tester.pump();
      expect(bg(), Colors.transparent);
      await drag.up();
      await tester.pumpAndSettle();
      expect(tapped, 1);
    });

    testWidgets('点击 GroupRow 行尾交互按钮不点亮整行，点击纯图标行尾仍正常高亮', (tester) async {
      var rowTapped = 0;
      var actionTapped = 0;
      await tester.pumpWidget(
        _host(
          ListView(
            children: [
              GroupCard(
                children: [
                  GroupRow(
                    key: const ValueKey('row-with-button'),
                    title: '带菜单的行',
                    onPress: () => rowTapped++,
                    suffix: ZhixinIconButton(
                      tooltip: '更多',
                      icon: FLucideIcons.ellipsis,
                      onPressed: () => actionTapped++,
                    ),
                  ),
                  GroupRow(
                    key: const ValueKey('row-with-icon'),
                    title: '纯图标行尾',
                    onPress: () => rowTapped++,
                    suffix: const Icon(FLucideIcons.chevronRight, size: 16),
                  ),
                ],
              ),
            ],
          ),
        ),
      );

      Color? rowBg(Key key) =>
          (tester
                      .widget<AnimatedContainer>(
                        find.descendant(
                          of: find.byKey(key),
                          matching: find.byType(AnimatedContainer),
                        ),
                      )
                      .decoration
                  as BoxDecoration?)
              ?.color;

      // 按下行尾独立按钮时整行保持透明，抬起只触发行尾按钮。
      final btnPress = await tester.startGesture(
        tester.getCenter(find.byIcon(FLucideIcons.ellipsis)),
      );
      await tester.pump();
      expect(rowBg(const ValueKey('row-with-button')), Colors.transparent);
      await btnPress.up();
      await tester.pumpAndSettle();
      expect(actionTapped, 1);
      expect(rowTapped, 0);

      // 按下纯展示图标行尾时整行立即高亮并触发行点击。
      final iconPress = await tester.startGesture(
        tester.getCenter(find.byIcon(FLucideIcons.chevronRight)),
      );
      await tester.pump();
      expect(rowBg(const ValueKey('row-with-icon')), isNot(Colors.transparent));
      await iconPress.up();
      await tester.pumpAndSettle();
      expect(rowTapped, 1);
    });

    testWidgets('SliverGroupCard 按视口懒加载长列表且仅首尾切片裁切圆角', (tester) async {
      final built = <int>[];
      await tester.pumpWidget(
        _host(
          CustomScrollView(
            slivers: [
              SliverGroupCard(
                itemCount: 100,
                itemBuilder: (context, index) {
                  built.add(index);
                  return GroupRow(
                    key: ValueKey('lazy-row-$index'),
                    title: '第 $index 项',
                    onPress: () {},
                  );
                },
              ),
            ],
          ),
        ),
      );
      expect(built.length, lessThan(25));
      expect(built, contains(0));
      expect(built, isNot(contains(99)));
      // 首行带圆角裁切与无分隔线，中间行无 ClipRSuperellipse 且带分隔线。
      expect(
        find.descendant(
          of: find
              .ancestor(
                of: find.byKey(const ValueKey('lazy-row-0')),
                matching: find.byType(GroupCardSlice),
              )
              .first,
          matching: find.byType(ClipRSuperellipse),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find
              .ancestor(
                of: find.byKey(const ValueKey('lazy-row-1')),
                matching: find.byType(GroupCardSlice),
              )
              .first,
          matching: find.byType(ClipRSuperellipse),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find
              .ancestor(
                of: find.byKey(const ValueKey('lazy-row-1')),
                matching: find.byType(GroupCardSlice),
              )
              .first,
          matching: find.byType(HairlineDivider),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('附带材料和语音入口时按实际余宽选择单行提问提示', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final (width, hint, expected) in const [
        (360.0, ComposerBar.defaultHint, ComposerBar.defaultHint),
        (280.0, ComposerBar.defaultHint, '输入问题'),
        (220.0, ComposerBar.defaultHint, '提问'),
        (280.0, '补充说明（可选）', '可补充说明'),
        (220.0, '补充说明（可选）', '可选'),
      ]) {
        await tester.pumpWidget(
          _host(
            SizedBox(
              width: width,
              child: QuestionComposer(
                contextItems: const [Text('概率论讲义 · 第 1 页')],
                input: ComposerBar(
                  controller: controller,
                  hint: hint,
                  onPickImage: () {},
                  voiceInput: const SizedBox.square(dimension: 44),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(expected), findsOneWidget);
        expect(
          tester.getSize(find.text(expected)).height,
          lessThanOrEqualTo(
            tester.getSize(find.byType(EditableText)).height + 1,
          ),
        );
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('底栏输入框占位字在 44 高度内垂直居中', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _host(
          ComposerBar(
            controller: controller,
            hint: '输入你的问题',
            fieldKey: const ValueKey('composer-field'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final hintRect = tester.getRect(find.text('输入你的问题'));
      final fieldRect = tester.getRect(
        find.descendant(
          of: find.byKey(const ValueKey('composer-field')),
          matching: find.byType(InputDecorator),
        ),
      );
      expect(hintRect.center.dy, closeTo(fieldRect.center.dy, 0.2));
    });
  });
}

/// 测试里替代 `ZhixinHero`：只检验 GroupRow 把标题控件放进这一行，
/// 不引入跨页转场需要的那一整套 Navigator 与会话。
class ZhixinHeroStub extends StatelessWidget {
  const ZhixinHeroStub({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
