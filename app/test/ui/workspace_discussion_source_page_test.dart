import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/conversation.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/ui/features/discussion_message.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/discussion_source.dart';
import 'package:zhixin/ui/features/home_shell.dart';
import 'package:zhixin/ui/features/materials_page.dart';

import 'workspace_support.dart';

/// 讨论页的来源读取：限定在某页时读那一页，有正文时可以跳到完整材料；
/// 窄屏里点引用条另开材料页，正文与讨论都不换。
void main() {
  registerWorkspaceTests();

  /// 建一份三页的材料，第三页正文含被引文字。
  Future<String> seedMaterial(WidgetTester tester) async {
    late String materialId;
    await tester.runAsync(() async {
      final material = scope!.testing.materials;
      materialId = await material.create(title: '高等数学讲义', totalPages: 3);
      await material.addPage(
        materialId: materialId,
        pageNo: 1,
        content: '第一页正文：导数与连续的关系。',
      );
      await material.addPage(
        materialId: materialId,
        pageNo: 2,
        content: '第二页正文：泰勒公式把函数展开为多项式与余项之和。',
      );
      await material.addPage(
        materialId: materialId,
        pageNo: 3,
        content: '第三页正文：其中余项称为拉格朗日型余项。',
      );
    });
    return materialId;
  }

  /// 打开来源弹窗；弹窗内部的读取排在真异步区里，先让它走完再画帧。
  Future<void> openSourceSheet(
    WidgetTester tester,
    ConversationRecord current, {
    int? pageNo,
  }) async {
    final context = tester.element(find.byType(HomeShell));
    await tester.runAsync(() async {
      unawaited(showDiscussionSourceSheet(context, current, pageNo: pageNo));
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pumpAndSettle();
  }

  testWidgets('讨论限定到某一页时来源弹窗读那一页，标题写清页码', (tester) async {
    await openApp(tester);
    final materialId = await seedMaterial(tester);
    final current = ConversationRecord(
      id: 'conv-source-page',
      materialId: materialId,
      materialTitle: '高等数学讲义',
    );

    await openSourceSheet(tester, current, pageNo: 3);

    // 标题写出所在页，正文是第三页，不是第一页。
    expect(find.text('高等数学讲义 · 第 3 页'), findsOneWidget);
    expect(find.textContaining('拉格朗日型余项'), findsOneWidget);
    expect(find.textContaining('导数与连续的关系'), findsNothing);
    expect(find.text('当前页还没有原文'), findsNothing);
    expect(find.text('打开完整材料'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('来源弹窗打开完整材料，停在讨论所在的那一页', (tester) async {
    await openApp(tester);
    final materialId = await seedMaterial(tester);
    final current = ConversationRecord(
      id: 'conv-source-open',
      materialId: materialId,
      materialTitle: '高等数学讲义',
    );

    await openSourceSheet(tester, current, pageNo: 2);
    await tester.tap(find.text('打开完整材料'));
    await settle(tester);

    expect(find.byType(MaterialDetailPage), findsOneWidget);
    expect(find.text('2 / 3 页'), findsOneWidget);
    expect(find.textContaining('泰勒公式'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏讨论点引用条另开材料页并停在引用那一页', (tester) async {
    await openApp(tester);
    final materialId = await seedMaterial(tester);
    late String conversationId;
    await tester.runAsync(() async {
      conversationId = await scope!.chat.discussion.createConversation(
        title: '余项是什么',
        materialId: materialId,
      );
      await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.user,
        content: '余项怎么来的？',
      );
      await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.assistant,
        content: '余项来自展开式与原函数的差。',
        payload: ChatMessagePayload(
          fromModel: true,
          citations: [
            Citation(
              materialId: materialId,
              materialTitle: '高等数学讲义',
              pageNo: 3,
              quote: '其中余项称为拉格朗日型余项。',
              verified: true,
            ),
          ],
        ),
      );
    });
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => DiscussionPage(conversationId: conversationId),
      ),
    );
    await settle(tester);
    expect(find.byType(CitationStrip), findsOneWidget);

    // 手机宽度下没有左侧阅读栏，点引用条改为打开材料页。
    await tester.tap(find.byType(CitationStrip));
    await settle(tester);

    expect(find.byType(MaterialDetailPage), findsOneWidget);
    expect(find.text('3 / 3 页'), findsOneWidget);
    expect(find.textContaining('拉格朗日型余项'), findsWidgets);
    // 讨论页与那条回答没有被替换掉，返回之后还在。
    navigator.pop();
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(find.text('余项怎么来的？'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
