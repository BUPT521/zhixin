import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/features/attachment_entry.dart';
import 'package:zhixin/ui/design/theme.dart';

/// “添加内容”抽屉：三种来源与各自交出的选择值。
void main() {
  Widget app(void Function(AttachmentChoice?) onChosen) => forui.FTheme(
    data: zhixinForuiTheme,
    child: MaterialApp(
      theme: zhixinTheme,
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => onChosen(await chooseAttachment(context)),
          child: const Text('打开面板'),
        ),
      ),
    ),
  );

  testWidgets('抽屉里同时给出拍摄、相册与文件三种来源', (tester) async {
    await tester.pumpWidget(app((_) {}));
    await tester.tap(find.text('打开面板'));
    await tester.pumpAndSettle();

    expect(find.text('添加内容'), findsOneWidget);
    expect(find.text('拍摄照片'), findsOneWidget);
    expect(find.text('从相册选择'), findsOneWidget);
    expect(find.text('从文件选择'), findsOneWidget);
    expect(find.textContaining('文件先存成材料'), findsOneWidget);
    expect(find.textContaining('同步账号数据时一并上传'), findsOneWidget);
    expect(find.textContaining('云端备份也包含原件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点相册与文件分别交出对应的选择', (tester) async {
    AttachmentChoice? choice;
    await tester.pumpWidget(app((value) => choice = value));
    await tester.tap(find.text('打开面板'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从相册选择'));
    await tester.pumpAndSettle();
    expect(choice, isA<PhotoAttachment>());
    expect((choice! as PhotoAttachment).source, ImageSource.gallery);

    choice = null;
    await tester.tap(find.text('打开面板'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从文件选择'));
    await tester.pumpAndSettle();
    expect(choice, isA<DocumentAttachment>());
  });
}
