// 讨论卡片操作与控制器的残余边界：查无此讨论、取消采集、各类卡片写入失败、
// 重复题干追加原题、记忆撤销回执缺失、以及控制器重试的各类模型错误说明。

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/discussion_service.dart';
import 'package:zhixin/application/learning_service.dart';
import 'package:zhixin/application/memory_view.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/conversation.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/source_excerpt.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/models/write_result.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/features/discussion_card_actions.dart';
import 'package:zhixin/ui/features/discussion_controller.dart';
import 'package:zhixin/ui/features/discussion_stream.dart';

import '../support/app_settle.dart';
import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

class _EdgeDiscussionService extends DiscussionService {
  _EdgeDiscussionService(DiscussionService inner)
    : super(
        conversations: inner.conversations,
        questions: inner.questions,
        attempts: inner.attempts,
        ai: inner.ai,
        context: inner.context,
        memories: inner.memories,
        receipts: inner.receipts,
        tasks: inner.tasks,
        materials: inner.materials,
        runtime: inner.runtime,
        transactions: inner.transactions,
        cleanupAttachmentPaths: inner.cleanupAttachmentPaths,
        assets: inner.assets,
        cache: inner.cache,
      );

  bool returnMissingRecord = false;
  SavedNote? savedNoteResult;
  bool failSaveAsNote = false;
  bool failAcceptProposal = false;
  bool failAppendProposal = false;
  bool failDeferProposal = false;
  bool failRenameProposal = false;
  bool failSetTags = false;
  bool failSetMaterial = false;
  Object? replyError;
  int appendCalls = 0;

  @override
  Future<ConversationRecord?> byId(String id) async {
    if (returnMissingRecord) return null;
    return super.byId(id);
  }

  @override
  Future<SavedNote?> savedNoteFor(String messageId) async => null;

  @override
  Future<SavedNote> saveAsNote({
    required String conversationId,
    required String messageId,
    String? targetNoteId,
  }) async {
    if (failSaveAsNote) throw StateError('测试注入：转存失败');
    if (savedNoteResult case final result?) return result;
    return super.saveAsNote(
      conversationId: conversationId,
      messageId: messageId,
      targetNoteId: targetNoteId,
    );
  }

  @override
  Future<String> acceptQuestionProposal({
    required String conversationId,
    required PendingQuestionProposal proposal,
  }) async {
    if (failAcceptProposal) throw StateError('测试注入：收入题库失败');
    return super.acceptQuestionProposal(
      conversationId: conversationId,
      proposal: proposal,
    );
  }

  @override
  Future<String> appendQuestionProposal({
    required String conversationId,
    required PendingQuestionProposal proposal,
    required String questionId,
  }) async {
    appendCalls++;
    if (failAppendProposal) throw StateError('测试注入：追加失败');
    return questionId;
  }

  @override
  Future<void> deferQuestionProposal({
    required String conversationId,
    required PendingQuestionProposal proposal,
  }) async {
    if (failDeferProposal) throw StateError('测试注入：暂缓失败');
  }

  @override
  Future<void> renameQuestionProposalStem({
    required String conversationId,
    required PendingQuestionProposal proposal,
    String? title,
    required String newStem,
  }) async {
    if (failRenameProposal) throw StateError('测试注入：改题干失败');
  }

  @override
  Future<WriteResult> setTags(String conversationId, List<Tag> tags) async {
    if (failSetTags) throw StateError('测试注入：改标签失败');
    return super.setTags(conversationId, tags);
  }

  @override
  Future<WriteResult> setMaterial(
    String conversationId, {
    required String? materialId,
    int? pageNo,
  }) async {
    if (failSetMaterial) throw StateError('测试注入：改材料失败');
    return super.setMaterial(
      conversationId,
      materialId: materialId,
      pageNo: pageNo,
    );
  }

  @override
  Future<ChatResult> reply({
    String? conversationId,
    String text = '',
    List<String> imagePaths = const [],
    bool repeatLast = false,
    String? materialId,
    int? pageNo,
    String? goalId,
    List<Tag> tags = const [],
    String? questionId,
    String? attemptId,
    SelectedSources selectedSources = const {},
    Set<String> attachedMaterialIds = const {},
    void Function(ChatMessage message)? onUserMessage,
    void Function(String text)? onPartial,
    LlmCancelToken? cancelToken,
  }) async {
    if (replyError case final error?) throw error;
    return super.reply(
      conversationId: conversationId,
      text: text,
      imagePaths: imagePaths,
      repeatLast: repeatLast,
      materialId: materialId,
      pageNo: pageNo,
      goalId: goalId,
      tags: tags,
      questionId: questionId,
      attemptId: attemptId,
      selectedSources: selectedSources,
      attachedMaterialIds: attachedMaterialIds,
      onUserMessage: onUserMessage,
      onPartial: onPartial,
      cancelToken: cancelToken,
    );
  }
}

class _EdgeLearningService extends LearningService {
  _EdgeLearningService(LearningService inner)
    : super(
        questions: inner.questions,
        attempts: inner.attempts,
        conversations: inner.conversations,
        memories: inner.memories,
        receipts: inner.receipts,
        tasks: inner.tasks,
        ai: inner.ai,
        context: inner.context,
        runtime: inner.runtime,
        transactions: inner.transactions,
      );

  Object? captureError;
  List<Question> duplicates = const [];

  @override
  Future<String> capture({
    String title = '',
    required String stem,
    String? goalId,
    String? conversationId,
    String? originMessageId,
    String? materialId,
    int? pageNo,
    String? expectedPageId,
    void Function()? onSourceUnavailable,
    String referenceSolution = '',
    List<String> tagNames = const [],
    List<String> imagePaths = const [],
    Future<String?> Function(List<Question>)? chooseDuplicate,
  }) async {
    if (captureError case final error?) throw error;
    return super.capture(
      stem: stem,
      goalId: goalId,
      conversationId: conversationId,
      originMessageId: originMessageId,
      materialId: materialId,
      pageNo: pageNo,
      expectedPageId: expectedPageId,
      onSourceUnavailable: onSourceUnavailable,
      referenceSolution: referenceSolution,
      tagNames: tagNames,
      imagePaths: imagePaths,
      chooseDuplicate: chooseDuplicate,
    );
  }

  @override
  Future<List<Question>> duplicateCandidates(
    String stem,
    List<String> imageHashes,
  ) async => duplicates;
}

DiscussionController _newController() => DiscussionController(
  onSubmitted: null,
  isNearBottom: () => true,
  reduceMotion: () => true,
  currentScrollOffset: () => 0,
  onJumpToEnd: () {},
  onFollowSettled: () {},
  onJumpToBottomImmediate: () {},
  onJumpToOffset: (_) {},
  onRevealSearchHit: () {},
);

void main() {
  registerWorkspaceTests();

  void replaceChat({
    required _EdgeDiscussionService discussion,
    required _EdgeLearningService learning,
  }) {
    final current = scope!.services;
    scope!.testing.replaceServices(
      AppServices(
        chat: ChatServices(
          discussion: discussion,
          learning: learning,
          context: current.chat.context,
        ),
        study: current.study,
        library: current.library,
        memory: current.memory,
        settings: current.settings,
        data: current.data,
        account: current.account,
      ),
    );
  }

  Future<void> pumpDone(WidgetTester tester, Future<void> future) async {
    var done = false;
    unawaited(future.whenComplete(() => done = true));
    for (var round = 0; round < 80 && !done; round++) {
      await tester.pump(const Duration(milliseconds: 25));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 10),
      );
    }
    expect(done, isTrue, reason: '等待异步卡片动作完成超时');
  }

  testWidgets('卡片操作覆盖缺失讨论、取消采集、各类失败提示、重复题追加与记忆撤销', (tester) async {
    await openApp(tester, size: const Size(390, 1200));
    final discussion = _EdgeDiscussionService(scope!.chat.discussion);
    final learning = _EdgeLearningService(scope!.chat.learning);
    replaceChat(discussion: discussion, learning: learning);

    final seeded = (await tester.runAsync(() async {
      final convId = await scope!.chat.discussion.createConversation(
        title: '边界测试讨论',
      );
      final msg = await scope!.testing.conversations.append(
        convId,
        role: MessageRole.assistant,
        content: '助手消息',
      );
      final existingQ = await scope!.testing.questions.create(
        stem: '求 sin x 导数',
      );
      return (convId: convId, msg: msg, existingQ: existingQ);
    }))!;

    final stream = DiscussionStream();
    addTearDown(stream.dispose);
    final notices = <String>[];
    final actions = DiscussionCardActions(
      stream: stream,
      onChanged: () {},
      showNotice: notices.add,
    );
    final context = tester.element(find.byType(ZhixinBottomBar));
    final proposal = PendingQuestionProposal(
      messageId: seeded.msg.id,
      proposalId: 'p1',
      draft: const QuestionProposalDraft(stem: '求 sin x 导数'),
    );

    // startAnswering：讨论不存在、用户取消、捕获失败。
    discussion.returnMissingRecord = true;
    await pumpDone(tester, actions.startAnswering(context, 'missing-id'));
    expect(notices.last, '未找到这条讨论');
    expect(stream.answering, isFalse);

    discussion.returnMissingRecord = false;
    learning.captureError = const CaptureCancelled();
    final beforeCancel = notices.length;
    await pumpDone(tester, actions.startAnswering(context, seeded.convId));
    expect(notices.length, beforeCancel);
    expect(stream.answering, isFalse);

    learning.captureError = StateError('采集炸了');
    await pumpDone(tester, actions.startAnswering(context, seeded.convId));
    expect(notices.last, contains('打开作答没有完成'));
    learning.captureError = null;

    // saveAsNote：已转存分支与异常分支。
    discussion.savedNoteResult = const SavedNote(
      materialId: 'note-1',
      receiptId: 'r-1',
      created: false,
      appended: false,
    );
    final saveFuture = actions.saveAsNote(
      context,
      conversationId: seeded.convId,
      message: seeded.msg,
    );
    await waitFor(tester, find.text('新建笔记'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建笔记'));
    await pumpDone(tester, saveFuture);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('这条消息已经转存为笔记'), findsOneWidget);
    await clearToasts(tester);

    discussion
      ..savedNoteResult = null
      ..failSaveAsNote = true;
    final saveFailFuture = actions.saveAsNote(
      context,
      conversationId: seeded.convId,
      message: seeded.msg,
    );
    await waitFor(tester, find.text('新建笔记'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建笔记'));
    await pumpDone(tester, saveFailFuture);
    expect(notices.last, contains('转存为笔记没有完成'));
    discussion.failSaveAsNote = false;

    // acceptQuestionProposal：命中重复题选原题 -> 走 appendQuestionProposal。
    learning.duplicates = [Question(id: seeded.existingQ, stem: '求 sin x 导数')];
    final acceptDup = actions.acceptQuestionProposal(
      context,
      conversationId: seeded.convId,
      proposal: proposal,
    );
    await waitFor(
      tester,
      find.byKey(ValueKey('question-picker-${seeded.existingQ}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(ValueKey('question-picker-${seeded.existingQ}')),
    );
    await pumpDone(tester, acceptDup);
    await tester.pump(const Duration(milliseconds: 200));
    expect(discussion.appendCalls, 1);
    expect(find.text('已追加到原题'), findsOneWidget);
    await clearToasts(tester);

    // acceptQuestionProposal / appendQuestionProposal / defer / edit 失败提示。
    learning.duplicates = const [];
    discussion.failAcceptProposal = true;
    await pumpDone(
      tester,
      actions.acceptQuestionProposal(
        context,
        conversationId: seeded.convId,
        proposal: proposal,
      ),
    );
    expect(notices.last, contains('收入这道题没有完成'));
    discussion.failAcceptProposal = false;

    discussion.failAppendProposal = true;
    final appendFail = actions.appendQuestionProposal(
      context,
      conversationId: seeded.convId,
      proposal: proposal,
    );
    await waitFor(
      tester,
      find.byKey(ValueKey('question-picker-${seeded.existingQ}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(ValueKey('question-picker-${seeded.existingQ}')),
    );
    await pumpDone(tester, appendFail);
    expect(notices.last, contains('追加到已有题目没有完成'));
    discussion.failAppendProposal = false;

    discussion.failDeferProposal = true;
    await pumpDone(
      tester,
      actions.deferQuestionProposal(
        context,
        conversationId: seeded.convId,
        proposal: proposal,
      ),
    );
    expect(notices.last, contains('暂缓这道题没有完成'));
    discussion.failDeferProposal = false;

    discussion.failRenameProposal = true;
    final renameFail = actions.editQuestionProposalStem(
      context,
      conversationId: seeded.convId,
      proposal: proposal,
    );
    await waitFor(tester, find.widgetWithText(forui.FButton, '保存'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).last, '新题干');
    await tester.tap(find.widgetWithText(forui.FButton, '保存'));
    await tester.pumpAndSettle();
    expect(find.textContaining('保存题干没有完成'), findsOneWidget);
    expect(find.text('新题干'), findsOneWidget);
    discussion.failRenameProposal = false;
    await tester.tap(find.widgetWithText(forui.FButton, '保存'));
    await pumpDone(tester, renameFail);
    await tester.pumpAndSettle();
    expect(find.text('修改题干'), findsNothing);
    await clearToasts(tester);

    // undoMemory：无回执早退；有回执调用撤销并写失败说明。
    final beforeUndo = notices.length;
    await pumpDone(
      tester,
      actions.undoMemory(
        context,
        item: MemoryItemView.message(
          messageId: seeded.msg.id,
          draft: const MemoryDraft(id: 'm1', content: '无回执'),
        ),
      ),
    );
    expect(notices.length, beforeUndo);

    await pumpDone(
      tester,
      actions.undoMemory(
        context,
        item: MemoryItemView.message(
          messageId: seeded.msg.id,
          draft: const MemoryDraft(
            id: 'm2',
            content: '有回执',
            receiptId: 'missing-receipt',
          ),
        ),
      ),
    );
    expect(notices.last, contains('撤销记录已清理'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('取图或导入文档期间调用发送也不会提前写入问题', (tester) async {
    await openApp(tester);
    final controller = _newController();
    addTearDown(controller.dispose);
    final context = tester.element(find.byType(ZhixinBottomBar));
    controller.initialize(
      context,
      conversationId: null,
      initialText: '等附件选好再问',
      initialImages: const [],
      autoSend: false,
    );
    controller.attachments.picking = true;
    await controller.send(context);
    controller.attachments.picking = false;
    controller.attachments.pickingDocument = true;
    await controller.send(context);
    expect(controller.input.text, '等附件选好再问');
    expect(controller.generating, isFalse);
    expect(
      await tester.runAsync(() => scope!.chat.discussion.records()),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('控制器重试覆盖各类模型异常与通用异常说明，并同步材料页码', (tester) async {
    useFakeSecureStorage();
    final server = FakeServer();
    await openApp(
      tester,
      size: const Size(390, 1200),
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    final discussion = _EdgeDiscussionService(scope!.chat.discussion);
    final learning = _EdgeLearningService(scope!.chat.learning);
    replaceChat(discussion: discussion, learning: learning);

    final convId = (await tester.runAsync(() async {
      final account = scope!.accountServices.account;
      await account.setServerBaseUrl('http://server.test');
      await account.register(
        identifier: 'retry-edge@example.test',
        password: 'password123',
        code: '123456',
      );
      return scope!.chat.discussion.createConversation(title: '重试边界');
    }))!;
    final controller = _newController();
    addTearDown(controller.dispose);
    final context = tester.element(find.byType(ZhixinBottomBar));
    controller.initialize(
      context,
      conversationId: convId,
      initialText: '',
      initialImages: const [],
      autoSend: false,
      initialMaterialId: 'mat-1',
      initialPageNo: 1,
    );
    await pumpDone(tester, controller.readConfigured(context));
    expect(controller.configured, isTrue);

    // followPage 只在材料匹配且页码变化时更新。
    controller.followPage('other-mat', 5);
    expect(controller.sourcePage, 1);
    controller.followPage('mat-1', 3);
    expect(controller.sourcePage, 3);

    final cases = <(Object, String)>[
      (const LlmException(LlmFailure.notConfigured, '未配置'), '登录知新服务之后再试'),
      (const LlmException(LlmFailure.auth, '鉴权失败'), '请重新登录后再试'),
      (const LlmException(LlmFailure.contactUnverified, '未验证'), '请联系服务管理员'),
      (
        const LlmException(
          LlmFailure.quotaExhausted,
          '额度用完',
          quotaReason: QuotaExhaustedReason.points,
        ),
        '可以在账号页购买积分之后继续',
      ),
      (
        const LlmException(
          LlmFailure.quotaExhausted,
          '同步中',
          quotaReason: QuotaExhaustedReason.syncing,
        ),
        '积分余额正在同步，请稍后重试',
      ),
      (
        const LlmException(
          LlmFailure.quotaExhausted,
          '消费授权',
          quotaReason: QuotaExhaustedReason.policy,
        ),
        '超出消费授权或限额，可在账号页调整消费设置',
      ),
      (const LlmException(LlmFailure.offline, '断网'), '可以点下方重试'),
      (StateError('意外崩溃'), '重新回答没有完成'),
    ];

    for (final (error, expectedText) in cases) {
      discussion.replyError = error;
      await pumpDone(tester, controller.retry(context));
      expect(controller.failure, contains(expectedText));
      expect(controller.retryableNotice, isTrue);
    }

    // 确认状态提示互斥：showResult 清 failure，showFailure 清 result。
    controller.showResult('已恢复');
    expect(controller.failure, isNull);
    expect(controller.result, '已恢复');
    controller.showFailure('又失败了');
    expect(controller.result, isNull);
    expect(controller.failure, '又失败了');
    expect(tester.takeException(), isNull);
  });
}
