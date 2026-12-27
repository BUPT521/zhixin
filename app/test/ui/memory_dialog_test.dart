import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/memory_draft.dart';
import 'package:zhixin/domain/models/write_result.dart';
import 'package:zhixin/ui/features/memory_dialog.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';

/// 记忆编辑框的写入上限与表一致，都是 2000 字（ADR-0051）。
void main() {
  MemoryDraft? result;

  setUp(() => result = null);

  Widget app() => forui.FTheme(
    data: zhixinForuiTheme,
    child: MaterialApp(
      theme: zhixinTheme,
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            await showZhixinDialog<MemoryDialogResult>(
              context: context,
              builder: (_) => MemoryDialog(
                onSave: (_, draft) async {
                  result = draft;
                  return const WriteResult.applied();
                },
              ),
            );
          },
          child: const Text('记一条'),
        ),
      ),
    ),
  );

  Future<void> openDialog(WidgetTester tester) async {
    await tester.pumpWidget(app());
    await tester.tap(find.widgetWithText(TextButton, '记一条'));
    await tester.pumpAndSettle();
  }

  Future<void> enterContent(WidgetTester tester, String content) async {
    await tester.enterText(find.byType(EditableText).last, content);
    await tester.pumpAndSettle();
  }

  Future<void> tapSave(WidgetTester tester) async {
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
  }

  testWidgets('有效期用统一的日期字段，没选时显示长期有效', (tester) async {
    await openDialog(tester);
    expect(find.text('有效期'), findsOneWidget);
    expect(find.text('长期有效'), findsOneWidget);
  });

  testWidgets('超过 2000 字时不保存，留在弹窗里提示并说明怎么办', (tester) async {
    await openDialog(tester);
    await enterContent(tester, '长' * 2001);
    await tapSave(tester);

    expect(find.textContaining('一条记忆最多 2000 字'), findsOneWidget);
    expect(find.byType(ZhixinDialogLayout), findsOneWidget, reason: '弹窗不关闭');
    expect(result, isNull);
  });

  testWidgets('正好 2000 字可以保存', (tester) async {
    await openDialog(tester);
    final content = '长' * 2000;
    await enterContent(tester, content);
    await tapSave(tester);

    expect(result?.content, content);
    expect(find.byType(ZhixinDialogLayout), findsNothing);
  });
}
