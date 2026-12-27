import 'package:flutter/rendering.dart' show SemanticsAction;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/features/discussion_header.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/material_picker.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 讨论上方的标签与材料胶囊：新讨论发送前先选、已有讨论改选，写进记录或
/// 只作用于这一次提问，输入条与记录随后写出当前选择。
void main() {
  registerWorkspaceTests();

  Finder pickerRow(String title) => find.descendant(
    of: find.byType(MaterialPicker),
    matching: find.text(title),
  );

  Future<void> openConversation(
    WidgetTester tester, {
    String? conversationId,
  }) async {
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => DiscussionPage(
              conversationId: conversationId,
              startNew: conversationId == null,
            ),
          ),
        );
    await settle(tester);
  }

  /// 材料选择器先选材料，再选这一份的哪一页；两步都会读一次库。
  Future<void> chooseMaterialPage(
    WidgetTester tester,
    String title,
    int pageNo,
  ) async {
    await waitFor(tester, find.text('查找材料'));
    await tester.tap(pickerRow(title));
    await waitFor(tester, find.text('《$title》的哪一页'));
    await tester.ensureVisible(find.text('第 $pageNo 页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第 $pageNo 页'));
    await settle(tester);
  }

  testWidgets('读屏可以激活标签与材料入口，发送时两者都不提供点击动作', (tester) async {
    final actions = <String>[];
    Widget bar(bool sending) => pageHost(
      DiscussionContextBar(
        tags: const [],
        materialLabel: null,
        sending: sending,
        onChooseGoal: () => actions.add('标签'),
        onChooseMaterial: () => actions.add('材料'),
      ),
      scaffold: true,
    );
    await tester.pumpWidget(bar(false));
    await tester.pumpAndSettle();
    tester.semantics.tap(find.semantics.byLabel('选择标签'));
    tester.semantics.tap(find.semantics.byLabel('选择材料'));
    await tester.pump();
    expect(actions, ['标签', '材料']);

    await tester.pumpWidget(bar(true));
    await tester.pumpAndSettle();
    for (final label in ['选择标签', '选择材料']) {
      final node = tester.getSemantics(find.bySemanticsLabel(label));
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isFalse);
    }
  });

  testWidgets('新讨论发送前先选材料，输入条写清关于哪份材料的哪一页', (tester) async {
    await openApp(tester, size: const Size(390, 1000));
    await tester.runAsync(() async {
      final id = await scope!.testing.materials.create(
        title: '概率论讲义',
        totalPages: 2,
      );
      await scope!.testing.materials.addPage(
        materialId: id,
        pageNo: 1,
        content: '条件概率的定义与乘法公式。',
      );
      await scope!.testing.materials.addPage(
        materialId: id,
        pageNo: 2,
        content: '全概率公式把复杂事件拆成互斥的几部分。',
      );
    });
    await openConversation(tester);
    expect(find.text('选择材料'), findsOneWidget);

    await tester.tap(find.text('选择材料'));
    await settle(tester);
    await chooseMaterialPage(tester, '概率论讲义', 2);

    // 书名与页码只在输入框内显示，顶部直接更换材料。
    expect(find.text('概率论讲义'), findsOneWidget);
    expect(find.text('更换材料'), findsOneWidget);
    expect(find.bySemanticsLabel('关于《概率论讲义》第 2 页'), findsOneWidget);
    final records = await tester.runAsync(
      () => scope!.chat.discussion.records(),
    );
    expect(records, hasLength(0), reason: '选材料不写记录，随第一条消息才落库');
    expect(tester.takeException(), isNull);
  });

  testWidgets('已有讨论换成另一份材料，记录与输入框都改成新材料', (tester) async {
    await openApp(tester, size: const Size(390, 1000));
    final seeded = await tester.runAsync(() async {
      final oldId = await scope!.testing.materials.create(
        title: '线性代数讲义',
        totalPages: 1,
      );
      await scope!.testing.materials.addPage(
        materialId: oldId,
        pageNo: 1,
        content: '矩阵的秩按行阶梯形里的非零行计数。',
      );
      final newId = await scope!.testing.materials.create(
        title: '概率论讲义',
        totalPages: 1,
      );
      await scope!.testing.materials.addPage(
        materialId: newId,
        pageNo: 1,
        content: '条件概率的定义与乘法公式。',
      );
      final conversationId = await scope!.chat.discussion.createConversation(
        title: '换一份材料',
        materialId: oldId,
      );
      return (oldId, newId, conversationId);
    });
    final (_, newId, conversationId) = seeded!;
    await openConversation(tester, conversationId: conversationId);
    await waitFor(tester, find.text('线性代数讲义'));

    await tester.tap(find.text('线性代数讲义'));
    await settle(tester);
    await waitFor(tester, find.text('查找材料'));
    await tester.tap(pickerRow('概率论讲义'));
    await waitFor(tester, find.text('《概率论讲义》的哪一页'));
    await tester.ensureVisible(find.text('第 1 页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第 1 页'));
    await waitFor(tester, find.text('概率论讲义'));
    expect(find.textContaining('已使用材料'), findsNothing);
    await settle(tester);

    expect(find.text('概率论讲义'), findsOneWidget);
    expect(find.text('更换材料'), findsOneWidget);
    expect(find.text('线性代数讲义'), findsNothing);
    final record = await tester.runAsync(
      () => scope!.chat.discussion.byId(conversationId),
    );
    expect(record!.materialId, newId);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已有讨论改标签，标签胶囊与记录一起换成新标签', (tester) async {
    await openApp(tester);
    final seeded = await tester.runAsync(() async {
      await scope!.study.plan.addGoal(title: '期末复习');
      return scope!.chat.discussion.createConversation(title: '改一个标签');
    });
    final conversationId = seeded!;
    await openConversation(tester, conversationId: conversationId);
    expect(find.text('选择标签'), findsOneWidget);

    await tester.tap(find.text('选择标签'));
    await settle(tester);
    await tester.tap(find.text('期末复习'));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('tag-picker-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    await settle(tester);

    expect(find.text('标签：期末复习'), findsOneWidget);
    final record = await tester.runAsync(
      () => scope!.chat.discussion.byId(conversationId),
    );
    expect(record!.tagNames, ['期末复习']);
    expect(tester.takeException(), isNull);
  });
}
