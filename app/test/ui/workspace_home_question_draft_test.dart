import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  void mockGallery() {
    const imagePickerChannel = MethodChannel('plugins.flutter.io/image_picker');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // 每次取图给一张新的缓存副本：确认框选之后取图入口会删掉上一张原图。
    final jpeg = img.encodeJpg(img.Image(width: 64, height: 48), quality: 95);
    var next = 0;
    messenger.setMockMethodCallHandler(imagePickerChannel, (call) async {
      final file = File(p.join(directory.path, 'gallery-${next++}.jpg'))
        ..writeAsBytesSync(jpeg);
      return file.path;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(imagePickerChannel, null),
    );
  }

  Finder homeField() => find.descendant(
    of: find.byKey(const ValueKey('now-composer-input')),
    matching: editableFields(),
  );
  Finder chatField() => find.descendant(
    of: find.byType(DiscussionPage),
    matching: editableFields(),
  );

  Future<void> addPhoto(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('now-composer-add')));
    await settle(tester);
    await tester.tap(find.text('从相册选择'));
    await waitFor(tester, find.text('框选题目'));
    await waitForGone(tester, find.byType(PageLoading));
    await waitForGone(tester, find.byType(forui.FCircularProgress));
    await tester.tap(find.byKey(const ValueKey('question-crop-confirm')));
    await waitFor(tester, find.byType(DiscussionPage));
    await settle(tester);
  }

  testWidgets('未发出的照片在返回和继续编辑后仍可预览，移除后保留文字', (tester) async {
    await openApp(tester, size: const Size(360, 800));
    mockGallery();
    await addPhoto(tester);
    expect(find.bySemanticsLabel('已选图片 1'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.text('继续编辑 · 1 张图片'), findsOneWidget);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.view.resetViewInsets);
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    tester.view.physicalSize = const Size(320, 680);
    tester.view.viewInsets = const FakeViewPadding(bottom: 270);
    await settle(tester);
    final selected = find.byKey(const ValueKey('now-draft-open'));
    expect(tester.getRect(selected).bottom, lessThanOrEqualTo(410));
    expect(tester.getRect(homeField()).bottom, lessThanOrEqualTo(410));
    await preview(tester, 'home-pending-keyboard');
    expect(tester.takeException(), isNull);
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    tester.view.resetViewInsets();
    tester.view.physicalSize = const Size(360, 800);
    await settle(tester);
    await preview(tester, 'home-pending-photo');
    await tester.tap(find.byKey(const ValueKey('now-composer-resume')));
    await settle(tester);
    expect(find.bySemanticsLabel('已选图片 1'), findsOneWidget);
    const revised = '图里的第二步能说明一下吗？';
    await tester.enterText(chatField(), revised);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('now-draft-remove')));
    await settle(tester);
    expect(tester.widget<EditableText>(homeField()).controller.text, revised);
    expect(find.byKey(const ValueKey('now-draft-open')), findsNothing);
    expect(
      await tester.runAsync(() => scope!.chat.discussion.records()),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('重复带入图片共用两张上限，取消不会误发或清空第一张', (tester) async {
    await openApp(tester, size: const Size(390, 844));
    mockGallery();
    await addPhoto(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    await addPhoto(tester);
    expect(find.bySemanticsLabel('已选图片 2'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('now-composer-add')));
    await settle(tester);
    await tester.tap(find.text('从相册选择'));
    await settle(tester);
    expect(find.text('继续编辑 · 2 张图片'), findsOneWidget);
    expect(find.byType(DiscussionPage), findsNothing);
    expect(
      await tester.runAsync(() => scope!.chat.discussion.records()),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('从查找带入的来源在回答前可见，返回可保留改动或清除来源', (tester) async {
    await openApp(tester, size: const Size(390, 844));
    final source = await tester.runAsync(() async {
      final repo = scope!.testing.conversations;
      final id = await repo.create();
      return repo.append(id, role: MessageRole.user, content: '上次的问题');
    });
    scope!.broughtSources.add('message/${source!.id}');
    await tester.enterText(homeField(), '最初的问题');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('now-composer-send')));
    await settle(tester);
    expect(find.textContaining('已加入 1 条来源'), findsOneWidget);
    expect(tester.widget<EditableText>(chatField()).controller.text, '最初的问题');
    await tester.enterText(chatField(), '补充过条件的问题');
    await tester.pump();
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(
      tester.widget<EditableText>(homeField()).controller.text,
      '补充过条件的问题',
    );
    expect(scope!.broughtSources.length, 1);
    final records = await tester.runAsync(
      () => scope!.chat.discussion.records(),
    );
    expect(records!.single.id, source.conversationId);
    await tester.tap(find.byKey(const ValueKey('now-composer-send')));
    await settle(tester);
    await tester.tap(find.text('不带入'));
    await settle(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(scope!.broughtSources.isEmpty, isTrue);
    expect(
      tester.widget<EditableText>(homeField()).controller.text,
      '补充过条件的问题',
    );
    expect(tester.takeException(), isNull);
  });
}
