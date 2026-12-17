import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/date_time_dialogs.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_calendar.dart';

/// 日期与时间选择：Android 与桌面端日期走自研 iOS 风格紧凑日历，时间仍由
/// Material 选择器承担；这里验证范围钳制、翻月与年月切换、确认与取消。
void main() {
  testWidgets('日期选择限制范围，确认后返回本地日期', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    DateTime? result;
    await tester.pumpWidget(
      _host((context) async {
        result = await showZhixinDatePicker(
          context: context,
          initialDate: DateTime(2026, 11, 1),
          firstDate: DateTime(2026, 11, 12),
          lastDate: DateTime(2026, 11, 30),
        );
      }),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.byType(ZhixinDatePickerDialog), findsOneWidget);
    expect(find.text('2026年11月12日'), findsOneWidget);

    // 范围下界之前的日期不可点，点击后胶囊日期保持在 12 日。
    await tester.tap(find.text('5'));
    await tester.pumpAndSettle();
    expect(find.text('2026年11月12日'), findsOneWidget);

    await tester.tap(find.text('12'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result, DateTime(2026, 11, 12));

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('13'));
    await tester.pumpAndSettle();
    expect(find.text('2026年11月13日'), findsOneWidget);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result, DateTime(2026, 11, 13));
  });

  testWidgets('日历支持翻月、年月快捷切换与取消返回空值', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var result = DateTime(2000, 1, 1);
    DateTime? picked;
    await tester.pumpWidget(
      _host((context) async {
        picked = await showZhixinDatePicker(
          context: context,
          initialDate: DateTime(2026, 11, 15),
          firstDate: DateTime(2025, 1, 1),
          lastDate: DateTime(2027, 12, 31),
        );
        result = picked ?? DateTime(1999, 1, 1);
      }),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('2026年11月'), findsOneWidget);

    // 翻到下个月。
    await tester.tap(find.byTooltip('下个月'));
    await tester.pumpAndSettle();
    expect(find.text('2026年12月'), findsOneWidget);

    // 打开年月选择器并切到 2027 年 3 月。
    await tester.tap(find.text('2026年12月'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2027年'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('3月'));
    await tester.pumpAndSettle();
    expect(find.text('2027年3月'), findsOneWidget);

    await tester.tap(find.text('20'));
    await tester.pumpAndSettle();
    expect(find.text('2027年3月20日'), findsOneWidget);

    // 取消返回空值。
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(picked, isNull);
    expect(result, DateTime(1999, 1, 1));
  });

  testWidgets('日历在深色外观与放大字号下不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    DateTime? result;
    await tester.pumpWidget(
      _host(
        (context) async {
          result = await showZhixinDatePicker(
            context: context,
            initialDate: DateTime(2026, 11, 15),
            firstDate: DateTime(2026, 1, 1),
            lastDate: DateTime(2027, 12, 31),
          );
        },
        brightness: Brightness.dark,
        textScale: 1.5,
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.byType(ZhixinDatePickerDialog), findsOneWidget);

    await tester.tap(find.text('2026年11月'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1月'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('8'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    expect(result, DateTime(2026, 1, 8));
    expect(tester.takeException(), isNull);
  });

  testWidgets('时间选择确认返回当前时刻，取消返回空值', (tester) async {
    const initialTime = TimeOfDay(hour: 18, minute: 47);
    TimeOfDay? result;
    await tester.pumpWidget(
      _host((context) async {
        result = await showZhixinTimePicker(
          context: context,
          initialTime: initialTime,
        );
      }),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.byType(TimePickerDialog), findsOneWidget);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result, initialTime);

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
  });

  testWidgets('连续选两次时间时标题说明这次选的是开始还是结束', (tester) async {
    await tester.pumpWidget(
      _host((context) async {
        await showZhixinTimePicker(
          context: context,
          initialTime: const TimeOfDay(hour: 19, minute: 0),
          helpText: '开始时间',
        );
      }),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('开始时间'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    // 不传 helpText 时保持原来的“选择时间”。
    await tester.pumpWidget(
      _host((context) async {
        await showZhixinTimePicker(
          context: context,
          initialTime: const TimeOfDay(hour: 19, minute: 0),
        );
      }),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('选择时间'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  testWidgets('按下日期格立即铺一层底色，划走与抬起都撤回', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _host((context) async {
        await showZhixinDatePicker(
          context: context,
          initialDate: DateTime(2026, 11, 15),
          firstDate: DateTime(2025, 1, 1),
          lastDate: DateTime(2027, 12, 31),
        );
      }),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    final day = find.text('20');
    final cell = find
        .ancestor(of: day, matching: find.byType(PressFeedback))
        .first;
    Color? tint() =>
        (tester
                    .widget<AnimatedContainer>(
                      find.descendant(
                        of: cell,
                        matching: find.byType(AnimatedContainer),
                      ),
                    )
                    .decoration
                as BoxDecoration?)
            ?.color;
    expect(tint(), Colors.transparent);

    // 落指第 0 帧就铺底色，划走超过阈值之后立即撤回。
    final press = await tester.startGesture(tester.getCenter(day));
    await tester.pump();
    expect(tint(), isNot(Colors.transparent));
    await press.moveBy(const Offset(0, 30));
    await tester.pump();
    expect(tint(), Colors.transparent);
    await press.up();
    await tester.pumpAndSettle();
  });

  testWidgets('选中与按下的日期格同色同时，数字字重不随选中变化', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    // 取上一个月打开，月历里没有今天，颜色的断言不受运行当天日期影响。
    final now = DateTime.now();
    final month = DateTime(now.year, now.month - 1);
    await tester.pumpWidget(
      _host((context) async {
        await showZhixinDatePicker(
          context: context,
          initialDate: DateTime(month.year, month.month, 15),
          firstDate: DateTime(month.year - 1, 1, 1),
          lastDate: DateTime(month.year + 1, 12, 31),
        );
      }),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    Color? colorOf(String day) {
      final cell = find
          .ancestor(of: find.text(day), matching: find.byType(PressFeedback))
          .first;
      return tester
          .widget<AnimatedDefaultTextStyle>(
            find.descendant(
              of: cell,
              matching: find.byType(AnimatedDefaultTextStyle),
            ),
          )
          .style
          .color;
    }

    Color? circleOf(String day) {
      final cell = find
          .ancestor(of: find.text(day), matching: find.byType(PressFeedback))
          .first;
      final container = tester.widget<AnimatedContainer>(
        find.descendant(of: cell, matching: find.byType(AnimatedContainer)),
      );
      return (container.decoration as BoxDecoration?)?.color;
    }

    final selectedCircle = circleOf('15');
    expect(selectedCircle, isNotNull);
    expect(selectedCircle, isNot(Colors.transparent));
    final colors = tester
        .element(find.byType(ZhixinDatePickerDialog))
        .zhixin
        .colors;
    expect(colorOf('15'), colors.primary);
    expect(colorOf('20'), colors.onSurface);

    // 落指就同时换上选中那一档圆底与主色数字，不再先出底色、松手才变色。
    final press = await tester.startGesture(tester.getCenter(find.text('20')));
    await tester.pump();
    expect(circleOf('20'), selectedCircle);
    expect(colorOf('20'), colors.primary);
    await press.up();
    await tester.pumpAndSettle();

    // 松手落定之后仍是同一档，旧的那一天底色与数字一起退回。
    expect(circleOf('20'), selectedCircle);
    expect(circleOf('15'), Colors.transparent);
    expect(colorOf('20'), colors.primary);
    expect(colorOf('15'), colors.onSurface);

    // 今天、选中与普通日期的数字字重相同。
    FontWeight? weightOf(String day) => tester
        .widget<AnimatedDefaultTextStyle>(
          find
              .ancestor(
                of: find.text(day),
                matching: find.byType(AnimatedDefaultTextStyle),
              )
              .first,
        )
        .style
        .fontWeight;
    expect(weightOf('20'), weightOf('21'));
    expect(weightOf('15'), weightOf('21'));
  });

  testWidgets('年月选择的按下底色与选中底色相同，文字字重固定', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _host((context) async {
        await showZhixinDatePicker(
          context: context,
          initialDate: DateTime(2026, 11, 15),
          firstDate: DateTime(2025, 1, 1),
          lastDate: DateTime(2027, 12, 31),
        );
      }),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2026年11月'));
    await tester.pumpAndSettle();

    Color? pressedFillOf(String label) {
      final cell = find
          .ancestor(of: find.text(label), matching: find.byType(PressFeedback))
          .first;
      final container = tester.widget<AnimatedContainer>(
        find.descendant(of: cell, matching: find.byType(AnimatedContainer)),
      );
      return (container.decoration as BoxDecoration?)?.color;
    }

    Color? selectedFillOf(String label) {
      // 外层的 AnimatedContainer 内部也包了一层 DecoratedBox，取离文字最近的
      // 那一层，才是这一格自己的底色。
      final box = tester.widget<DecoratedBox>(
        find
            .ancestor(of: find.text(label), matching: find.byType(DecoratedBox))
            .first,
      );
      return (box.decoration as ShapeDecoration).color;
    }

    final monthFill = selectedFillOf('11月');

    Color? colorOf(String label) => tester
        .widget<AnimatedDefaultTextStyle>(
          find
              .ancestor(
                of: find.text(label),
                matching: find.byType(AnimatedDefaultTextStyle),
              )
              .first,
        )
        .style
        .color;
    final colors = tester
        .element(find.byType(ZhixinDatePickerDialog))
        .zhixin
        .colors;

    // 年月两层文字都不因选中改字重。
    FontWeight? weightOf(String label) => tester
        .widget<AnimatedDefaultTextStyle>(
          find
              .ancestor(
                of: find.text(label),
                matching: find.byType(AnimatedDefaultTextStyle),
              )
              .first,
        )
        .style
        .fontWeight;
    expect(weightOf('4月'), weightOf('5月'));
    expect(weightOf('2026年'), weightOf('2027年'));

    // 按下年份与月份时，底色和数字同在第 0 帧换成主色。
    final yearPress = await tester.startGesture(
      tester.getCenter(find.text('2027年')),
    );
    await tester.pump();
    expect(pressedFillOf('2027年'), selectedFillOf('2026年'));
    expect(colorOf('2027年'), colors.primary);
    await yearPress.moveBy(const Offset(0, 30));
    await yearPress.up();
    await tester.pumpAndSettle();

    final press = await tester.startGesture(tester.getCenter(find.text('5月')));
    await tester.pump();
    expect(pressedFillOf('5月'), monthFill);
    expect(colorOf('5月'), colors.primary);
    await press.up();
    await tester.pumpAndSettle();
  });
}

Widget _host(
  ValueChanged<BuildContext> open, {
  Brightness brightness = Brightness.light,
  double textScale = 1.0,
}) => MaterialApp(
  theme: brightness == Brightness.light ? zhixinTheme : zhixinDarkTheme,
  localizationsDelegates: const [
    ...GlobalMaterialLocalizations.delegates,
    forui.FLocalizations.delegate,
  ],
  locale: const Locale('zh', 'CN'),
  supportedLocales: const [Locale('zh', 'CN')],
  builder: (context, home) => MediaQuery(
    data: MediaQuery.of(context)
        .copyWith(textScaler: TextScaler.linear(textScale)),
    child: forui.FTheme(
      data: brightness == Brightness.light
          ? zhixinForuiTheme
          : zhixinDarkForuiTheme,
      child: home!,
    ),
  ),
  home: Builder(
    builder: (context) => Scaffold(
      body: TextButton(onPressed: () => open(context), child: const Text('打开')),
    ),
  ),
);
