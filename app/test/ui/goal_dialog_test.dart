import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/features/goal_dialog.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';

/// 新建学习目标：名称是必填字段，校验问题写在字段旁，保存按钮保持可点；
/// 截止日期用统一的日期字段，没选时显示占位。
void main() {
  GoalDraft? result;

  setUp(() => result = null);

  Widget app() => forui.FTheme(
    data: zhixinForuiTheme,
    child: MaterialApp(
      theme: zhixinTheme,
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            result = await showGoalDialog(context);
          },
          child: const Text('新建目标'),
        ),
      ),
    ),
  );

  Finder titleField() => find.descendant(
    of: find.widgetWithText(forui.FTextField, '目标名称'),
    matching: find.byType(EditableText),
  );

  testWidgets('目标名称为空时保存留在对话框，补上名称后返回草稿', (tester) async {
    await tester.pumpWidget(app());
    await tester.tap(find.text('新建目标'));
    await tester.pumpAndSettle();

    expect(find.text('截止日期（可选）'), findsOneWidget);
    expect(find.text('选择日期'), findsOneWidget);

    await tester.tap(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 200));
    // FTextField 的字段错误要下一帧才进入组件树，补一帧再断言。
    await tester.pump();

    expect(
      find.byType(ZhixinDialogLayout),
      findsOneWidget,
      reason: '校验不通过时留在对话框',
    );
    expect(find.text('先写一个目标名称再保存。'), findsOneWidget);
    expect(result, isNull);

    await tester.enterText(titleField(), '周五前完成极限章节作业');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(result?.title, '周五前完成极限章节作业');
    expect(find.byType(ZhixinDialogLayout), findsNothing);
  });
}
