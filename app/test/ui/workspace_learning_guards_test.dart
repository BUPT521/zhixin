import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/domain/models/action_receipt.dart' show ReceiptState;
import 'package:zhixin/domain/models/answer_draft.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/ui/features/learning_page.dart';

import 'workspace_support.dart';

/// 按顺序返回预设回答的模型替身；记下每次收到的上下文。
class _ScriptedAi implements BuddyAi {
  _ScriptedAi({this.modelConfig = const LlmConfig()});

  final LlmConfig modelConfig;
  List<BuddyReply> replies = const [];
  final contexts = <BuddyContext>[];
  int _index = 0;
  Future<void> Function()? beforeReply;

  @override
  Future<Result<LlmConfig?>> config() async => Success(modelConfig);

  @override
  Future<BuddyReply> ask({
    required BuddyContext context,
    required List<ChatMessage> history,
    required String text,
    String? inputMessageId,
    List<LlmImage> images = const [],
    void Function(String text)? onText,
    LlmCancelToken? cancelToken,
    LlmConfigSnapshot? configSnapshot,
  }) async {
    contexts.add(context);
    await beforeReply?.call();
    final reply = replies[_index.clamp(0, replies.length - 1)];
    _index++;
    return reply;
  }
}

void main() {
  registerWorkspaceTests();

  testWidgets('独立题保存回答、引文和记忆回执，后一次求助进专属线程', (tester) async {
    final ai = _ScriptedAi();
    await openApp(tester, ai: ai, size: const Size(390, 1400));
    await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final material = await scope!.testing.materials.create(title: '练习讲义');
      await scope!.testing.materials.addPage(
        materialId: material,
        pageNo: 1,
        content: '先计算分母',
      );
      final id = await learning.capture(
        stem: '条件概率',
        materialId: material,
        pageNo: 1,
      );
      ai.replies = [
        BuddyReply(
          text: '原题讲解',
          citations: [
            CitationDraft(materialId: material, pageNo: 1, quote: '计算分母'),
            CitationDraft(materialId: material, pageNo: 2, quote: '未提供'),
          ],
          memories: const [
            MemoryDraft(
              content: '我想复习条件概率',
              source: MemorySource.user,
              isPinned: true,
            ),
          ],
        ),
        const BuddyReply(text: '复习提示'),
      ];
      await learning.help(questionId: id, mode: BuddyMode.explain);
      final first = await learning.loadQuestion(id);
      final message = first.recentMessages.single;
      // 求助消息写进这次作答的专属线程，题目本身不再挂来源讨论。
      final threadId = message.conversationId;
      expect(threadId, isNotNull);
      expect(first.question.conversationId, isNull);
      expect(message.content, '原题讲解');
      expect(message.payload!.citations.single.verified, isTrue);
      expect(message.payload!.encode(), isNot(contains('next_steps')));
      // ADR-0166：即使模型草案带 source=user 也不再静默落库，用户确认后才写入。
      expect(first.memoryItems.single.pending, isTrue);
      expect(await scope!.testing.memories.list(), isEmpty);
      final acceptedMemory = await scope!.chat.discussion.acceptMemoryItem(
        conversationId: threadId,
        messageId: message.id,
        itemId: first.memoryItems.single.itemId,
      );
      final receipt = acceptedMemory.change!.receiptId;
      expect(await scope!.testing.receipts.byId(receipt), isNotNull);
      final memory = (await scope!.testing.memories.list()).single;
      for (var i = 0; i < 2; i++) {
        await learning.help(questionId: id, mode: BuddyMode.hint);
      }
      final hinted = await learning.loadQuestion(id);
      final hints = hinted.recentMessages
          .where((message) => message.content == '复习提示')
          .toList();
      expect(hints, hasLength(2));
      // 同一条开放作答的提示与讲解共用一个线程，都记在这次作答名下。
      expect(hints.map((message) => message.conversationId).toSet(), {
        threadId,
      });
      // 上下文照常带上已记下的记忆，模型可以按编号读取。
      expect(
        ai.contexts.last.memories.map((item) => item.id),
        contains(memory.id),
      );
      expect(await ai.contexts.last.memoryLookup!(memory.id), isNotNull);
      await scope!.data.undo.undoReceipt(receipt);
      expect(await scope!.testing.memories.list(), isEmpty);
      final afterUndo = (await learning.loadQuestion(id)).memoryItems;
      expect(afterUndo, hasLength(1));
      expect(afterUndo.single.receiptState, ReceiptState.reverted);
      expect(afterUndo.single.canUndo, isFalse);
    });
  });

  testWidgets('截断、停止与中断的帮助不算用到提示', (tester) async {
    final ai = _ScriptedAi()
      ..replies = const [
        BuddyReply(text: '截断的半句提示', truncated: true),
        BuddyReply(text: '停止前的半句提示', stopped: true),
        BuddyReply(text: '中断前的半句提示', interrupted: true),
        BuddyReply(text: '完整的提示'),
      ];
    await openApp(tester, ai: ai, size: const Size(390, 1400));

    final usedHints = (await tester.runAsync(() async {
      final id = await scope!.chat.learning.capture(stem: '提示推进边界');
      final result = <bool>[];
      for (var i = 0; i < 4; i++) {
        await scope!.chat.learning.help(questionId: id, mode: BuddyMode.hint);
        final view = await scope!.chat.learning.loadQuestion(id);
        result.add(view.openAttempt!.usedHint);
      }
      return result;
    }))!;

    expect(usedHints, [false, false, false, true]);
  });

  testWidgets('正式批改落在已提交作答上，未改判时按未判定结算', (tester) async {
    final ai = _ScriptedAi();
    await openApp(tester, ai: ai, size: const Size(390, 1400));

    final (questionId, attemptId) = (await tester.runAsync(() async {
      final id = await scope!.chat.learning.capture(stem: '批改对象');
      final attempt = await scope!.chat.learning.openAttempt(id);
      return (id, attempt.id);
    }))!;
    ai.replies = [
      BuddyReply(
        text: '这步符号写反了',
        gradeResult: GradeAttemptDraft(
          attemptId: attemptId,
          modelResult: AttemptModelResult.wrong,
          modelBasis: '移项之后符号应当相反',
          feedback: '先改这一处再提交',
          firstErrorPoint: '第二行移项',
          suggestedMastery: QuestionMastery.unmastered,
        ),
      ),
    ];

    final checked = (await tester.runAsync(() async {
      // 模型批改：写入模型结论与依据，不改写用户改判，也不新建第二条作答。
      await scope!.chat.learning.help(
        questionId: questionId,
        mode: BuddyMode.grade,
      );
      final graded = await scope!.chat.learning.loadQuestion(questionId);
      expect(graded.attempts.length, 1);
      final payload = graded.recentMessages.single.payload!;
      expect(
        payload.encode(),
        isNot(contains('next_steps')),
        reason: 'propose_next_steps 已随 1.0.0 精简移除，批改不再写入待办提案',
      );
      expect(
        await scope!.testing.receipts.byId(payload.operations.single.receiptId),
        isNotNull,
      );
      // 用户没有改判就提交：保留模型批改结论，但这次不作对错结算。
      await scope!.chat.learning.submit(
        attemptId: graded.openAttempt!.id,
        answerText: '作答内容',
        isCorrect: null,
      );
      final submitted = await scope!.chat.learning.loadQuestion(questionId);
      final submittedAttempt = submitted.attempts.single;
      expect(submittedAttempt.isCorrect, isNull);
      expect(submittedAttempt.modelResult, AttemptModelResult.wrong);
      expect(submitted.question.mastery, QuestionMastery.unrated);
      expect(submitted.question.intervalDays, 0);
      expect(submitted.question.nextReviewAt, isNull);
      // 提交之后再次批改，仍然针对同一条已提交作答。
      await scope!.chat.learning.help(
        questionId: questionId,
        mode: BuddyMode.grade,
      );
      final regraded = await scope!.chat.learning.loadQuestion(questionId);
      final attemptRow = regraded.attempts.single;
      return (
        submitted.attempts.length,
        regraded.attempts.length,
        attemptRow.isCorrect,
        attemptRow.modelResult,
        submitted.question.mastery,
      );
    }))!;

    expect(checked.$1, 1);
    expect(checked.$2, 1);
    expect(checked.$3, isNull, reason: '模型批改不写入用户改判字段');
    expect(checked.$4, AttemptModelResult.wrong);
    expect(checked.$5, QuestionMastery.unrated);
  });

  testWidgets('正式批改只拿到正文时不写模型结论，也不留批改回执', (tester) async {
    final ai = _ScriptedAi()
      ..replies = const [BuddyReply(text: '这一步应该是 3，不过我没有给出结论。')];
    await openApp(tester, ai: ai, size: const Size(390, 1400));

    final checked = (await tester.runAsync(() async {
      final id = await scope!.chat.learning.capture(stem: '只给正文的批改');
      await scope!.chat.learning.openAttempt(id);
      final result = await scope!.chat.learning.help(
        questionId: id,
        mode: BuddyMode.grade,
      );
      final view = await scope!.chat.learning.loadQuestion(id);
      return (
        result.gradeResult,
        view.attempts.single.modelResult,
        view.attempts.single.modelBasis,
        view.attempts.single.submitted,
        view.recentMessages.single.payload!.operations,
        view.question.mastery,
      );
    }))!;

    // 批改只认 grade_attempt 交付的结论：这一轮只有正文，按未取得结构化判定
    // 处理，作答表不写模型结论，也不生成可撤销的批改回执（ADR-0154）。
    expect(checked.$1, isNull);
    expect(checked.$2, isNull);
    expect(checked.$3, isNull);
    expect(checked.$4, isFalse);
    expect(checked.$5, isEmpty);
    expect(checked.$6, QuestionMastery.unrated);
  });

  testWidgets('纯图题在题图未发送时不计提示，也不写批改结论', (tester) async {
    final ai = _ScriptedAi(modelConfig: const LlmConfig(allowImages: false))
      ..replies = const [BuddyReply(text: '模型不该被调用')];
    await openApp(tester, ai: ai, size: const Size(390, 1400));

    final checked = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await scope!.testing.questions.create(
        stem: '',
        imageHashes: const ['missing-image'],
      );
      await learning.openAttempt(id);
      final hinted = await learning.help(questionId: id, mode: BuddyMode.hint);
      final graded = await learning.help(questionId: id, mode: BuddyMode.grade);
      final view = await learning.loadQuestion(id);
      return (
        hinted.usedHint,
        graded.gradeResult,
        view.attempts.single.modelResult,
        view.recentMessages,
        ai.contexts,
      );
    }))!;

    // 题图一张都发不出去：两次求助都没有调用模型，也没有写入任何学习事实。
    expect(checked.$5, isEmpty);
    expect(checked.$1, isFalse);
    expect(checked.$2, isNull);
    expect(checked.$3, isNull);
    expect(checked.$4, isEmpty);
  });

  testWidgets('部分题图没有发送时提示不计入，批改也不接受结论', (tester) async {
    final ai = _ScriptedAi();
    await openApp(tester, ai: ai, size: const Size(390, 1400));

    final checked = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final file = File('${directory.path}/question.jpg')
        ..writeAsBytesSync(<int>[1, 2, 3, 4]);
      final seeded = await learning.capture(stem: '', imagePaths: [file.path]);
      final seed = (await scope!.testing.questions.byId(seeded))!;
      final id = await scope!.testing.questions.create(
        stem: '',
        imageHashes: [seed.imageHashes.single, 'missing-image'],
      );
      final attempt = await learning.openAttempt(id);
      ai.replies = [
        const BuddyReply(text: '只看到一张题图的提示'),
        BuddyReply(
          text: '只看到一张题图的批改',
          gradeResult: GradeAttemptDraft(
            attemptId: attempt.id,
            modelResult: AttemptModelResult.wrong,
            modelBasis: '只核对了其中一张题图',
          ),
        ),
      ];
      final hinted = await learning.help(questionId: id, mode: BuddyMode.hint);
      final graded = await learning.help(questionId: id, mode: BuddyMode.grade);
      final view = await learning.loadQuestion(id);
      return (
        hinted.usedHint,
        graded.gradeResult,
        view.attempts.single.modelResult,
        [
          for (final message in view.recentMessages)
            ...?message.payload?.operations,
        ],
        ai.contexts.length,
      );
    }))!;

    expect(checked.$5, 1, reason: '提示可以参考部分题图，批改缺图时不调用模型');
    expect(checked.$1, isFalse);
    expect(checked.$2, isNull);
    expect(checked.$3, isNull);
    expect(checked.$4, isEmpty);
  });

  testWidgets('批改点名其他作答时不写当前草稿，也不留批改回执', (tester) async {
    final ai = _ScriptedAi()
      ..replies = [
        BuddyReply(
          text: '按另一条作答给出的批改',
          gradeResult: GradeAttemptDraft(
            attemptId: 'attempt-elsewhere',
            modelResult: AttemptModelResult.wrong,
            modelBasis: '移项之后符号应当相反',
          ),
        ),
      ];
    await openApp(tester, ai: ai, size: const Size(390, 1400));

    final checked = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await learning.capture(stem: '批改编号核对');
      await learning.openAttempt(id);
      final result = await learning.help(questionId: id, mode: BuddyMode.grade);
      final view = await learning.loadQuestion(id);
      return (
        result.gradeResult,
        view.attempts.single.modelResult,
        view.attempts.single.modelBasis,
        view.recentMessages.single.payload!.operations,
      );
    }))!;

    // 结论、依据与回执都只认本轮作答：编号不符时按未取得结构化判定收尾。
    expect(checked.$1, isNull);
    expect(checked.$2, isNull);
    expect(checked.$3, isNull);
    expect(checked.$4, isEmpty);
  });

  testWidgets('批改期间同步了同一作答的新内容，旧结论不落库，再次批改前先核对', (tester) async {
    final ai = _ScriptedAi();
    await openApp(tester, ai: ai);
    await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await learning.capture(stem: '核对更新过的答案');
      final attempt = await learning.openAttempt(id);
      await learning.saveDraft(attemptId: attempt.id, draftText: '批改前的答案');
      final expected = (
        id: attempt.id,
        draft: const AnswerDraft(answer: '批改前的答案'),
      );
      ai.replies = [
        BuddyReply(
          text: '原作答的反馈',
          gradeResult: GradeAttemptDraft(
            attemptId: attempt.id,
            modelResult: AttemptModelResult.wrong,
            modelBasis: '原作答缺少中间步骤',
          ),
        ),
      ];
      ai.beforeReply = () async {
        await learning.saveDraft(attemptId: attempt.id, draftText: '新补充的中间步骤');
      };
      final result = await learning.help(
        questionId: id,
        mode: BuddyMode.grade,
        expectedGrade: expected,
      );
      expect(result.gradeResult, isNull);
      final view = await learning.loadQuestion(id);
      expect(view.openAttempt!.answerText, '新补充的中间步骤');
      expect(view.openAttempt!.modelResult, isNull);
      expect(view.openAttempt!.modelBasis, isNull);
      expect(view.recentMessages.single.content, '原作答的反馈');
      expect(view.recentMessages.single.payload!.operations, isEmpty);
      await expectLater(
        learning.help(
          questionId: id,
          mode: BuddyMode.grade,
          expectedGrade: expected,
        ),
        throwsA(isA<UserFailure>()),
      );
      expect(ai.contexts, hasLength(1));
    });
  });

  testWidgets('重新开始作答不隐藏参考解法与上次作答，提示照常请求', (tester) async {
    final ai = _ScriptedAi()..replies = const [BuddyReply(text: '先看题目里的条件')];
    await openApp(tester, ai: ai, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(() async {
      final id = await scope!.chat.learning.capture(
        stem: '重新开始时也要能看解法',
        referenceSolution: '参考解法：先求导再代值',
      );
      final attempt = await scope!.chat.learning.openAttempt(id);
      await scope!.chat.learning.submit(
        attemptId: attempt.id,
        answerText: '旧答案',
        isCorrect: true,
      );
      return id;
    }))!;

    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => LearningPage(questionId: questionId),
      ),
    );
    await settle(tester);
    // 非复习时题卡保留折叠的参考解法与一行上次作答摘要。
    expect(find.text('参考解法'), findsOneWidget);
    expect(find.textContaining('上次作答：答对'), findsOneWidget);

    // 从学习库“重做”进入，参考解法与上次作答摘要照常显示。
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) =>
            LearningPage(questionId: questionId, startFreshAttempt: true),
      ),
    );
    await settle(tester);
    expect(find.text('参考解法'), findsOneWidget);
    expect(find.textContaining('参考解法：先求导再代值'), findsNothing);
    expect(find.textContaining('上次作答：答对'), findsOneWidget);
    expect(find.textContaining('旧答案'), findsNothing);

    await tester.tap(find.text('要提示'));
    await settle(tester);
    expect(ai.contexts.last.mode, BuddyMode.hint);
    expect(ai.contexts.last.question!.stem, '重新开始时也要能看解法');
    expect(find.textContaining('先看题目里的条件', findRichText: true), findsWidgets);
    final open = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(open.usedHint, isTrue);
    expect(tester.takeException(), isNull);
  });
}
