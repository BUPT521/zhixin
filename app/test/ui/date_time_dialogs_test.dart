import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/date_time_dialogs.dart';
import 'package:zhixin/ui/design/theme.dart';

/// 日期与时间选择：Android 与桌面端的日期走 Forui 现成的月历，时间仍由
/// Material 选择器承担；这里验证范围钳制、月份切换、确认与取消，以及深色
/// 外观与放大字号下的排布。
void main() {
  testWidgets('日期范围之外的日期不可点，确认后返回本地日期', (tester) async {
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
    expect(find.byType(forui.FCalendar), findsOneWidget);
    expect(find.text('选择日期'), findsOneWidget);
    expect(find.text('2026年11月'), findsOneWidget);

    // 初始日期早于范围下界，落在这个月里的一天直接确定时取下界。
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result, DateTime(2026, 11, 12));

    // 范围之外的一天点了也不改选中日期。
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('11'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result, DateTime(2026, 11, 12));

    // 范围之内的一天照常选中。
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('13'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result, DateTime(2026, 11, 13));
  });

  testWidgets('日历可切换月份，取消返回空值', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    DateTime? picked = DateTime(2000, 1, 1);
    await tester.pumpWidget(
      _host((context) async {
        picked = await showZhixinDatePicker(
          context: context,
          initialDate: DateTime(2026, 11, 15),
          firstDate: DateTime(2025, 1, 1),
          lastDate: DateTime(2027, 12, 31),
        );
      }),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('2026年11月'), findsOneWidget);

    // 点标题行进入月份选择，再点 3 月回到该年的日期网格。
    await tester.tap(find.text('2026年11月'));
    await tester.pumpAndSettle();
    expect(find.text('2026年'), findsOneWidget);
    await tester.tap(find.text('3月'));
    await tester.pumpAndSettle();
    expect(find.text('2026年3月'), findsOneWidget);
    expect(find.text('2026年11月15日 周日'), findsOneWidget);

    await tester.tap(find.text('20'));
    await tester.pumpAndSettle();
    expect(find.text('2026年3月20日 周五'), findsOneWidget);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(picked, DateTime(2026, 3, 20));

    // 取消返回空值。
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('20'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(picked, isNull);
  });

  testWidgets('深色外观与放大字号下日期选择不溢出', (tester) async {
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
    expect(find.byType(forui.FCalendar), findsOneWidget);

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

  testWidgets('窄屏日历网格左右对称且切到年份视图不溢出', (tester) async {
    for (final size in const [Size(320, 640), Size(360, 640)]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        _host((context) async {
          await showZhixinDatePicker(
            context: context,
            initialDate: DateTime(2026, 12, 25),
            firstDate: DateTime(2025, 1, 1),
            lastDate: DateTime(2030, 12, 31),
          );
        }),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      final calRect = tester.getRect(find.byType(forui.FCalendar));
      final mon = tester.getRect(find.text('一'));
      final sun = tester.getRect(find.text('日'));
      expect(
        mon.left - calRect.left,
        closeTo(calRect.right - sun.right, 1.0),
        reason: '$size 下星期一与星期日距日历边缘应对称',
      );

      await tester.tap(find.text('2026年12月'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2026年'));
      await tester.pumpAndSettle();
      expect(find.textContaining('2020年'), findsWidgets);
      expect(tester.takeException(), isNull, reason: '$size 年份视图不应溢出');

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    }
    await tester.binding.setSurfaceSize(null);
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
