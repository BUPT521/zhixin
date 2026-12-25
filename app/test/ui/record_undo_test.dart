import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 三条写入都产生可撤销回执，提示条上给“撤销”：清空讨论、改讨论标签与
/// 材料改标签。撤销走统一的前后像路径（清单 B14）。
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

  Future<void> openTab(WidgetTester tester, String tab) async {
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(tab).hitTestable());
    await settle(tester);
  }

  /// 提示条上的“撤销”。
  Finder undoButton() =>
      find.descendant(of: find.byType(forui.FToast), matching: find.text('撤销'));

  testWidgets('清空讨论写回执，提示条上的撤销把讨论与消息恢复', (tester) async {
    await openApp(tester);
    late String conversationId;
    await tester.runAsync(() async {
      conversationId = await scope!.chat.discussion.createConversation(
        title: '要清空的讨论',
      );
      await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.user,
        content: '这条消息会随讨论进回收站。',
      );
    });
    await openTab(tester, recordsTabDiscussions);
    final row = find.byKey(ValueKey('record-row-$conversationId'));
    await pumpUntil(tester, row);

    await tester.longPress(row);
    await settle(tester);
    await tester.tap(find.text('清空记录'));
    await settle(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(forui.FDialog),
        matching: find.text('清空'),
      ),
    );
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('已清空这条记录'), findsOneWidget);
    expect(undoButton(), findsOneWidget);
    await tester.tap(undoButton());
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));

    final restored = await tester.runAsync(
      () => scope!.chat.discussion.byId(conversationId),
    );
    expect(restored, isNotNull);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('改讨论标签写回执，撤销恢复修改前的标签', (tester) async {
    await openApp(tester);
    late String conversationId;
    late String tagId;
    await tester.runAsync(() async {
      conversationId = await scope!.chat.discussion.createConversation(
        title: '要改标签的讨论',
      );
      await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.user,
        content: '给这条讨论加一个标签。',
      );
      tagId = await scope!.testing.tasks.createGoal(title: '标签甲');
    });
    await openTab(tester, recordsTabDiscussions);
    final row = find.byKey(ValueKey('record-row-$conversationId'));
    await pumpUntil(tester, row);

    await tester.longPress(row);
    await settle(tester);
    await tester.tap(find.text('改标签'));
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('tag-picker-option-$tagId')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('已更新讨论标签'), findsOneWidget);
    expect(undoButton(), findsOneWidget);
    final tagged = await tester.runAsync(
      () => scope!.chat.discussion.byId(conversationId),
    );
    expect(tagged!.tags.map((tag) => tag.id), contains(tagId));

    await tester.tap(undoButton());
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));
    final reverted = await tester.runAsync(
      () => scope!.chat.discussion.byId(conversationId),
    );
    expect(reverted!.tags, isEmpty);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('材料改标签写回执，撤销恢复修改前的标签', (tester) async {
    await openApp(tester);
    late String materialId;
    late String tagId;
    await tester.runAsync(() async {
      materialId = await scope!.testing.materials.create(title: '要改标签的讲义');
      await scope!.testing.materials.addPage(
        materialId: materialId,
        pageNo: 1,
        content: '第一页原文。',
      );
      tagId = await scope!.testing.tasks.createGoal(title: '标签乙');
    });
    await openTab(tester, recordsTabMaterials);
    await pumpUntil(tester, find.text('要改标签的讲义'));
    await tester.tap(find.text('要改标签的讲义'));
    await pumpUntil(tester, find.text('第一页原文。'));

    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is ZhixinIconButton && widget.tooltip == '更多',
      ),
    );
    await pumpUntil(tester, find.text('改标签'));
    await tester.tap(find.text('改标签'));
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('tag-picker-option-$tagId')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('已更新材料标签'), findsOneWidget);
    expect(undoButton(), findsOneWidget);
    final tagged = await tester.runAsync(
      () => scope!.library.material.byId(materialId),
    );
    expect(tagged!.tags.map((tag) => tag.id), contains(tagId));

    await tester.tap(undoButton());
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));
    final reverted = await tester.runAsync(
      () => scope!.library.material.byId(materialId),
    );
    expect(reverted!.tags, isEmpty);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });
}
