import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 材料包含笔记：新建笔记写 `material` 与 `material_page` 第 1 页，材料页签与
/// 详情按“笔记”来源展示；详情可以编辑正文，并给出 72 小时撤销回执。
void main() {
  registerWorkspaceTests();

  Future<void> settle(WidgetTester tester) async {
    await settleFrames(tester, scope);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 480,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('等待界面出现超时：$finder');
  }

  Future<void> openMaterialsTab(WidgetTester tester) async {
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabMaterials).hitTestable());
    await settle(tester);
  }

  testWidgets('新建笔记写入 material 与第 1 页，材料页签按笔记来源展示', (tester) async {
    await openApp(tester);
    await openMaterialsTab(tester);
    await tester.tap(find.byKey(const ValueKey('records-add-entry')));
    await settle(tester);
    await tester.tap(find.text('粘贴原文'));
    await settle(tester);
    await tester.tap(find.text('纯文本'));
    await settle(tester);
    await tester.tap(find.text('笔记').last);
    await settle(tester);

    expect(find.text('笔记标题'), findsOneWidget);
    final fields = editableFields();
    await tester.enterText(fields.at(1), '极值的判别步骤');
    await settle(tester);
    await tester.enterText(fields.first, '先求导，再找驻点，最后比较端点。');
    await settle(tester);
    await tester.tap(find.text('保存'));
    await settle(tester);
    // 保存之后按材料打开详情：正文、笔记类型与第 1 页都在。
    await pumpUntil(tester, find.text('先求导，再找驻点，最后比较端点。'));
    expect(find.text('笔记'), findsWidgets);
    expect(find.textContaining('1 / 1 页'), findsOneWidget);

    // 落库方式是 material(source_kind=note) 与 material_page 第 1 页。
    final stored = await tester.runAsync(() async {
      final all = await scope!.library.material.list();
      final note = all.singleWhere((item) => item.title == '极值的判别步骤');
      final pages = await scope!.library.material.pages(note.id);
      return (
        kind: note.sourceKind,
        totalPages: note.effectiveTotalPages,
        pageNo: pages.single.pageNo,
        content: pages.single.content,
      );
    });
    expect(stored!.kind, MaterialSourceKind.manual);
    expect(stored.totalPages, 1);
    expect(stored.pageNo, 1);
    expect(stored.content, '先求导，再找驻点，最后比较端点。');

    // 回到材料列表：这一行按“笔记”来源显示类型与页数。
    await tester.binding.handlePopRoute();
    await settle(tester);
    await pumpUntil(tester, find.text('极值的判别步骤'));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('records-materials-list')),
        matching: find.text('笔记'),
      ),
      findsOneWidget,
    );
    expect(find.text('1 页'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('新建笔记写入失败保留标题和正文，重试只生成一份笔记', (tester) async {
    await openApp(tester, size: const Size(390, 1200));
    await openMaterialsTab(tester);
    await tester.tap(find.byKey(const ValueKey('records-add-entry')));
    await settle(tester);
    await tester.tap(find.text('粘贴原文'));
    await settle(tester);
    await tester.tap(find.text('纯文本'));
    await settle(tester);
    await tester.tap(find.text('笔记').last);
    await settle(tester);
    final fields = editableFields();
    await tester.enterText(fields.at(1), '分部积分');
    await tester.enterText(fields.first, '先判断哪一项求导后更简单。');
    await settle(tester);
    await tester.runAsync(
      () => scope!.testing.db.execute('''
      CREATE TRIGGER fail_note_page BEFORE INSERT ON material_page
      BEGIN
        SELECT RAISE(ABORT, '模拟正文写入失败');
      END;
    '''),
    );
    await tester.tap(find.text('保存'));
    await pumpUntil(tester, find.text('重试保存'));
    await settle(tester);
    expect(tester.widget<EditableText>(fields.at(1)).controller.text, '分部积分');
    expect(
      tester.widget<EditableText>(fields.first).controller.text,
      '先判断哪一项求导后更简单。',
    );
    expect(find.text('已保存笔记'), findsNothing);
    await tester.runAsync(
      () => scope!.testing.db.execute('DROP TRIGGER fail_note_page'),
    );

    await tester.tap(find.text('重试保存'));
    await settle(tester);
    await pumpUntil(tester, find.textContaining('1 / 1 页'));
    expect(find.text('先判断哪一项求导后更简单。'), findsOneWidget);
    final notes = await tester.runAsync(() => scope!.library.material.list());
    expect(notes!.where((item) => item.title == '分部积分'), hasLength(1));
    await clearToasts(tester);
  });

  testWidgets('编辑笔记正文写 material_page 并给出撤销回执', (tester) async {
    await openApp(tester);
    await tester.runAsync(
      () => scope!.library.material.saveAsNote(
        title: '导数的定义',
        content: '导数定义为一个极限。',
      ),
    );
    await settle(tester);
    await openMaterialsTab(tester);
    await pumpUntil(tester, find.text('导数的定义'));
    await tester.tap(find.text('导数的定义'));
    await pumpUntil(tester, find.text('导数定义为一个极限。'));

    // 笔记详情里“更正这一页”换成“编辑笔记”，写的是同一张 material_page。
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is ZhixinIconButton && widget.tooltip == '更多',
      ),
    );
    await pumpUntil(tester, find.text('编辑笔记'));
    expect(find.text('更正这一页'), findsNothing);
    await tester.tap(find.text('编辑笔记'));
    await pumpUntil(tester, find.byType(forui.FDialog));

    final field = find.descendant(
      of: find.byType(forui.FDialog),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, '导数定义为一个极限，记作 f′(x)。');
    await tester.tap(find.text('保存'));
    await settle(tester);
    await pumpUntil(tester, find.text('导数定义为一个极限，记作 f′(x)。'));
    expect(find.text('撤销'), findsWidgets);

    // 撤销回执把正文恢复成修改前的内容。
    await tester.tap(find.text('撤销').last);
    await settle(tester);
    await pumpUntil(tester, find.text('导数定义为一个极限。'));
    expect(find.text('导数定义为一个极限，记作 f′(x)。'), findsNothing);

    final restored = await tester.runAsync(() async {
      final all = await scope!.library.material.list();
      final note = all.singleWhere((item) => item.title == '导数的定义');
      final page = await scope!.library.material.page(note.id, 1);
      return page?.content;
    });
    expect(restored, '导数定义为一个极限。');
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('笔记详情列出全部来源，点按跳回题目与讨论', (tester) async {
    await openApp(tester);
    late String noteId;
    late String questionId;
    late String conversationId;
    late String messageId;
    await tester.runAsync(() async {
      questionId = await scope!.testing.questions.create(stem: '来源题目：求函数的极限');
      conversationId = await scope!.chat.discussion.createConversation(
        title: '极限讨论',
      );
      final message = await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.assistant,
        content: '极限先看左右极限是否相等。',
      );
      messageId = message.id;
      await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.user,
        content: '后面再看单侧极限。',
      );
      final note = await scope!.library.material.writeNote(
        title: '极限笔记',
        content: '第一段：先看定义。',
        originTable: 'question',
        originId: questionId,
      );
      noteId = note.materialId;
      await scope!.library.material.appendToNote(
        materialId: noteId,
        content: '第二段：再看左右极限。',
        originTable: 'message',
        originId: message.id,
      );
    });
    await settle(tester);
    await openMaterialsTab(tester);
    await pumpUntil(tester, find.text('极限笔记'));
    await tester.tap(find.text('极限笔记'));
    await pumpUntil(tester, find.textContaining('第一段：先看定义。'));

    // 笔记详情列出全部来源：题目与讨论各一行，按建立时间从早到晚。
    await pumpUntil(tester, find.text('来源'));
    expect(find.textContaining('来源题目：求函数的极限'), findsOneWidget);
    final source = find.text('搭子的回答 · 极限讨论');
    expect(source, findsOneWidget);
    expect(find.text('极限先看左右极限是否相等。'), findsOneWidget);
    expect(find.text('后面再看单侧极限。'), findsNothing);

    // 点按题目来源进入题目页。
    await tester.tap(find.byKey(ValueKey('note-origin-question-$questionId')));
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    await pumpUntil(tester, find.text('来源'));

    // 点按跳回原消息，后来追加的提问不改变落点。
    await tester.tap(source);
    await settle(tester);
    final discussion = tester.widget<DiscussionPage>(
      find.byType(DiscussionPage),
    );
    expect(discussion.conversationId, conversationId);
    expect(discussion.initialMessageId, messageId);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('来源被删除时笔记详情显示来源已删除且不再跳转', (tester) async {
    await openApp(tester);
    late String noteTitle;
    await tester.runAsync(() async {
      final questionId = await scope!.testing.questions.create(
        stem: '要删掉的来源题目',
      );
      final note = await scope!.library.material.writeNote(
        title: '只剩删除来源的笔记',
        content: '正文还在，来源已经删掉。',
        originTable: 'question',
        originId: questionId,
      );
      noteTitle = note.title;
      await scope!.chat.learning.deleteQuestion(questionId);
    });
    await settle(tester);
    await openMaterialsTab(tester);
    await pumpUntil(tester, find.text(noteTitle));
    await tester.tap(find.text(noteTitle));
    await pumpUntil(tester, find.textContaining('正文还在，来源已经删掉。'));

    await pumpUntil(tester, find.text('来源已删除'));
    expect(find.textContaining('要删掉的来源题目'), findsNothing);
    expect(find.byType(LearningPage), findsNothing);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });
}
