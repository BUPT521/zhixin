import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/ui/features/discussion_attachments.dart';
import 'package:zhixin/ui/features/discussion_page.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 讨论页输入区里待发的内容：已经带入的来源与图片可以逐项移除，选不进来时
/// 只给一句说明，存图不完整时保留草稿与全部待发附件。
void main() {
  registerWorkspaceTests();

  Future<void> pushDiscussion(
    WidgetTester tester, {
    String? id,
    String initialText = '',
    String? documentId,
    List<XFile> images = const [],
  }) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => DiscussionPage(
          startNew: id == null,
          conversationId: id,
          initialText: initialText,
          initialDocumentId: documentId,
          initialImages: images,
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

  testWidgets('返回已有讨论恢复自己的文字、图片与文件，发送后再进入不会带回或重发', (tester) async {
    await openApp(tester, size: const Size(390, 1100));
    final id = (await tester.runAsync(
      () => scope!.testing.conversations.create(title: '条件概率'),
    ))!;
    final other = (await tester.runAsync(
      () => scope!.testing.conversations.create(title: '排列组合'),
    ))!;
    final material = await tester.runAsync(
      () => scope!.testing.materials.create(title: '课堂讲义'),
    );
    final image = await writeImage(tester, 'draft.jpg');
    final field = find.descendant(
      of: find.byType(DiscussionPage),
      matching: editableFields(),
    );
    const draft = '如果两个事件不独立呢？';
    await pushDiscussion(
      tester,
      id: id,
      documentId: material,
      images: [XFile(image.path)],
    );
    await tester.enterText(field, draft);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await settle(tester);

    await pushDiscussion(tester, id: other);
    expect(tester.widget<EditableText>(field).controller.text, isEmpty);
    expect(find.bySemanticsLabel('已选图片 1'), findsNothing);
    expect(find.textContaining('已加入 1 条来源'), findsNothing);
    await tester.binding.handlePopRoute();
    await settle(tester);

    await pushDiscussion(tester, id: id, initialText: '入口预填的问题');
    expect(tester.widget<EditableText>(field).controller.text, draft);
    expect(find.bySemanticsLabel('已选图片 1'), findsOneWidget);
    expect(find.textContaining('已加入 1 条来源'), findsOneWidget);
    expect(
      await tester.runAsync(() => scope!.testing.conversations.messages(id)),
      isEmpty,
    );
    await tester.tap(find.bySemanticsLabel('发送'));
    await settle(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);

    await pushDiscussion(tester, id: id);
    expect(tester.widget<EditableText>(field).controller.text, isEmpty);
    expect(find.bySemanticsLabel('已选图片 1'), findsNothing);
    expect(find.textContaining('已加入 1 条来源'), findsNothing);
    final messages = await tester.runAsync(
      () => scope!.testing.conversations.messages(id),
    );
    expect(
      messages!.where((m) => m.role == MessageRole.user).single.content,
      draft,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('消息写入前再次加入同一条来源，选择仍留给下一问', (tester) async {
    await openApp(tester);
    final sources = scope!.broughtSources;
    await pushDiscussion(tester);
    sources.add('message/first');
    await settle(tester);
    expect(find.textContaining('已加入 1 条来源'), findsOneWidget);
    await tester.enterText(editableFields(), '再解释一下这段原话');
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    expect(sources.isEmpty, isTrue);
    sources.add('message/first');
    await settle(tester);
    expect(sources.identities, {'message/first'});
    expect(find.textContaining('已加入 1 条来源'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final changeScope in [false, true]) {
    testWidgets('${changeScope ? '切换空间' : '替换资料库'}后同一会话编号不会恢复先前的草稿', (
      tester,
    ) async {
      await openApp(tester);
      final id = (await tester.runAsync(
        () => scope!.testing.conversations.create(title: '导数'),
      ))!;
      final document = await tester.runAsync(
        () => scope!.testing.materials.create(title: '导数讲义'),
      );
      expect(scope!.broughtSources.add('material_page/selected-page'), isTrue);
      await pushDiscussion(tester, id: id, documentId: document);
      expect(find.text('已加入 2 条来源'), findsOneWidget);
      await tester.enterText(editableFields(), '未发的问题');
      await tester.pump();
      await tester.binding.handlePopRoute();
      await settle(tester);
      if (changeScope) {
        // 切换空间会重新创建 AppScope。这里复用原来的数据库，确保讨论编号相同。
        final previous = scope!;
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(previous.closeSpace);
        await openApp(tester);
        expect(scope, isNot(same(previous)));
      } else {
        scope!.dataVersion.value++;
      }
      await pushDiscussion(tester, id: id);
      expect(scope!.broughtSources.isEmpty, isTrue);
      expect(find.text('不带入'), findsNothing);
      expect(
        tester.widget<EditableText>(editableFields()).controller.text,
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('提问前核对原话和文件，逐项移除后仍能看到原文失效，清除时保留草稿', (tester) async {
    await openApp(tester, size: const Size(360, 800));
    final seed = (await tester.runAsync(() async {
      final repo = scope!.testing.conversations;
      final id = await repo.create(title: '抽样时，放回和不放回有什么区别？');
      final message = await repo.append(
        id,
        role: MessageRole.user,
        content: '两次抽球，第二次抽到红球的概率会变吗？',
      );
      final file = await scope!.testing.materials.create(title: '概率论讲义');
      return (message: message.id, file: file);
    }))!;
    final source = 'message/${seed.message}';
    expect(scope!.broughtSources.add(source), isTrue);
    const draft = '如果第一次抽出的是蓝球呢？';
    await pushDiscussion(tester, initialText: draft, documentId: seed.file);
    const quote = '两次抽球，第二次抽到红球的概率会变吗？';
    await waitFor(tester, find.text(quote));
    await settle(tester);
    expect(find.text(quote).hitTestable(), findsOneWidget);
    expect(find.text('你 · 抽样时，放回和不放回有什么区别？'), findsOneWidget);
    expect(find.text('概率论讲义').hitTestable(), findsOneWidget);
    await preview(tester, 'discussion-sources');
    await tester.tap(find.byKey(ValueKey('selected-remove-${seed.file}')));
    await waitForGone(tester, find.text('概率论讲义'));
    await waitFor(tester, find.text(quote));
    expect(find.text('已加入 1 条来源'), findsOneWidget);
    expect(scope!.broughtSources.identities, {source});
    await tester.runAsync(
      () => scope!.testing.conversations.deleteMessage(seed.message),
    );
    await waitFor(tester, find.textContaining('原文已变化'));
    expect(find.text(quote), findsNothing);
    await tester.tap(find.text('不带入'));
    await settle(tester);
    expect(find.text('本次提问的来源'), findsNothing);
    expect(
      tester.widget<EditableText>(editableFields()).controller.text,
      draft,
    );
    expect(
      (await tester.runAsync(() => scope!.chat.discussion.records()))!,
      hasLength(1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('进页面已经带入的来源写成一行说明，点「不带入」之后整行收起', (tester) async {
    await openApp(tester);
    final materialId = await tester.runAsync(
      () => scope!.testing.materials.create(title: '概率论讲义'),
    );
    await pushDiscussion(tester, documentId: materialId);
    expect(find.text('已加入 1 条来源'), findsOneWidget);
    await waitFor(tester, find.text('概率论讲义'));

    await tester.tap(find.text('不带入'));
    await tester.pumpAndSettle();

    expect(find.text('已加入 1 条来源'), findsNothing);
    expect(find.text('不带入'), findsNothing);
    expect(scope!.broughtSources.isEmpty, isTrue);
    expect(find.text('概率论讲义'), findsNothing);
    await tester.tap(find.text('撤销'));
    await settle(tester);
    expect(find.text('已加入 1 条来源'), findsOneWidget);
    await waitFor(tester, find.text('概率论讲义'));
    await tester.tap(find.text('已加入 1 条来源'));
    await waitFor(tester, find.byKey(ValueKey('selected-remove-$materialId')));
    await settle(tester);
    expect(find.textContaining('已附文件').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('带入的来源随这条提问发出之后自动清除', (tester) async {
    await openApp(tester);
    final materialId = await tester.runAsync(
      () => scope!.testing.materials.create(title: '概率论讲义'),
    );
    await pushDiscussion(tester, documentId: materialId);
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
    expect(find.text('已加入 1 条来源'), findsNothing);
    expect(scope!.broughtSources.isEmpty, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点待发图片中央可预览，关闭后图片仍在，点叉号才移除', (tester) async {
    await openApp(tester);
    final image = await writeImage(tester, 'draft-photo.jpg');
    await pushDiscussion(tester, images: [XFile(image.path)]);
    expect(find.bySemanticsLabel('已选图片 1'), findsOneWidget);
    expect(find.bySemanticsLabel('移除图片'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('已选图片 1'));
    await waitFor(tester, find.byType(InteractiveViewer));
    await settle(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.bySemanticsLabel('已选图片 1'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('移除图片'));
    await settle(tester);

    expect(find.bySemanticsLabel('已选图片 1'), findsNothing);
    expect(find.bySemanticsLabel('移除图片'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('选图入口打不开取图能力时给一句说明，入口随后恢复可点', (tester) async {
    await openApp(tester);
    await pushDiscussion(tester);

    // 用例里没有注册取图通道：点“从相册选择”等同于平台取图失败。
    await tester.tap(find.bySemanticsLabel('添加内容'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('attachment-gallery')));
    await waitFor(tester, find.text('这张图片没有读取成功，可以换一张再试。'));
    await tester.pump();

    // 取图失败只影响这一次选择：待发列表仍为空，图标入口回到可点。
    expect(find.text('这张图片没有读取成功，可以换一张再试。'), findsOneWidget);
    expect(find.bySemanticsLabel('已选图片 1'), findsNothing);
    final addSemantics = tester.widget<Semantics>(
      find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.label == '添加内容',
      ),
    );
    expect(addSemantics.properties.enabled, isTrue);
    expect(addSemantics.properties.onTap, isNotNull);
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

  testWidgets('存图只返回成功写入的副本名，供发送前核对数量与清理', (tester) async {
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

  testWidgets('有图片未存好就不发送，清理副本并保留整份草稿，移除缺图后可重试', (tester) async {
    await openApp(tester);
    final image = await writeImage(tester, 'partial-photo.jpg');
    await pushDiscussion(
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

    expect(find.textContaining('图片未能全部保存，本条消息未发送'), findsOneWidget);
    expect(find.bySemanticsLabel('已选图片 1'), findsOneWidget);
    expect(find.bySemanticsLabel('已选图片 2'), findsOneWidget);
    expect(
      tester.widget<EditableText>(editableFields()).controller.text,
      '这张图还带得出去吗',
    );
    expect(
      await tester.runAsync(() => scope!.chat.discussion.records()),
      isEmpty,
    );
    expect(await tester.runAsync(image.exists), isTrue);
    final leftovers = await tester.runAsync(
      () =>
          Directory(scope!.paths.imagesDir)
              .list()
              .where((file) => p.basename(file.path).startsWith('m-'))
              .toList(),
    );
    expect(leftovers, isEmpty);

    await tester.tap(find.bySemanticsLabel('移除图片').first);
    await settle(tester);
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
    expect(question.imageHashes, hasLength(1));
    expect(tester.takeException(), isNull);
  });
}
