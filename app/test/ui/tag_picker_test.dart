import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/features/tag_picker.dart';

void main() {
  List<Tag>? picked;
  Tag? deleted;

  setUp(() {
    picked = null;
    deleted = null;
  });

  final tags = [
    const Tag(id: 'p1', title: '高等数学', isPinned: true),
    const Tag(id: 'l1', title: '极限'),
    const Tag(id: 'l2', title: '导数'),
    const Tag(id: 'u1', title: '旧标签'),
  ];

  Widget app() => forui.FTheme(
    data: zhixinForuiTheme,
    child: MaterialApp(
      theme: zhixinTheme,
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            picked = await showTagPicker(
              context,
              tags: tags,
              selected: const [Tag(id: 'l1', title: '极限')],
              unusedTagIds: const {'u1'},
              onCreate: () async => null,
              onDelete: (tag) async {
                deleted = tag;
                return true;
              },
            );
          },
          child: const Text('打开标签'),
        ),
      ),
    ),
  );

  testWidgets('多选标签按常用与非常用分组，保存返回完整选择', (tester) async {
    await tester.pumpWidget(app());
    await tester.tap(find.text('打开标签'));
    await tester.pumpAndSettle();

    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('常用标签'), findsOneWidget);
    expect(find.text('非常用标签'), findsOneWidget);
    expect(find.text('未使用标签'), findsOneWidget);

    // 已选的一个与再点亮的一个都要在保存时一起返回。
    await tester.tap(find.byKey(const ValueKey('tag-picker-option-p1')));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('tag-picker-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    await tester.pumpAndSettle();

    expect(picked!.map((tag) => tag.id).toSet(), {'p1', 'l1'});
  });

  testWidgets('搜索只保留命中的标签', (tester) async {
    await tester.pumpWidget(app());
    await tester.tap(find.text('打开标签'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(EditableText).first, '导数');
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 350);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).first)
          .controller
          .text,
      '导数',
    );
    expect(
      find.byKey(const ValueKey('tag-picker-save')).hitTestable(),
      findsOneWidget,
    );

    expect(find.byKey(const ValueKey('tag-picker-option-l2')), findsOneWidget);
    expect(find.byKey(const ValueKey('tag-picker-option-p1')), findsNothing);
    expect(find.byKey(const ValueKey('tag-picker-option-l1')), findsNothing);
  });

  testWidgets('未使用标签可以就地删除，删除后从列表消失', (tester) async {
    await tester.pumpWidget(app());
    await tester.tap(find.text('打开标签'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(
      find.byKey(const ValueKey('tag-picker-delete-u1')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tag-picker-delete-u1')));
    await tester.pumpAndSettle();

    expect(deleted?.id, 'u1');
    expect(find.byKey(const ValueKey('tag-picker-option-u1')), findsNothing);
  });
}
