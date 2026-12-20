import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/application/context_request.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/records_page.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/design/zhixin_composer.dart';
import 'package:zhixin/ui/design/zhixin_toast.dart';

import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  testWidgets('添加一页遇到已有页码时不覆盖，提示到详情更正', (tester) async {
    await openApp(tester);
    final materialId = await tester.runAsync(() async {
      final id = await scope!.library.material.create(title: '概率论讲义');
      await scope!.library.material.addPage(
        materialId: id,
        pageNo: 1,
        content: '已经校对过的原文',
      );
      return id;
    });
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabMaterials).hitTestable());
    await settle(tester);
    // 材料行的低频动作收在长按菜单里。
    final materialRow = find.byKey(ValueKey('material-row-$materialId'));
    await tester.ensureVisible(materialRow);
    await tester.longPress(materialRow);
    await settle(tester);
    await tester.tap(find.text('添加一页'));
    await settle(tester);

    final fields = find.descendant(
      of: find.byType(forui.FDialog),
      matching: editableFields(),
    );
    expect(fields, findsNWidgets(3));
    await tester.enterText(fields.at(0), '1');
    await tester.enterText(fields.at(2), '后来粘贴的原文');
    await tester.tap(find.text('保存').last);
    await settle(tester);
    expect(find.textContaining('第 1 页已有原文'), findsOneWidget);

    await tester.tap(find.text('取消').last);
    await settle(tester);
    final pages = await tester.runAsync(
      () => scope!.library.material.pages(materialId!),
    );
    expect(pages!.single.content, '已经校对过的原文');
    expect(tester.takeException(), isNull);
  });

  testWidgets('过期记忆单独标出且不参与回答上下文', (tester) async {
    await openApp(tester);
    // 先用记忆页的新增写一条语义记忆，再把有效期改到昨天，使它成为过期条目。
    await tester.runAsync(() async {
      await scope!.memory.edit.add(content: '本周只有半小时可用于复习');
      await updateRow(scope!.testing.db, 'memory', {
        'valid_until': DateTime.now()
            .subtract(const Duration(days: 1))
            .toIso8601String(),
      });
    });
    // 记忆从“我的”进入：首页不再放记忆入口。
    await openMineEntry(tester, '学习记忆');
    expect(find.text('已过期'), findsOneWidget);
    expect(find.text('本周只有半小时可用于复习'), findsOneWidget);
    final memories = await tester.runAsync(
      () async =>
          (await scope!.chat.context.load(const ContextRequest())).memories,
    );
    expect(
      memories!.any((memory) => memory.content == '本周只有半小时可用于复习'),
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('贴一道题校验空内容，输入文字后可补充出处', (tester) async {
    await openApp(tester, size: const Size(363, 792));
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    // 空题库的题目页签里给“贴一道题”入口。
    await tester.tap(find.text(recordsTabQuestions));
    await settle(tester);
    await tester.tap(find.widgetWithText(forui.FButton, '贴一道题'));
    await settle(tester);

    final dialog = find.byType(forui.FDialog);
    expect(dialog, findsOneWidget);
    // 保存按钮常亮；没有文字也没有图片时点按不关闭对话框，在字段下方说明原因。
    final empty = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '保存'),
    );
    expect(empty.onPress, isNotNull);
    await tester.tap(find.widgetWithText(forui.FButton, '保存'));
    await settle(tester);
    expect(find.text('填写题目文字或添加图片后保存。'), findsOneWidget);
    expect(find.byType(forui.FDialog), findsOneWidget);
    expect(find.text('出处（可选）'), findsNothing);

    await tester.enterText(
      find.descendant(of: dialog, matching: editableFields()).first,
      '求条件概率',
    );
    await settle(tester);
    expect(find.text('出处（可选）'), findsOneWidget);
    final filled = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '保存'),
    );
    expect(filled.onPress, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('立即开始建议会保存进行中的事项与对话回执', (tester) async {
    await openApp(tester);
    final id = await tester.runAsync(() async {
      final conversation = await scope!.testing.conversations.create(
        title: '再练一次',
      );
      await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.user,
        content: '第 8 题又做错了，怎么办',
      );
      await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.assistant,
        content: '先收下这条安排，再自己独立做一遍。',
        payload: const ChatMessagePayload(
          nextSteps: [
            ChatNextStep(
              id: 's1',
              title: '再独立做一遍第 8 题',
              note: '合上笔记重新做一遍。',
              estimatedMinutes: 10,
            ),
          ],
        ),
      );
      return conversation;
    });
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => DiscussionPage(conversationId: id),
      ),
    );
    await settle(tester);

    await tester.ensureVisible(find.text('立即开始'));
    await tester.tap(find.text('立即开始').hitTestable());
    await settle(tester);
    await tester.tap(find.text('无归属').hitTestable());
    await settle(tester);
    final stored = await tester.runAsync(() => scope!.testing.tasks.items());
    expect(stored!.single.title, '再独立做一遍第 8 题');
    expect(stored.single.status, PlanItemStatus.doing);
    expect(find.text('已添加事项：再独立做一遍第 8 题'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页把三天内到期的事项放进快到期的事项', (tester) async {
    await openApp(tester, clock: () => DateTime(2026, 11, 10, 10));
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(
        title: '整理错题',
        dueAt: DateTime(2026, 11, 12),
        estimatedMinutes: 25,
      );
      scope!.dataVersion.value++;
    });
    await settle(tester);

    expect(find.text('快到期的事项'), findsOneWidget);
    expect(find.text('全部事项'), findsOneWidget);
    expect(find.text('整理错题'), findsOneWidget);
    // 事项行第二行写预计用时，右侧写截止日期（只写自然日）。
    expect(find.text('预计 25 分钟'), findsOneWidget);
    expect(find.text('11月12日'), findsOneWidget);
    expect(find.text('接下来'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页提问输入条固定悬在底栏上方，不随待办出现或滚动改变位置', (tester) async {
    await openApp(tester, clock: () => DateTime(2026, 11, 10, 10));
    final composerFinder = find.descendant(
      of: find.byType(NowPage),
      matching: find.byType(ComposerFrame),
    );
    final frame = tester.widget<ComposerFrame>(composerFinder);
    expect(frame.glass, isFalse);

    final initialComposer = tester.getRect(composerFinder);
    final bottomBar = tester.getRect(find.byType(ZhixinBottomBar));
    expect(initialComposer.bottom, lessThanOrEqualTo(bottomBar.top));

    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(
        title: '完成今日复习',
        dueAt: DateTime(2026, 11, 12),
        estimatedMinutes: 20,
      );
      for (var i = 0; i < 4; i++) {
        await scope!.testing.conversations.create(title: '历史讨论 $i');
      }
      scope!.dataVersion.value++;
    });
    await settle(tester);

    expect(find.text('快到期的事项'), findsOneWidget);
    final populatedComposer = tester.getRect(composerFinder);
    expect(populatedComposer.top, closeTo(initialComposer.top, 0.5));
    expect(populatedComposer.bottom, closeTo(initialComposer.bottom, 0.5));

    await tester.drag(
      find.byKey(const PageStorageKey('now-scroll')),
      const Offset(0, -180),
    );
    await settle(tester);
    final scrolledComposer = tester.getRect(composerFinder);
    expect(scrolledComposer.top, closeTo(initialComposer.top, 0.5));
    expect(scrolledComposer.bottom, closeTo(initialComposer.bottom, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('键盘起落时输入条在原停靠位与键盘上沿之间，不沉底再跳回', (tester) async {
    const screenHeight = 924.0;
    await openApp(tester, size: const Size(424, screenHeight));
    addTearDown(tester.view.resetViewInsets);
    final composer = find.byType(ComposerFrame);
    final resting = tester.getRect(composer);
    final restingBottom = resting.bottom;

    double expectedBottom(double keyboard) {
      final riding = screenHeight - keyboard - 8;
      return riding < restingBottom ? riding : restingBottom;
    }

    // 键盘抬起：先停在原位，等键盘上沿进入八点间距之后才随它上升；任何一步都不往下沉。
    for (final keyboard in const [
      20.0,
      40.0,
      60.0,
      80.0,
      90.0,
      96.0,
      120.0,
      200.0,
      364.0,
    ]) {
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await tester.pump();
      final bottom = tester.getRect(composer).bottom;
      expect(
        bottom,
        closeTo(expectedBottom(keyboard), 0.5),
        reason: '键盘抬到 $keyboard 时输入条底边不得低于原位，也不得离键盘超过必要间距',
      );
      expect(bottom, lessThanOrEqualTo(restingBottom + 0.01));
    }

    // 键盘落下：到原位就停住，直到键盘完全收起都留在原位。
    for (final keyboard in const [
      300.0,
      240.0,
      160.0,
      120.0,
      100.0,
      96.0,
      60.0,
      20.0,
      0.0,
    ]) {
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await tester.pump();
      expect(
        tester.getRect(composer).bottom,
        closeTo(expectedBottom(keyboard), 0.5),
        reason: '键盘落到 $keyboard 时输入条不得继续下沉，也不得在收起后跳起',
      );
    }

    expect(tester.getRect(composer), resting);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页短提示避让底部输入条，切到其余栏目时回到仅避让底栏', (tester) async {
    await openApp(tester);
    final nowContext = tester.element(find.byType(NowPage));
    showToast(nowContext, '首页底部提示');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final composer = tester.getRect(
      find.descendant(
        of: find.byType(NowPage),
        matching: find.byType(ComposerFrame),
      ),
    );
    final homeToast = tester.getRect(find.byType(forui.FToast));
    expect(homeToast.bottom, lessThanOrEqualTo(composer.top + 0.5));

    await tester.pump(const Duration(seconds: 5));
    await settle(tester);

    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    final recordsContext = tester.element(find.byType(RecordsPage));
    showToast(recordsContext, '记录页底部提示');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final bar = tester.getRect(find.byType(ZhixinBottomBar));
    final recordsToast = tester.getRect(find.byType(forui.FToast));
    expect(recordsToast.bottom, lessThanOrEqualTo(bar.top + 0.5));
    // 记录页没有首页底部输入条，提示不必抬到输入条上方那么高。
    expect(recordsToast.bottom, greaterThan(composer.top));
    expect(tester.takeException(), isNull);
  });
}
