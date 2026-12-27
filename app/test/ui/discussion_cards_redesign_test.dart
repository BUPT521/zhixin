import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/application/buddy_actions.dart';
import 'package:zhixin/application/discussion_service.dart';
import 'package:zhixin/application/memory_view.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/material.dart' show Citation;
import 'package:zhixin/domain/models/memory.dart' show Memory;
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_ticks.dart';
import 'package:zhixin/ui/features/discussion_cards.dart';
import 'package:zhixin/ui/features/discussion_message.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/shared/image_preview.dart';

import 'workspace_support.dart';

Widget wrap(Widget child) {
  return MaterialApp(
    theme: zhixinTheme,
    builder: (context, child) =>
        forui.FTheme(data: zhixinForuiTheme, child: child!),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

void main() {
  group('四类卡片外观', () {
    testWidgets('题目卡：题干摘要、掌握度四格与文字、去作答和更多菜单', (tester) async {
      var answered = 0;
      var linked = 0;
      await tester.pumpWidget(
        wrap(
          QuestionCard(
            stem: '求极限 lim(x→0) (sin x − x) / x³',
            mastery: QuestionMastery.basic,
            onAnswer: () => answered++,
            onCreateItem: () => linked++,
          ),
        ),
      );

      expect(find.byType(ZhixinMasteryTicks), findsOneWidget);
      expect(find.text('题目'), findsOneWidget);
      expect(find.text('基本掌握'), findsOneWidget);
      expect(find.text('求极限 lim(x→0) (sin x − x) / x³'), findsOneWidget);
      await tester.tap(find.text('去作答'));
      expect(answered, 1);
      expect(linked, 0);

      // 新建待办这类低频操作收进菜单，不堆在卡片上。
      await tester.tap(find.byIcon(FLucideIcons.ellipsis));
      await tester.pumpAndSettle();
      expect(find.text('新建待办'), findsOneWidget);
      await tester.tap(find.text('新建待办'));
      await tester.pumpAndSettle();
      expect(linked, 1);
      await tester.pump(const Duration(milliseconds: 150));
    });

    testWidgets('题目卡有题图时在右侧显示缩略图，多张图标出余量', (tester) async {
      final dir = Directory.systemTemp.createTempSync('zhixin-question-card-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File(p.join(dir.path, 'shot.png'))
        ..writeAsBytesSync(img.encodePng(img.Image(width: 8, height: 8)));
      await tester.pumpWidget(
        wrap(
          QuestionCard(
            stem: '如图求极限',
            mastery: QuestionMastery.unmastered,
            imagePaths: [file.path, file.path, file.path],
            onAnswer: () {},
          ),
        ),
      );

      expect(find.byType(ImageThumbnail), findsOneWidget);
      final thumbnail = tester.widget<ImageThumbnail>(
        find.byType(ImageThumbnail),
      );
      expect(
        (thumbnail.path, thumbnail.width, thumbnail.height),
        (file.path, 72, 56),
      );
      expect(find.text('+2'), findsOneWidget);
      expect(find.bySemanticsLabel('查看题图，还有 2 张'), findsOneWidget);
      // 没有题图时保持原样，不占位也不留空白。
      await tester.pumpWidget(
        wrap(
          QuestionCard(
            stem: '纯文字题干',
            mastery: QuestionMastery.unmastered,
            onAnswer: () {},
          ),
        ),
      );
      expect(find.byType(ImageThumbnail), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('记忆建议、题目提取与未知提案共用提案卡外观', (tester) async {
      await tester.pumpWidget(
        wrap(
          Column(
            children: [
              MemoryCard(
                item: MemoryItemView.message(
                  messageId: 'msg-1',
                  draft: const MemoryDraft(
                    id: 'm1',
                    content: '讲解概率时先用具体例子。',
                    source: MemorySource.inferred,
                  ),
                ),
                onAccept: () {},
                onDismiss: () {},
                onUndo: () {},
              ),
              const UnsupportedProposalCard(
                proposal: ChatProposal(
                  id: 'future-1',
                  kind: 'course_link',
                  status: 'pending',
                  input: {'title': '关联到课程'},
                ),
              ),
              QuestionProposalCard(
                proposals: const [
                  PendingQuestionProposal(
                    messageId: 'msg-1',
                    proposalId: 'q1',
                    draft: QuestionProposalDraft(
                      stem: '求极限',
                      pageNo: 3,
                      imageHashes: ['a'],
                    ),
                  ),
                ],
                onAccept: (_) async {},
              ),
            ],
          ),
        ),
      );

      expect(find.byType(ProposalCard), findsNWidgets(2));
      expect(
        find.byKey(const ValueKey('memory-compact-strip')),
        findsOneWidget,
      );
      expect(find.text('讲解概率时先用具体例子。'), findsOneWidget);
      expect(find.text('需要新版本处理'), findsOneWidget);
      expect(find.text('从照片里识别出 1 道题'), findsOneWidget);
      expect(find.text('记下'), findsOneWidget);
      expect(find.text('收进题库'), findsOneWidget);
      // 未知提案只读展示，不再有接受、开始或暂缓。
      expect(find.text('下一步建议'), findsNothing);
      expect(find.text('保存为学习事项'), findsNothing);
      // 三张提案卡同一套圆角、边线与内边距，不再各造一种 Card。
      expect(find.byType(forui.FCard), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('提案卡逐题可改题干、暂缓与追加到已有题目，回调带对应题目', (tester) async {
      final edited = <String>[];
      final deferred = <String>[];
      final appended = <String>[];
      final accepted = <List<PendingQuestionProposal>>[];
      await tester.pumpWidget(
        wrap(
          QuestionProposalCard(
            proposals: const [
              PendingQuestionProposal(
                messageId: 'msg-1',
                proposalId: 'q1',
                draft: QuestionProposalDraft(stem: '题干甲'),
              ),
              PendingQuestionProposal(
                messageId: 'msg-1',
                proposalId: 'q2',
                draft: QuestionProposalDraft(stem: '题干乙'),
              ),
            ],
            onAccept: (picked) async => accepted.add(picked),
            onEditStem: (proposal) => edited.add(proposal.proposalId),
            onDefer: (proposal) => deferred.add(proposal.proposalId),
            onAppend: (proposal) => appended.add(proposal.proposalId),
          ),
        ),
      );

      // 逐题操作收在每道题行尾的更多菜单里，卡片上只剩一枚主按钮。
      expect(find.text('改题干'), findsNothing);
      expect(find.text('追加到已有题目'), findsNothing);
      expect(proposalQuestionMenu(), findsNWidgets(2));

      Future<void> pick(int row, String label) async {
        await tester.tap(proposalQuestionMenu().at(row));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
      }

      await pick(0, '追加到已有题目');
      expect(appended, ['q1']);
      await pick(0, '改题干');
      await pick(1, '改题干');
      expect(edited, ['q1', 'q2']);
      await pick(1, '暂缓');
      expect(deferred, ['q2']);
      expect(accepted, isEmpty);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('引用条用勾与叹号加文字写明核对状态，点按打开材料', (tester) async {
      const verified = Citation(
        materialId: 'mat-1',
        materialTitle: '高等数学讲义',
        pageNo: 41,
        quote: '拉格朗日型余项',
        verified: true,
      );
      const pending = Citation(
        materialId: 'mat-1',
        materialTitle: '高等数学讲义',
        pageNo: 42,
        quote: '对不上的引文',
        verified: false,
      );
      final opened = <Citation>[];
      await tester.pumpWidget(
        wrap(
          Column(
            children: [
              CitationStrip(
                citation: verified,
                onOpen: () => opened.add(verified),
              ),
              CitationStrip(
                citation: pending,
                onOpen: () => opened.add(pending),
              ),
            ],
          ),
        ),
      );

      expect(find.byIcon(FLucideIcons.check), findsOneWidget);
      expect(find.text('原文已核对'), findsOneWidget);
      expect(find.byIcon(FLucideIcons.circleAlert), findsOneWidget);
      expect(find.text('待核实'), findsOneWidget);
      expect(find.text('高等数学讲义'), findsNWidgets(2));
      expect(find.text('第 41 页'), findsOneWidget);
      expect(find.text('第 42 页'), findsOneWidget);
      final colors = tester
          .element(find.byType(CitationStrip).first)
          .zhixin
          .colors;
      expect(
        tester.widget<Text>(find.text('原文已核对')).style?.color,
        colors.primary,
      );
      expect(
        tester.widget<Text>(find.text('待核实')).style?.color,
        colors.attention,
      );

      await tester.tap(find.text('第 41 页'));
      await tester.pumpAndSettle();
      expect(opened.single.pageNo, 41);

      // 待核实的引文展开后说明对不上，仍可打开原文核对。
      await tester.tap(find.bySemanticsLabel('展开引文').last);
      await tester.pumpAndSettle();
      expect(find.text('引文与原文不符，请对照原文'), findsOneWidget);
      expect(find.text('对不上的引文'), findsOneWidget);
      await tester.tap(find.text('打开材料原文').last);
      await tester.pumpAndSettle();
      expect(opened.last.pageNo, 42);
      expect(tester.takeException(), isNull);
    });

    testWidgets('回执条一行灰字加主色撤销，撤销回调带对应改动', (tester) async {
      const changes = [
        AppliedChange(receiptId: 'r-1', text: '收入题目：求极限'),
        AppliedChange(receiptId: 'r-2', text: '已添加记忆：讲解先用例子'),
      ];
      final undone = <AppliedChange>[];
      await tester.pumpWidget(
        wrap(ChangeReceiptCard(changes: changes, onUndo: undone.add)),
      );

      expect(find.byType(ReceiptStrip), findsNWidgets(2));
      expect(find.text('收入题目：求极限'), findsOneWidget);
      expect(find.text('已添加记忆：讲解先用例子'), findsOneWidget);
      final colors = tester
          .element(find.byType(ReceiptStrip).first)
          .zhixin
          .colors;
      expect(
        tester.widget<Text>(find.text('收入题目：求极限')).style?.color,
        colors.onSurfaceVariant,
      );
      expect(
        tester.widget<Text>(find.text('撤销').first).style?.color,
        colors.primary,
      );
      await tester.tap(find.text('撤销').last);
      expect(undone, [changes.last]);
      await tester.pump(const Duration(milliseconds: 150));
    });
  });

  group('讨论消息流', () {
    registerWorkspaceTests();

    Future<void> openConversation(
      WidgetTester tester, {
      required String conversationId,
      String? planItemId,
    }) async {
      final navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => DiscussionPage(
            conversationId: conversationId,
            planItemId: planItemId,
          ),
        ),
      );
      await settle(tester);
    }

    testWidgets('题目卡点去作答整页进入题目页，顶栏不再有开始作答', (tester) async {
      await openApp(tester, size: const Size(390, 1400));
      late String conversationId;
      late String questionId;
      await tester.runAsync(() async {
        conversationId = await scope!.chat.discussion.createConversation(
          title: '泰勒展开的余项',
        );
        await scope!.testing.conversations.append(
          conversationId,
          role: MessageRole.user,
          content: '求极限 lim(x→0) (sin x − x) / x³',
        );
        questionId = await scope!.chat.learning.capture(
          stem: '求极限 lim(x→0) (sin x − x) / x³',
          conversationId: conversationId,
        );
      });
      await openConversation(
        tester,
        conversationId: conversationId,
        planItemId: 'plan-9',
      );

      // 顶栏不再出现开始作答，题目卡是唯一入口。
      expect(find.text('开始作答'), findsNothing);
      expect(find.text('继续作答'), findsNothing);
      expect(find.byType(QuestionCard), findsOneWidget);
      expect(find.text('题目'), findsOneWidget);
      expect(find.byType(ZhixinMasteryTicks), findsNothing);
      expect(find.text('未掌握'), findsNothing);
      expect(find.text('去作答'), findsOneWidget);

      await tester.ensureVisible(find.text('去作答'));
      await tester.tap(find.text('去作答'));
      await settle(tester);
      expect(find.byType(LearningPage), findsOneWidget);
      final page = tester.widget<LearningPage>(find.byType(LearningPage));
      expect(page.questionId, questionId);
      expect(page.planItemId, 'plan-9');
      expect(tester.takeException(), isNull);
    });

    testWidgets('讨论里的题目卡显示题图缩略图', (tester) async {
      await openApp(tester, size: const Size(390, 1400));
      late String conversationId;
      await tester.runAsync(() async {
        final state = scope!;
        final images = await Directory(state.paths.imagesDir)
            .create(recursive: true);
        await File(p.join(images.path, 'question.png'))
            .writeAsBytes(img.encodePng(img.Image(width: 8, height: 8)));
        conversationId = await state.chat.discussion.createConversation(
          title: '带图的提问',
        );
        await state.testing.conversations.append(
          conversationId,
          role: MessageRole.user,
          content: '如图求极限',
        );
        await state.chat.learning.capture(
          stem: '如图求极限',
          conversationId: conversationId,
          imagePaths: const ['question.png'],
        );
      });
      await openConversation(tester, conversationId: conversationId);

      expect(find.byType(QuestionCard), findsOneWidget);
      final thumbnail = find.descendant(
        of: find.byType(QuestionCard),
        matching: find.byType(ImageThumbnail),
      );
      expect(thumbnail, findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) => widget is Semantics && widget.properties.label == '查看题图',
        ),
        findsOneWidget,
      );
      expect(find.text('去作答'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('普通讨论不自动生成题目占位卡，点用户消息下“收入题库”后建题并去作答', (tester) async {
      await openApp(tester, size: const Size(390, 1400));
      late String conversationId;
      await tester.runAsync(() async {
        conversationId = await scope!.chat.discussion.createConversation(
          title: '条件概率',
        );
        await scope!.testing.conversations.append(
          conversationId,
          role: MessageRole.user,
          content: '第 8 题求条件概率',
        );
      });
      await openConversation(tester, conversationId: conversationId);

      // 没有关联题也没有模型提案时，消息流不自动画题目占位卡。
      expect(find.byType(QuestionCard), findsNothing);
      expect(find.text('未收入题库'), findsNothing);
      expect(find.text('去作答'), findsNothing);
      expect(find.text('第 8 题求条件概率'), findsOneWidget);
      expect(find.text('收入题库'), findsOneWidget);

      await tester.ensureVisible(find.text('收入题库'));
      await tester.tap(find.text('收入题库'));
      await settle(tester);
      expect(find.byType(LearningPage), findsOneWidget);
      final page = tester.widget<LearningPage>(find.byType(LearningPage));

      final questions = await tester.runAsync(
        () => scope!.testing.questions.ofConversation(conversationId),
      );
      expect(questions, hasLength(1));
      expect(page.questionId, questions!.single.id);
      expect(questions.single.stem, '第 8 题求条件概率');
      expect(questions.single.conversationId, conversationId);

      // 返回讨论时，题目卡没有替用户填写掌握度。
      await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
      await settle(tester);
      expect(find.byType(DiscussionPage), findsOneWidget);
      expect(find.byType(QuestionCard), findsOneWidget);
      expect(find.text('未掌握'), findsNothing);
      expect(find.byType(ZhixinMasteryTicks), findsNothing);
      expect(find.text('去作答'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('消息流里的引用条、记忆建议与回执条各自只出现一种外观', (tester) async {
      await openApp(tester, size: const Size(390, 1600));
      late String conversationId;
      await tester.runAsync(() async {
        const quote = '条件概率是已知一个事件发生时，另一个事件发生的概率。';
        final materialId = await scope!.testing.materials.create(
          title: '概率论讲义',
          totalPages: 7,
        );
        await scope!.testing.materials.addPage(
          materialId: materialId,
          pageNo: 7,
          content: quote,
        );
        conversationId = await scope!.chat.discussion.createConversation(
          title: '条件概率',
        );
        await scope!.testing.conversations.append(
          conversationId,
          role: MessageRole.user,
          content: '为什么条件概率要除以条件事件的概率？',
        );
        await scope!.testing.conversations.append(
          conversationId,
          role: MessageRole.assistant,
          content: '已知 B 发生时，只在 B 的范围内看 A。',
          payload: ChatMessagePayload(
            fromModel: true,
            citations: [
              Citation(
                materialId: materialId,
                materialTitle: '概率论讲义',
                pageNo: 7,
                quote: quote,
                verified: true,
              ),
            ],
            memoryItems: const [
              MemoryDraft(
                id: 'memory-1',
                content: '讲解概率时先用具体例子。',
                source: MemorySource.inferred,
              ),
            ],
          ),
        );
      });
      await openConversation(tester, conversationId: conversationId);

      expect(find.byType(CitationStrip), findsOneWidget);
      expect(find.text('原文已核对'), findsOneWidget);
      expect(find.text('参考依据'), findsNothing);
      expect(
        find.byKey(const ValueKey('memory-compact-strip')),
        findsOneWidget,
      );
      expect(find.text('讲解概率时先用具体例子。'), findsOneWidget);
      expect(find.byType(ReceiptStrip), findsNothing);

      // 点“记下”之后，记忆紧凑条换成一行回执，用主色撤销。
      await tester.ensureVisible(find.text('记下'));
      await tester.tap(find.text('记下'));
      await settle(tester);
      expect(find.byKey(const ValueKey('memory-compact-strip')), findsNothing);
      expect(find.byType(ReceiptStrip), findsOneWidget);
      expect(find.textContaining('已记下：'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('题目资产卡遵守 ADR-0165 单一外壳，且紧凑记忆条支持相似合并入口', (tester) async {
      Memory? mergedTarget;
      await tester.pumpWidget(
        wrap(
          Column(
            children: [
              QuestionCard(
                stem: '求极限 lim(x→0) sin(x)/x',
                mastery: QuestionMastery.basic,
                onAnswer: () {},
              ),
              MemoryCard(
                item: const MemoryItemView.message(
                  messageId: 'msg-1',
                  draft: MemoryDraft(id: 'm1', content: '本周晚上只有半小时'),
                  similarMemories: [
                    Memory(id: 'old-1', content: '本周晚上只有半小时，周末照旧'),
                  ],
                ),
                onAccept: () {},
                onDismiss: () {},
                onUndo: () {},
                onMerge: (target) => mergedTarget = target,
              ),
            ],
          ),
        ),
      );

      final decorated = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byType(QuestionCard),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      expect(
        decorated.decoration,
        tester.element(find.byType(QuestionCard)).zhixin.cardDecoration,
      );
      expect(find.byKey(const ValueKey('memory-similar-hint')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('memory-merge-button')));
      expect(mergedTarget?.id, 'old-1');
      await tester.pump(const Duration(milliseconds: 150));
    });

    testWidgets('提案卡标题不会被短提示平分宽度', (tester) async {
      const title = '从本次讨论里整理出一项复习安排';
      await tester.pumpWidget(
        wrap(
          const SizedBox(
            width: 340,
            child: ProposalCard(title: title, hint: '建议'),
          ),
        ),
      );

      final titleRect = tester.getRect(find.text(title));
      final hintRect = tester.getRect(find.text('建议'));
      expect(titleRect.height, lessThan(24), reason: '长标题应利用剩余宽度保持单行');
      expect(hintRect.left - titleRect.right, greaterThanOrEqualTo(8));
      expect(tester.takeException(), isNull);
    });
  });
}
