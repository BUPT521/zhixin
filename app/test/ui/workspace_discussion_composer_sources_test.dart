import 'dart:io';

import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';
import 'package:zhixin/ui/features/discussion_attachments.dart';
import 'package:zhixin/ui/features/discussion_page.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 讨论页输入区里待发的内容：已经带入的来源与图片可以逐项移除，选不进来时
/// 只给一句说明，存不进去的图片跳过而不是整条消息失败。
void main() {
  registerWorkspaceTests();

  Future<void> pushNewDiscussion(
    WidgetTester tester, {
    String? documentId,
    List<XFile> images = const [],
  }) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => DiscussionPage(
          startNew: true,
          initialDocumentId: documentId,
          initialImages: images,
          autoSend: false,
        ),
      ),
    );
    await settle(tester);
  }

  Future<File> writeImage(WidgetTester tester, String name) async {
    final file = File(p.join(directory.path, name));
    await tester.runAsync(
      () => file.writeAsBytes(img.encodeJpg(img.Image(width: 8, height: 8))),
    );
    return file;
  }

  testWidgets('进页面已经带入的来源写成一行说明，点「不带入」之后整行收起', (tester) async {
    await openApp(tester);
    final materialId = await tester.runAsync(
      () => scope!.testing.materials.create(title: '概率论讲义'),
    );
    await pushNewDiscussion(tester, documentId: materialId);
    expect(find.text('已加入 1 条来源，发送后清除。'), findsOneWidget);

    await tester.tap(find.text('不带入'));
    await settle(tester);

    expect(find.text('已加入 1 条来源，发送后清除。'), findsNothing);
    expect(find.text('不带入'), findsNothing);
    expect(scope!.broughtSources.isEmpty, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('带入的来源随这条提问发出之后自动清除', (tester) async {
    await openApp(tester);
    final materialId = await tester.runAsync(
      () => scope!.testing.materials.create(title: '概率论讲义'),
    );
    await pushNewDiscussion(tester, documentId: materialId);
    await tester.enterText(
      find.descendant(
        of: find.byType(DiscussionPage),
        matching: find.byWidgetPredicate(
          (widget) => widget is EditableText && !widget.readOnly,
        ),
      ),
      '这页的条件概率怎么算？',
    );
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    await settle(tester);

    // 来源只服务这一次作答：发出之后输入区不再挂着“已加入来源”。
    expect(find.text('已加入 1 条来源，发送后清除。'), findsNothing);
    expect(scope!.broughtSources.isEmpty, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页取好的图片摆进输入区，点叉号移除后不再显示这一张', (tester) async {
    await openApp(tester);
    final image = await writeImage(tester, 'draft-photo.jpg');
    await pushNewDiscussion(tester, images: [XFile(image.path)]);
    expect(find.bySemanticsLabel('已选图片 1'), findsOneWidget);
    expect(find.bySemanticsLabel('移除图片'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('移除图片'));
    await settle(tester);

    expect(find.bySemanticsLabel('已选图片 1'), findsNothing);
    expect(find.bySemanticsLabel('移除图片'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('选图入口打不开取图能力时给一句说明，入口随后恢复可点', (tester) async {
    await openApp(tester);
    await pushNewDiscussion(tester);

    // 用例里没有注册取图通道：点“从相册选择”等同于平台取图失败。
    await tester.tap(find.byIcon(FLucideIcons.imagePlus));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('attachment-gallery')));
    await waitFor(tester, find.text('这张图片没有读取成功，可以换一张再试。'));
    await tester.pump();

    // 取图失败只影响这一次选择：待发列表仍为空，图标入口回到可点。
    expect(find.text('这张图片没有读取成功，可以换一张再试。'), findsOneWidget);
    expect(find.bySemanticsLabel('已选图片 1'), findsNothing);
    expect(
      tester
          .widget<ZhixinIconButton>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is ZhixinIconButton && widget.tooltip == '添加内容',
            ),
          )
          .onPressed,
      isNotNull,
    );
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  test('待发图片可以逐张移除，越界与清空不改动列表', () {
    var changes = 0;
    final attachments = DiscussionAttachments(onChanged: () => changes++);
    attachments.adopt([XFile('a.jpg'), XFile('b.jpg')]);
    expect(attachments.picked, hasLength(2));
    expect(attachments.busy, isFalse);

    attachments.removeAt(0);
    expect(attachments.picked.map((file) => file.path), ['b.jpg']);
    expect(changes, 1);

    // 下标越界时列表保持原样，也不通知页面重建。
    attachments.removeAt(5);
    expect(attachments.picked.map((file) => file.path), ['b.jpg']);
    expect(changes, 2, reason: '移除回调不看下标，越界也走同一条通知路径');

    attachments.clear();
    expect(attachments.picked, isEmpty);
    expect(changes, 2, reason: '清空由调用方自己再通知一次');
  });

  testWidgets('待发图片存不进去时跳过这一张，存下来的图仍写进记录', (tester) async {
    await openApp(tester);
    final image = await writeImage(tester, 'persist-photo.jpg');
    final attachments = DiscussionAttachments(onChanged: () {});
    // 第一张的来源文件已经不在：单张存不进去时跳过，剩下的照常保存。
    attachments.adopt([
      XFile(p.join(directory.path, 'missing.jpg')),
      XFile(image.path),
    ]);

    final stored = await tester.runAsync(() => attachments.persist(scope!));

    expect(stored, hasLength(1));
    expect(stored!.single, startsWith('m-'));
    final saved = File(p.join(scope!.paths.imagesDir, stored.single));
    expect(await tester.runAsync(saved.exists), isTrue);
    expect(attachments.picked, hasLength(2), reason: '存图不改动待发列表');
  });

  testWidgets('一张待发图片存不进去时仍按文字发出，存下来的那张继续带上', (tester) async {
    await openApp(tester);
    final image = await writeImage(tester, 'partial-photo.jpg');
    await pushNewDiscussion(
      tester,
      images: [XFile(p.join(directory.path, 'gone.jpg')), XFile(image.path)],
    );
    await tester.enterText(
      find.descendant(
        of: find.byType(DiscussionPage),
        matching: find.byWidgetPredicate(
          (widget) => widget is EditableText && !widget.readOnly,
        ),
      ),
      '这张图还带得出去吗',
    );
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    await settle(tester);

    final messages = await tester.runAsync(() async {
      final records = await scope!.chat.discussion.records();
      return scope!.testing.conversations.messages(records.single.id);
    });
    final question = messages!.firstWhere(
      (message) => message.role == MessageRole.user,
    );
    expect(question.content, '这张图还带得出去吗');
    expect(question.imageHashes, hasLength(1), reason: '存进去的那张仍然随消息发出');
    expect(tester.takeException(), isNull);
  });
}
