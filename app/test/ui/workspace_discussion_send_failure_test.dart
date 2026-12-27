import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/discussion_service.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/source_excerpt.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/design/zhixin_composer.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/materials_page.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 发送这条消息失败的两种位置：问题还没有写进记录时保留输入，写进记录之后
/// 保留问题并把恢复入口交给“重试这次回答”。
class _FailingDiscussion extends DiscussionService {
  _FailingDiscussion(DiscussionService inner)
    : super(
        conversations: inner.conversations,
        questions: inner.questions,
        attempts: inner.attempts,
        ai: inner.ai,
        context: inner.context,
        memories: inner.memories,
        receipts: inner.receipts,
        tasks: inner.tasks,
        materials: inner.materials,
        runtime: inner.runtime,
        transactions: inner.transactions,
        cleanupAttachmentPaths: inner.cleanupAttachmentPaths,
        assets: inner.assets,
        cache: inner.cache,
      );

  /// 已经写入记录的问题由这个开关决定：真时先落库再失败，假时一进就失败。
  bool saveBeforeFailing = false;
  Completer<void>? beforeWrite;
  List<String> savedImages = const [];
  int notified = 0;

  @override
  Future<ChatResult> reply({
    String? conversationId,
    String text = '',
    List<String> imagePaths = const [],
    bool repeatLast = false,
    String? materialId,
    int? pageNo,
    String? goalId,
    List<Tag> tags = const [],
    String? questionId,
    String? attemptId,
    SelectedSources selectedSources = const {},
    Set<String> attachedMaterialIds = const {},
    void Function(ChatMessage message)? onUserMessage,
    void Function(String text)? onPartial,
    LlmCancelToken? cancelToken,
  }) async {
    if (!saveBeforeFailing) throw StateError('测试注入：发送没有完成');
    if (beforeWrite case final gate?) await gate.future;
    if (imagePaths.isNotEmpty) {
      // 保留真实的图片入库流程，在问题写入后中断回答。
      return super.reply(
        conversationId: conversationId,
        text: text,
        imagePaths: imagePaths,
        attachedMaterialIds: attachedMaterialIds,
        onUserMessage: (message) {
          savedImages = imagePaths;
          onUserMessage?.call(message);
          throw StateError('测试注入：图片已保存，回答没有完成');
        },
      );
    }
    final id = conversationId ?? await conversations.create(title: text.trim());
    final message = await conversations.append(
      id,
      role: MessageRole.user,
      content: text.trim(),
    );
    onUserMessage?.call(message);
    notified++;
    throw StateError('测试注入：回答没有完成');
  }
}

void main() {
  registerWorkspaceTests();

  Future<void> replaceDiscussion(
    WidgetTester tester,
    _FailingDiscussion fake,
  ) async {
    final current = scope!.services;
    scope!.testing.replaceServices(
      AppServices(
        chat: ChatServices(
          discussion: fake,
          learning: current.chat.learning,
          context: current.chat.context,
        ),
        study: current.study,
        library: current.library,
        memory: current.memory,
        settings: current.settings,
        data: current.data,
        account: current.account,
      ),
    );
  }

  Future<void> openDiscussion(
    WidgetTester tester, {
    String? id,
    VoidCallback? onSubmitted,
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
          onSubmitted: onSubmitted,
          initialImages: images,
        ),
      ),
    );
    await settle(tester);
  }

  Finder composerField() => find.descendant(
    of: find.byType(DiscussionPage),
    matching: find.byWidgetPredicate(
      (widget) => widget is EditableText && !widget.readOnly,
    ),
  );

  for (final edited in [false, true]) {
    testWidgets('首条消息在返回后才落库，首页${edited ? '保留新问题' : '清除已发送的问题'}', (
      tester,
    ) async {
      await openApp(tester);
      final gate = Completer<void>();
      final fake = _FailingDiscussion(scope!.chat.discussion)
        ..saveBeforeFailing = true
        ..beforeWrite = gate;
      await replaceDiscussion(tester, fake);
      final field = find.descendant(
        of: find.byKey(const ValueKey('now-composer-input')),
        matching: find.byType(EditableText),
      );
      await tester.enterText(field, '准备发送的问题');
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('发送'));
      await waitFor(tester, find.byType(DiscussionPage));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
      await settle(tester);
      expect(find.byType(DiscussionPage), findsNothing);
      expect(tester.widget<EditableText>(field).controller.text, '准备发送的问题');
      if (edited) await tester.enterText(field, '接下来想问的内容');
      gate.complete();
      await settle(tester);
      expect(fake.notified, 1, reason: '讨论页已退出，写入回调仍须正常完成');
      expect(
        tester.widget<EditableText>(field).controller.text,
        edited ? '接下来想问的内容' : '',
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('写入未完成就退出再进不会重复发送，旧回调保留后来重写的相同文字', (tester) async {
    await openApp(tester);
    final id = (await tester.runAsync(
      () => scope!.testing.conversations.create(title: '概率'),
    ))!;
    final gate = Completer<void>();
    final fake = _FailingDiscussion(scope!.chat.discussion)
      ..saveBeforeFailing = true
      ..beforeWrite = gate;
    await replaceDiscussion(tester, fake);
    await openDiscussion(tester, id: id);
    const draft = '这一步为什么成立？';
    await tester.enterText(composerField(), draft);
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await settle(tester);
    await openDiscussion(tester, id: id);
    final bar = find.descendant(
      of: find.byType(DiscussionPage),
      matching: find.byType(ComposerBar),
    );
    expect(tester.widget<ComposerBar>(bar).onSend, isNull);
    await tester.enterText(composerField(), '');
    await tester.enterText(composerField(), draft);
    gate.complete();
    await settle(tester);
    expect(fake.notified, 1);
    expect(tester.widget<EditableText>(composerField()).controller.text, draft);
    expect(tester.widget<ComposerBar>(bar).onSend, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首条消息写入后只通知入口一次，追问不再清空入口草稿', (tester) async {
    await openApp(tester);
    final fake = _FailingDiscussion(scope!.chat.discussion)
      ..saveBeforeFailing = true;
    await replaceDiscussion(tester, fake);
    var submitted = 0;
    await openDiscussion(tester, onSubmitted: () => submitted++);
    for (final text in ['首条问题', '继续追问']) {
      await tester.enterText(composerField(), text);
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('发送'));
      await settle(tester);
      expect(submitted, 1);
    }
    expect(fake.notified, 2);
  });

  testWidgets('问题没有写进记录就失败时保留输入，提示里不提供重试这次回答', (tester) async {
    await openApp(tester);
    final fake = _FailingDiscussion(scope!.chat.discussion);
    await replaceDiscussion(tester, fake);
    await openDiscussion(tester);
    await tester.enterText(composerField(), '这一问会失败');
    await tester.pump();

    await tester.tap(find.bySemanticsLabel('发送'));
    await waitFor(tester, find.textContaining('发送这条消息没有完成'));
    await settle(tester);

    expect(find.text('发送这条消息没有完成，请重试。'), findsOneWidget);
    expect(find.text('重试'), findsNothing, reason: '问题没保存，重试无从接续');
    expect(
      tester.widget<EditableText>(composerField()).controller.text,
      '这一问会失败',
    );
    // 没有写进记录，也就没有新讨论；发送按钮回到可点状态。
    final records = await tester.runAsync(
      () => scope!.chat.discussion.records(),
    );
    expect(records, hasLength(0), reason: '问题没有写进记录');
    expect(find.bySemanticsLabel('发送'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('本页提问还没写进讨论就失败，返回材料仍可编辑原问题', (tester) async {
    await openApp(tester);
    await replaceDiscussion(tester, _FailingDiscussion(scope!.chat.discussion));
    final id = await tester.runAsync(() async {
      final service = scope!.library.material;
      final id = await service.create(title: '函数');
      await service.addPage(materialId: id, pageNo: 1, content: '导数的定义');
      return id;
    });
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => MaterialDetailPage(materialId: id!),
          ),
        );
    await waitFor(tester, find.text('就这一页提问'));
    await settle(tester);
    await tester.tap(find.text('就这一页提问'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final field = find.descendant(
      of: find.byKey(const ValueKey('material-ask-panel')),
      matching: find.byType(EditableText),
    );
    const question = '这里为什么要取极限？';
    await tester.enterText(field, question);
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    await waitFor(tester, find.textContaining('发送这条消息没有完成'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(tester.widget<EditableText>(field).controller.text, question);
    expect(tester.takeException(), isNull);
  });

  testWidgets('图片发送失败时保留草稿，重发写入后即使回答失败也清理取图副本', (tester) async {
    await openApp(tester, size: const Size(390, 1000));
    final fake = _FailingDiscussion(scope!.chat.discussion);
    await replaceDiscussion(tester, fake);
    final photo = File(p.join(directory.path, 'retry-photo.jpg'));
    await tester.runAsync(
      () => photo.writeAsBytes(img.encodeJpg(img.Image(width: 8, height: 8))),
    );
    await openDiscussion(tester, images: [XFile(photo.path)]);
    await tester.enterText(composerField(), '看这张图');
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    await waitFor(tester, find.text('发送这条消息没有完成，请重试。'));
    await settle(tester);
    expect(await tester.runAsync(photo.exists), isTrue);
    expect(find.bySemanticsLabel('已选图片 1'), findsOneWidget);

    fake.saveBeforeFailing = true;
    await tester.tap(find.bySemanticsLabel('发送'));
    await waitFor(tester, find.textContaining('问题已保存'));
    await settle(tester);
    expect(find.bySemanticsLabel('已选图片 1'), findsNothing);
    expect(await tester.runAsync(photo.exists), isFalse);
    final stored = File(
      p.join(scope!.paths.imagesDir, fake.savedImages.single),
    );
    expect(
      await tester.runAsync(stored.exists),
      isTrue,
      reason: '已落库问题仍可能引用原路径',
    );
    final cached = await tester.runAsync(() async {
      final record = (await fake.records()).single;
      final message = (await scope!.testing.conversations.messages(record.id))
          .single;
      return File(scope!.paths.resolveImage(message.imageHashes.single))
          .exists();
    });
    expect(cached, isTrue, reason: '清理取图副本不影响已保存的消息图片');
    expect(tester.takeException(), isNull);
  });

  testWidgets('问题已经写进记录后回答失败，重试入口带用户去登录', (tester) async {
    await openApp(tester);
    final fake = _FailingDiscussion(scope!.chat.discussion)
      ..saveBeforeFailing = true;
    await replaceDiscussion(tester, fake);
    await openDiscussion(tester);
    await tester.enterText(composerField(), '这一问会存下来');
    await tester.pump();

    await tester.tap(find.bySemanticsLabel('发送'));
    await waitFor(tester, find.textContaining('生成回答没有完成'));
    await settle(tester);

    // 问题已经落库并显示，输入框随发送清空，失败说明指出可以重试这次回答。
    expect(find.textContaining('发送这条消息没有完成'), findsNothing);
    expect(find.textContaining('问题已保存'), findsOneWidget);
    expect(find.textContaining('可以点下方「重试」'), findsOneWidget);
    expect(find.text('这一问会存下来'), findsWidgets);
    expect(
      tester.widget<EditableText>(composerField()).controller.text,
      isEmpty,
    );
    final retry = find.text('重试');
    expect(retry, findsOneWidget);

    // 没有登录时不重复请求，先去账号页；回来之后输入区仍可用。
    await tester.tap(retry);
    await settle(tester);
    expect(find.byType(AccountPage), findsOneWidget);
    final records = await tester.runAsync(
      () => scope!.chat.discussion.records(),
    );
    expect(records, hasLength(1));
    expect(tester.takeException(), isNull);
  });
}
