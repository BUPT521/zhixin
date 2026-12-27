import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/action_receipt.dart' show ReceiptState;
import 'package:zhixin/domain/models/answer_draft.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';

import '../support/fake_server.dart';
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

  Future<void> openQuestion(WidgetTester tester, String id) async {
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(builder: (_) => LearningPage(questionId: id)),
        );
    await settle(tester);
  }

  Future<void> tapVisible(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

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
        proposal: first.memoryItems.single.draft,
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
      await scope!.chat.learning.saveDraft(
        attemptId: attempt.id,
        draftText: '作答内容',
      );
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

  testWidgets('另一次作答求助后，仍能从同一入口选择并打开改答案前的批改', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final ai = _ScriptedAi();
    await openApp(tester, ai: ai, size: const Size(340, 790));
    final (id, oldThread) = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await learning.capture(stem: '展开平方公式');
      final draft = await learning.openAttempt(id);
      await learning.saveDraft(attemptId: draft.id, draftText: '原式');
      ai.replies = [
        BuddyReply(
          text: '第一次的批改。',
          gradeResult: GradeAttemptDraft(
            attemptId: draft.id,
            modelResult: AttemptModelResult.wrong,
            feedback: '末项少了平方。',
          ),
        ),
        const BuddyReply(text: '另一次做题时的提示。'),
      ];
      await learning.help(questionId: id, mode: BuddyMode.grade);
      final thread = (await learning.loadQuestion(id)).helpThreadId!;
      await learning.submit(
        attemptId: draft.id,
        answerText: '修改后的式子',
        isCorrect: true,
      );
      await learning.help(questionId: id, mode: BuddyMode.hint);
      return (id, thread);
    }))!;
    await openQuestion(tester, id);
    final entry = find.byKey(const ValueKey('learning-help-thread'));
    expect(entry, findsOneWidget);
    await tapVisible(tester, entry);
    final old = find.byKey(ValueKey('learning-help-$oldThread'));
    expect(old, findsOneWidget);
    expect(find.text('第一次的批改。 末项少了平方。'), findsOneWidget);
    expect(find.textContaining('正式批改'), findsOneWidget);
    // 先取消一次，不应打开任何讨论。
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(DiscussionPage), findsNothing);
    await tapVisible(tester, entry);
    await tapVisible(tester, old);
    await settle(tester);
    expect(
      tester.widget<DiscussionPage>(find.byType(DiscussionPage)).conversationId,
      oldThread,
    );
    expect(find.textContaining('末项少了平方。', findRichText: true), findsOneWidget);
    expect(ai.contexts, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('批改后继续编辑，自动保存清除旧建议，直接记录新答案保留原求助反馈', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = _ScriptedAi();
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1500),
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    await tester.runAsync(() async {
      final account = scope!.accountServices.account;
      await account.setServerBaseUrl('http://server.test');
      await account.register(
        identifier: 'quiz@example.test',
        password: 'password123',
        code: '123456',
      );
      expect(await scope!.modelReady(), isTrue);
    });
    final learning = scope!.chat.learning;
    final (id, attemptId) = (await tester.runAsync(() async {
      final id = await learning.capture(stem: '计算 2 + 3');
      final draft = await learning.openAttempt(id);
      return (id, draft.id);
    }))!;
    ai.replies = [
      BuddyReply(
        text: '请核对原算式。',
        gradeResult: GradeAttemptDraft(
          attemptId: attemptId,
          modelResult: AttemptModelResult.wrong,
          modelBasis: '算成乘法了',
          firstErrorPoint: '最后一步有误',
          feedback: '注意原题中的加号。',
          suggestedTags: const ['加法'],
          suggestedMastery: QuestionMastery.vague,
        ),
      ),
    ];
    await openQuestion(tester, id);
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-answer-toggle')),
    );
    final field = find
        .descendant(of: find.byType(LearningPage), matching: editableFields())
        .first;
    await tester.enterText(field, '结果是 6');
    await settle(tester);
    await tester.tap(find.text('请 AI 批改'));
    await settle(tester);
    expect(find.text('有误'), findsOneWidget);
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-continue-editing')),
    );
    await settle(tester);
    final graded = (await tester.runAsync(() => learning.loadQuestion(id)))!;
    final suggestion = graded.tagProposals.single;
    expect(graded.openAttempt!.feedback, '注意原题中的加号。');

    final proposal = find.byKey(
      const ValueKey('learning-tag-proposal-dismiss'),
    );
    expect(proposal, findsOneWidget);
    await tester.enterText(field, '结果是 5');
    await tester.pump();
    expect(proposal, findsNothing);
    // 尚未写回就撤销输入时，仍是原来的作答。
    await tester.enterText(field, '结果是 6');
    await tester.pump();
    expect(proposal, findsOneWidget);
    await tester.enterText(field, '结果是 5');
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    final edited = (await tester.runAsync(() => learning.loadQuestion(id)))!;
    expect(edited.openAttempt!.answerText, '结果是 5');
    expect(edited.openAttempt!.grading, isNull);
    expect(edited.openAttempt!.feedback, isEmpty);
    expect(edited.tagProposals, isEmpty);
    await tester.runAsync(() async {
      await expectLater(
        learning.acceptSuggestedTags(
          questionId: id,
          messageId: suggestion.messageId,
          proposalId: suggestion.proposalId,
          tags: suggestion.tags,
        ),
        throwsA(isA<UserFailure>()),
      );
    });
    await tester.tap(find.byKey(const ValueKey('learning-verdict-correct')));
    await settle(tester);
    final submitted = (await tester.runAsync(() => learning.loadQuestion(id)))!;
    expect(submitted.attempts.single.isCorrect, isTrue);
    expect(submitted.attempts.single.grading, isNull);
    expect(submitted.attempts.single.feedback, isEmpty);
    expect(submitted.question.mastery, QuestionMastery.unrated);
    expect(submitted.helpThreadId, graded.helpThreadId);
    expect(
      submitted.recentMessages.single.content,
      '请核对原算式。\n\n注意原题中的加号。\n\n最后一步有误\n\n算成乘法了',
    );
    expect(ai.contexts, hasLength(1));
  });

  testWidgets('两份离线草稿按修改时间选择，较早的内容可读，直接判定只提交当前作答', (tester) async {
    await openApp(tester, size: const Size(390, 1500));
    final learning = scope!.chat.learning;
    final (id, currentId) = (await tester.runAsync(() async {
      final id = await learning.capture(stem: '计算矩形的面积');
      final draft = await learning.openAttempt(id);
      await learning.saveDraft(attemptId: draft.id, draftText: '最后修改的答案');
      // 先建的作答最后修改，另一份草稿创建较晚，但没有继续改动。
      await scope!.testing.db.execute(
        'UPDATE attempt SET created_at = ?, updated_at = ? WHERE id = ?',
        ['2024-01-01T00:00:00.000Z', '2024-01-03T00:00:00.000Z', draft.id],
      );
      await insertRow(scope!.testing.db, 'attempt', {
        'id': 'other-draft',
        'question_id': id,
        'answer_text': '另一份草稿的原文',
        'created_at': '2024-01-02T00:00:00.000Z',
        'updated_at': '2024-01-02T00:00:00.000Z',
      });
      final view = await learning.loadQuestion(id);
      expect(view.openAttempt!.id, draft.id);
      expect(view.otherDrafts.single.id, 'other-draft');
      expect((await learning.openAttempt(id)).id, draft.id);
      expect(
        (await scope!.testing.attempts.openByQuestion([id]))[id]!.id,
        draft.id,
      );
      return (id, draft.id);
    }))!;
    await openQuestion(tester, id);
    expect(find.text('最后修改的答案'), findsOneWidget);
    expect(find.text('历次作答'), findsNothing);
    await tester.tap(find.text('其他草稿'));
    await settle(tester);
    expect(find.text('另一份草稿的原文'), findsOneWidget);
    expect(find.text('未提交'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('learning-verdict-correct')));
    await settle(tester);
    final submitted = (await tester.runAsync(() => learning.loadQuestion(id)))!;
    final recorded = submitted.attempts.singleWhere((item) => item.submitted);
    expect(recorded.id, currentId);
    expect(recorded.answerText, '最后修改的答案');
    expect(recorded.isCorrect, isTrue);
    expect(submitted.openAttempt!.answerText, '另一份草稿的原文');
  });

  testWidgets('批改期间出现另一份更新的草稿，原反馈留在求助记录，不改动或提交两份草稿', (tester) async {
    final ai = _ScriptedAi();
    await openApp(tester, ai: ai);
    await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await learning.capture(stem: '核对计算结果');
      final attempt = await learning.openAttempt(id);
      await learning.saveDraft(attemptId: attempt.id, draftText: '答案 5');
      final expected = (
        id: attempt.id,
        draft: const AnswerDraft(answer: '答案 5'),
      );
      ai.replies = [
        BuddyReply(
          text: '请复核。',
          gradeResult: GradeAttemptDraft(
            attemptId: attempt.id,
            modelResult: AttemptModelResult.wrong,
            feedback: '旧作答中的加号有误。',
            suggestedTags: const ['计算'],
          ),
        ),
      ];
      ai.beforeReply = () async {
        await scope!.testing.db.execute(
          'UPDATE attempt SET updated_at = ? WHERE id = ?',
          ['2024-01-01T00:00:00.000Z', attempt.id],
        );
        await insertRow(scope!.testing.db, 'attempt', {
          'id': 'newer-draft',
          'question_id': id,
          'answer_text': '答案 5',
          'created_at': '2024-01-02T00:00:00.000Z',
          'updated_at': '2024-01-02T00:00:00.000Z',
        });
      };
      final result = await learning.help(
        questionId: id,
        mode: BuddyMode.grade,
        expectedGrade: expected,
      );
      expect(result.gradeResult, isNull);
      expect(result.attempt.id, 'newer-draft');
      final stale = await learning.submit(
        attemptId: attempt.id,
        answerText: '答案 5',
        expectedDraft: expected.draft,
        isCorrect: true,
      );
      expect(stale.changed, isFalse);
      final direct = await learning.submit(
        attemptId: attempt.id,
        answerText: '直接提交旧答案',
        isCorrect: true,
      );
      expect(direct.changed, isFalse);
      final view = await learning.loadQuestion(id);
      expect(view.openAttempt!.id, 'newer-draft');
      expect(view.otherDrafts.single.id, attempt.id);
      expect(view.attempts.every((a) => a.grading == null && a.isOpen), isTrue);
      expect(view.tagProposals, isEmpty);
      expect(view.recentMessages.single.attemptId, attempt.id);
      expect(view.recentMessages.single.content, '请复核。\n\n旧作答中的加号有误。');
      expect(view.recentMessages.single.payload!.operations, isEmpty);
    });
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
      expect(view.recentMessages.single.content, '原作答的反馈\n\n原作答缺少中间步骤');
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
