import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:image_picker/image_picker.dart' show ImageSource, XFile;
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/application/pdf_import.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/rules/content_identity.dart';
import 'package:zhixin/ui/design/zhixin_sheet_options.dart';
import 'package:zhixin/ui/features/attachment_entry.dart';
import 'package:zhixin/ui/features/discussion_card_actions.dart';
import 'package:zhixin/ui/features/discussion_draft.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/discussion_stream.dart';
import 'package:zhixin/ui/features/material_page_widgets.dart';
import 'package:zhixin/ui/features/material_picker.dart';
import 'package:zhixin/ui/features/navigation.dart' show openMaterial;

import '../support/docx_fixture.dart';
import '../support/pptx_fixture.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 提问输入条“添加内容”抽屉与转存笔记的去向：抽屉取消时返回空、三个来源各自
/// 交出选择；选中的文件先存成材料再带回编号；笔记候选没有笔记时只提示。
void main() {
  registerWorkspaceTests();

  late FilePickerPlatform previousFilePicker;
  setUp(() => previousFilePicker = FilePickerPlatform.instance);
  tearDown(() => FilePickerPlatform.instance = previousFilePicker);

  /// 抽屉与面板要等真实异步区里那一次调用挂上路由，再交给假时间推进动画。
  late BuildContext pageContext;

  Future<void> pumpPage(
    WidgetTester tester, {
    MaterialService? material,
  }) async {
    scope = await pumpAppScope(
      tester,
      size: const Size(390, 1400),
      home: Builder(
        builder: (context) {
          pageContext = context;
          return const SizedBox.shrink();
        },
      ),
    );
    if (material != null) _replaceLibrary(material: material);
  }

  /// 打开一个浮层面板并把返回值记下来；面板要等交互才会关闭。
  Future<void> openPanel<T>(
    WidgetTester tester,
    Future<T?> Function() open,
    void Function(T? value) store,
  ) async {
    await tester.runAsync(() async {
      unawaited(open().then(store));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
  }

  /// 关掉面板之后让返回值回到用例。
  Future<void> collectResult(WidgetTester tester) async {
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
  }

  Finder toastText(String text) =>
      find.descendant(of: find.byType(forui.FToast), matching: find.text(text));

  testWidgets('添加内容的抽屉：三个来源各自交出选择，取消返回空', (tester) async {
    await pumpPage(tester);
    AttachmentChoice? choice;

    await openPanel(
      tester,
      () => chooseAttachment(pageContext),
      (v) => choice = v,
    );
    expect(find.text('添加内容'), findsOneWidget);
    expect(find.text('拍摄照片'), findsOneWidget);
    expect(find.text('从相册选择'), findsOneWidget);
    expect(find.text('从文件选择'), findsOneWidget);
    await tester.tap(find.text('拍摄照片'));
    await collectResult(tester);
    expect(choice, isA<PhotoAttachment>());
    expect((choice as PhotoAttachment).source, ImageSource.camera);

    await openPanel(
      tester,
      () => chooseAttachment(pageContext),
      (v) => choice = v,
    );
    await tester.tap(find.text('从相册选择'));
    await collectResult(tester);
    expect((choice as PhotoAttachment).source, ImageSource.gallery);

    await openPanel(
      tester,
      () => chooseAttachment(pageContext),
      (v) => choice = v,
    );
    await tester.tap(find.text('从文件选择'));
    await collectResult(tester);
    expect(choice, isA<DocumentAttachment>());

    // 按返回键收起抽屉：没有选择，结果是空。
    await openPanel(
      tester,
      () => chooseAttachment(pageContext),
      (v) => choice = v,
    );
    await tester.binding.handlePopRoute();
    await collectResult(tester);
    expect(choice, isNull);
    expect(find.text('添加内容'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页草稿加文件后先预览，点发送才写入编辑后的问题', (tester) async {
    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(name: '课堂笔记.txt', bytes: _utf8('今天复习了条件概率。')),
    ]);
    await openApp(tester, size: const Size(390, 1200));
    const draft = '这一步';
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('now-composer-input')),
        matching: editableFields(),
      ),
      draft,
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('now-composer-add')));
    await settle(tester);
    await tester.tap(find.text('从文件选择'));
    await settle(tester);

    final input = find.descendant(
      of: find.byType(DiscussionPage),
      matching: editableFields(),
    );
    expect(tester.widget<EditableText>(input).controller.text, draft);
    expect(find.text('已加入 1 条来源'), findsOneWidget);
    await waitFor(tester, find.text('已附文件，回答时可从中查找相关页。'));
    expect(find.textContaining('课堂笔记').hitTestable(), findsOneWidget);
    await tester.tap(find.text('已加入 1 条来源'));
    await waitFor(tester, find.text('移除'));
    await settle(tester);
    expect(find.textContaining('课堂笔记').hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(tester.widget<EditableText>(input).controller.text, draft);
    expect(
      await tester.runAsync(() => scope!.chat.discussion.records()),
      isEmpty,
    );

    const question = '这一步为什么用条件概率？';
    await tester.enterText(input, question);
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    await settle(tester);
    final messages = await tester.runAsync(() async {
      final record = (await scope!.chat.discussion.records()).single;
      return scope!.testing.conversations.messages(record.id);
    });
    expect(messages!.first.content, question);
    expect(find.text('已加入 1 条来源'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('新讨论未发送就返回，首页保留修改和整份文件，重新核对后才发送', (tester) async {
    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(name: '课堂笔记.txt', bytes: _utf8('概率论课堂笔记。')),
    ]);
    await openApp(tester, size: const Size(390, 844));
    final home = find.descendant(
      of: find.byKey(const ValueKey('now-composer-input')),
      matching: editableFields(),
    );
    final chat = find.descendant(
      of: find.byType(DiscussionPage),
      matching: editableFields(),
    );
    await tester.enterText(home, '这一步');
    await tester.tap(find.byKey(const ValueKey('now-composer-add')));
    await settle(tester);
    await tester.tap(find.text('从文件选择'));
    await settle(tester);
    const revised = '分母为什么是条件事件的概率？';
    await tester.enterText(chat, revised);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(tester.widget<EditableText>(home).controller.text, revised);
    expect(find.text('继续编辑 · 1 份文件'), findsOneWidget);
    expect(
      await tester.runAsync(() => scope!.chat.discussion.records()),
      isEmpty,
    );
    await preview(tester, 'home-pending-document');
    await tester.tap(find.byKey(const ValueKey('now-composer-send')));
    await settle(tester);
    expect(tester.widget<EditableText>(chat).controller.text, revised);
    expect(find.textContaining('已加入 1 条来源'), findsOneWidget);
    expect(
      await tester.runAsync(() => scope!.chat.discussion.records()),
      isEmpty,
    );
    await tester.tap(find.bySemanticsLabel('发送'));
    await settle(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    final saved = await tester.runAsync(() async {
      final record = (await scope!.chat.discussion.records()).single;
      return scope!.testing.conversations.messages(record.id);
    });
    expect(
      saved!.where((m) => m.role == MessageRole.user).single.content,
      revised,
    );
    expect(tester.widget<EditableText>(home).controller.text, isEmpty);
    expect(find.byKey(const ValueKey('now-draft-open')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  Future<String> startAsk(WidgetTester tester) async {
    final id = (await tester.runAsync(() async {
      final material = scope!.library.material;
      final id = await material.create(title: '高等数学讲义');
      await material.addPage(materialId: id, pageNo: 1, content: '一阶导数');
      await material.addPage(materialId: id, pageNo: 2, content: '泰勒公式与余项');
      return id;
    }))!;
    unawaited(
      openMaterial(tester.element(find.byType(Navigator).first), id, pageNo: 2),
    );
    await waitFor(tester, find.text('就这一页提问'));
    await settle(tester);
    await tester.tap(find.text('就这一页提问'));
    await settle(tester);
    return id;
  }

  Finder materialInput() => find.descendant(
    of: find.byType(MaterialAskComposer),
    matching: editableFields(),
  );

  Finder discussionInput() => find.descendant(
    of: find.byType(DiscussionPage),
    matching: editableFields(),
  );

  testWidgets('带着已选原文就这一页提问，返回接着改，确认后才发送一次', (tester) async {
    final ai = DelayedHelpAi()..resume.complete();
    await openApp(tester, ai: ai);
    final source = (await tester.runAsync(() async {
      final repo = scope!.testing.conversations;
      final conversation = await repo.create();
      return repo.append(
        conversation,
        role: MessageRole.user,
        content: '上次我只展开到二阶',
      );
    }))!;
    scope!.broughtSources.add('message/${source.id}');
    final id = await startAsk(tester);
    final field = materialInput();
    final chat = discussionInput();
    await tester.enterText(field, '为什么还要余项？');
    await tester.pump();
    final entry = tester.widget<EditableText>(field);
    entry.controller.selection = const TextSelection.collapsed(offset: 3);
    expect(entry.textInputAction, TextInputAction.go);
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await waitFor(tester, find.text('上次我只展开到二阶'));
    await settle(tester);
    expect(ai.entered.isCompleted, isFalse);
    expect(find.bySemanticsLabel('关于《高等数学讲义》第 2 页'), findsOneWidget);
    expect(
      tester.widget<EditableText>(chat).controller.selection.baseOffset,
      3,
    );
    const revised = '这里的余项可以如何估计？';
    await tester.enterText(chat, revised);
    const caret = TextSelection.collapsed(offset: 4);
    tester.widget<EditableText>(chat).controller.selection = caret;
    await tester.pump();
    await tester.binding.handlePopRoute();
    await settle(tester);
    final returned = tester.widget<EditableText>(field);
    expect(returned.controller.text, revised);
    expect(returned.controller.selection, caret);
    expect(returned.textInputAction, TextInputAction.go);
    expect(find.bySemanticsLabel('查看并继续编辑'), findsOneWidget);
    expect(scope!.broughtSources.length, 1);
    await preview(tester, 'material-ask-return');
    expect(ai.entered.isCompleted, isFalse);
    final drafts = await tester.runAsync(
      () => scope!.chat.discussion.records(),
    );
    expect(drafts!.single.id, source.conversationId);
    await tester.tap(find.bySemanticsLabel('查看并继续编辑'));
    await waitFor(tester, find.text('上次我只展开到二阶'));
    await settle(tester);
    expect(tester.widget<EditableText>(chat).controller.text, revised);
    expect(tester.widget<EditableText>(chat).controller.selection, caret);
    await tester.tap(find.text('不带入'));
    await settle(tester);
    expect(ai.entered.isCompleted, isFalse);
    await tester.tap(find.bySemanticsLabel('发送'));
    await waitFor(
      tester,
      find.textContaining('恢复之后才回来的提示', findRichText: true),
    );
    expect(ai.entered.isCompleted, isTrue);
    await tester.runAsync(() async {
      final records = await scope!.chat.discussion.records();
      final saved = records.where((r) => r.id != source.conversationId).single;
      expect(saved.materialId, id);
      expect(saved.pageNo, 2);
      final messages = await scope!.testing.conversations.messages(saved.id);
      expect(
        messages.where((m) => m.role == MessageRole.user).single.content,
        revised,
      );
    });
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('就这一页提问'), findsOneWidget);
    expect(find.text('第 2 页'), findsOneWidget);
    expect(scope!.broughtSources.isEmpty, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('材料页窄屏大字有键盘时，先核对或撤下查找来源，草稿留在本页', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.view.resetViewInsets);
    await openApp(tester, size: const Size(320, 740));
    await startAsk(tester);
    final field = materialInput();
    await tester.enterText(field, '怎么估计');
    tester.view.viewInsets = const FakeViewPadding(bottom: 284);
    final question = await tester.runAsync(
      () => scope!.testing.questions.create(stem: '余项会不会大于一？'),
    );
    final identity = 'question/$question';
    scope!.broughtSources.add(identity);
    await settle(tester);
    expect(
      tester.widget<EditableText>(field).textInputAction,
      TextInputAction.go,
    );
    expect(find.bySemanticsLabel('关于《高等数学讲义》第 2 页'), findsOneWidget);
    final source = find.byKey(const ValueKey('material-review-sources'));
    expect(find.text('来源 1'), findsOneWidget);
    expect(tester.getBottomLeft(field).dy, lessThanOrEqualTo(456));
    expect(tester.getSize(source).width, greaterThanOrEqualTo(44));
    expect(find.text('泰勒公式与余项').hitTestable(), findsOneWidget);
    await preview(tester, 'material-ask-narrow');
    await tester.tap(source);
    tester.view.resetViewInsets();
    final remove = find.byKey(ValueKey('selected-remove-$identity'));
    await waitFor(tester, remove);
    await settle(tester);
    await tester.tap(remove);
    await settle(tester);
    expect(scope!.broughtSources.isEmpty, isTrue);
    expect(tester.widget<EditableText>(field).controller.text, '怎么估计');
    expect(
      tester.widget<EditableText>(field).textInputAction,
      TextInputAction.send,
    );
    expect(find.byType(DiscussionPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('未发送就改选了材料、附件或页码，返回后保留选择，旧回执不能清空重写的草稿', () {
    final draft = QuestionEntryDraft();
    final space = ValueNotifier(0);
    addTearDown(space.dispose);
    addTearDown(draft.dispose);
    draft.bindSpace(space);
    draft.input.text = '比较两个例子';
    final first = draft.handOff(materialId: 'source', pageNo: 2);
    first.onReturn(
      NewQuestionDraft(
        input: draft.input.value,
        images: [XFile('example.png')],
        documents: const {'notes'},
        tags: const [],
        materialId: 'other',
        pageNo: 5,
      ),
    );
    final retry = draft.handOff(materialId: 'source', pageNo: 3);
    expect(retry.initial.materialId, 'other');
    expect(retry.initial.pageNo, 5);
    expect(retry.initial.images.single.path, 'example.png');
    expect(retry.initial.documents.single, 'notes');
    first.onSubmitted();
    expect(draft.input.text, '比较两个例子');
    retry.onReturn(retry.initial);
    draft.input.clear();
    draft.input.text = '比较两个例子';
    retry.onSubmitted();
    expect(draft.input.text, '比较两个例子');
    expect(draft.selected, isNotNull);
    final prior = draft.handOff(materialId: 'source', pageNo: 3);
    space.value++;
    prior.onReturn(prior.initial);
    expect(draft.input.text, isEmpty);
    expect(draft.selected, isNull);
  });

  testWidgets('换库后首页和已打开的预览均不向新空间带入旧问题', (tester) async {
    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(name: '课堂笔记.txt', bytes: _utf8('相互独立。')),
    ]);
    await openApp(tester, size: const Size(390, 844));
    final home = find.descendant(
      of: find.byKey(const ValueKey('now-composer-input')),
      matching: editableFields(),
    );
    await tester.enterText(home, '只留在原来的空间');
    await tester.tap(find.byKey(const ValueKey('now-composer-add')));
    await settle(tester);
    await tester.tap(find.text('从文件选择'));
    await settle(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('now-draft-open')));
    await settle(tester);
    expect(find.textContaining('已加入 1 条来源'), findsOneWidget);
    scope!.dataVersion.value++;
    await settle(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(tester.widget<EditableText>(home).controller.text, isEmpty);
    expect(find.byKey(const ValueKey('now-draft-open')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('附件文件先存成材料再带回编号，超限与读不出的只给提示', (tester) async {
    await pumpPage(tester);

    // 纯文本：按扩展名认成材料，文件名去掉扩展名作标题。
    final original = _utf8('\uFEFF今天复习了条件概率。\r\n');
    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(name: '课堂笔记.txt', bytes: original),
    ]);
    String? importedId;
    await tester.runAsync(() async {
      importedId = await importDocumentAttachment(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(importedId, isNotNull);
    expect(toastText('《课堂笔记》已存为材料，本次提问可用'), findsOneWidget);
    final textMaterial = await tester.runAsync(
      () => scope!.library.material.byId(importedId!),
    );
    expect(textMaterial!.sourceKind, MaterialSourceKind.text);
    expect(textMaterial.sourceFileName, '课堂笔记.txt');
    expect(textMaterial.sourceFileHash, contentHash(original));
    expect(
      await tester.runAsync(
        () => scope!.testing.materials.sourceFileBytes(importedId!),
      ),
      orderedEquals(original),
    );
    await clearToasts(tester);

    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(name: '课堂讲义.md', bytes: _utf8('# 复习\n**条件概率**的定义')),
    ]);
    final markdownId = await tester.runAsync(
      () => importDocumentAttachment(pageContext),
    );
    final markdownMaterial = await tester.runAsync(
      () => scope!.library.material.byId(markdownId!),
    );
    expect(markdownMaterial!.sourceKind, MaterialSourceKind.markdown);
    expect(markdownMaterial.sourceFileName, '课堂讲义.md');
    expect(
      markdownMaterial.sourceFileHash,
      contentHash(_utf8('# 复习\n**条件概率**的定义')),
    );
    await clearToasts(tester);

    // Word：片段随导入写入，标题仍取文件名。
    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(name: '概率讲义.docx', bytes: docxFixture()),
    ]);
    String? docxId;
    await tester.runAsync(() async {
      docxId = await importDocumentAttachment(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(docxId, isNotNull);
    final docxMaterial = await tester.runAsync(
      () => scope!.library.material.byId(docxId!),
    );
    expect(docxMaterial!.sourceKind, MaterialSourceKind.docx);
    await clearToasts(tester);

    // PPT：每张幻灯片算一页。
    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(name: '课堂课件.pptx', bytes: pptxFixture()),
    ]);
    String? pptxId;
    await tester.runAsync(() async {
      pptxId = await importDocumentAttachment(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1200));
    expect(pptxId, isNotNull);
    final pptxMaterial = await tester.runAsync(
      () => scope!.library.material.byId(pptxId!),
    );
    expect(pptxMaterial!.sourceKind, MaterialSourceKind.pptx);
    await clearToasts(tester);

    // 超过 PDF 上限：不读内容也不写材料，只说明一句。
    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(
        name: '整本讲义.pdf',
        bytes: Uint8List.fromList(const [0x25, 0x50, 0x44, 0x46]),
        reportedLength: maxPdfBytes + 1,
      ),
    ]);
    String? oversizeId;
    await tester.runAsync(() async {
      oversizeId = await importDocumentAttachment(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(oversizeId, isNull);
    expect(toastText('PDF 文件超过 512 MB 上限'), findsOneWidget);
    await clearToasts(tester);

    // 打不开文件选择器：说明里写清这次提问没有变动。
    FilePickerPlatform.instance = _ThrowingFilePicker();
    String? failedId;
    await tester.runAsync(() async {
      failedId = await importDocumentAttachment(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(failedId, isNull);
    expect(find.textContaining('打开文件选择器没有完成'), findsOneWidget);
    expect(find.textContaining('请重试'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('附件导入时当前本机记录切换就提示重新选择文件，不写入材料', (tester) async {
    await pumpPage(tester);
    _replaceLibrary(
      material: _EpochChangingMaterialService(scope!.library.material),
    );
    FilePickerPlatform.instance = _FixedFilePicker([
      _FakePickedFile(name: '复习提纲.md', bytes: _utf8('## 复习\n\n先做条件概率。')),
    ]);

    String? importedId;
    await tester.runAsync(() async {
      importedId = await importDocumentAttachment(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(importedId, isNull);
    expect(find.textContaining('当前资料库已切换或更新，请重新选择文件'), findsOneWidget);
    final materials = await tester.runAsync(
      () => scope!.library.material.list(),
    );
    expect(materials, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('转存时读不到笔记仍能新建，重试追加时保留原消息和来源', (tester) async {
    await pumpPage(tester);
    final material = scope!.library.material;
    final seed = (await tester.runAsync(() async {
      final note = await material.writeNote(title: '复习笔记', content: '先看定义');
      final id = await scope!.chat.discussion.createConversation(title: '条件概率');
      final message = await scope!.testing.conversations.append(
        id,
        role: MessageRole.assistant,
        content: '再看例题',
      );
      return (noteId: note.materialId, message: message);
    }))!;
    final stream = DiscussionStream();
    addTearDown(stream.dispose);
    final actions = DiscussionCardActions(
      stream: stream,
      onChanged: () {},
      showNotice: fail,
    );
    _replaceLibrary(material: _FailingListService(material));
    final save = actions.saveAsNote(
      pageContext,
      conversationId: seed.message.conversationId,
      message: seed.message,
    );
    await waitFor(tester, find.text('追加到已有笔记'));
    await tester.pumpAndSettle();
    expect(find.textContaining('读取笔记列表没有完成'), findsOneWidget);
    expect(find.textContaining('还没有笔记'), findsNothing);
    final create = find.byKey(const ValueKey('note-target-create'));
    expect(tester.widget<ZhixinSheetOption>(create).onPress, isNotNull);
    _replaceLibrary(material: material);
    await tester.tap(find.text('追加到已有笔记'));
    final target = find.byKey(ValueKey('note-pick-${seed.noteId}'));
    await waitFor(tester, target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await waitFor(tester, find.textContaining('已追加到笔记'));
    await save;
    await tester.runAsync(() async {
      expect(await material.list(), hasLength(1));
      final page = await material.page(seed.noteId, 1);
      expect(page!.content, contains('先看定义'));
      expect(page.content, contains('再看例题'));
      final origin = (await material.noteOrigins(seed.noteId)).single;
      expect(origin.table, 'message');
      expect(origin.id, seed.message.id);
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('转存笔记：没有笔记时只提示，有笔记时按最近改动列出并交出选中的一份', (tester) async {
    await pumpPage(tester);
    Material? picked;
    await openPanel(
      tester,
      () => showNotePicker(pageContext),
      (v) => picked = v,
    );
    expect(find.text('暂无笔记，请先选“新建笔记”'), findsOneWidget);
    expect(picked, isNull);
    await collectResult(tester);
    await clearToasts(tester);

    // 两份笔记：后写的那份排在前面。
    await tester.runAsync(() async {
      await scope!.library.material.writeNote(
        title: '先写的笔记',
        content: '第一份正文。',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await scope!.library.material.writeNote(
        title: '后写的笔记',
        content: '第二份正文。',
      );
    });
    await openPanel(
      tester,
      () => showNotePicker(pageContext),
      (v) => picked = v,
    );
    expect(find.text('追加到哪份笔记'), findsOneWidget);
    expect(find.text('先写的笔记'), findsOneWidget);
    expect(find.text('后写的笔记'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('后写的笔记')).dy,
      lessThan(tester.getTopLeft(find.text('先写的笔记')).dy),
    );
    await tester.tap(find.text('后写的笔记'));
    await collectResult(tester);
    expect(picked, isNotNull);
    expect(picked!.title, '后写的笔记');
    expect(tester.takeException(), isNull);
  });

  testWidgets('材料选择器在没有材料时提示先导入，不打开面板', (tester) async {
    await pumpPage(tester);
    MaterialSelection? selection;
    await tester.runAsync(() async {
      selection = await showMaterialPicker(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(selection, isNull);
    expect(find.text('还没有材料，请到学习库导入'), findsOneWidget);
    expect(find.text('查找材料'), findsNothing);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('笔记与材料列表读不出来时提示再打开一次，选择结果为空', (tester) async {
    await pumpPage(tester);
    _replaceLibrary(material: _FailingListService(scope!.library.material));

    Material? note;
    await tester.runAsync(() async {
      note = await showNotePicker(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(note, isNull);
    expect(find.textContaining('读取笔记列表没有完成'), findsOneWidget);
    expect(find.textContaining('暂无笔记'), findsNothing);
    expect(find.textContaining('请重新打开'), findsOneWidget);
    await clearToasts(tester);

    MaterialSelection? selection;
    await tester.runAsync(() async {
      selection = await showMaterialPicker(pageContext);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(selection, isNull);
    expect(find.textContaining('读取材料列表没有完成'), findsOneWidget);
    expect(find.textContaining('还没有材料'), findsNothing);
    expect(find.textContaining('请重新打开'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });
}

Uint8List _utf8(String text) => Uint8List.fromList(utf8.encode(text));

/// 只替换页面经 AppScope 取到的材料服务，其余服务保持原样。
void _replaceLibrary({required MaterialService material}) {
  final current = scope!.services;
  final library = current.library;
  scope!.testing.replaceServices(
    AppServices(
      chat: current.chat,
      study: current.study,
      library: LibraryServices(
        material: material,
        search: library.search,
        searchIndexFactory: library.searchIndexFactory,
      ),
      memory: current.memory,
      settings: current.settings,
      data: current.data,
      account: current.account,
    ),
  );
}

/// 材料服务替身：数据代次逐次变化，用来走“导入期间本机记录已切换”那一支。
class _EpochChangingMaterialService extends MaterialService {
  _EpochChangingMaterialService(MaterialService inner)
    : _inner = inner,
      super(
        materials: inner.materials,
        transactions: inner.transactions,
        runtime: inner.runtime,
        receipts: inner.receipts,
        account: inner.account,
        assets: inner.assets,
      );

  final MaterialService _inner;
  int _reads = 0;

  /// 第一次读到的代次作为导入基线，之后每次都比它新一档。
  @override
  int get dataEpoch => _inner.dataEpoch + (_reads++ == 0 ? 0 : 1);
}

/// 材料服务替身：材料列表读取按失败返回，用来走选择器与笔记候选的读取失败。
class _FailingListService extends MaterialService {
  _FailingListService(MaterialService inner)
    : super(
        materials: inner.materials,
        transactions: inner.transactions,
        runtime: inner.runtime,
        receipts: inner.receipts,
        account: inner.account,
        assets: inner.assets,
      );

  @override
  Future<List<Material>> list({String? goalId}) async =>
      throw StateError('测试注入：材料列表读取失败');
}

/// 依次交出预先排好的文件；用完之后按取消返回空。
class _FixedFilePicker extends FilePickerPlatform {
  _FixedFilePicker(this._files);

  final List<PlatformFile> _files;
  int _taken = 0;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    if (_taken >= _files.length) return null;
    return _files[_taken++];
  }
}

/// 打不开的选择器：交给页面的失败说明由这里来的那一支。
class _ThrowingFilePicker extends FilePickerPlatform {
  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => throw StateError('测试注入：文件选择器打不开');
}

/// 假文件：大小按 [reportedLength] 报告，读取时才交出字节。
final class _FakePickedFile extends PlatformFile {
  _FakePickedFile({
    required this.name,
    required this.bytes,
    this.reportedLength,
  });

  @override
  final String name;

  final Uint8List bytes;
  final int? reportedLength;

  @override
  Uri get uri => Uri.file(name);

  @override
  XFile get xFile => XFile(name);

  @override
  int? lengthSync() => reportedLength ?? bytes.length;

  @override
  Future<int?> length() async => reportedLength ?? bytes.length;

  @override
  Future<Uint8List> readAsBytes() async => bytes;

  @override
  Stream<Uint8List> readAsByteStream() => Stream.value(bytes);
}
