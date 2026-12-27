import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/models/write_result.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';
import 'package:zhixin/ui/features/plan_dialogs.dart';

import '../support/ui_harness.dart';

/// 新建与修改待办的对话框：名称必填，开始日期与开始时刻都可留空；交出草稿时
/// 只选日期是设备本地当天零点，选了时刻是带时分的时刻（清单 B10）。
void main() {
  ItemDraft? result;

  setUp(() => result = null);

  Widget app({PlanItem? initial, String? suggestedTitle}) => pageHost(
    Builder(
      builder: (context) => Center(
        child: TextButton(
          onPressed: () async {
            await showZhixinDialog<WriteResult>(
              context: context,
              builder: (_) => ItemDialog(
                initial: initial,
                suggestedTitle: suggestedTitle,
                onSave: (draft) async {
                  result = draft;
                  return const WriteResult.applied();
                },
              ),
            );
          },
          child: const Text('打开待办'),
        ),
      ),
    ),
    scaffold: true,
  );

  Finder titleField() => find.descendant(
    of: find.widgetWithText(forui.FTextField, '待办名称'),
    matching: find.byType(EditableText),
  );

  /// 字段行里的日期或时刻按钮：点按打开对应的选择器，清除动作另有一颗按钮。
  forui.FButton fieldButton(WidgetTester tester, String text) =>
      tester.widget<forui.FButton>(find.widgetWithText(forui.FButton, text));

  for (final size in [const Size(320, 568), const Size(568, 320)]) {
    testWidgets('键盘挤压待办弹窗后仍能读写整行名称并滚到保存 $size', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final tall = size.height > size.width;
      final padding = tall
          ? const FakeViewPadding(top: 52, bottom: 24)
          : const FakeViewPadding(left: 52, bottom: 24);
      tester.view.padding = padding;
      tester.view.viewPadding = padding;
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      await tester.pumpWidget(app());
      await tester.tap(find.text('打开待办'));
      await tester.pumpAndSettle();
      final state = tester.state<EditableTextState>(titleField());
      await tester.enterText(titleField(), '核对公式');
      final keyboard = tall ? 282.0 : 172.0;
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      tester.view.padding = FakeViewPadding(
        top: padding.top,
        left: padding.left,
      );
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.state<EditableTextState>(titleField()), same(state));
      expect(state.widget.focusNode.hasFocus, isTrue);
      expect(state.widget.controller.text, '核对公式');
      await tester.ensureVisible(titleField());
      await tester.pumpAndSettle();
      final scroll = find
          .ancestor(
            of: titleField(),
            matching: find.byType(SingleChildScrollView),
          )
          .first;
      final viewport = tester.getRect(scroll);
      final field = tester.getRect(titleField());
      expect(field.top, greaterThanOrEqualTo(viewport.top - 1));
      expect(field.bottom, lessThanOrEqualTo(viewport.bottom + 1));
      expect(viewport.bottom, lessThanOrEqualTo(size.height - keyboard));
      await tester.ensureVisible(find.text('保存'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(result?.title, '核对公式');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('名称为空时保存留在对话框，补上名称后交出裁剪过的草稿', (tester) async {
    await tester.pumpWidget(app());
    await tester.tap(find.text('打开待办'));
    await tester.pumpAndSettle();
    expect(find.text('新建待办'), findsOneWidget);

    // 保存按钮常亮；没有名称时点按不关闭，问题写在字段下方。
    await tester.tap(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(result, isNull);
    expect(find.text('新建待办'), findsOneWidget);
    expect(find.text('请填写待办名称。'), findsOneWidget);

    // 开始输入就把上一次的校验问题撤掉。
    await tester.enterText(titleField(), '  整理错题  ');
    await tester.pump();
    expect(find.text('请填写待办名称。'), findsNothing);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(result?.title, '整理错题');
    expect(result?.startAt, isNull);
    expect(find.text('新建待办'), findsNothing);
  });

  testWidgets('新建时可以只填名称，选择日期之前不显示时刻', (tester) async {
    await tester.pumpWidget(app());
    await tester.tap(find.text('打开待办'));
    await tester.pumpAndSettle();

    expect(find.text('选择日期'), findsOneWidget);
    expect(find.text('全天'), findsNothing);
    expect(find.text('开始日期（可选）'), findsOneWidget);
    expect(find.text('开始时刻（可选）'), findsNothing);
    expect(fieldButton(tester, '选择日期').onPress, isNotNull);
    expect(find.text('请先选择开始日期'), findsNothing);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(result, isNull, reason: '名称没写时仍然留在对话框');
  });

  testWidgets('修改只选日期的待办时回显当天零点，保存仍是只选日期', (tester) async {
    final startAt = DateTime(2026, 11, 12);
    await tester.pumpWidget(
      app(
        initial: PlanItem(id: 'p1', title: '整理第三章', startAt: startAt),
      ),
    );
    await tester.tap(find.text('打开待办'));
    await tester.pumpAndSettle();

    expect(find.text('修改待办'), findsOneWidget);
    expect(tester.widget<EditableText>(titleField()).controller.text, '整理第三章');
    expect(find.text('2026-11-12'), findsOneWidget);
    // 只选日期读回设备本地零点，时刻字段仍写“全天”。
    expect(find.text('全天'), findsOneWidget);
    expect(fieldButton(tester, '全天').onPress, isNotNull);
    expect(find.text('请先选择开始日期'), findsNothing);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(result?.title, '整理第三章');
    expect(result?.startAt, startAt);
    expect(result?.startAt?.isUtc, isFalse);
  });

  testWidgets('修改带时刻的待办时回显时刻，保存交出同一时刻', (tester) async {
    final startAt = DateTime(2026, 11, 12, 9, 30);
    await tester.pumpWidget(
      app(
        initial: PlanItem(id: 'p1', title: '上午做题', startAt: startAt),
      ),
    );
    await tester.tap(find.text('打开待办'));
    await tester.pumpAndSettle();

    final local = startAt.toLocal();
    final clock =
        '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
    expect(find.text('2026-11-12'), findsOneWidget);
    expect(find.text(clock), findsOneWidget);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(result?.startAt, startAt.toUtc());
    expect(result?.startAt?.isUtc, isTrue, reason: '选了时刻按 UTC 毫秒时刻交出');
  });

  testWidgets('只修改待办名称时保留原始开始时刻的秒和毫秒', (tester) async {
    final startAt = DateTime(2026, 11, 12, 0, 0, 37, 456).toUtc();
    await tester.pumpWidget(
      app(
        initial: PlanItem(id: 'p1', title: '整理错题', startAt: startAt),
      ),
    );
    await tester.tap(find.text('打开待办'));
    await tester.pumpAndSettle();
    expect(find.text('00:00'), findsOneWidget);
    await tester.enterText(titleField(), '整理第三章错题');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(result?.title, '整理第三章错题');
    expect(result?.startAt, startAt);
    expect(result?.startAt?.isUtc, isTrue);
  });

  testWidgets('清除开始日期之后时刻跟着清空，保存交出没有开始时间的草稿', (tester) async {
    await tester.pumpWidget(
      app(
        initial: PlanItem(
          id: 'p1',
          title: '上午做题',
          startAt: DateTime(2026, 11, 12, 9, 30),
        ),
      ),
    );
    await tester.tap(find.text('打开待办'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(forui.FButton, '清除日期'));
    await tester.pumpAndSettle();

    expect(find.text('选择日期'), findsOneWidget);
    expect(find.text('全天'), findsNothing);
    expect(find.text('开始时刻（可选）'), findsNothing);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(result?.title, '上午做题');
    expect(result?.startAt, isNull);
  });

  testWidgets('取消不交出草稿', (tester) async {
    await tester.pumpWidget(app(suggestedTitle: '再练一次第 8 题'));
    await tester.tap(find.text('打开待办'));
    await tester.pumpAndSettle();

    // 从题目或标签进入时把建议的标题写在输入框里，用户可以直接保存。
    expect(
      tester.widget<EditableText>(titleField()).controller.text,
      '再练一次第 8 题',
    );

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(find.text('新建待办'), findsNothing);
  });

  testWidgets('清除时刻只清时刻，开始日期仍然保留', (tester) async {
    await tester.pumpWidget(
      app(
        initial: PlanItem(
          id: 'p1',
          title: '上午做题',
          startAt: DateTime(2026, 11, 12, 9, 30),
        ),
      ),
    );
    await tester.tap(find.text('打开待办'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(forui.FButton, '清除时刻'));
    await tester.pumpAndSettle();

    expect(find.text('2026-11-12'), findsOneWidget);
    expect(find.text('全天'), findsOneWidget);
    expect(find.text('清除时刻'), findsNothing);
    // 只留日期时时刻字段照旧可点，再选一次时刻仍有地方。
    expect(fieldButton(tester, '全天').onPress, isNotNull);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(result?.startAt, DateTime(2026, 11, 12));
  });
}
