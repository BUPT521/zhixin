import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart' hide Material, MaterialPage;
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/write_result.dart';
import 'package:zhixin/ui/design/zhixin_header.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';
import 'package:zhixin/ui/features/discussion_message.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/materials_page.dart';

import '../support/app_settle.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 材料阅读页的顶栏更多菜单：哪些操作按来源给、删除与更正记录、本页题目、
/// 笔记来源，以及读不到这份材料时的说明与返回。
void main() {
  registerWorkspaceTests();

  /// 轮询到目标控件出现；页面读取都在真异步区里完成。
  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 480,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('等待界面出现超时：$finder');
  }

  Future<void> finishTransition(WidgetTester tester) => tester.pumpAndSettle(
    const Duration(milliseconds: 100),
    EnginePhase.sendSemanticsUpdate,
    const Duration(seconds: 5),
  );

  Future<GlobalKey<NavigatorState>> pumpShell(WidgetTester tester) async {
    final navigator = GlobalKey<NavigatorState>();
    scope = await pumpAppScope(
      tester,
      size: const Size(390, 1400),
      navigator: navigator,
    );
    return navigator;
  }

  Future<void> pushDetail(
    WidgetTester tester,
    GlobalKey<NavigatorState> navigator,
    String materialId,
  ) async {
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => MaterialDetailPage(materialId: materialId),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Finder moreMenu() => find.byWidgetPredicate(
    (widget) => widget is ZhixinIconButton && widget.tooltip == '更多',
  );

  /// 打开顶栏“更多”，读到菜单项之后返回。
  Future<void> openMoreMenu(WidgetTester tester) async {
    await tester.tap(moreMenu());
    await pumpUntil(tester, find.text('改标签'));
    await finishTransition(tester);
  }

  /// 点菜单以外的遮罩收起浮层，回到阅读页。
  Future<void> dismissMenu(WidgetTester tester) async {
    await tester.tapAt(const Offset(16, 420));
    await finishTransition(tester);
  }

  testWidgets('更多菜单按材料来源给操作：PDF 有精细解析，笔记是编辑笔记', (tester) async {
    final navigator = await pumpShell(tester);
    late String textId;
    late String pdfId;
    late String noteId;
    await tester.runAsync(() async {
      final material = scope!.library.material;
      textId = await material.create(title: '纯文本讲义');
      await material.addPage(
        materialId: textId,
        pageNo: 1,
        content: '纯文本的第一页正文。',
      );
      pdfId = await material.create(
        title: 'PDF 讲义',
        kind: MaterialSourceKind.pdf,
      );
      await material.addPage(
        materialId: pdfId,
        pageNo: 1,
        content: 'PDF 的第一页轻量正文。',
      );
      noteId = await material.create(
        title: '我的笔记',
        kind: MaterialSourceKind.manual,
      );
      await material.addPage(materialId: noteId, pageNo: 1, content: '笔记的正文。');
    });

    // 普通材料：页内查找在顶栏动作里；更多菜单里有更正这一页，没有 PDF 才有的两项，也没有编辑笔记。
    await pushDetail(tester, navigator, textId);
    await pumpUntil(tester, find.text('纯文本的第一页正文。'));
    expect(
      find.byWidgetPredicate(
        (widget) => widget is ZhixinHeaderAction && widget.tooltip == '页内查找',
      ),
      findsOneWidget,
    );
    await openMoreMenu(tester);
    for (final label in ['本页讨论与题目', '更正这一页', '更正记录', '改标签', '删除材料']) {
      expect(find.text(label), findsOneWidget, reason: '菜单里没有 $label');
    }
    expect(find.text('页内查找'), findsNothing);
    expect(find.text('精细解析这一页'), findsNothing);
    expect(find.text('编辑笔记'), findsNothing);
    await dismissMenu(tester);
    navigator.currentState!.pop();
    await finishTransition(tester);

    // PDF 材料：文字较少时正文区状态条与更多菜单都提供精细解析入口，点范围入口先要登录。
    await pushDetail(tester, navigator, pdfId);
    await pumpUntil(tester, find.text('PDF 的第一页轻量正文。'));
    expect(
      find.byKey(const ValueKey('material-pdf-page-state-sparse')),
      findsOneWidget,
    );
    await openMoreMenu(tester);
    expect(find.text('精细解析这一页'), findsNWidgets(2));
    expect(find.text('按范围精细解析与进度'), findsOneWidget);
    expect(find.text('更正这一页'), findsOneWidget);
    await tester.tap(find.text('按范围精细解析与进度'));
    await pumpUntil(tester, find.text('请先登录后再精细解析'));
    expect(find.byType(forui.FDialog), findsNothing);
    await finishTransition(tester);
    navigator.currentState!.pop();
    await finishTransition(tester);

    // 笔记：菜单里只有编辑笔记，没有更正这一页。
    await pushDetail(tester, navigator, noteId);
    await pumpUntil(tester, find.text('笔记的正文。'));
    await openMoreMenu(tester);
    expect(find.text('编辑笔记'), findsOneWidget);
    expect(find.text('更正这一页'), findsNothing);
    expect(find.text('更正记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PDF 空页发起精细解析：取消不写，确认后失败只提示且正文不变', (tester) async {
    final navigator = await pumpShell(tester);
    late String pdfId;
    await tester.runAsync(() async {
      // 扫描页没有文字层：导入时允许空正文，这里按同一条写入路径造出来。
      pdfId = await scope!.library.material.importMaterial(
        title: '扫描版讲义',
        kind: MaterialSourceKind.pdf,
        pages: const [
          (
            pageNo: 1,
            content: '',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
        ],
      );
    });
    await pushDetail(tester, navigator, pdfId);
    await pumpUntil(tester, find.text('本页没有提取到文字。'));
    // PDF 的空页给的是精细解析这一页，不是“添加一页”。
    expect(find.text('添加一页'), findsNothing);

    await tester.tap(find.text('精细解析这一页'));
    await pumpUntil(tester, find.text('开始精细解析'));
    expect(find.textContaining('没有原件时会上传整份 PDF'), findsOneWidget);
    expect(find.textContaining('复用已有结果不扣积分'), findsOneWidget);
    expect(find.textContaining('替换本页正文，可在“更正记录”中撤销'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await finishTransition(tester);
    expect(find.byType(forui.FDialog), findsNothing);
    expect(find.byType(forui.FToast), findsNothing);

    // 确认之后才发起：原件不在本机时只提示一句，轻量正文原样留着。
    await tester.tap(find.text('精细解析这一页'));
    await pumpUntil(tester, find.text('开始精细解析'));
    await tester.tap(find.text('开始精细解析'));
    await pumpUntil(
      tester,
      find.textContaining(RegExp('原始 PDF 文件不在本机|尚未允许联网|需要登录')),
    );
    expect(find.text('本页没有提取到文字。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('删除材料：取消则保留，确认后移入回收站并返回上一页', (tester) async {
    final navigator = await pumpShell(tester);
    late String materialId;
    await tester.runAsync(() async {
      materialId = await scope!.library.material.create(title: '要删的讲义');
      await scope!.library.material.addPage(
        materialId: materialId,
        pageNo: 1,
        content: '这一段会随材料进回收站。',
      );
    });
    await pushDetail(tester, navigator, materialId);
    await pumpUntil(tester, find.text('这一段会随材料进回收站。'));

    await openMoreMenu(tester);
    await tester.tap(find.text('删除材料'));
    await pumpUntil(tester, find.text('删除「要删的讲义」'));
    expect(find.text('将移入回收站保留 14 天，可在“我的 → 回收站”还原。'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await finishTransition(tester);
    final kept = await tester.runAsync(
      () => scope!.library.material.byId(materialId),
    );
    expect(kept, isNotNull);
    expect(find.byType(MaterialDetailPage), findsOneWidget);

    // 再点一次确认删除：材料进回收站，阅读页退回上一级，提示条给撤销。
    await openMoreMenu(tester);
    await tester.tap(find.text('删除材料'));
    await pumpUntil(tester, find.text('删除「要删的讲义」'));
    await tester.tap(find.text('删除'));
    await pumpUntil(tester, find.text('已把材料移入回收站'));
    expect(
      find.descendant(of: find.byType(forui.FToast), matching: find.text('撤销')),
      findsOneWidget,
    );
    await finishTransition(tester);
    expect(find.byType(MaterialDetailPage), findsNothing);
    final listed = await tester.runAsync(() => scope!.library.material.list());
    expect(listed, isEmpty);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('已有空白页可直接补充正文，空的关联与更正记录只给短提示', (tester) async {
    final navigator = await pumpShell(tester);
    late String materialId;
    await tester.runAsync(() async {
      materialId = await scope!.library.material.importMaterial(
        title: '待补正文的讲义',
        pages: const [
          (
            pageNo: 1,
            content: '',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
        ],
      );
    });
    await pushDetail(tester, navigator, materialId);
    await pumpUntil(tester, find.text('这一页还没有原文。'));
    expect(find.text('补充正文'), findsOneWidget);
    expect(find.text('添加一页'), findsNothing);

    // 本页没有关联题目：只提示一句，不打开题目面板。
    await openMoreMenu(tester);
    await tester.tap(find.text('本页讨论与题目'));
    await pumpUntil(tester, find.text('第 1 页暂无关联的讨论或题目'));
    expect(find.text('第 1 页的题目'), findsNothing);

    await clearToasts(tester);
    await openMoreMenu(tester);
    await tester.tap(find.text('更正记录'));
    await pumpUntil(tester, find.text('第 1 页暂无可撤销的更正'));
    expect(find.text('第 1 页的更正记录'), findsNothing);
    await clearToasts(tester);

    await tester.tap(find.text('补充正文'));
    await pumpUntil(tester, find.text('保存更正'));
    await tester.enterText(
      find.descendant(
        of: find.byType(forui.FDialog),
        matching: find.byType(EditableText),
      ),
      '补写的第 1 页',
    );
    await tester.tap(find.text('保存更正'));
    await pumpUntil(
      tester,
      find.byKey(const ValueKey('material-page-content-1')),
    );
    final pages = await tester.runAsync(
      () => scope!.library.material.pages(materialId),
    );
    expect(pages!.single.content, '补写的第 1 页');
    expect(pages.single.pageNo, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('还没有页码的材料：普通材料给添加一页，Word 材料只说明', (tester) async {
    final navigator = await pumpShell(tester);
    late String textId;
    late String docxId;
    await tester.runAsync(() async {
      textId = await scope!.library.material.create(title: '空讲义');
      docxId = await scope!.library.material.create(
        title: '空 Word 讲义',
        kind: MaterialSourceKind.docx,
      );
    });

    await pushDetail(tester, navigator, textId);
    await pumpUntil(tester, find.text('这份材料还没有原文'));
    expect(find.text('添加原文后可引用或发起讨论。'), findsNothing);
    expect(find.text('添加一页'), findsOneWidget);
    navigator.currentState!.pop();
    await finishTransition(tester);

    // Word 材料的片段随导入写入，空态里不再给添加入口。
    await pushDetail(tester, navigator, docxId);
    await pumpUntil(tester, find.text('这份材料还没有原文'));
    expect(find.text('请重新导入 Word 文件。'), findsOneWidget);
    expect(find.text('添加一页'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('笔记详情区分原话和解释，点来源回到原讨论中的那条消息', (tester) async {
    final navigator = await pumpShell(tester);
    late String noteId;
    late String messageId;
    late String conversationId;
    await tester.runAsync(() async {
      conversationId = await scope!.chat.discussion.createConversation(
        title: '来源讨论',
      );
      final message = await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.user,
        content: '我以为零向量有方向。',
      );
      messageId = message.id;
      final reply = await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.assistant,
        content: '零向量没有确定的方向。',
      );
      final note = await scope!.library.material.writeNote(
        title: '带来源的笔记',
        content: '笔记正文第一段。',
        originTable: 'message',
        originId: message.id,
        summary: '存为笔记：带来源的笔记',
      );
      noteId = note.materialId;
      await scope!.library.material.appendToNote(
        materialId: noteId,
        content: '笔记正文第二段。',
        originTable: 'message',
        originId: reply.id,
      );
    });
    final reader = _NoteOriginReader(scope!.library.material);
    _replaceLibrary(material: reader);
    await pushDetail(tester, navigator, noteId);
    await pumpUntil(tester, find.text('来源'));
    expect(reader.subscriptions, 1);
    expect(find.text('你的原话 · 来源讨论'), findsOneWidget);
    expect(find.text('我以为零向量有方向。'), findsOneWidget);
    expect(find.text('搭子的回答 · 来源讨论'), findsOneWidget);
    expect(find.text('零向量没有确定的方向。'), findsOneWidget);

    // 两条来源共用一次订阅。读取失败和重试期间不泄露删除前的摘录。
    reader.fail = true;
    await tester.runAsync(
      () => scope!.testing.conversations.delete(conversationId),
    );
    await pumpUntil(tester, find.textContaining('读取这份笔记的来源没有完成'));
    await finishTransition(tester);
    expect(find.text('我以为零向量有方向。'), findsNothing);
    expect(find.text('零向量没有确定的方向。'), findsNothing);
    expect(find.textContaining('来源讨论'), findsNothing);
    expect(find.textContaining('笔记正文第一段。'), findsOneWidget);
    reader.fail = false;
    await tester.tap(find.widgetWithText(forui.FButton, '重试'));
    await tester.pump();
    expect(find.text('我以为零向量有方向。'), findsNothing);
    await pumpUntil(tester, find.text('来源已删除'));
    expect(find.text('来源已删除'), findsNWidgets(2));
    expect(find.text('这条来源已经删除'), findsNothing);
    expect(reader.subscriptions, 2);
    await tester.runAsync(
      () => scope!.testing.conversations.restore(conversationId),
    );
    await pumpUntil(tester, find.text('我以为零向量有方向。'));
    expect(find.text('零向量没有确定的方向。'), findsOneWidget);
    expect(find.text('来源已删除'), findsNothing);
    expect(reader.subscriptions, 2);

    scope!.dataVersion.value++;
    await tester.pump();
    expect(find.textContaining('来源讨论'), findsNothing);
    await pumpUntil(tester, find.text('你的原话 · 来源讨论'));
    await tester.tap(find.text('你的原话 · 来源讨论'));
    await pumpUntil(
      tester,
      find.byWidgetPredicate(
        (w) =>
            w is DiscussionMessage &&
            w.highlighted &&
            w.message.id == messageId,
      ),
    );
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从笔记读到引文原页，返回后原文更正、删除和还原也更新原讨论', (tester) async {
    final navigator = await pumpShell(tester);
    late String source, noteId, conversation, messageId;
    const quote = '只有分母非零时才能相除。';
    await tester.runAsync(() async {
      final materials = scope!.testing.materials;
      source = await materials.create(title: '代数讲义');
      await materials.addPage(materialId: source, pageNo: 1, content: '第一章');
      await materials.addPage(
        materialId: source,
        pageNo: 2,
        content: '只有分母非零时\n才能相除。',
      );
      final chat = scope!.chat.discussion;
      conversation = await chat.createConversation(title: '等式两边相除');
      final message = await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.assistant,
        content: '先检查两边要除的数是否可能为零。',
        payload: ChatMessagePayload(
          citations: [
            Citation(
              materialId: source,
              materialTitle: '旧书名',
              pageNo: 2,
              quote: quote,
              verified: true,
            ),
          ],
        ),
      );
      messageId = message.id;
      noteId = (await chat.saveAsNote(
        conversationId: conversation,
        messageId: messageId,
      )).materialId;
    });

    await pushDetail(tester, navigator, noteId);
    await pumpUntil(tester, find.byType(CitationStrip));
    expect(find.text('代数讲义'), findsOneWidget);
    expect(find.text('原文已核对'), findsOneWidget);
    await tester.tap(find.byType(CitationStrip));
    await pumpUntil(tester, find.text('2 / 2 页'));
    await finishTransition(tester);
    final page = tester.widget<MaterialDetailPage>(
      find.byType(MaterialDetailPage),
    );
    expect(page.materialId, source);
    expect(page.citationQuote, quote);
    expect(find.text('原文已核对'), findsOneWidget);
    navigator.currentState!.pop();
    await finishTransition(tester);

    await tester.runAsync(() async {
      final library = scope!.library.material;
      await library.correctPage(
        page: (await library.page(source, 2))!,
        corrected: '两边不能同时除以零。',
      );
    });
    await pumpUntil(tester, find.text('待核实'));
    expect(find.text('原文已核对'), findsNothing);
    await tester.tap(find.byKey(ValueKey('note-origin-message-$messageId')));
    await pumpUntil(tester, find.byType(DiscussionMessage));
    await finishTransition(tester);
    expect(find.text('待核实'), findsOneWidget);
    await tester.runAsync(() => scope!.library.material.delete(source));
    await settle(tester);
    expect(find.byType(CitationStrip), findsNothing);
    expect(find.text('代数讲义'), findsNothing);
    await tester.runAsync(() => scope!.testing.materials.restore(source));
    await pumpUntil(tester, find.byType(CitationStrip));
    expect(find.text('待核实'), findsOneWidget);
    await tester.runAsync(() async {
      final library = scope!.library.material;
      final stored = await scope!.testing.conversations.messageById(messageId);
      expect(stored!.payload!.citations.single.verified, isTrue);
      await library.correctPage(
        page: (await library.page(source, 2))!,
        corrected: quote,
      );
    });
    await pumpUntil(tester, find.text('原文已核对'));
    navigator.currentState!.pop();
    await finishTransition(tester);
    expect(find.text('原文已核对'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('多页笔记在第 2 页同样显示来源卡片', (tester) async {
    final navigator = await pumpShell(tester);
    late String noteId;
    await tester.runAsync(() async {
      final conversationId = await scope!.testing.conversations.create();
      final message = await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.assistant,
        content: '这条回答要转存成多页笔记。',
      );
      final note = await scope!.library.material.writeNote(
        title: '多页笔记',
        content: '第一页正文。',
        originTable: 'message',
        originId: message.id,
        summary: '存为笔记：多页笔记',
      );
      noteId = note.materialId;
      await scope!.library.material.addPage(
        materialId: noteId,
        pageNo: 2,
        content: '第二页正文。',
      );
    });
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => MaterialDetailPage(materialId: noteId, pageFrom: 2),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await pumpUntil(tester, find.text('第二页正文。'));
    await pumpUntil(tester, find.text('来源'));
    expect(find.text('搭子的回答'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('笔记正文可以就地编辑，正文为空时留在对话框里说明', (tester) async {
    final navigator = await pumpShell(tester);
    late String noteId;
    await tester.runAsync(() async {
      final note = await scope!.library.material.writeNote(
        title: '可编辑的笔记',
        content: '原来的笔记正文。',
      );
      noteId = note.materialId;
    });
    await pushDetail(tester, navigator, noteId);
    await pumpUntil(tester, find.text('原来的笔记正文。'));

    await openMoreMenu(tester);
    await tester.tap(find.text('编辑笔记'));
    await pumpUntil(tester, find.byKey(const ValueKey('note-edit-content')));
    await finishTransition(tester);
    final field = find.descendant(
      of: find.byKey(const ValueKey('note-edit-content')),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(field).controller.text, '原来的笔记正文。');

    // 正文清空之后保存：说明写在字段下方，对话框不关闭。
    await tester.enterText(field, '   ');
    await tester.tap(find.text('保存'));
    await finishTransition(tester);
    expect(find.text('写一点正文再保存。'), findsOneWidget);

    await tester.enterText(field, '编辑之后的笔记正文。');
    await tester.tap(find.text('保存'));
    await pumpUntil(tester, find.text('已保存笔记'));
    expect(
      find.descendant(of: find.byType(forui.FToast), matching: find.text('撤销')),
      findsOneWidget,
    );
    await pumpUntil(tester, find.text('编辑之后的笔记正文。'));
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('更正原文时误点遮罩可以继续，放弃修改或改回原样都保留已保存的正文', (tester) async {
    final navigator = await pumpShell(tester);
    final service = scope!.library.material;
    const original = '讲义原文。';
    final id = await tester.runAsync(() async {
      final id = await service.create(title: '更正讲义');
      await service.addPage(materialId: id, pageNo: 1, content: original);
      return id;
    });
    await pushDetail(tester, navigator, id!);
    await pumpUntil(tester, find.text(original));
    final field = find.descendant(
      of: find.byType(forui.FDialog),
      matching: find.byType(EditableText),
    );
    Future<void> edit() async {
      await openMoreMenu(tester);
      await tester.tap(find.text('更正这一页'));
      await pumpUntil(tester, field);
      await finishTransition(tester);
    }

    await edit();
    await tester.enterText(field, '补充一个条件。');
    await tester.tap(find.text('保存后，后续引用将使用新内容。'));
    await finishTransition(tester);
    expect(find.text('放弃修改'), findsNothing);
    await tester.tapAt(const Offset(8, 8));
    await finishTransition(tester);
    expect(find.text('放弃修改'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await finishTransition(tester);
    expect(tester.widget<EditableText>(field).controller.text, '补充一个条件。');
    await tester.tap(find.text('取消'));
    await finishTransition(tester);
    await tester.tap(find.text('放弃修改'));
    await finishTransition(tester);
    expect(field, findsNothing);
    expect(find.text(original), findsOneWidget);
    expect(
      (await tester.runAsync(() => service.page(id, 1)))!.content,
      original,
    );

    await edit();
    await tester.enterText(field, '临时修改。');
    await tester.enterText(field, original);
    await tester.binding.handlePopRoute();
    await finishTransition(tester);
    expect(find.text('放弃修改'), findsNothing);
    expect(field, findsNothing);
    expect(find.text(original), findsOneWidget);
  });

  testWidgets('编辑时另一端追加内容，保留输入并在每次确认前核对最新正文', (tester) async {
    final navigator = await pumpShell(tester);
    final service = scope!.library.material;
    final note = await tester.runAsync(
      () => service.writeNote(title: '条件', content: '原文'),
    );
    final id = note!.materialId;
    await pushDetail(tester, navigator, id);
    await pumpUntil(tester, find.text('原文'));
    await openMoreMenu(tester);
    await tester.tap(find.text('编辑笔记'));
    final field = find.descendant(
      of: find.byKey(const ValueKey('note-edit-content')),
      matching: find.byType(EditableText),
    );
    await pumpUntil(tester, field);
    await finishTransition(tester);
    await tester.enterText(field, '我补充的条件。');
    for (final extra in ['新的推导', '第二次更正']) {
      await tester.runAsync(
        () => service.appendToNote(materialId: id, content: extra),
      );
      await tester.tap(find.text(extra == '新的推导' ? '保存' : '确认修改'));
      await pumpUntil(tester, find.text('确认修改'));
      await settleFrames(tester, scope);
      expect(tester.widget<EditableText>(field).controller.text, '我补充的条件。');
      final page = await tester.runAsync(() => service.page(id, 1));
      expect(page!.content, contains(extra));
      expect(find.text(page.content), findsWidgets);
    }
    await tester.binding.handlePopRoute();
    await finishTransition(tester);
    await tester.tap(find.text('继续编辑'));
    await finishTransition(tester);
    expect(tester.widget<EditableText>(field).controller.text, '我补充的条件。');
    expect(find.textContaining('正文已在别处修改'), findsOneWidget);
    await tester.enterText(field, '我补充的条件与第二次更正。');
    await tester.tap(find.text('确认修改'));
    await pumpUntil(tester, find.text('已保存笔记'));
    await finishTransition(tester);
    expect(field, findsNothing);
    expect(find.text('我补充的条件与第二次更正。'), findsOneWidget);
    await clearToasts(tester);
  });

  testWidgets('保存笔记期间返回不关闭编辑框，写入失败后可以保留正文重试', (tester) async {
    final navigator = await pumpShell(tester);
    final material = _RetryCorrectionService(scope!.library.material);
    _replaceLibrary(material: material);
    final note = await tester.runAsync(
      () => material.writeNote(title: '重试保存的笔记', content: '修改前的正文。'),
    );
    await pushDetail(tester, navigator, note!.materialId);
    await pumpUntil(tester, find.text('修改前的正文。'));
    await openMoreMenu(tester);
    await tester.tap(find.text('编辑笔记'));
    final editor = find.byKey(const ValueKey('note-edit-content'));
    await pumpUntil(tester, editor);
    await finishTransition(tester);
    final field = find.descendant(
      of: editor,
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, '保留这段修改。');
    await tester.tap(find.text('保存'));
    await tester.pump();
    await navigator.currentState!.maybePop();
    await tester.tapAt(const Offset(8, 8));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('放弃修改'), findsNothing);
    expect(find.text('保存中…'), findsOneWidget);
    expect(material.attempts, 1);

    material.release.complete();
    await pumpUntil(tester, find.text('重试保存'));
    await tester.tap(find.text('取消'));
    await finishTransition(tester);
    await tester.tap(find.text('继续编辑'));
    await finishTransition(tester);
    expect(tester.widget<EditableText>(field).controller.text, '保留这段修改。');
    await tester.tap(find.text('重试保存'));
    await pumpUntil(tester, find.text('已保存笔记'));
    await finishTransition(tester);
    expect(editor, findsNothing);
    expect(material.attempts, 2);
    await pumpUntil(tester, find.text('保留这段修改。'));
    await clearToasts(tester);
  });

  testWidgets('更正记录列出这一页的近期更正，面板里点撤销恢复原文', (tester) async {
    final navigator = await pumpShell(tester);
    late String materialId;
    await tester.runAsync(() async {
      final material = scope!.library.material;
      materialId = await material.create(title: '有更正记录的讲义');
      await material.addPage(
        materialId: materialId,
        pageNo: 1,
        content: '更正之前的原文。',
      );
      final page = await material.page(materialId, 1);
      await material.correctPage(page: page!, corrected: '更正之后的原文。');
    });
    await pushDetail(tester, navigator, materialId);
    await pumpUntil(tester, find.text('更正之后的原文。'));

    await openMoreMenu(tester);
    await tester.tap(find.text('更正记录'));
    await pumpUntil(tester, find.text('第 1 页的更正记录'));
    await finishTransition(tester);
    expect(find.text('更正材料第 1 页'), findsOneWidget);

    // 面板里的撤销同时收起面板，正文按订阅读回更正之前的内容。
    await tester.tap(find.text('撤销'));
    await pumpUntil(tester, find.text('更正之前的原文。'));
    await finishTransition(tester);
    expect(find.text('更正材料第 1 页'), findsNothing);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('读不到这份材料时就地说明并收起骨架，点重试重新订阅', (tester) async {
    final navigator = await pumpShell(tester);
    late String materialId;
    await tester.runAsync(() async {
      materialId = await scope!.library.material.create(title: '读不出来的讲义');
    });
    final failing = _FailingMaterialService(scope!.library.material);
    _replaceLibrary(material: failing);
    await pushDetail(tester, navigator, materialId);

    await pumpUntil(tester, find.textContaining('读取这份材料没有完成'));
    expect(find.textContaining('请重试'), findsOneWidget);
    expect(find.byType(ListSkeleton), findsNothing);
    expect(find.text('未找到这份材料'), findsNothing);
    expect(find.text('重试'), findsOneWidget);
    expect(failing.watchMaterialCalls, 1);

    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(failing.watchMaterialCalls, 2);
    // 按钮的按下动画与提示条的定时器要在用例结束前走完。
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('阅读中的材料被删除时显示未找到，返回回到上一级', (tester) async {
    final navigator = await pumpShell(tester);
    late String materialId;
    await tester.runAsync(() async {
      materialId = await scope!.library.material.create(title: '会被删掉的讲义');
      await scope!.library.material.addPage(
        materialId: materialId,
        pageNo: 1,
        content: '删除之前读到的一页。',
      );
    });
    await pushDetail(tester, navigator, materialId);
    await pumpUntil(tester, find.text('删除之前读到的一页。'));

    // 页面之外的删除由订阅读到空值，页面换成“未找到”与返回，不再留着旧正文。
    await tester.runAsync(() => scope!.library.material.delete(materialId));
    await pumpUntil(tester, find.text('未找到这份材料'));
    expect(find.textContaining('如果误删，可在“我的 → 回收站”中查找。'), findsOneWidget);
    await tester.tap(find.text('返回'));
    await finishTransition(tester);
    expect(find.byType(MaterialDetailPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('阅读进度写不进去时不打断阅读', (tester) async {
    final navigator = await pumpShell(tester);
    late String materialId;
    await tester.runAsync(() async {
      materialId = await scope!.library.material.create(title: '进度写不进的讲义');
      await scope!.library.material.addPage(
        materialId: materialId,
        pageNo: 1,
        content: '阅读进度失败也照样显示的正文。',
      );
    });
    _replaceLibrary(material: _FailingMarkReadService(scope!.library.material));
    await pushDetail(tester, navigator, materialId);
    await pumpUntil(tester, find.text('阅读进度失败也照样显示的正文。'));
    expect(find.textContaining('读取这份材料没有完成'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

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

class _NoteOriginReader extends MaterialService {
  _NoteOriginReader(MaterialService inner)
    : super(
        materials: inner.materials,
        transactions: inner.transactions,
        runtime: inner.runtime,
        receipts: inner.receipts,
        account: inner.account,
        assets: inner.assets,
      );

  int subscriptions = 0;
  bool fail = false;

  @override
  Stream<List<NoteOrigin>> watchNoteOrigins(String materialId) {
    subscriptions++;
    return super.watchNoteOrigins(materialId);
  }

  @override
  Future<List<NoteOrigin>> noteOrigins(String materialId) async {
    if (fail) throw StateError('测试注入：来源读取失败');
    return super.noteOrigins(materialId);
  }
}

/// 材料服务替身：材料订阅按失败返回，用来走读不到这份材料的那一支。
class _FailingMaterialService extends MaterialService {
  _FailingMaterialService(MaterialService inner)
    : super(
        materials: inner.materials,
        transactions: inner.transactions,
        runtime: inner.runtime,
        receipts: inner.receipts,
        account: inner.account,
        assets: inner.assets,
      );

  int watchMaterialCalls = 0;

  @override
  Stream<Material?> watchMaterial(String id) {
    watchMaterialCalls++;
    return Stream<Material?>.error(StateError('测试注入：材料读取失败'));
  }
}

class _RetryCorrectionService extends MaterialService {
  _RetryCorrectionService(MaterialService inner)
    : super(
        materials: inner.materials,
        transactions: inner.transactions,
        runtime: inner.runtime,
        receipts: inner.receipts,
        account: inner.account,
        assets: inner.assets,
      );

  final release = Completer<void>();
  int attempts = 0;

  @override
  Future<WriteResult> correctPage({
    required MaterialPage page,
    required String corrected,
  }) async {
    if (++attempts == 1) {
      await release.future;
      throw StateError('测试注入：第一次写入失败');
    }
    return super.correctPage(page: page, corrected: corrected);
  }
}

/// 材料服务替身：写阅读进度失败，其余访问照常转发。
class _FailingMarkReadService extends MaterialService {
  _FailingMarkReadService(MaterialService inner)
    : super(
        materials: inner.materials,
        transactions: inner.transactions,
        runtime: inner.runtime,
        receipts: inner.receipts,
        account: inner.account,
        assets: inner.assets,
      );

  @override
  Future<void> markRead(String materialId, int pageNo) async =>
      throw StateError('测试注入：阅读进度写入失败');
}
