import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoDatePicker, CupertinoButton;
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/date_time_dialogs.dart';
import 'package:zhixin/ui/design/theme.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 日期与时间选择的边角：范围整体颠倒时收口到同一天、iOS 滚轮面板的取消与
/// 改值，以及已经过期的截止日期仍停在原日期上。
void main() {
  registerWorkspaceTests();

  Widget host(ValueChanged<BuildContext> open) => MaterialApp(
    theme: zhixinTheme,
    localizationsDelegates: const [
      ...GlobalMaterialLocalizations.delegates,
      forui.FLocalizations.delegate,
    ],
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN')],
    builder: (context, home) =>
        forui.FTheme(data: zhixinForuiTheme, child: home!),
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () => open(context),
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );

  testWidgets('范围整体颠倒时收口到同一天，初始日期也夹到下界', (tester) async {
    DateTime? result;
    await tester.pumpWidget(
      host((context) async {
        result = await showZhixinDatePicker(
          context: context,
          initialDate: DateTime(2020, 1, 1),
          firstDate: DateTime(2026, 11, 12),
          lastDate: DateTime(2026, 11, 1),
        );
      }),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('选择日期'), findsOneWidget);
    expect(find.text('2026年11月'), findsOneWidget);

    // 初始日期早于下界，落在下界这一天；上界早于下界时也收成这一天。
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result, DateTime(2026, 11, 12));
  });

  testWidgets('iOS 滚轮面板取消交出空值，改过滚轮之后确定交出改后的值', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    DateTime? pickedDate = DateTime(2000);
    TimeOfDay? pickedTime;
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        localizationsDelegates: const [
          ...GlobalMaterialLocalizations.delegates,
          forui.FLocalizations.delegate,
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
                      initialDate: DateTime(2026, 11, 12),
                      firstDate: DateTime(2026, 11, 1),
                      lastDate: DateTime(2026, 11, 30),
                    );
                  },
                  child: const Text('选日期并取消'),
                ),
                TextButton(
                  onPressed: () async {
                    pickedDate = await showZhixinDatePicker(
                      context: context,
                      initialDate: DateTime(2026, 11, 12),
                      firstDate: DateTime(2026, 11, 1),
                      lastDate: DateTime(2026, 11, 30),
                    );
                  },
                  child: const Text('选日期并改值'),
                ),
                TextButton(
                  onPressed: () async {
                    pickedTime = await showZhixinTimePicker(
                      context: context,
                      initialTime: const TimeOfDay(hour: 19, minute: 30),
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

    // 取消：交回空值，不改调用方原来的取值。
    await tester.tap(find.text('选日期并取消'));
    await tester.pumpAndSettle();
    expect(find.byType(CupertinoDatePicker), findsOneWidget);
    expect(find.byType(CupertinoButton), findsNWidgets(2));
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(pickedDate, isNull);

    // 改滚轮：滚轮回调交出带时刻的日期，面板按当天交出。
    await tester.tap(find.text('选日期并改值'));
    await tester.pumpAndSettle();
    tester
        .widget<CupertinoDatePicker>(find.byType(CupertinoDatePicker))
        .onDateTimeChanged(DateTime(2026, 11, 20, 15, 30));
    await tester.pump();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(pickedDate, DateTime(2026, 11, 20), reason: '滚轮给出的时刻并对齐到当天');

    // 时间滚轮只取时与分。
    await tester.tap(find.text('选时间'));
    await tester.pumpAndSettle();
    tester
        .widget<CupertinoDatePicker>(find.byType(CupertinoDatePicker))
        .onDateTimeChanged(DateTime(2000, 1, 1, 8, 5));
    await tester.pump();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(pickedTime, const TimeOfDay(hour: 8, minute: 5));
  });

  testWidgets('可选范围整体在将来时不显示今天，日历从初始月份打开', (tester) async {
    final year = DateTime.now().year + 1;
    DateTime? result;
    await tester.pumpWidget(
      host((context) async {
        result = await showZhixinDatePicker(
          context: context,
          initialDate: DateTime(year, 6, 1),
          firstDate: DateTime(year, 1, 1),
          lastDate: DateTime(year, 12, 31),
        );
      }),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    // 今天不在可选范围里：月历照常按初始日期所在的月份排。
    expect(find.text('今天'), findsNothing);
    expect(find.text('$year年6月'), findsOneWidget);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result, DateTime(year, 6, 1));
  });

  testWidgets('已经过期的截止日期停在原日期上，没有截止日期时从今天算起', (tester) async {
    useFakeSecureStorage();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    DateTime? overdue;
    DateTime? absent;

    scope = await pumpAppScope(
      tester,
      size: const Size(420, 1000),
      home: Builder(
        builder: (context) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                onPressed: () async {
                  overdue = await showDueDatePicker(
                    context,
                    DateTime(2020, 5, 6),
                  );
                },
                child: const Text('选已过期的截止日期'),
              ),
              TextButton(
                onPressed: () async {
                  absent = await showDueDatePicker(context, null);
                },
                child: const Text('选空截止日期'),
              ),
            ],
          ),
        ),
      ),
    );

    // 原来的截止日期已经过期：不跳到今天，仍停在 2020-05-06 这一天。
    await tester.tap(find.text('选已过期的截止日期'));
    await tester.pumpAndSettle();
    expect(find.text('选择日期'), findsOneWidget);
    expect(find.text('2020年5月'), findsOneWidget);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(overdue, DateTime(2020, 5, 6));

    await tester.tap(find.text('选已过期的截止日期'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2020年5月'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2020年'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('今天'));
    await tester.pumpAndSettle();
    expect(find.text('${today.year}年${today.month}月'), findsOneWidget);
    expect(overdue, DateTime(2020, 5, 6), reason: '点今天后仍需确认');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(overdue, today);

    // 没有截止日期时初始值取今天，范围也从今天起算。
    await tester.tap(find.text('选空截止日期'));
    await tester.pumpAndSettle();
    expect(find.text('${today.year}年${today.month}月'), findsOneWidget);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(absent, today);
  });
}
