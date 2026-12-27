import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/application/buddy_actions.dart';
import 'package:zhixin/application/context_service.dart';
import 'package:zhixin/application/discussion_service.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/application/learning_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/application/evidence_service.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/attachment_store.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/action_receipt.dart' show ReceiptState;
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/models/zhixin_link.dart';
import 'package:zhixin/application/attachment_service.dart';
import 'package:zhixin/domain/rules/notices.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/counting_database.dart';
import '../support/service_runtime.dart';
import '../support/test_db.dart';
import '../support/discussion_helpers.dart';

import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/data/db/sql.dart';

/// 固定回答的模型替身；不联网，也不碰 Keystore。
class _FakeAi implements BuddyAi {
  _FakeAi({this.reply, LlmConfig? config, this.error}) : configValue = config;

  BuddyReply? reply;
  LlmConfig? configValue;
  LlmException? error;
  int calls = 0;
  int configCalls = 0;
  List<LlmImage> images = const [];
  BuddyContext? lastContext;
  List<ChatMessage> lastHistory = const [];
  String lastText = '';
  List<String> streamChunks = const [];
  Completer<void>? entered;
  Completer<void>? resume;

  @override
  Future<Result<LlmConfig?>> config() async {
    configCalls++;
    return Success(configValue);
  }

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
    calls++;
    lastContext = context;
    lastHistory = history;
    lastText = text;
    this.images = images;
    entered?.complete();
    final waiting = resume;
    if (waiting != null) await waiting.future;
    final failure = error;
    if (failure != null) throw failure;
    final visible = StringBuffer();
    for (final chunk in streamChunks) {
      visible.write(chunk);
      onText?.call(visible.toString());
    }
    return reply ?? const BuddyReply(text: '先看定义，再回到这一步。');
  }
}

class _Harness {
  _Harness({
    BuddyReply? reply,
    LlmConfig? config,
    LlmException? error,
    this.recordFailure,
  }) : ai = _FakeAi(reply: reply, config: config, error: error);

  /// 当前时刻：数据版本的两分钟重试窗口按它判断，用例需要跨窗口时直接改。
  late DateTime now = DateTime(2026, 11, 6, 20, 30);
  DateTime clock() => now;
  final ModelFailureRecorder? recordFailure;
  int epoch = 0;
  final _FakeAi ai;
  late RawDatabase db;
  late TestRig rig;
  late ConversationRepository conversations;
  late TaskRepository tasks;
  late MemoryRepository memories;
  late ActionReceiptRepository receipts;
  late QuestionRepository questions;
  late AttemptRepository attempts;
  late MaterialRepository materials;
  late UndoService undo;
  late DiscussionService service;

  LearningService get learning => LearningService(
    questions: questions,
    attempts: attempts,
    conversations: conversations,
    memories: memories,
    receipts: receipts,
    tasks: tasks,
    ai: ai,
    context: service.context,
    runtime: service.runtime,
    transactions: rig.transactions,
  );

  Future<void> open() async {
    rig = await openTestRig(clock: clock);
    db = rig.db;
    conversations = ConversationRepository(db);
    tasks = TaskRepository(db);
    memories = MemoryRepository(db);
    receipts = ActionReceiptRepository(db, clock: clock);
    questions = QuestionRepository(db, clock: clock);
    attempts = AttemptRepository(db, clock: clock);
    materials = MaterialRepository(db);
    undo = UndoService(
      receipts: receipts,
      transactions: rig.transactions,
      clock: clock,
    );
    final policy = TimePolicy(clock: clock);
    service = DiscussionService(
      conversations: conversations,
      questions: questions,
      attempts: attempts,
      ai: ai,
      context: ContextService(
        tasks: tasks,
        attempts: attempts,
        questions: questions,
        memories: memories,
        conversations: conversations,
        materials: materials,
        runtime: testRuntime(policy: () => policy),
        evidence: EvidenceService(repository: EvidenceRepository(db)),
      ),
      memories: memories,
      receipts: receipts,
      tasks: tasks,
      materials: materials,
      assets: rig.assets,
      cache: rig.cache,
      runtime: testRuntime(
        policy: () => policy,
        filesDir: () => rig.filesDir,
        dataEpoch: () => epoch,
        recordFailure: recordFailure,
      ),
      transactions: rig.transactions,
      cleanupAttachmentPaths: (paths) =>
          AttachmentStore(filesDir: rig.filesDir).cleanupCandidates(db, paths),
    );
  }
}

void main() {
  test('笔记标题取正文首个有文字的行，没有时用讨论标题加日期', () {
    expect(
      DiscussionService.noteTitle(
        '## 小标题\n\n正文第一段。',
        '条件概率',
        DateTime(2026, 12, 21),
      ),
      '小标题',
    );
    expect(
      DiscussionService.noteTitle('\n\n', '条件概率', DateTime(2026, 12, 21)),
      '条件概率 2026-12-21',
    );
  });

  test('笔记正文保留消息正文，并附来源讨论与被引用的材料页', () {
    final content = DiscussionService.noteContent(
      '已知 B 发生时，只在 B 的范围内看 A。',
      '条件概率',
      const [
        Citation(
          materialId: 'm1',
          materialTitle: '概率论讲义',
          pageNo: 7,
          quote: '条件概率是已知一个事件发生时，另一个事件发生的概率。',
          verified: true,
        ),
        Citation(
          materialId: 'm1',
          materialTitle: '概率论讲义',
          pageNo: 7,
          quote: '条件概率是已知一个事件发生时，另一个事件发生的概率。',
          verified: true,
        ),
      ],
    );
    expect(content, startsWith('已知 B 发生时'));
    expect(content, contains('- 讨论《条件概率》'));
    expect(content, contains('- 《概率论讲义》第 7 页'));
    expect('- 《概率论讲义》第 7 页'.allMatches(content), hasLength(1));
  });

  test('复习按历史易度排期，撤销后重算，连续答对也不自动评为已掌握', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.db.close);
    final learning = h.learning;
    final id = await learning.capture(stem: '独立复习');
    for (final days in [1, 6, 17, 48]) {
      final attempt = await learning.openAttempt(id);
      final result = await learning.submit(
        attemptId: attempt.id,
        answerText: '答案',
        isCorrect: true,
      );
      if (days == 17) {
        await h.undo.undoReceipt(result.receiptId!);
        expect((await h.questions.byId(id))!.intervalDays, 6);
        await learning.submit(
          attemptId: attempt.id,
          answerText: '答案',
          isCorrect: true,
        );
      }
      final current = (await h.questions.byId(id))!;
      expect(current.intervalDays, days);
      expect(current.mastery, QuestionMastery.unrated);
      h.now = h.now.add(Duration(days: days));
      expect(current.nextReviewAt, h.now.toUtc());
    }
    await learning.setMastery(id, QuestionMastery.mastered);
    expect((await h.questions.byId(id))!.nextReviewAt, isNull);
  });

  test('查重未命中只读匹配字段，命中时按优先级补齐解法和标签', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.rig.close);
    final hash = 'b' * 64;
    final both = await h.questions.create(
      stem: '求 x',
      imageHashes: [hash],
      referenceSolution: '移项',
      tags: ['代数'],
    );
    final text = await h.questions.create(stem: '求x');
    final photo = await h.questions.create(stem: '读图', imageHashes: [hash]);
    final counting = CountingDatabase(h.db);
    h.questions = QuestionRepository(counting, clock: h.clock);
    final learning = h.learning;
    expect(await learning.duplicateCandidates('不匹配', []), isEmpty);
    expect(counting.selects, 1);
    expect(counting.rawReads, 0);
    final matches = await learning.duplicateCandidates('求 x', [hash]);
    expect(matches.map((q) => q.id), [both, text, photo]);
    expect(matches.first.referenceSolution, '移项');
    expect(matches.first.tagNames, ['代数']);
  });

  test('查重对照图片和题干，支持另存、复用与取消，忽略回收站和占位文字', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.db.close);
    final learning = h.learning;
    final hash = 'a' * 64;
    final original = await h.questions.create(
      title: '代数式求值',
      stem: '求 x + 1',
      imageHashes: [hash],
    );
    final image = await h.questions.create(stem: '图片题目', imageHashes: [hash]);
    expect(await learning.duplicateCandidates('图片题目', []), isEmpty);
    expect(
      (await learning.duplicateCandidates('求x+1', [hash])).map((q) => q.id),
      [original, image],
    );
    expect(await learning.duplicateCandidates('求X+1', []), isEmpty);
    expect(await learning.duplicateCandidates('代数式求值', []), isEmpty);
    expect(
      await learning.capture(
        stem: '求x+1',
        chooseDuplicate: (matches) async => matches.single.id,
      ),
      original,
    );
    expect(await h.attempts.openFor(original), isNotNull);
    await expectLater(
      learning.capture(stem: '求x+1', chooseDuplicate: (_) async => null),
      throwsA(isA<CaptureCancelled>()),
    );
    expect(await h.questions.list(), hasLength(2));
    final extra = await learning.capture(
      stem: '求x+1',
      chooseDuplicate: (_) async => '',
    );
    expect(extra, isNot(original));
    await h.questions.delete(original);
    expect((await learning.duplicateCandidates('求x+1', [])).single.id, extra);
  });

  test('同名提案按编号读取原消息，重复接受只建一题，撤销恢复卡片、草稿与标签', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.db.close);
    final material = await h.materials.create(title: '习题', totalPages: 2);
    for (var pageNo = 1; pageNo <= 2; pageNo++) {
      await h.materials.addPage(
        materialId: material,
        pageNo: pageNo,
        content: '第 $pageNo 页',
      );
    }
    final hash = 'a' * 64;
    final prior = await h.questions.create(stem: '已有题');
    await h.questions.setTags(prior, ['共用']);
    h.ai.reply = BuddyReply(
      text: '两页各有一道题',
      questionProposals: [
        QuestionProposalDraft(stem: '求解', materialId: material, pageNo: 1),
        QuestionProposalDraft(
          stem: '求解',
          materialId: material,
          pageNo: 2,
          suggestedTags: const ['共用', '新标签'],
          imageHashes: [hash],
        ),
      ],
    );
    final result = await h.service.reply(text: '整理题目');
    final message = result.assistantMessage;
    final id = message.conversationId;
    final second = DiscussionService.pendingQuestionProposals([message]).last;
    Future<String> accept(String key, {String? conversation}) =>
        h.service.acceptQuestionProposal(
          conversationId: conversation ?? id,
          proposal: PendingQuestionProposal(
            messageId: message.id,
            proposalId: key,
            draft: second.draft,
          ),
        );
    await expectLater(accept(''), throwsA(isA<UserFailure>()));
    await expectLater(
      accept('q2', conversation: await h.service.createConversation()),
      throwsA(isA<UserFailure>()),
    );
    final results = await Future.wait([
      for (var i = 0; i < 2; i++)
        accept('q2').then<Object>((v) => v, onError: (Object e) => e),
    ]);
    expect(results.whereType<UserFailure>(), hasLength(1));
    final qid = results.whereType<String>().single;
    final question = (await h.questions.byId(qid))!;
    expect((question.materialId, question.pageNo), (material, 2));
    expect(question.imageHashes, [hash]);
    final stored = (await h.conversations.messageById(message.id))!.payload!;
    expect(stored.questionProposals.first.acceptedQuestionId, isNull);
    expect(stored.questionProposals.last.acceptedQuestionId, qid);
    expect(stored.questionProposals.last.imageHashes, [hash]);
    expect(await h.attempts.openFor(qid), isNotNull);
    expect(await h.receipts.active(), hasLength(1));
    await h.undo.undoReceipt(stored.operations.single.receiptId);
    expect(await h.questions.byId(qid), isNull);
    expect(await h.attempts.openFor(qid), isNull);
    expect((await h.questions.byId(prior))!.tagNames, ['共用']);
    final restored = (await h.conversations.messageById(message.id))!.payload!;
    expect(restored.operations, isEmpty);
    expect(restored.questionProposals.last.acceptedQuestionId, isNull);
  });

  test('收编题目时若原出处已失效，不借用讨论后来关联的材料', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.db.close);
    final material = await h.materials.create(title: '习题');
    await h.materials.addPage(materialId: material, pageNo: 1, content: '第一页');
    h.ai.reply = BuddyReply(
      text: '识别出两道题',
      questionProposals: [
        QuestionProposalDraft(
          stem: '材料不存在',
          materialId: 'missing-material',
          pageNo: 7,
        ),
        QuestionProposalDraft(stem: '页码不存在', materialId: material, pageNo: 99),
      ],
    );
    final result = await h.service.reply(text: '整理题目');
    final message = result.assistantMessage;
    final proposals = DiscussionService.pendingQuestionProposals(
      await h.service.history(message.conversationId),
    );
    Future<(String?, int?)> accept(PendingQuestionProposal proposal) async {
      final id = await h.service.acceptQuestionProposal(
        conversationId: message.conversationId,
        proposal: proposal,
      );
      final question = (await h.questions.byId(id))!;
      return (question.materialId, question.pageNo);
    }

    await h.service.setMaterial(
      message.conversationId,
      materialId: material,
      pageNo: 1,
    );
    expect(await accept(proposals.first), (null, null));
    expect(await accept(proposals.last), (null, null));
  });

  test('同一消息的待确认题目拆分后可重合，旧身份不再可写', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.db.close);
    h.ai.reply = BuddyReply(
      text: '提案',
      questionProposals: const [
        QuestionProposalDraft(
          title: '函数',
          stem: '条件\n（1）求值\n（2）证明',
          suggestedTags: ['数学'],
        ),
        QuestionProposalDraft(stem: '独立题'),
      ],
    );
    final message = (await h.service.reply(text: '整理题目')).assistantMessage;
    final id = message.conversationId;
    Future<List<PendingQuestionProposal>> pending() async =>
        DiscussionService.pendingQuestionProposals(await h.service.history(id));
    final old = (await pending()).first;
    expect(old.draft.title, '函数');
    await h.service.regroupQuestions(
      conversationId: id,
      selected: [old],
      stems: ['条件\n（1）求值', '条件\n（2）证明'],
    );
    final parts = await pending();
    expect(parts, hasLength(3));
    expect(parts.first.draft.suggestedTags, ['数学']);
    expect(parts.first.draft.title, isEmpty);
    await expectLater(
      h.service.regroupQuestions(
        conversationId: id,
        selected: [old],
        stems: ['一', '二'],
      ),
      throwsA(isA<UserFailure>()),
    );
    await h.service.regroupQuestions(
      conversationId: id,
      selected: parts.take(2).toList(),
      stems: [old.draft.stem],
    );
    expect((await pending()).map((p) => p.draft.stem), [old.draft.stem, '独立题']);
  });

  test('题目提案可暂缓、可改题干，收入时按改好的题干保存，重读仍保持结论', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.db.close);
    h.ai.reply = BuddyReply(
      text: '识别出两道题',
      questionProposals: const [
        QuestionProposalDraft(stem: '题干甲', pageNo: 1, suggestedTags: ['极限']),
        QuestionProposalDraft(stem: '题干乙', pageNo: 2),
      ],
    );
    final result = await h.service.reply(text: '整理题目');
    final message = result.assistantMessage;
    final id = message.conversationId;

    Future<List<PendingQuestionProposal>> pending() async =>
        DiscussionService.pendingQuestionProposals(await h.service.history(id));
    expect((await pending()).map((item) => item.draft.stem), ['题干甲', '题干乙']);
    final original = await pending();

    // 空题干拒绝；改写写进消息载荷，待确认列表跟着换成新题干。
    await expectLater(
      h.service.renameQuestionProposalStem(
        conversationId: id,
        proposal: original.first,
        newStem: '   ',
      ),
      throwsA(isA<UserFailure>()),
    );
    await h.service.renameQuestionProposalStem(
      conversationId: id,
      proposal: original.first,
      title: '自定义题名',
      newStem: '  改写后的题干  ',
    );
    expect((await pending()).map((item) => item.draft.stem), ['改写后的题干', '题干乙']);

    // 暂缓第二题：待确认列表不再出现，消息与提案保留，重复暂缓不报错。
    await h.service.deferQuestionProposal(
      conversationId: id,
      proposal: original.last,
    );
    await h.service.deferQuestionProposal(
      conversationId: id,
      proposal: original.last,
    );
    expect((await pending()).map((item) => item.proposalId), ['q1']);
    final stored = (await h.conversations.messageById(message.id))!.payload!;
    expect(stored.questionProposals.last.deferred, isTrue);
    expect(stored.questionProposals.last.stem, '题干乙');
    expect(stored.questionProposals.first.deferred, isFalse);

    // 暂缓的提案不能再改题干，也不能再收入题库；已收入的也不能再改。
    expect((await pending()).single.proposalId, 'q1');
    await expectLater(
      h.service.renameQuestionProposalStem(
        conversationId: id,
        proposal: original.last,
        newStem: '不该保存',
      ),
      throwsA(isA<UserFailure>()),
    );
    await expectLater(
      h.service.acceptQuestionProposal(
        conversationId: id,
        proposal: original.last,
      ),
      throwsA(isA<UserFailure>()),
    );
    final edited = (await pending()).single;
    final qid = await h.service.acceptQuestionProposal(
      conversationId: id,
      proposal: edited,
    );
    final question = (await h.questions.byId(qid))!;
    expect(question.stem, '改写后的题干');
    expect(question.title, '自定义题名');
    expect(question.pageNo, isNull, reason: '没有可指认的材料页时不落页码');
    await expectLater(
      h.service.renameQuestionProposalStem(
        conversationId: id,
        proposal: edited,
        newStem: '已收入之后再改',
      ),
      throwsA(isA<UserFailure>()),
    );

    // 换一份服务从库里重读历史：已收入与已暂缓的都不再等待确认。
    final reread = DiscussionService.pendingQuestionProposals(
      await h.service.history(id),
    );
    expect(reread, isEmpty);
    final after = (await h.conversations.messageById(message.id))!.payload!;
    expect(after.questionProposals.first.acceptedQuestionId, qid);
    expect(after.questionProposals.first.stem, '改写后的题干');
    expect(after.questionProposals.last.deferred, isTrue);
  });

  test('待确认题目已改图或改名时，原卡片不能收题、追加、暂缓或删图', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.db.close);
    final original = await h.questions.create(stem: '已有题目');
    final first = 'a' * 64;
    final second = 'b' * 64;
    h.ai.reply = BuddyReply(
      text: '整理好了',
      questionProposals: [
        QuestionProposalDraft(stem: '求导数', imageHashes: [first, second]),
        const QuestionProposalDraft(stem: '求极限'),
      ],
    );
    final message = (await h.service.reply(text: '整理题目')).assistantMessage;
    final id = message.conversationId;
    Future<List<PendingQuestionProposal>> pending() async =>
        DiscussionService.pendingQuestionProposals(await h.service.history(id));
    final cards = await pending();
    await h.service.removeQuestionProposalImage(
      conversationId: id,
      proposal: cards.first,
      imageHash: first,
    );
    await h.service.renameQuestionProposalStem(
      conversationId: id,
      proposal: cards.last,
      newStem: '求极限',
      title: '函数极限',
    );
    for (final stale in cards) {
      await expectLater(
        h.service.acceptQuestionProposal(conversationId: id, proposal: stale),
        throwsA(isA<UserFailure>()),
      );
      await expectLater(
        h.service.appendQuestionProposal(
          conversationId: id,
          proposal: stale,
          questionId: original,
        ),
        throwsA(isA<UserFailure>()),
      );
      await expectLater(
        h.service.deferQuestionProposal(conversationId: id, proposal: stale),
        throwsA(isA<UserFailure>()),
      );
    }
    await expectLater(
      h.service.removeQuestionProposalImage(
        conversationId: id,
        proposal: cards.first,
        imageHash: second,
      ),
      throwsA(isA<UserFailure>()),
    );
    expect(await h.attempts.openFor(original), isNull);
    expect(await h.questions.list(), hasLength(1));
    expect(await h.receipts.active(), isEmpty);
    final latest = await pending();
    expect(latest, hasLength(2));
    expect(latest.first.draft.imageHashes, [second]);
    expect(latest.last.draft.title, '函数极限');
    for (final card in latest) {
      await h.service.acceptQuestionProposal(
        conversationId: id,
        proposal: card,
      );
    }
    expect(await pending(), isEmpty);
    expect(await h.questions.list(), hasLength(3));
  });

  test('题目提案追加到已有题目只新增作答，原题不变，撤销后提案重新等待确认', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.db.close);
    final original = await h.questions.create(
      stem: '原题',
      referenceSolution: '原解法',
    );
    final drafted = await h.questions.create(stem: '有草稿的题');
    final draft = await h.attempts.ensureOpen(drafted, draftText: '写了一半');
    h.ai.reply = BuddyReply(
      text: '识别出两道题',
      questionProposals: const [
        QuestionProposalDraft(stem: '同一道题的另一种写法', referenceSolution: '新解法'),
        QuestionProposalDraft(stem: '另一道题'),
      ],
    );
    final result = await h.service.reply(text: '整理题目');
    final message = result.assistantMessage;
    final id = message.conversationId;
    Future<List<String>> pending() async => [
      for (final item in DiscussionService.pendingQuestionProposals(
        await h.service.history(id),
      ))
        item.proposalId,
    ];

    final proposals = DiscussionService.pendingQuestionProposals([message]);
    await expectLater(
      h.service.appendQuestionProposal(
        conversationId: id,
        proposal: proposals.first,
        questionId: 'missing',
      ),
      throwsA(isA<UserFailure>()),
    );

    final appended = await h.service.appendQuestionProposal(
      conversationId: id,
      proposal: proposals.first,
      questionId: original,
    );
    expect(appended, original);
    final question = (await h.questions.byId(original))!;
    expect((question.stem, question.referenceSolution), ('原题', '原解法'));
    expect(await h.attempts.openFor(original), isNotNull, reason: '追加会建立一条草稿');
    expect(await pending(), ['q2']);
    await expectLater(
      h.service.acceptQuestionProposal(
        conversationId: id,
        proposal: proposals.first,
      ),
      throwsA(isA<UserFailure>()),
    );

    // 原题已有草稿时沿用那一条，不另建；撤销也不删它。
    await h.service.appendQuestionProposal(
      conversationId: id,
      proposal: proposals.last,
      questionId: drafted,
    );
    expect((await h.attempts.openFor(drafted))!.id, draft.id);
    expect(await pending(), isEmpty);

    final receipts = (await h.conversations.messageById(message.id))!
        .payload!
        .operations;
    expect(receipts.map((item) => item.text), ['追加到已有题目：原题', '追加到已有题目：有草稿的题']);
    await h.undo.undoReceipt(receipts.last.receiptId);
    expect((await h.attempts.openFor(drafted))!.id, draft.id);
    await h.undo.undoReceipt(receipts.first.receiptId);
    expect(await h.attempts.openFor(original), isNull);
    expect((await h.questions.byId(original))!.stem, '原题');
    expect(await pending(), ['q1', 'q2']);
  });

  for (final scenario in ['正常恢复', '后续作答', '后续编辑']) {
    test('提交作答与调度、标签整组撤销：$scenario', () async {
      final h = _Harness();
      await h.open();
      addTearDown(h.db.close);
      final learning = h.learning;
      final qid = await h.questions.create(stem: '例题');
      await h.questions.setTags(qid, ['原标签']);
      final draft = await h.attempts.ensureOpen(
        qid,
        draftText: '草稿',
        approach: '草稿思路',
      );
      final result = await learning.submit(
        attemptId: draft.id,
        answerText: '答案',
        approach: '提交思路',
        isCorrect: false,
        tagNames: ['新标签'],
      );
      final rid = result.receiptId!;
      expect((await h.attempts.byId(draft.id))!.submitted, isTrue);
      switch (scenario) {
        case '后续作答':
          await h.attempts.ensureOpen(qid);
        case '后续编辑':
          await h.attempts.markUsedHint(draft.id);
      }
      if (scenario == '正常恢复') {
        await h.undo.undoReceipt(rid);
        final restored = (await h.attempts.openFor(qid))!;
        // 撤销回执保存的是整行前像：作答的正文、思路与提交字段一起回到提交前，
        // 不再只还原题目字段而留下已提交的作答（01 §6.1）。
        expect(restored.id, draft.id);
        expect(restored.answerText, '草稿');
        expect(restored.approach, '草稿思路');
        expect(restored.isCorrect, isNull);
        expect(restored.submittedAt, isNull);
        expect((await h.questions.byId(qid))!.nextReviewAt, isNull);
        expect((await h.questions.tagsFor(qid)).single, '原标签');
        expect((await h.receipts.byId(rid))!.reverted, isTrue);
      } else {
        await expectLater(h.undo.undoReceipt(rid), throwsA(isA<UserFailure>()));
        expect((await h.receipts.byId(rid))!.reverted, isFalse);
        expect((await h.attempts.byId(draft.id))!.submitted, isTrue);
        expect((await h.questions.tagsFor(qid)).single, '新标签');
        expect((await h.questions.byId(qid))!.nextReviewAt, isNotNull);
      }
    });
  }

  test('恢复期间结束的模型请求不会写入新库', () async {
    final h = _Harness(reply: const BuddyReply(text: '延迟回答'));
    await h.open();
    addTearDown(h.db.close);
    final id = await h.service.createConversation();
    h.ai.entered = Completer<void>();
    h.ai.resume = Completer<void>();

    final pending = h.service.reply(conversationId: id, text: '问题');
    await h.ai.entered!.future;
    h.epoch++;
    h.ai.resume!.complete();

    await expectLater(pending, throwsA(isA<UserFailure>()));
    final messages = await h.conversations.recent(id);
    expect(messages, hasLength(1));
    expect(messages.single.role, MessageRole.user);
  });

  test('V1：仅凭文字开始无归属求助，能从记录重新打开', () async {
    final h = _Harness(reply: const BuddyReply(text: '先看独立性的定义'));
    await h.open();
    addTearDown(h.db.close);

    final result = await h.service.reply(text: '为什么这里需要独立性？');
    final id = result.userMessage.conversationId;

    expect(h.ai.calls, 1);
    expect(result.fromModel, isTrue);
    expect(result.reply, '先看独立性的定义');

    final record = await h.service.byId(id);
    expect(record, isNotNull);
    expect(record!.goalId, isNull);
    expect(record.displayTitle, '为什么这里需要独立性？');

    final messages = await h.service.history(id);
    expect(messages, hasLength(2));
    expect(messages.first.role, MessageRole.user);
    expect(messages.last.role, MessageRole.assistant);
    expect(messages.last.content, '先看独立性的定义');

    // 讨论不再“结束”，每条记录都留在记录列表里。
    final records = await h.service.records();
    expect(records.single.id, id);

    final reopened = await h.service.history(id);
    expect(reopened, hasLength(2));

    // 从记录重新打开后继续说，还是同一条讨论。
    final again = await h.service.reply(conversationId: id, text: '那什么时候不用？');
    expect(again.userMessage.conversationId, id);
    expect(await h.service.history(id), hasLength(4));

    expect(await h.tasks.items(), isEmpty);
  });

  test('回答边生成边回调正文，用户消息先出现，最后仍保存整条回答', () async {
    final h = _Harness(reply: const BuddyReply(text: '先看定义，再回到这一步。'));
    await h.open();
    addTearDown(h.db.close);
    h.ai.streamChunks = const ['先看定义，', '再回到这一步。'];

    final partials = <String>[];
    ChatMessage? shown;
    final result = await h.service.reply(
      text: '为什么这里需要独立性？',
      onUserMessage: (message) => shown = message,
      onPartial: partials.add,
    );

    expect(shown, isNotNull);
    expect(shown!.role, MessageRole.user);
    expect(shown!.content, '为什么这里需要独立性？');
    expect(partials, ['先看定义，', '先看定义，再回到这一步。']);
    expect(result.reply, '先看定义，再回到这一步。');

    final messages = await h.service.history(result.userMessage.conversationId);
    expect(messages.map((message) => message.content), [
      '为什么这里需要独立性？',
      '先看定义，再回到这一步。',
    ]);
  });

  test('停止生成时保留已经显示的部分，不写记忆和建议', () async {
    final h = _Harness(reply: const BuddyReply(text: '先看定义', stopped: true));
    await h.open();
    addTearDown(h.db.close);
    h.ai.streamChunks = const ['先看定义'];

    final partials = <String>[];
    final result = await h.service.reply(
      text: '为什么这里需要独立性？',
      onPartial: partials.add,
    );

    expect(result.stopped, isTrue);
    expect(result.reply, '先看定义');
    expect(result.fromModel, isTrue);
    expect(result.notices, [Notice.userStopped]);
    expect(partials, ['先看定义']);
    expect(await h.tasks.items(), isEmpty);

    final messages = await h.service.history(result.userMessage.conversationId);
    expect(messages.last.content, '先看定义');
    expect(messages.last.payload?.stopped, isTrue);
  });

  test('还没有正文就停止时记录一句已停止生成', () async {
    final h = _Harness(reply: const BuddyReply(text: '', stopped: true));
    await h.open();
    addTearDown(h.db.close);

    final result = await h.service.reply(text: '停一下');
    expect(result.stopped, isTrue);
    expect(result.fromModel, isFalse);
    expect(result.reply, '已停止生成。');
    expect(result.notices, [Notice.userStopped]);

    final messages = await h.service.history(result.userMessage.conversationId);
    expect(messages.last.content, '已停止生成。');
    expect(messages.last.payload?.stopped, isTrue);
  });

  test('流中断保存部分回答，重试复用原问题与原图', () async {
    const memory = MemoryDraft(
      isPinned: true,
      content: '用户希望先看定义',
      source: MemorySource.user,
    );
    final h = _Harness(
      config: const LlmConfig(apiKey: 'test'),
      reply: const BuddyReply(
        text: '先看定义',
        interrupted: true,
        interruptedReason: '网络不可用',
        memories: [memory],
      ),
    );
    await h.open();
    addTearDown(h.db.close);
    h.ai.streamChunks = const ['先看定义'];
    const imageBytes = [7, 8, 9];
    final image = File('${h.rig.filesDir}/question_images/test.jpg');
    await image.parent.create(recursive: true);
    await image.writeAsBytes(imageBytes);

    final partials = <String>[];
    final result = await h.service.reply(
      text: '为什么这里需要独立性？',
      imagePaths: ['test.jpg'],
      onPartial: partials.add,
    );

    expect(result.interrupted, isTrue);
    expect(result.fromModel, isTrue);
    expect(result.reply, '先看定义');
    expect(result.notices, [Notice.generationInterrupted]);
    expect(result.outcome.detail, '网络不可用');
    expect(partials, ['先看定义']);

    final messages = await h.service.history(result.userMessage.conversationId);
    expect(messages.last.content, '先看定义');
    expect(messages.last.payload?.fromModel, isTrue);
    expect(messages.last.payload?.interrupted, isTrue);
    expect(messages.last.payload?.modelFailed, isFalse);
    expect(await h.memories.list(), isEmpty);
    expect(h.ai.images.single.bytes, imageBytes);
    await image.delete();

    // 中断之后仍然可以补一条完整回答，用户消息不重复。
    h.ai.reply = const BuddyReply(text: '完整回答', memories: [memory]);
    final retried = await h.service.reply(
      conversationId: result.userMessage.conversationId,
      repeatLast: true,
    );
    expect(retried.fromModel, isTrue);
    expect(retried.reply, '完整回答');
    expect(retried.userMessage.id, result.userMessage.id);
    expect(retried.userMessage.imageHashes, [AssetStore.hashBytes(imageBytes)]);
    expect(h.ai.lastText, '为什么这里需要独立性？');
    expect(h.ai.images.single.bytes, imageBytes);
    final afterRetry = await h.service.history(
      result.userMessage.conversationId,
    );
    expect(afterRetry, hasLength(3));
    expect(afterRetry[1].interrupted, isTrue);
    expect(afterRetry.last.content, '完整回答');
    expect(await h.memories.list(), isEmpty);
    final retryItems = await h.service.memoryItemsFromMessages(afterRetry);
    expect(retryItems.single.pending, isTrue);
    expect(retryItems.single.draft.content, memory.content);
  });

  test('中断之后重试接续上一轮读到的材料页，并读取当前原文', () async {
    final h = _Harness(config: const LlmConfig(apiKey: 'test'));
    await h.open();
    addTearDown(h.db.close);
    final goal = await h.tasks.createGoal(title: '概率');
    final material = await h.materials.create(title: '概率讲义', goalId: goal);
    for (var pageNo = 1; pageNo <= 3; pageNo++) {
      await h.materials.addPage(
        materialId: material,
        pageNo: pageNo,
        content: '第 $pageNo 页原文',
      );
    }
    h.ai.reply = BuddyReply(
      text: '先看第二页的原文',
      interrupted: true,
      interruptedReason: '网络不可用',
      providedSources: [
        CitationSource(materialId: material, pageNo: 2, content: '第 2 页原文'),
      ],
    );

    final first = await h.service.reply(
      text: '条件概率怎么理解？',
      goalId: goal,
      materialId: material,
      pageNo: 1,
    );
    final id = first.userMessage.conversationId;
    final saved = (await h.service.history(id)).last;
    expect(saved.payload?.usedPages.map((page) => page.pageKey), [
      (material, 2),
    ]);

    // 重试之前更正这一页：接续读到的必须是当前保存的原文。
    final corrected = (await h.materials.page(material, 2))!;
    await h.materials.correctPage(pageId: corrected.id, content: '第二页更正之后的内容');
    h.ai.reply = const BuddyReply(text: '完整回答');

    final retried = await h.service.reply(conversationId: id, repeatLast: true);
    expect(retried.reply, '完整回答');
    final reused = h.ai.lastContext!.materialHits
        .where((hit) => hit.materialId == material && hit.pageNo == 2)
        .single;
    expect(reused.content, '第二页更正之后的内容');
  });

  test('记录换了目标之后不接续原目标下的材料页', () async {
    final h = _Harness(config: const LlmConfig(apiKey: 'test'));
    await h.open();
    addTearDown(h.db.close);
    final goal = await h.tasks.createGoal(title: '概率');
    final material = await h.materials.create(title: '概率讲义', goalId: goal);
    await h.materials.addPage(
      materialId: material,
      pageNo: 2,
      content: '第 2 页原文',
    );
    h.ai.reply = BuddyReply(
      text: '先看第二页的原文',
      interrupted: true,
      interruptedReason: '网络不可用',
      providedSources: [
        CitationSource(materialId: material, pageNo: 2, content: '第 2 页原文'),
      ],
    );
    final first = await h.service.reply(text: '条件概率怎么理解？', goalId: goal);
    final id = first.userMessage.conversationId;

    final other = await h.tasks.createGoal(title: '矩阵');
    await h.service.setGoal(id, other);
    h.ai.reply = const BuddyReply(text: '完整回答');

    await h.service.reply(conversationId: id, repeatLast: true);
    expect(
      h.ai.lastContext!.materialHits.where(
        (hit) => hit.materialId == material && hit.pageNo == 2,
      ),
      isEmpty,
    );
  });

  test('长讨论只读到字数预算为止，原问题仍在历史里', () async {
    final h = _Harness(reply: const BuddyReply(text: '先看定义'));
    await h.open();
    addTearDown(h.db.close);

    final result = await h.service.reply(text: '原问题');
    final id = result.userMessage.conversationId;
    for (var index = 0; index < 80; index++) {
      await h.conversations.append(
        id,
        role: MessageRole.assistant,
        content: '第 $index 条 ${'资料' * 130}',
      );
    }

    final history = await h.service.history(id);
    expect(history.length, lessThan(83));
    expect(history.first.content, '原问题');
    expect(history.last.content, contains('第 79 条'));

    // 继续讨论时读到的历史同样停在预算内，不再把整条讨论读回。
    h.ai.reply = const BuddyReply(text: '接着讲');
    await h.service.reply(conversationId: id, text: '继续');
    expect(h.ai.lastHistory.length, lessThan(83));
    expect(h.ai.lastHistory.first.content, '原问题');
  });

  test('重答的最后一条用户消息不在预算内时仍能取到', () async {
    final h = _Harness(
      reply: const BuddyReply(text: '第一次回答'),
      config: const LlmConfig(apiKey: 'test'),
    );
    await h.open();
    addTearDown(h.db.close);

    final first = await h.service.reply(text: '第一个问题');
    final id = first.userMessage.conversationId;
    await h.conversations.append(
      id,
      role: MessageRole.assistant,
      content: '很长的一段回答：${'内容' * 6500}',
    );

    final retried = await h.service.reply(conversationId: id, repeatLast: true);

    expect(h.ai.calls, 2);
    expect(retried.userMessage.content, '第一个问题');
    expect(h.ai.lastText, '第一个问题');
    expect(h.ai.lastHistory, isEmpty);
  });

  test('模型失败降级时记录失败标记，供界面给出重试入口', () async {
    final h = _Harness(error: const LlmException(LlmFailure.offline, '断网'));
    await h.open();
    addTearDown(h.db.close);

    final result = await h.service.reply(text: '为什么这里需要独立性？');
    expect(result.fromModel, isFalse);
    expect(result.modelFailed, isTrue);
    expect(result.notices, [Notice.modelCallFailed]);

    final messages = await h.service.history(result.userMessage.conversationId);
    expect(messages.last.payload?.fromModel, isFalse);
    expect(messages.last.payload?.modelFailed, isTrue);
  });

  test('模型失败说明随回答保存，技术细节只写进诊断', () async {
    final recorded = <(Object, String)>[];
    final h = _Harness(
      error: const LlmException(LlmFailure.auth, '401 invalid key sk-secret'),
      recordFailure: (error, stack, {required kind}) =>
          recorded.add((error, kind)),
    );
    await h.open();
    addTearDown(h.db.close);

    final result = await h.service.reply(text: '为什么这里需要独立性？');
    final messages = await h.service.history(result.userMessage.conversationId);

    // 重新打开讨论时，失败类型与提示状态仍挂在这一次回答上；技术细节不进库。
    expect(messages.last.payload?.failureName, 'auth');
    expect(messages.last.payload?.notices, [Notice.modelCallFailed]);
    expect(messages.last.payload?.encode(), isNot(contains('sk-secret')));
    expect(recorded, hasLength(1));
    expect(recorded.single.$2, 'model_call');
    expect((recorded.single.$1 as LlmException).detail, contains('sk-secret'));
  });

  test('额度用完的原因随回答保存，重新打开时仍能区分购买与等待', () async {
    final h = _Harness(
      error: const LlmException(
        LlmFailure.quotaExhausted,
        'available points are not enough for this request',
        quotaReason: QuotaExhaustedReason.points,
      ),
    );
    await h.open();
    addTearDown(h.db.close);

    final result = await h.service.reply(text: '为什么这里需要独立性？');
    final messages = await h.service.history(result.userMessage.conversationId);

    expect(messages.last.payload?.failureName, 'quotaExhausted');
    expect(messages.last.payload?.quotaReason, 'points');
    expect(result.outcome.quotaReason, QuotaExhaustedReason.points);
  });

  test('V1：仅凭图片开始求助，原图按哈希与记录一起保存', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_image_');
    addTearDown(() => dir.delete(recursive: true));
    final image = File('${dir.path}/photo.jpg');
    await image.writeAsBytes([1, 2, 3, 4, 5]);
    final hash = AssetStore.hashBytes(await image.readAsBytes());

    final h = _Harness(
      reply: BuddyReply(
        text: '这道题要先列出已知条件',
        questionProposals: [
          QuestionProposalDraft(stem: '指定题图题目', imageHashes: [hash]),
          const QuestionProposalDraft(stem: '未指定题图题目'),
        ],
      ),
      config: const LlmConfig(apiKey: 'test', allowImages: true),
    );
    await h.open();
    addTearDown(h.db.close);

    final result = await h.service.reply(imagePaths: [image.path]);
    final id = result.userMessage.conversationId;

    expect(h.ai.calls, 1);
    expect(h.ai.images, hasLength(1));
    expect(result.userMessage.content, isEmpty);
    expect(result.userMessage.imageHashes, [hash]);

    final record = await h.service.byId(id);
    expect(record, isNotNull);
    expect(record!.displayTitle, isNotEmpty);

    final messages = await h.service.history(id);
    expect(messages.first.hasImages, isTrue);
    final pending = DiscussionService.pendingQuestionProposals(messages);
    expect(pending, hasLength(2));
    expect(pending.first.draft.imageHashes, [hash]);
    expect(pending.last.draft.imageHashes, isEmpty);
  });

  test('V1：模型未开启图片输入时先存图，不调用模型', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_image2_');
    addTearDown(() => dir.delete(recursive: true));
    final image = File('${dir.path}/photo.jpg');
    await image.writeAsBytes([1, 2, 3]);

    final h = _Harness(
      config: const LlmConfig(apiKey: 'test', allowImages: false),
    );
    await h.open();
    addTearDown(h.db.close);

    final result = await h.service.reply(imagePaths: [image.path]);
    expect(h.ai.calls, 0);
    expect(result.outcome.omittedImages, [
      AttachmentOmissionReason.uploadDisabled,
    ]);
    expect(result.notices, contains(Notice.imagesUnavailable));
    expect(result.reply, contains('图片已保存在本次讨论中'));
    expect(
      (await h.service.history(result.userMessage.conversationId))
          .first
          .imageHashes,
      [AssetStore.hashBytes(await image.readAsBytes())],
    );
  });

  test('V1：模型不可用时按调用失败说明，记录照常保存', () async {
    final h = _Harness(
      error: const LlmException(LlmFailure.notConfigured, '还没有登录知新服务'),
    );
    await h.open();
    addTearDown(h.db.close);

    final result = await h.service.reply(text: '独立性是什么意思');
    expect(result.fromModel, isFalse);
    // 没有配置模型与调用失败走同一条路径：这次没有正文，界面给失败说明与
    // 登录、重试入口。
    expect(result.modelFailed, isTrue);
    expect(result.notices, [Notice.modelCallFailed]);
    expect(result.reply, isEmpty);
    expect(
      await h.service.history(result.userMessage.conversationId),
      hasLength(2),
    );
    expect(await h.tasks.items(), isEmpty);
  });

  test('V1：配置模型之后可以重新回答同一个问题', () async {
    final h = _Harness(
      error: const LlmException(LlmFailure.notConfigured, '还没有登录知新服务'),
    );
    await h.open();
    addTearDown(h.db.close);

    final first = await h.service.reply(text: '为什么这里需要独立性？');
    final id = first.userMessage.conversationId;
    expect(first.fromModel, isFalse);
    // 失败的那一轮不写正文，恢复入口由结构化状态决定。
    expect(first.reply, isEmpty);
    expect(first.notices, contains(Notice.modelCallFailed));

    h.ai
      ..error = null
      ..configValue = const LlmConfig(apiKey: 'test')
      ..reply = const BuddyReply(text: '独立性指两个事件同时发生的概率等于各自概率的乘积。');
    final retried = await h.service.reply(conversationId: id, repeatLast: true);

    expect(retried.fromModel, isTrue);
    expect(retried.reply, contains('独立性'));
    // 不重复写用户消息，新回答追加在后面。
    expect(retried.userMessage.id, first.userMessage.id);
    expect(h.ai.lastText, '为什么这里需要独立性？');
    final messages = await h.service.history(id);
    expect(messages, hasLength(3));
    expect(
      messages.where((message) => message.role == MessageRole.user),
      hasLength(1),
    );
    expect(messages.last.content, contains('独立性'));
    expect(messages.last.payload?.fromModel, isTrue);
  });

  test('没有配置模型时不重新回答，也不写空消息', () async {
    final h = _Harness(
      error: const LlmException(LlmFailure.notConfigured, '还没有登录知新服务'),
    );
    await h.open();
    addTearDown(h.db.close);

    final first = await h.service.reply(text: '为什么这里需要独立性？');
    final id = first.userMessage.conversationId;

    await expectLater(
      h.service.reply(conversationId: id, repeatLast: true),
      throwsA(isA<LlmException>()),
    );
    expect(await h.service.history(id), hasLength(2));
  });

  test('重答只读取一次模型配置', () async {
    final h = _Harness(
      error: const LlmException(LlmFailure.notConfigured, '还没有登录知新服务'),
    );
    await h.open();
    addTearDown(h.db.close);

    final first = await h.service.reply(text: '为什么这里需要独立性？');
    h.ai
      ..error = null
      ..configValue = const LlmConfig(apiKey: 'test');
    final before = h.ai.configCalls;
    final retried = await h.service.reply(
      conversationId: first.userMessage.conversationId,
      repeatLast: true,
    );

    // 重答先读一次配置判断能不能回答，调用模型时复用这一份，不再读第二次。
    expect(retried.fromModel, isTrue);
    expect(h.ai.configCalls - before, 1);
  });

  test('V1：达到长度上限时保留正文并提示被截断', () async {
    final h = _Harness(
      reply: const BuddyReply(text: '先看定义，再回到这一步。', truncated: true),
    );
    await h.open();
    addTearDown(h.db.close);

    final result = await h.service.reply(text: '独立性是什么意思');
    expect(result.fromModel, isTrue);
    expect(result.stopped, isFalse);
    expect(result.reply, '先看定义，再回到这一步。');
    expect(result.notices, [Notice.answerTruncated]);

    final messages = await h.service.history(result.userMessage.conversationId);
    expect(messages.last.content, '先看定义，再回到这一步。');
    expect(messages.last.payload?.fromModel, isTrue);
  });

  test('V1：普通求助不写待办，模型带回的下一步建议也不再写入消息', () async {
    final h = _Harness(reply: const BuddyReply(text: '可以先把这一问做完'));
    await h.open();
    addTearDown(h.db.close);

    final goalId = await h.tasks.createGoal(title: '概率论期末');
    final itemId = await h.tasks.createItem(
      title: '第三章作业',
      startAt: DateTime(2026, 11, 7, 22),
    );
    final result = await h.service.reply(text: '这里为什么要用期望？');

    final goal = await h.tasks.goalById(goalId);
    expect(goal!.active, isTrue);
    final items = await h.tasks.items();
    expect(items, hasLength(1));
    expect(items.single.id, itemId);
    expect(items.single.status, PlanItemStatus.todo);

    // AI 工具删除之后不再写新的下一步建议：模型即使带回建议也不落库，
    // 更不会生成待办，消息载荷里连 next_steps 键都不再出现。
    final messages = await h.service.history(result.userMessage.conversationId);
    expect(messages.last.payload?.encode(), isNot(contains('next_steps')));
    expect(await h.tasks.items(), hasLength(1));
    expect(await h.service.changesFromMessages(messages), isEmpty);
  });

  test('引用只核对本轮带入的材料，不拿库里的其他页顶替', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.db.close);
    final currentMaterial = await h.materials.create(title: '本轮材料');
    await h.materials.addPage(
      materialId: currentMaterial,
      pageNo: 1,
      content: '条件概率的定义。',
    );
    await h.materials.addPage(
      materialId: currentMaterial,
      pageNo: 2,
      content: '留给下一次讨论的定理。',
    );
    final otherMaterial = await h.materials.create(title: '没有带入的材料');
    await h.materials.addPage(
      materialId: otherMaterial,
      pageNo: 2,
      content: '这一段也很像。',
    );
    h.ai.reply = BuddyReply(
      text: '依据见材料。',
      citations: [
        CitationDraft(
          materialId: currentMaterial,
          pageNo: 1,
          quote: '条件概率的定义。',
        ),
        CitationDraft(
          materialId: currentMaterial,
          pageNo: 2,
          quote: '留给下一次讨论的定理。',
        ),
        CitationDraft(materialId: otherMaterial, pageNo: 2, quote: '这一段也很像。'),
      ],
    );

    final result = await h.service.reply(
      text: '解释条件概率',
      materialId: currentMaterial,
      pageNo: 1,
    );
    expect(result.citations, hasLength(1));
    expect(result.citations.single.materialId, currentMaterial);
    expect(result.citations.single.verified, isTrue);
  });

  test('引用只认本轮工具真正提供的原文与当前版本', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.db.close);
    final material = await h.materials.create(title: '补搜材料');
    await h.materials.addPage(
      materialId: material,
      pageNo: 2,
      content: '补搜到的原文：P(AB)=P(A)P(B)。',
    );
    await h.materials.addPage(
      materialId: material,
      pageNo: 3,
      content: '这一页在本轮补读之后又被更正。',
    );
    // 模拟补搜工具返回的两页：第二页与当前原文一致，第三页提供的是更正前的说法。
    h.ai.reply = BuddyReply(
      text: '依据补搜到的两页回答。',
      citations: [
        CitationDraft(materialId: material, pageNo: 2, quote: 'P(AB)=P(A)P(B)'),
        CitationDraft(
          materialId: material,
          pageNo: 3,
          quote: '这一页在本轮补读之后又被更正。',
        ),
      ],
      providedSources: [
        CitationSource(
          materialId: material,
          pageNo: 2,
          content: '补搜到的原文：P(AB)=P(A)P(B)。',
          sourceVersion: 'v2',
        ),
        CitationSource(
          materialId: material,
          pageNo: 3,
          content: '更正前的旧说法。',
          sourceVersion: 'v3-old',
        ),
      ],
    );

    final result = await h.service.reply(text: '独立性怎么判断');
    expect(result.citations, hasLength(1));
    expect(result.citations.single.pageNo, 2);
    expect(result.citations.single.verified, isTrue);
  });

  test('界面传入的图片文件名按内容哈希入库，换机恢复后仍能显示原图', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.db.close);
    final bytes = [7, 8, 9];
    final file = File('${h.rig.filesDir}/question_images/m-2.jpg');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
    final hash = AssetStore.hashBytes(bytes);

    final result = await h.service.reply(
      text: '这题怎么做',
      imagePaths: ['m-2.jpg'],
    );

    expect(result.userMessage.imageHashes, [hash]);
    expect(await h.rig.assets.verify(h.rig.raw, hash), isTrue);
    expect(File(h.rig.cache.pathFor(hash)).existsSync(), isTrue);
  });

  test('文字追问仍带上一条消息的原图，而不是只发占位符', () async {
    final h = _Harness(
      config: const LlmConfig(
        endpoint: 'https://example.com/v1/responses',
        model: 'test-model',
        apiKey: 'test-key',
      ),
    );
    await h.open();
    addTearDown(h.db.close);
    final image = File('${h.rig.filesDir}/question_images/m-1.jpg');
    await image.parent.create(recursive: true);
    await image.writeAsBytes([1, 2, 3]);

    final first = await h.service.reply(text: '这题怎么做', imagePaths: ['m-1.jpg']);
    expect(h.ai.images, hasLength(1));

    await h.service.reply(
      conversationId: first.assistantMessage.conversationId,
      text: '我还卡在这一步',
    );
    expect(h.ai.lastText, '我还卡在这一步');
    expect(h.ai.images, hasLength(1));
  });

  test('模型推断的记忆先出卡片，用户记下后才写入', () async {
    final h = _Harness(
      reply: const BuddyReply(
        text: '先看定义',
        memories: [
          MemoryDraft(content: '放缩方向不确定', source: MemorySource.inferred),
        ],
      ),
    );
    await h.open();
    addTearDown(h.db.close);

    final result = await h.service.reply(text: '继续讲放缩');
    final conversationId = result.userMessage.conversationId;
    expect(
      await h.memories.activeForContext(now: DateTime(2026, 11, 6, 20, 30)),
      isEmpty,
    );
    var items = await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    );
    expect(items, hasLength(1));
    expect(items.single.pending, isTrue);
    expect(items.single.draft.source, MemorySource.inferred);

    // 确认之后，模型推断的记忆按情景标签写进库，卡片改为已记下并可撤销。
    final accepted = await h.service.acceptMemoryItem(
      conversationId: conversationId,
      messageId: items.single.messageId!,
      proposal: items.single.draft,
    );
    expect(accepted.applied, isTrue);
    final saved = (await h.memories.list()).single;
    expect(saved.content, '放缩方向不确定');
    expect(
      saved.link,
      ZhixinLink.conversation(
        conversationId,
        messageId: result.assistantMessage.id,
      ),
    );

    items = await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    );
    expect(items.single.applied, isTrue);
    expect(items.single.receiptId, isNotNull);

    await h.undo.undoReceipt(items.single.receiptId!);
    expect(await h.memories.list(), isEmpty);
    items = await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    );
    expect(items, hasLength(1));
    expect(items.single.receiptState, ReceiptState.reverted);
    expect(items.single.canUndo, isFalse);
  });

  test('超过写入长度的记忆保留卡片，确认时说明未保存', () async {
    final h = _Harness(
      reply: BuddyReply(
        text: '记住了',
        memories: [
          MemoryDraft(
            isPinned: true,
            content: '长' * (memoryContentLimit + 1),
            source: MemorySource.user,
          ),
        ],
      ),
    );
    await h.open();
    addTearDown(h.db.close);

    final result = await h.service.reply(text: '记一下');
    final conversationId = result.userMessage.conversationId;
    // 超过 2000 字：没有写入，结果里带上跳过原因，不再只说“已经存在”。
    expect(result.skipped, hasLength(1));
    expect(result.skipped.single.reason, MemorySkipReason.tooLong);
    expect(result.skipped.single.message, contains('2000'));
    expect(await h.memories.list(), isEmpty);
    final items = await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    );
    expect(items, hasLength(1), reason: '卡片保留');
    expect(items.single.pending, isTrue);

    final accepted = await h.service.acceptMemoryItem(
      conversationId: conversationId,
      messageId: items.single.messageId!,
      proposal: items.single.draft,
    );
    expect(accepted.applied, isFalse);
    expect(accepted.notice, contains('未保存'));
    expect(accepted.skip?.reason, MemorySkipReason.tooLong);
    // 卡片没有收起，用户可以改写内容或再点一次。
    final after = await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    );
    expect(after, hasLength(1));
    expect(after.single.pending, isTrue);
    expect(await h.memories.list(), isEmpty);
  });

  test('即使草案带 source=user 也不自动落库，全部写入需用户确认', () async {
    final h = _Harness(
      reply: const BuddyReply(
        text: '我整理成记忆建议了',
        memories: [
          MemoryDraft(
            isPinned: true,
            content: '喜欢先看例子',
            source: MemorySource.user,
          ),
        ],
      ),
    );
    await h.open();
    addTearDown(h.db.close);

    final result = await h.service.reply(text: '我喜欢先看例子');
    final conversationId = result.userMessage.conversationId;
    expect(await h.memories.list(), isEmpty);

    var items = await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    );
    expect(items.single.pending, isTrue);

    final accepted = await h.service.acceptMemoryItem(
      conversationId: conversationId,
      messageId: items.single.messageId!,
      proposal: items.single.draft,
    );
    expect(accepted.applied, isTrue);
    final written = await h.memories.activeForContext(
      now: DateTime(2026, 11, 6, 20, 30),
    );
    expect(written.single.content, '喜欢先看例子');
    expect(written.single.isPinned, isTrue);
    expect(written.single.link?.kind, ZhixinLinkKind.conversation);

    items = await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    );
    expect(items.single.applied, isTrue);
    expect(items.single.receiptId, isNotNull);

    await h.undo.undoReceipt(items.single.receiptId!);
    expect(await h.memories.list(), isEmpty);
    final after = await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    );
    expect(after, hasLength(1));
    expect(after.single.receiptState, ReceiptState.reverted);
    expect(after.single.canUndo, isFalse);
  });

  test('待确认新增记忆命中相似旧条目时可合并更新并撤销', () async {
    final h = _Harness(
      reply: const BuddyReply(
        text: '建议记下',
        memories: [MemoryDraft(content: '本周晚上只有半小时')],
      ),
    );
    await h.open();
    addTearDown(h.db.close);
    final existingId = await h.memories.create(
      content: '本周晚上只有半小时，周末照旧',
      isPinned: true,
    );

    final result = await h.service.reply(text: '记住：本周晚上只有半小时');
    final conversationId = result.userMessage.conversationId;
    final items = await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    );
    expect(items.single.pending, isTrue);
    expect(items.single.similarMemories.map((m) => m.id), [existingId]);

    final merged = await h.service.acceptMemoryItem(
      conversationId: conversationId,
      messageId: items.single.messageId!,
      proposal: items.single.draft,
      edited: const MemoryDraft(content: '本周晚上只有半小时，周末多练题', isPinned: true),
      mergeTarget: items.single.similarMemories.single,
    );
    expect(merged.applied, isTrue);
    expect(await h.memories.list(), hasLength(1));
    expect((await h.memories.byId(existingId))!.content, '本周晚上只有半小时，周末多练题');
    expect((await h.memories.byId(existingId))!.isPinned, isTrue);
    expect((await h.memories.byId(existingId))!.link, isNull);

    await h.undo.undoReceipt(merged.change!.receiptId);
    expect((await h.memories.byId(existingId))!.content, '本周晚上只有半小时，周末照旧');
  });

  test('确认修改与撤销都保留第一次记忆建议的出处和当时的原话', () async {
    final h = _Harness(
      reply: const BuddyReply(
        text: '这是最初的回答。',
        memories: [MemoryDraft(content: '概率题先说明定义')],
      ),
    );
    await h.open();
    addTearDown(h.db.close);
    final first = await h.service.reply(text: '做概率题先提醒我看定义。');
    final original = ZhixinLink.conversation(
      first.assistantMessage.conversationId,
      messageId: first.assistantMessage.id,
    );
    final created = await h.service.acceptMemoryItem(
      conversationId: original.id,
      messageId: first.assistantMessage.id,
      proposal: first.assistantMessage.payload!.memoryItems.single,
    );
    final saved = (await h.memories.byId(created.change!.memoryId!))!;
    h.ai.reply = BuddyReply(
      text: '可以调整讲法。',
      memories: [
        MemoryDraft(
          action: MemoryCardAction.update,
          targetId: saved.id,
          content: '先画图',
          previous: MemoryDraftSnapshot.of(saved),
        ),
      ],
    );
    final second = await h.service.reply(text: '以后概率题先画图。');
    final edited = await h.service.acceptMemoryItem(
      conversationId: second.assistantMessage.conversationId,
      messageId: second.assistantMessage.id,
      proposal: second.assistantMessage.payload!.memoryItems.single,
      edited: const MemoryDraft(content: '条件概率题先画图'),
    );
    final changed = (await h.memories.byId(saved.id))!;
    expect(changed.content, '条件概率题先画图');
    expect(changed.link, original);
    final source = (await h.conversations.messageById(original.messageId!))!;
    expect(source.content, '这是最初的回答。');
    expect(source.payload!.memoryItems.single.content, saved.content);
    await h.undo.undoReceipt(edited.change!.receiptId);
    final restored = (await h.memories.byId(saved.id))!;
    expect(restored.content, saved.content);
    expect(restored.link, original);
  });

  test('合并前原记忆已有变化时保留最新记录和待确认建议，拒绝后不再写入', () async {
    final h = _Harness(
      reply: const BuddyReply(
        text: '建议记下',
        memories: [MemoryDraft(content: '考试期间先练选择题')],
      ),
    );
    await h.open();
    addTearDown(h.db.close);
    final id = await h.memories.create(content: '考试期间先练选择题，再做大题');
    final result = await h.service.reply(text: '考试期间先练选择题。');
    final conversationId = result.assistantMessage.conversationId;
    final item = (await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    )).single;
    final preview = item.similarMemories.single;
    await h.memories.updateContent(id, content: '考试期间先练选择题，时间充足时再做大题');
    await expectLater(
      h.service.acceptMemoryItem(
        conversationId: conversationId,
        messageId: item.messageId!,
        proposal: item.draft,
        edited: const MemoryDraft(content: '考试期间只练选择题'),
        mergeTarget: preview,
      ),
      throwsA(isA<UserFailure>()),
    );
    final current = (await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    )).single;
    expect(current.pending, isTrue);
    expect(current.receiptId, isNull);
    expect(current.similarMemories.single.content, '考试期间先练选择题，时间充足时再做大题');
    await h.service.dismissMemoryItem(
      conversationId: conversationId,
      messageId: item.messageId!,
      proposal: item.draft,
    );
    await expectLater(
      h.service.acceptMemoryItem(
        conversationId: conversationId,
        messageId: item.messageId!,
        proposal: item.draft,
      ),
      throwsA(isA<UserFailure>()),
    );
    expect((await h.memories.list()).single.content, '考试期间先练选择题，时间充足时再做大题');
  });

  test('核对时建议换成了同编号的另一项操作，旧卡片无法确认或拒绝', () async {
    final h = _Harness(
      reply: const BuddyReply(
        text: '建议记下',
        memories: [MemoryDraft(content: '上课前先预习')],
      ),
    );
    await h.open();
    addTearDown(h.db.close);
    final id = await h.memories.create(content: '上课前先预习');
    final existing = (await h.memories.byId(id))!;
    final message = (await h.service.reply(text: '更新偏好')).assistantMessage;
    final old = message.payload!.memoryItems.single;
    await h.conversations.updatePayload(
      message.id,
      (payload) => payload.copyWith(
        memoryItems: [
          MemoryDraft(
            id: old.id,
            action: MemoryCardAction.delete,
            targetId: id,
            content: existing.content,
            previous: MemoryDraftSnapshot.of(existing),
          ),
        ],
      ),
    );
    await expectLater(
      h.service.acceptMemoryItem(
        conversationId: message.conversationId,
        messageId: message.id,
        proposal: old,
      ),
      throwsA(isA<UserFailure>()),
    );
    await expectLater(
      h.service.dismissMemoryItem(
        conversationId: message.conversationId,
        messageId: message.id,
        proposal: old,
      ),
      throwsA(isA<UserFailure>()),
    );
    expect((await h.memories.list()).single.content, existing.content);
    expect(await h.receipts.active(), isEmpty);
    final current = (await h.conversations.messageById(message.id))!
        .payload!
        .memoryItems
        .single;
    expect(current.action, MemoryCardAction.delete);
    expect(current.status, MemoryCardStatus.pending);
  });

  test('待确认期间到期的新增、修改和删除建议均不写入或生成回执', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.db.close);
    final until = h.now.add(const Duration(minutes: 10));
    final id = await h.memories.create(content: '今天复习线性代数', validUntil: until);
    final existing = (await h.memories.byId(id))!;
    h.ai.reply = BuddyReply(
      text: '建议已列出。',
      memories: [
        MemoryDraft(content: '这次先看定义', validUntil: until),
        for (final action in [MemoryCardAction.update, MemoryCardAction.delete])
          MemoryDraft(
            action: action,
            targetId: id,
            content: '本周复习线性代数',
            previous: MemoryDraftSnapshot.of(existing),
          ),
      ],
    );
    final result = await h.service.reply(text: '核对一下最近的安排');
    final message = result.assistantMessage;
    h.now = until;
    expect(message.payload!.memoryItems, hasLength(3));
    await expectLater(
      h.service.acceptMemoryItem(
        conversationId: message.conversationId,
        messageId: message.id,
        proposal: message.payload!.memoryItems.first,
        edited: const MemoryDraft(content: '这次先看定义'),
      ),
      throwsA(isA<UserFailure>()),
      reason: '不能在编辑期间移除已经到期的原建议期限',
    );
    for (final draft in message.payload!.memoryItems) {
      final expired = await h.service.acceptMemoryItem(
        conversationId: message.conversationId,
        messageId: message.id,
        proposal: draft,
      );
      expect(expired.applied, isFalse);
      expect(expired.skip?.reason, MemorySkipReason.expired);
    }
    final saved = (await h.memories.list()).single;
    expect(saved.content, existing.content);
    expect(saved.validUntil, existing.validUntil);
    expect(await h.memories.activeForContext(now: until), isEmpty);
    final after = (await h.conversations.messageById(message.id))!;
    for (final draft in after.payload!.memoryItems) {
      expect(draft.receiptId, isNull);
      expect(draft.status, MemoryCardStatus.dismissed);
    }
  });

  test('记忆写入失败时回答照常保存，确认失败后卡片留作待确认', () async {
    final h = _Harness(
      reply: const BuddyReply(
        text: '记住了',
        memories: [
          MemoryDraft(
            isPinned: true,
            content: '喜欢先看例子',
            source: MemorySource.user,
          ),
        ],
      ),
    );
    await h.open();
    addTearDown(h.db.close);
    await h.db.execute('''
      CREATE TRIGGER fail_memory_insert BEFORE INSERT ON memory
      BEGIN
        SELECT RAISE(ABORT, '记忆写入失败');
      END;
    ''');

    final result = await h.service.reply(text: '我喜欢先看例子');
    final conversationId = result.userMessage.conversationId;
    expect(result.assistantMessage.content, '记住了');
    final messages = await h.service.history(conversationId);
    expect(messages, hasLength(2));
    expect(
      await h.memories.activeForContext(now: DateTime(2026, 11, 6, 20, 30)),
      isEmpty,
    );
    var items = await h.service.memoryItemsFromMessages(messages);
    expect(items.single.pending, isTrue);

    await expectLater(
      () => h.service.acceptMemoryItem(
        conversationId: conversationId,
        messageId: items.single.messageId!,
        proposal: items.single.draft,
      ),
      throwsA(anything),
    );
    items = await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    );
    expect(items.single.pending, isTrue);

    // 去掉故障后，用户可以在卡片上重试；这一次写入成功，卡片改为已记下。
    await h.db.execute('DROP TRIGGER fail_memory_insert');
    final retried = await h.service.acceptMemoryItem(
      conversationId: conversationId,
      messageId: items.single.messageId!,
      proposal: items.single.draft,
    );
    expect(retried.applied, isTrue);
    expect(
      await h.memories.activeForContext(now: DateTime(2026, 11, 6, 20, 30)),
      hasLength(1),
    );
    items = await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    );
    expect(items.single.applied, isTrue);
  });

  test('推断的记忆已经存在时给出提示并收起卡片', () async {
    final h = _Harness(
      reply: const BuddyReply(
        text: '这条已经记过',
        memories: [
          MemoryDraft(
            isPinned: true,
            content: '本周晚上只有半小时',
            source: MemorySource.inferred,
          ),
        ],
      ),
    );
    await h.open();
    addTearDown(h.db.close);
    await h.memories.create(
      id: 'memory-existing',
      isPinned: true,
      content: '本周晚上只有半小时',
    );

    final result = await h.service.reply(text: '这周晚上只有半小时');
    final conversationId = result.userMessage.conversationId;
    final item = (await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    )).single;

    final existing = await h.memories.activeForContext(
      now: DateTime(2026, 11, 6, 20, 30),
    );
    final accepted = await h.service.acceptMemoryItem(
      conversationId: conversationId,
      messageId: item.messageId!,
      proposal: item.draft,
    );
    expect(accepted.applied, isFalse);
    expect(accepted.notice, contains('已经存在'));
    expect(await h.memories.list(), hasLength(1), reason: '没有重复写入');
    expect(existing.single.content, '本周晚上只有半小时');
    expect(
      await h.service.memoryItemsFromMessages(
        await h.service.history(conversationId),
      ),
      isEmpty,
      reason: '重复的卡片收起，不再等着确认',
    );
  });

  test('用户点不记后卡片收起，记忆没有写入', () async {
    final h = _Harness(
      reply: const BuddyReply(
        text: '可以不记',
        memories: [
          MemoryDraft(content: '能独立列出条件', source: MemorySource.inferred),
        ],
      ),
    );
    await h.open();
    addTearDown(h.db.close);

    final result = await h.service.reply(text: '我好像会了');
    final conversationId = result.userMessage.conversationId;
    final item = (await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    )).single;
    await h.service.dismissMemoryItem(
      conversationId: conversationId,
      messageId: item.messageId!,
      proposal: item.draft,
    );

    expect(
      await h.memories.activeForContext(now: DateTime(2026, 11, 6, 20, 30)),
      isEmpty,
    );
    expect(
      await h.service.memoryItemsFromMessages(
        await h.service.history(conversationId),
      ),
      isEmpty,
    );
  });

  test('已记下的记忆卡不能再被点不记覆盖', () async {
    final h = _Harness(
      reply: const BuddyReply(
        text: '可以记下',
        memories: [
          MemoryDraft(content: '先列已知条件', source: MemorySource.inferred),
        ],
      ),
    );
    await h.open();
    addTearDown(h.db.close);

    final result = await h.service.reply(text: '记住先列已知条件');
    final conversationId = result.userMessage.conversationId;
    final item = (await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    )).single;
    await h.service.acceptMemoryItem(
      conversationId: conversationId,
      messageId: item.messageId!,
      proposal: item.draft,
    );

    await expectLater(
      h.service.dismissMemoryItem(
        conversationId: conversationId,
        messageId: item.messageId!,
        proposal: item.draft,
      ),
      throwsA(isA<UserFailure>()),
    );
    final after = (await h.service.memoryItemsFromMessages(
      await h.service.history(conversationId),
    )).single;
    expect(after.applied, isTrue);
    expect(after.draft.receiptId, isNotNull);
  });

  test('V2：创建多个目标互不归档，关联讨论各自保留', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.db.close);

    final first = await h.tasks.createGoal(title: '概率论期末');
    final second = await h.tasks.createGoal(title: '线性代数作业');
    expect((await h.tasks.goalById(second))!.active, isTrue);
    final goals = await h.tasks.goals();
    expect(goals, hasLength(2));
    expect(goals.every((goal) => goal.active), isTrue);

    final itemId = await h.tasks.createItem(title: '第三章作业');
    final doneId = await h.tasks.createItem(title: '第二节作业');
    await h.tasks.setItemStatus(doneId, PlanItemStatus.done);

    final conversations = ConversationRepository(h.db);
    final parked = await conversations.create(title: '第一节的讨论', goalId: first);

    final items = await h.tasks.items(includeDone: true);
    expect(
      items.firstWhere((item) => item.id == doneId).status,
      PlanItemStatus.done,
    );
    expect(items.any((item) => item.id == itemId), isTrue);

    expect((await conversations.byId(parked))!.goalId, first);
    expect(
      (await conversations.list(goalId: first)).map((row) => row.id),
      contains(parked),
    );
  });

  test('V2：讨论归属只来自用户明确选择', () async {
    final h = _Harness(reply: const BuddyReply(text: '可以这样继续'));
    await h.open();
    addTearDown(h.db.close);

    final goalA = await h.tasks.createGoal(title: '概率论期末');

    final withGoal = await h.service.reply(text: '这题写在概率论里');
    final withGoalId = withGoal.userMessage.conversationId;
    await h.service.setGoal(withGoalId, goalA);
    expect((await h.service.byId(withGoalId))!.goalId, goalA);

    final noGoal = await h.service.reply(text: '随手问一个线性代数的问题');
    final noGoalId = noGoal.userMessage.conversationId;
    expect((await h.service.byId(noGoalId))!.goalId, isNull);
    expect(await h.tasks.items(), isEmpty);
  });

  test('原作答讨论未指定材料或只关联整份材料，重试不带入后来新增的题目页', () async {
    final h = _Harness(
      config: const LlmConfig(apiKey: 'test'),
      reply: const BuddyReply(text: '先画出事件的范围'),
    );
    await h.open();
    addTearDown(h.db.close);
    final book = await h.materials.create(title: '课堂例题');
    final page = await h.materials.addPage(
      materialId: book,
      pageNo: 3,
      content: '后来才选的原文',
    );
    for (final original in <String?>[null, book]) {
      final id = await h.questions.create(stem: '事件是否独立');
      final attempt = await h.attempts.ensureOpen(id);
      final thread = await h.conversations.create(
        title: '原来讨论',
        attemptId: attempt.id,
        materialId: original,
      );
      await h.service.reply(conversationId: thread, text: '能再解释一下吗？');
      await h.learning.addQuestionMaterialPage(
        id,
        materialId: book,
        pageNo: 3,
        pageId: page,
      );
      await h.service.reply(conversationId: thread, repeatLast: true);
      expect(h.ai.lastContext!.material?.id, original);
      expect(h.ai.lastContext!.materialPage, isNull);
    }
  });

  test('题目求助只带标明的页，原作答讨论继续读当时的页', () async {
    final h = _Harness(
      config: const LlmConfig(apiKey: 'test'),
      reply: const BuddyReply(text: '核对原文的定义'),
    );
    await h.open();
    addTearDown(h.db.close);
    final book = await h.materials.create(title: '课堂例题');
    await h.materials.addPage(materialId: book, pageNo: 1, content: '原讨论的依据');
    final page = await h.materials.addPage(
      materialId: book,
      pageNo: 2,
      content: '新关联页',
    );
    final id = await h.questions.create(
      stem: '事件是否独立',
      materialId: book,
      pageNo: 1,
    );
    final answer = await h.learning.help(questionId: id, mode: BuddyMode.hint);
    expect(h.ai.lastContext!.materialPage?.pageNo, 1);
    final thread = (await h.conversations.byAttempt(answer.attempt.id))!;
    expect(thread.pageNo, 1);
    h.now = h.now.add(const Duration(seconds: 1));
    await h.learning.addQuestionMaterialPage(
      id,
      materialId: book,
      pageNo: 2,
      pageId: page,
    );
    await h.service.reply(conversationId: thread.id, text: '请继续');
    expect(h.ai.lastContext!.materialPage?.pageNo, 1);
    await h.service.reply(conversationId: thread.id, repeatLast: true);
    expect(h.ai.lastContext!.materialPage?.pageNo, 1);
    await h.learning.help(questionId: id, mode: BuddyMode.explain);
    expect(h.ai.lastContext!.materialPage?.pageNo, 2);
    expect((await h.conversations.byAttempt(answer.attempt.id))!.pageNo, 1);
  });

  test('点击后同步来的题目出处不会随本轮发送，迟到的回答不挂新页', () async {
    final h = _Harness(
      config: const LlmConfig(apiKey: 'test'),
      reply: const BuddyReply(text: '先画出事件的范围'),
    );
    await h.open();
    addTearDown(h.db.close);
    final id = await h.questions.create(stem: '事件是否独立');
    final before = await h.learning.loadQuestion(id);
    final book = await h.materials.create(title: '课堂例题');
    final first = await h.materials.addPage(
      materialId: book,
      pageNo: 1,
      content: '原文',
    );
    final second = await h.materials.addPage(
      materialId: book,
      pageNo: 2,
      content: '后来新增',
    );
    await h.learning.addQuestionMaterialPage(
      id,
      materialId: book,
      pageNo: 1,
      pageId: first,
    );
    await expectLater(
      h.learning.help(
        questionId: id,
        mode: BuddyMode.hint,
        expectedSource: before.helpSource,
      ),
      throwsA(isA<UserFailure>()),
    );
    expect(h.ai.calls, 0);
    expect(await h.attempts.forQuestion(id), isEmpty);
    final view = await h.learning.loadQuestion(id);
    h.ai.entered = Completer<void>();
    h.ai.resume = Completer<void>();
    final waiting = h.learning.help(
      questionId: id,
      mode: BuddyMode.hint,
      expectedSource: view.helpSource,
    );
    await h.ai.entered!.future;
    expect(h.ai.lastContext!.materialPage?.id, first);
    h.now = h.now.add(const Duration(seconds: 1));
    await h.learning.addQuestionMaterialPage(
      id,
      materialId: book,
      pageNo: 2,
      pageId: second,
    );
    await h.learning.removeQuestionMaterialSource(
      id,
      view.materialSources.available.single,
    );
    h.ai.resume!.complete();
    final answered = await waiting;
    final stored = (await h.conversations.byAttempt(answered.attempt.id))!;
    expect(stored.materialId, isNull);
    expect(stored.pageNo, isNull);
    expect((await h.service.history(stored.id)).last.content, '先画出事件的范围');
    expect((await h.learning.loadQuestion(id)).helpSource.pageId, second);
  });

  test('从材料页发起的讨论保留页码，切换同一材料中的页后按新选择继续', () async {
    final h = _Harness(reply: const BuddyReply(text: '先看这一页'));
    await h.open();
    addTearDown(h.db.close);
    final material = await h.materials.create(title: '讲义', totalPages: 3);
    for (final page in [1, 2, 3]) {
      await h.materials.addPage(
        materialId: material,
        pageNo: page,
        content: '这里是第 $page 页的证明',
      );
    }
    final result = await h.service.reply(
      text: '为什么要用这个条件？',
      materialId: material,
      pageNo: 2,
    );
    final id = result.userMessage.conversationId;
    expect((await h.service.byId(id))?.pageNo, 2);
    expect((await h.service.records(materialId: material)).single.pageNo, 2);
    await h.service.reply(conversationId: id, text: '可以再解释一下吗？');
    expect(h.ai.lastContext?.materialPage?.pageNo, 2);
    await h.service.setMaterial(id, materialId: material, pageNo: 3);
    expect((await h.service.byId(id))?.pageNo, 3);
    await h.service.reply(conversationId: id, text: '这一页又用了什么条件？');
    expect(h.ai.lastContext?.materialPage?.pageNo, 3);
    await h.service.setMaterial(id, materialId: material);
    expect((await h.service.byId(id))?.pageNo, isNull);
    expect((await h.service.byId(id))?.materialId, material);
  });

  test('指定页已不存在时不改为关联整份材料，也不生成空讨论或覆盖已有选择', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.db.close);
    final material = await h.materials.create(title: '原文');
    await h.materials.addPage(materialId: material, pageNo: 1, content: '首页');
    await expectLater(
      h.service.reply(text: '只看这一页', materialId: material, pageNo: 2),
      throwsA(isA<MaterialPageUnavailable>()),
    );
    expect(await h.service.records(), isEmpty);
    expect(h.ai.lastContext, isNull);
    final id = await h.conversations.create(materialId: material, pageNo: 1);
    await expectLater(
      h.service.setMaterial(id, materialId: material, pageNo: 2),
      throwsA(isA<MaterialPageUnavailable>()),
    );
    expect((await h.service.byId(id))?.pageNo, 1);
  });

  test('V3：按页码带入材料，引用逐字核对后才算已核实', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.db.close);

    final goalId = await h.tasks.createGoal(title: '概率论期末');
    final materialId = await h.materials.create(
      title: '概率论课件',
      kind: MaterialSourceKind.pdf,
      sourceRef: '第 12 讲',
      goalId: goalId,
    );
    await h.materials.addPage(
      materialId: materialId,
      pageNo: 12,
      label: '条件概率',
      content: '条件概率的定义是 P(A|B)=P(AB)/P(B)。',
    );
    h.ai.reply = BuddyReply(
      text: '先看这一页的定义',
      citations: [
        CitationDraft(
          materialId: materialId,
          pageNo: 12,
          quote: 'P(A|B)=P(AB)/P(B)',
        ),
        CitationDraft(
          materialId: materialId,
          pageNo: 12,
          quote: '独立性要求 P(AB)=P(A)P(B)',
        ),
      ],
    );

    final result = await h.service.reply(
      text: '条件概率怎么算',
      materialId: materialId,
      pageNo: 12,
    );
    expect(h.ai.lastContext!.materialPage!.content, contains('P(A|B)'));
    expect(h.ai.lastContext!.materialPage!.pageNo, 12);
    expect(result.citations, hasLength(2));
    expect(result.citations.first.verified, isTrue);
    expect(result.citations.last.verified, isFalse);

    final record = await h.service.byId(result.userMessage.conversationId);
    expect(record!.materialId, materialId);
    expect(record.materialTitle, '概率论课件');

    final messages = await h.service.history(record.id);
    final citations = DiscussionService.citationsOf(messages.last);
    expect(citations, hasLength(2));
    expect(citations.first.verified, isTrue);
    expect(citations.last.verified, isFalse);

    final prompt = buildBuddySystemPrompt(h.ai.lastContext!);
    expect(prompt, contains('材料原文'));
    expect(prompt, contains('本次材料：material_id='));
    expect(prompt, contains('《概率论课件》第 12 页'));
    expect(prompt, contains('quote 必须逐字摘录'));
  });

  test('V3：能检索较早的相关记录，其他目标的内容不参加判断', () async {
    final h = _Harness(reply: const BuddyReply(text: '接着上次说'));
    await h.open();
    addTearDown(h.db.close);

    final goalA = await h.tasks.createGoal(title: '概率论期末');
    final goalB = await h.tasks.createGoal(title: '线性代数作业');
    final oldA = await h.service.reply(text: '条件概率和独立性有什么区别');
    await h.service.setGoal(oldA.userMessage.conversationId, goalA);
    final oldB = await h.service.reply(text: '矩阵的秩怎么求');
    await h.service.setGoal(oldB.userMessage.conversationId, goalB);

    final materialA = await h.materials.create(title: '概率论讲义', goalId: goalA);
    await h.materials.addPage(
      materialId: materialA,
      pageNo: 3,
      content: '独立性要求条件概率等于无条件概率。',
    );
    final materialB = await h.materials.create(title: '线性代数讲义', goalId: goalB);
    await h.materials.addPage(
      materialId: materialB,
      pageNo: 3,
      content: '矩阵的秩是线性无关行向量的最大个数。',
    );

    final result = await h.service.reply(
      text: '条件概率和独立性',
      goalId: goalA,
      materialId: materialA,
      pageNo: 3,
    );
    final context = h.ai.lastContext!;
    expect(
      context.relatedRecords.map((record) => record.conversationId),
      contains(oldA.userMessage.conversationId),
    );
    expect(
      context.relatedRecords.map((record) => record.conversationId),
      isNot(contains(oldB.userMessage.conversationId)),
    );
    expect(
      context.materialHits.map((hit) => hit.materialTitle),
      isNot(contains('线性代数讲义')),
    );
    expect(
      context.relatedRecords.every((record) => record.content.contains('条件概率')),
      isTrue,
    );

    // 检索通过本地查询完成，不依赖模型。
    expect(result.userMessage.conversationId, isNotNull);
  });

  test('V3：更正只留追溯，回答以当前有效的记忆与材料原文为准', () async {
    final h = _Harness(reply: const BuddyReply(text: '按你的纠正来'));
    await h.open();
    addTearDown(h.db.close);

    final materialId = await h.materials.create(title: '概率论课件');
    await h.materials.addPage(
      materialId: materialId,
      pageNo: 12,
      content: '条件概率的定义是 P(A|B)=P(AB)/P(B)。',
    );
    await insertRow(h.db, 'memory', {
      'id': 'memory-1',
      'content': '以为条件概率和独立性等价',
      'valid_until': '2026-11-01T00:00:00',
      'created_at': '2026-11-01 09:00:00',
      'updated_at': '2026-11-01 09:00:00',
    });
    await h.service.reply(text: '再看条件概率', materialId: materialId, pageNo: 12);
    final context = h.ai.lastContext!;
    expect(
      context.memories.any((memory) => memory.content.contains('等价')),
      isFalse,
    );
    final prompt = buildBuddySystemPrompt(context);
    expect(prompt, isNot(contains('用户纠正过的内容')));
    expect(prompt, contains('P(A|B)=P(AB)/P(B)'));

    // 更正页内原文后，页面内容与后续上下文都是新原文；旧摘录不再能通过核对。
    final page = await h.materials.page(materialId, 12);
    await h.materials.correctPage(
      pageId: page!.id,
      content: '条件概率的定义是 P(A∩B)/P(B)。',
      label: page.label,
    );
    h.ai.reply = BuddyReply(
      text: '再看一次',
      citations: [
        CitationDraft(
          materialId: materialId,
          pageNo: 12,
          quote: 'P(A|B)=P(AB)/P(B)',
        ),
      ],
    );
    final again = await h.service.reply(
      text: '再核对一次',
      materialId: materialId,
      pageNo: 12,
    );
    expect(again.citations.single.verified, isFalse);
    expect(
      buildBuddySystemPrompt(h.ai.lastContext!),
      contains('条件概率的定义是 P(A∩B)/P(B)'),
    );
  });

  test('修改后删除或过期的记忆不进入回答', () async {
    final h = _Harness(reply: const BuddyReply(text: '好的'));
    await h.open();
    addTearDown(h.db.close);

    // 删除是设 deleted_at、过期是有效期已经过去：两种都不进入回答上下文。
    await insertRow(h.db, 'memory', {
      'id': 'memory-deleted',
      'content': '以为条件概率和独立性等价',
      'deleted_at': '2026-11-02T00:00:00',
      'created_at': '2026-11-01 09:00:00',
      'updated_at': '2026-11-01 09:00:00',
    });
    await insertRow(h.db, 'memory', {
      'id': 'memory-expired',
      'content': '本周晚上只有一小时',
      'valid_until': '2026-11-05T00:00:00',
      'created_at': '2026-11-01 09:00:00',
      'updated_at': '2026-11-01 09:00:00',
    });

    await h.service.reply(text: '继续讲条件概率');
    final context = h.ai.lastContext!;
    expect(context.memories, isEmpty);
    final prompt = buildBuddySystemPrompt(context);
    expect(prompt, isNot(contains('条件概率不等于独立性')));
    expect(prompt, isNot(contains('本周晚上只有一小时')));
  });

  test('撤销删除讨论只恢复随讨论隐藏的消息，记忆保留', () async {
    final h = _Harness();
    await h.open();
    addTearDown(h.db.close);

    final conversation = await h.conversations.create(title: '清空测试');
    final removed = await h.conversations.append(
      conversation,
      role: MessageRole.user,
      content: '已经单独删除',
    );
    await h.conversations.deleteMessage(removed.id);
    await h.conversations.append(
      conversation,
      role: MessageRole.user,
      content: '第一句',
    );
    await h.conversations.append(
      conversation,
      role: MessageRole.assistant,
      content: '第二句',
    );
    final questionId = await h.questions.create(
      conversationId: conversation,
      stem: '例 1',
    );
    await h.attempts.ensureOpen(questionId);
    await h.memories.create(id: 'memory-1', content: '一条与讨论无关的记忆');

    final deletion = await h.service.clear(conversation);

    expect(await h.conversations.byId(conversation), isNull);
    expect(await h.conversations.recent(conversation), isEmpty);
    expect((await h.memories.list()).single.id, 'memory-1');
    await h.undo.undoReceipt(deletion.receiptId!);
    expect(
      (await h.conversations.messages(conversation)).map((m) => m.content),
      ['第一句', '第二句'],
    );
    expect(await h.conversations.messageById(removed.id), isNull);
    final old = await h.service.clear(conversation);
    expect(await h.conversations.restore(conversation), isTrue);
    await h.service.clear(conversation);
    await expectLater(
      h.undo.undoReceipt(old.receiptId!),
      throwsA(isA<UserFailure>()),
    );
    expect(await h.conversations.byId(conversation), isNull);
    expect((await h.receipts.byId(old.receiptId!))!.reverted, isFalse);
  });
}
