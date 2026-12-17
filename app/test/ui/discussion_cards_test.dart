import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/application/buddy_actions.dart';
import 'package:zhixin/application/discussion_service.dart';
import 'package:zhixin/application/memory_view.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/features/discussion_cards.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

MemoryItemView memory({
  String content = '讲解概率时先用具体例子。',
  bool isPinned = false,
  MemorySource source = MemorySource.inferred,
  DateTime? validUntil,
  MemoryCardStatus status = MemoryCardStatus.pending,
  String? receiptId,
}) {
  return MemoryItemView.message(
    messageId: 'msg-1',
    draft: MemoryDraft(
      id: 'memory-1',
      isPinned: isPinned,
      content: content,
      source: source,
      validUntil: validUntil,
      status: status,
      receiptId: receiptId,
    ),
  );
}

PendingSuggestion suggestion({
  String title = '用抽球问题练习条件概率',
  String? note = '分别写出已知条件与要求的事件。',
  int? estimatedMinutes,
}) {
  return PendingSuggestion(
    messageId: 'msg-1',
    stepId: 's1',
    draft: NextStepDraft(
      title: title,
      note: note,
      estimatedMinutes: estimatedMinutes,
    ),
  );
}

PendingQuestionProposal proposal({
  required String proposalId,
  String stem = '已知数列极限，证明收敛',
  String referenceSolution = '先判断单调有界，再取极限。',
  List<String> suggestedTags = const ['数列极限', '单调有界'],
  int? pageNo = 12,
  List<String> imageHashes = const ['a', 'b'],
}) {
  return PendingQuestionProposal(
    messageId: 'msg-1',
    proposalId: proposalId,
    draft: QuestionProposalDraft(
      stem: stem,
      referenceSolution: referenceSolution,
      suggestedTags: suggestedTags,
      materialId: 'material-1',
      pageNo: pageNo,
      imageHashes: imageHashes,
    ),
  );
}

Widget wrap(Widget child) {
  return MaterialApp(
    theme: zhixinTheme,
    // 按钮已换成 Forui 的 FButton，它要求上层有 FTheme。
    builder: (context, child) =>
        forui.FTheme(data: zhixinForuiTheme, child: child!),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

void main() {
  testWidgets('待确认的记忆用提案卡写明类型、来源与有效期，确认与忽略分别回调', (tester) async {
    var accepted = 0;
    var dismissed = 0;
    await tester.pumpWidget(
      wrap(
        MemoryCard(
          item: memory(validUntil: DateTime(2026, 12, 31)),
          onAccept: () => accepted++,
          onDismiss: () => dismissed++,
          onUndo: () {},
        ),
      ),
    );

    expect(find.byType(ProposalCard), findsOneWidget);
    expect(find.text('建议记住'), findsOneWidget);
    expect(find.text('待确认'), findsOneWidget);
    expect(find.text('讲解概率时先用具体例子。'), findsOneWidget);
    expect(find.text('来自讨论 · 有效至 2026-12-31'), findsOneWidget);
    expect(find.text('撤销'), findsNothing);

    await tester.tap(find.text('记下'));
    expect(accepted, 1);
    expect(dismissed, 0);

    await tester.tap(find.text('不记'));
    expect(dismissed, 1);
    expect(accepted, 1);
    await tester.pump(const Duration(milliseconds: 150));
  });

  testWidgets('已写入的记忆用回执条给出撤销，不再显示确认操作', (tester) async {
    var undone = 0;
    await tester.pumpWidget(
      wrap(
        MemoryCard(
          item: memory(
            isPinned: true,
            source: MemorySource.user,
            status: MemoryCardStatus.accepted,
            receiptId: 'r9',
          ),
          onAccept: () {},
          onDismiss: () {},
          onUndo: () => undone++,
        ),
      ),
    );

    expect(find.byType(ReceiptStrip), findsOneWidget);
    expect(find.text('已记下：讲解概率时先用具体例子。'), findsOneWidget);
    expect(find.text('待确认'), findsNothing);
    expect(find.text('记下'), findsNothing);
    expect(find.text('不记'), findsNothing);

    final undo = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '撤销'),
    );
    final label = tester.widget<Text>(find.text('撤销'));
    final colors = tester.element(find.byType(ReceiptStrip)).zhixin.colors;
    expect(label.style?.color, colors.primary);
    expect(undo.onPress, isNotNull);
    await tester.tap(find.text('撤销'));
    expect(undone, 1);
    await tester.pump(const Duration(milliseconds: 150));
  });

  testWidgets('没有操作编号的已写入记忆不能撤销', (tester) async {
    await tester.pumpWidget(
      wrap(
        MemoryCard(
          item: memory(status: MemoryCardStatus.accepted),
          onAccept: () {},
          onDismiss: () {},
          onUndo: () {},
        ),
      ),
    );

    final undo = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '撤销'),
    );
    expect(undo.onPress, isNull);
  });

  testWidgets('建议卡与记忆建议共用提案卡外观，三个操作各自回调', (tester) async {
    var accepted = 0;
    var started = 0;
    var dismissed = 0;
    await tester.pumpWidget(
      wrap(
        SuggestionCard(
          suggestion: suggestion(estimatedMinutes: 10),
          onAccept: () => accepted++,
          onStart: () => started++,
          onDismiss: () => dismissed++,
        ),
      ),
    );

    expect(find.byType(ProposalCard), findsOneWidget);
    expect(find.text('下一步建议'), findsOneWidget);
    expect(find.text('约 10 分钟'), findsOneWidget);
    expect(find.text('用抽球问题练习条件概率'), findsOneWidget);
    expect(find.text('分别写出已知条件与要求的事件。'), findsOneWidget);

    await tester.tap(find.text('保存为学习事项'));
    expect(accepted, 1);
    await tester.tap(find.text('立即开始'));
    expect(started, 1);
    await tester.tap(find.text('暂缓'));
    expect(dismissed, 1);
    await tester.pump(const Duration(milliseconds: 150));
  });

  testWidgets('没有时长与说明的建议不显示多余的标签', (tester) async {
    await tester.pumpWidget(
      wrap(
        SuggestionCard(
          suggestion: suggestion(note: null),
          onAccept: () {},
          onStart: () {},
          onDismiss: () {},
        ),
      ),
    );

    expect(find.text('用抽球问题练习条件概率'), findsOneWidget);
    expect(find.textContaining('分钟'), findsNothing);
    expect(find.textContaining('要做的事'), findsNothing);
    expect(find.textContaining('结束条件'), findsNothing);
  });

  testWidgets('回执按条列出改动，一行灰字加主色撤销，撤销带出对应那一条', (tester) async {
    final undone = <AppliedChange>[];
    const changes = [
      AppliedChange(receiptId: 'r-3', text: '已添加记忆：语义 · 讲解先用例子'),
      AppliedChange(receiptId: 'r-4', text: '已创建学习事项：练习条件概率'),
    ];
    await tester.pumpWidget(
      wrap(ChangeReceiptCard(changes: changes, onUndo: undone.add)),
    );

    expect(find.byType(ReceiptStrip), findsNWidgets(2));
    expect(find.byType(CardDivider), findsNothing);
    expect(find.text('已添加记忆：语义 · 讲解先用例子'), findsOneWidget);
    expect(find.text('已创建学习事项：练习条件概率'), findsOneWidget);
    expect(find.text('撤销'), findsNWidgets(2));
    final colors = tester
        .element(find.byType(ReceiptStrip).first)
        .zhixin
        .colors;
    final text = tester.widget<Text>(find.text('已添加记忆：语义 · 讲解先用例子'));
    expect(text.style?.color, colors.onSurfaceVariant);
    final undoLabel = tester.widget<Text>(find.text('撤销').first);
    expect(undoLabel.style?.color, colors.primary);

    await tester.tap(find.text('撤销').at(1));
    expect(undone, [changes[1]]);
    await tester.pump(const Duration(milliseconds: 150));
  });

  testWidgets('题目提案合在一张提案卡里逐题勾选，写明题干、页码、题图、知识点与参考解法', (tester) async {
    List<PendingQuestionProposal>? accepted;
    await tester.pumpWidget(
      wrap(
        QuestionProposalCard(
          proposals: [
            proposal(proposalId: 'q2'),
            proposal(
              proposalId: 'q3',
              stem: '求极限',
              referenceSolution: '',
              suggestedTags: const [],
              pageNo: null,
              imageHashes: const [],
            ),
          ],
          onAccept: (picked) async => accepted = picked,
        ),
      ),
    );

    expect(find.byType(ProposalCard), findsOneWidget);
    expect(find.text('从照片里识别出 2 道题'), findsOneWidget);
    expect(find.text('勾选后收进题库'), findsOneWidget);
    expect(find.text('已知数列极限，证明收敛'), findsOneWidget);
    expect(find.text('求极限'), findsOneWidget);
    expect(find.text('第 12 页 · 含 2 张题图'), findsOneWidget);
    expect(find.text('知识点：数列极限、单调有界'), findsOneWidget);
    expect(find.text('参考解法：先判断单调有界，再取极限。'), findsOneWidget);

    // 取消第二道题：只收被勾选的那一道。
    await tester.tap(find.text('求极限'));
    await tester.pump();
    expect(find.text('已勾选 1 道，未勾选的不会收入。'), findsOneWidget);
    await tester.tap(find.text('收进题库'));
    await tester.pump();
    expect(accepted?.map((item) => item.proposalId), ['q2']);
    await tester.pump(const Duration(milliseconds: 150));
  });

  testWidgets('没有页码、题图与标签的提案不显示空的出处行', (tester) async {
    await tester.pumpWidget(
      wrap(
        QuestionProposalCard(
          proposals: [
            proposal(
              proposalId: 'q1',
              stem: '补全证明',
              referenceSolution: '',
              suggestedTags: const [],
              pageNo: null,
              imageHashes: const [],
            ),
          ],
          onAccept: (_) async {},
        ),
      ),
    );

    expect(find.text('识别出 1 道题'), findsOneWidget);
    expect(find.text('补全证明'), findsOneWidget);
    expect(find.textContaining('知识点'), findsNothing);
    expect(find.textContaining('参考解法'), findsNothing);
    expect(find.textContaining('含 0 张题图'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('连点收进题库只提交一次', (tester) async {
    final gate = Completer<void>();
    var calls = 0;
    await tester.pumpWidget(
      wrap(
        QuestionProposalCard(
          proposals: [proposal(proposalId: 'q1')],
          onAccept: (_) async {
            calls++;
            await gate.future;
          },
        ),
      ),
    );

    await tester.tap(find.text('收进题库'));
    await tester.tap(find.text('收进题库'));
    await tester.pump();
    expect(calls, 1);
    gate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('全部取消勾选时收进题库不可点', (tester) async {
    await tester.pumpWidget(
      wrap(
        QuestionProposalCard(
          proposals: [proposal(proposalId: 'q1')],
          onAccept: (_) async {},
        ),
      ),
    );

    await tester.tap(find.text('已知数列极限，证明收敛'));
    await tester.pump();
    final button = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '收进题库'),
    );
    expect(button.onPress, isNull);
  });

  testWidgets('超过写入长度的记忆写明未保存，卡片仍可记下或忽略', (tester) async {
    await tester.pumpWidget(
      wrap(
        MemoryCard(
          item: memory(content: '记' * 2001),
          onAccept: () {},
          onDismiss: () {},
          onUndo: () {},
        ),
      ),
    );

    expect(find.text('记忆内容超过 2000 字，未保存。'), findsOneWidget);
    expect(find.text('建议记住'), findsOneWidget);
    expect(find.text('待确认'), findsOneWidget);
    expect(find.text('记下'), findsOneWidget);
    expect(find.text('不记'), findsOneWidget);
    expect(find.text('已记下'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏与放大文字下记忆卡不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(
      wrap(
        MemoryCard(
          item: memory(
            content: '讲解概率时先用具体例子，再回到公式，最后才做需要两步推理的题目。',
            validUntil: DateTime(2026, 12, 31),
          ),
          onAccept: () {},
          onDismiss: () {},
          onUndo: () {},
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('建议记住'), findsOneWidget);
  });

  testWidgets('题目卡显示题干、掌握度四格与文字，去作答回调', (tester) async {
    var opened = 0;
    var linked = 0;
    await tester.pumpWidget(
      wrap(
        QuestionCard(
          stem: '求极限 lim(x→0) (sin x − x) / x³',
          mastery: QuestionMastery.vague,
          onAnswer: () => opened++,
          onLink: () => linked++,
        ),
      ),
    );

    expect(find.text('题目'), findsOneWidget);
    expect(find.text('求极限 lim(x→0) (sin x − x) / x³'), findsOneWidget);
    expect(find.text('模糊'), findsOneWidget);
    await tester.tap(find.text('去作答'));
    expect(opened, 1);

    // 更多菜单保留关联已有事项，不把编辑与关联都堆成按钮。
    await tester.tap(find.byIcon(FLucideIcons.ellipsis));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关联已有事项'));
    await tester.pumpAndSettle();
    expect(linked, 1);
    await tester.pump(const Duration(milliseconds: 150));
  });
}
