import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/application/docx_import.dart';
import 'package:zhixin/ui/features/docx_review_dialog.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';

import '../support/docx_fixture.dart';

/// Word 材料导入前的预览：片段默认展开；材料名称是必填字段，校验问题写在
/// 字段旁，保存按钮保持可点。
void main() {
  ({String title, String? goalId})? result;

  setUp(() => result = null);

  Future<DocxImport> readFixture(WidgetTester tester) async {
    final document = await tester.runAsync(
      () => DocxImport.read('概率讲义.docx', Stream.value(docxFixture())),
    );
    return document!;
  }

  Widget app(DocxImport document) => forui.FTheme(
    data: zhixinForuiTheme,
    child: MaterialApp(
      theme: zhixinTheme,
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            result = await showDocxReview(
              context,
              document: document,
              goals: const [],
            );
          },
          child: const Text('打开预览'),
        ),
      ),
    ),
  );

  Finder titleField() => find.descendant(
    of: find.widgetWithText(forui.FTextField, '材料名称'),
    matching: find.byType(EditableText),
  );

  testWidgets('片段预览默认展开，材料名称为空时保存留在对话框并写在字段旁', (tester) async {
    final document = await readFixture(tester);
    await tester.pumpWidget(app(document));
    await tester.tap(find.text('打开预览'));
    await tester.pumpAndSettle();

    expect(find.byType(ZhixinDialogLayout), findsOneWidget);
    expect(find.textContaining('个正文片段'), findsOneWidget);
    // 默认展开：不用再点标题就能看到片段正文。
    expect(find.textContaining('条件概率的定义是'), findsOneWidget);

    await tester.enterText(titleField(), '');
    await tester.tap(find.text('保存材料'));
    await tester.pump(const Duration(milliseconds: 200));
    // FTextField 的字段错误要下一帧才进入组件树，补一帧再断言。
    await tester.pump();

    expect(
      find.byType(ZhixinDialogLayout),
      findsOneWidget,
      reason: '校验不通过时留在对话框',
    );
    expect(find.text('先写一个材料名称再保存。'), findsOneWidget);
    expect(result, isNull);

    await tester.enterText(titleField(), '概率讲义');
    await tester.tap(find.text('保存材料'));
    await tester.pumpAndSettle();

    expect(result?.title, '概率讲义');
    expect(find.byType(ZhixinDialogLayout), findsNothing);
  });
}
