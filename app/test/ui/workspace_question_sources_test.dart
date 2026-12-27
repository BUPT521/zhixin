import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/materials_page.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 160; i++) {
      if (finder.evaluate().isNotEmpty) return;
      await tester.pump(const Duration(milliseconds: 50));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
    }
    fail('等待界面出现超时：$finder');
  }

  Future<String> openQuestion(
    WidgetTester tester, {
    bool multiple = false,
    String notesTitle = '课堂笔记',
  }) async {
    final id = (await tester.runAsync(() async {
      final materials = scope!.testing.materials;
      final book = await materials.create(title: '概率论讲义');
      await materials.addPage(materialId: book, pageNo: 1, content: '事件的集合表示');
      await materials.addPage(
        materialId: book,
        pageNo: 2,
        content: '互斥事件不能同时发生',
      );
      final notes = await materials.create(title: notesTitle);
      final page = await materials.addPage(
        materialId: notes,
        pageNo: 1,
        content: '用乘法公式判断独立性',
      );
      final learning = scope!.chat.learning;
      final question = await learning.capture(
        stem: '互斥和独立有什么区别？',
        materialId: multiple ? book : null,
        pageNo: multiple ? 2 : null,
      );
      if (multiple) {
        await learning.addQuestionMaterialPage(
          question,
          materialId: notes,
          pageNo: 1,
          pageId: page,
        );
      }
      return question;
    }))!;
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(builder: (_) => LearningPage(questionId: id)),
        );
    await settle(tester);
    await waitFor(tester, find.byKey(const ValueKey('learning-question-card')));
    return id;
  }

  Future<void> tap(WidgetTester tester, String title) async {
    final target = find.text(title);
    await waitFor(tester, target);
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await settle(tester);
  }

  Future<void> menu(WidgetTester tester, String title) async {
    await tester.tap(
      find.descendant(
        of: find.byType(LearningPage),
        matching: find.byIcon(FLucideIcons.ellipsis),
      ),
    );
    await settle(tester);
    await tap(tester, title);
  }

  testWidgets('没有出处时从菜单加一页，单击直达原文，添加第二页后能移除和撤销', (tester) async {
    await openApp(tester);
    final id = await openQuestion(tester);
    expect(find.textContaining('材料出处'), findsNothing);
    await menu(tester, '添加材料出处');
    await tap(tester, '概率论讲义');
    expect(find.textContaining('点选即可添加出处'), findsOneWidget);
    await tap(tester, '第 2 页');
    await waitFor(tester, find.text('关联材料第 2 页'));
    await clearToasts(tester);
    await tap(tester, '关联材料第 2 页');
    await waitFor(tester, find.text('2 / 2 页'));
    expect(find.byType(MaterialDetailPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    await menu(tester, '管理材料出处');
    await tap(tester, '添加');
    await tap(tester, '课堂笔记');
    await tap(tester, '第 1 页');
    await waitFor(tester, find.text('材料出处 · 2 处'));
    await clearToasts(tester);
    await settle(tester);
    await preview(tester, 'origins-card');
    expect(find.text('题目求助时参考《课堂笔记》第 1 页'), findsOneWidget);
    await tap(tester, '材料出处 · 2 处');
    expect(find.text('第 1 页 · 题目求助时参考'), findsOneWidget);
    await preview(tester, 'origins-sheet');
    final remove = find.byWidgetPredicate(
      (w) => w is ZhixinIconButton && w.tooltip == '移除出处《课堂笔记》第 1 页',
    );
    await tester.tap(remove);
    await waitFor(tester, find.text('撤销'));
    await tester.pump(const Duration(milliseconds: 400));
    await waitFor(tester, find.text('关联材料第 2 页'));
    await tester.tap(find.text('撤销'));
    await settle(tester);
    await waitFor(tester, find.text('材料出处 · 2 处'));
    final restored = await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(id),
    );
    expect(restored!.materialSources.available.map((s) => s.title), [
      '课堂笔记',
      '概率论讲义',
    ]);
    await clearToasts(tester);
  });

  testWidgets('宽屏打开另一处只切换左栏，不更改题目求助用的页面', (tester) async {
    await openApp(tester, size: const Size(1140, 810));
    final id = await openQuestion(tester, multiple: true);
    await tap(tester, '材料出处 · 2 处');
    await tap(tester, '概率论讲义');
    await waitFor(tester, find.text('2 / 2 页'));
    expect(find.text('题目求助时参考《课堂笔记》第 1 页'), findsOneWidget);
    final view = await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(id),
    );
    expect(view!.question.pageNo, 1);
    await settle(tester);
    await preview(tester, 'origins-wide');
  });

  testWidgets('选取期间删除出处不会打开失效页，从回收站恢复后可回到原文', (tester) async {
    await openApp(tester);
    final id = await openQuestion(tester, multiple: true);
    final view = await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(id),
    );
    final book = view!.materialSources.available.singleWhere(
      (s) => s.title == '概率论讲义',
    );
    await tap(tester, '材料出处 · 2 处');
    final deletion = await tester.runAsync(
      () => scope!.testing.materials.delete(book.materialId),
    );
    await tester.tap(find.text('概率论讲义'));
    await waitFor(tester, find.text('材料出处已变化，请重新选择'));
    expect(find.byType(MaterialDetailPage), findsNothing);
    await waitFor(tester, find.text('另有材料出处已删除'));
    await clearToasts(tester);
    await tester.runAsync(
      () => scope!.testing.materials.restore(
        book.materialId,
        deletionId: deletion,
      ),
    );
    await tap(tester, '材料出处 · 2 处');
    await tap(tester, '概率论讲义');
    await waitFor(tester, find.text('互斥事件不能同时发生'));
  });

  testWidgets('小屏大字能打开长标题出处，取消选择没有写入', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openApp(tester, size: const Size(340, 610));
    const title = '概率论课堂笔记及例题详解（第三章，事件之间的关系与运算）';
    final id = await openQuestion(tester, multiple: true, notesTitle: title);
    await tap(tester, '材料出处 · 2 处');
    expect(find.text(title), findsOneWidget);
    await preview(tester, 'origins-small');
    await tap(tester, '添加');
    await waitFor(tester, find.text('查找材料'));
    await tester.binding.handlePopRoute();
    await settle(tester);
    final view = await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(id),
    );
    expect(view!.materialSources.available.map((s) => s.title), [
      title,
      '概率论讲义',
    ]);
    expect(tester.takeException(), isNull);
  });
}
