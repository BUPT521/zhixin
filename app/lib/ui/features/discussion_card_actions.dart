import 'package:flutter/widgets.dart';

import '../../app_scope.dart';
import '../../application/buddy_actions.dart';
import '../../application/discussion_service.dart';
import '../../application/memory_view.dart';
import '../../application/learning_service.dart';
import '../shared/buddy_flows.dart';
import 'discussion_cards.dart';
import 'discussion_stream.dart';
import '../shared/failure_feedback.dart';
import 'navigation.dart';
import 'question_picker.dart';
import '../shared/undo_feedback.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_toast.dart';

/// 讨论页的卡片操作：开始作答、下一步建议、记忆卡片与改动回执。
///
/// 页面原来把这些流程与 State 的 setState 写在一起，建议、记忆与回执各自拼
/// 失败说明；现在收进一个普通控制器，页面只保留确认框（选择目标）与渲染。
/// 每一步的说明仍由 [describeFailure] 写，控制器只把结果交回页面的提示位。
class DiscussionCardActions {
  DiscussionCardActions({
    required this.stream,
    required this.onChanged,
    required this.showNotice,
  });

  /// 开始作答的等待标志与生成状态在流式回答控制器里，与发送共用输入区的按钮。
  final DiscussionStream stream;

  /// 等待状态变了让页面重建。
  final VoidCallback onChanged;

  /// 失败说明交给页面的提示位。
  final void Function(String notice) showNotice;

  /// 正在提交的题目提案：连点同一张卡片时只发出一次写入。
  final Set<String> _acceptingProposals = {};

  /// 从这条讨论开始作答：以当时最后一条用户消息为原题，作答挂在这条记录上。
  Future<void> startAnswering(
    BuildContext context,
    String conversationId, {
    String? planItemId,
    String? stem,
  }) async {
    if (stream.answering) return;
    stream.answering = true;
    onChanged();
    try {
      final scope = AppScope.of(context);
      final record = await scope.chat.discussion.byId(conversationId);
      if (record == null) {
        if (context.mounted) showNotice('未找到这条讨论');
        return;
      }
      final prompt = stem?.trim() ?? '';
      final text = prompt.isNotEmpty
          ? prompt
          : (record.lastUserMessage ?? record.displayTitle);
      final message = await scope.chat.learning.conversations.lastUserMessage(
        conversationId,
      );
      final questionId = await scope.chat.learning.capture(
        stem: text,
        imagePaths: message?.imageHashes ?? const [],
        chooseDuplicate: (matches) =>
            chooseDuplicateQuestion(context, matches, text),
        goalId: record.goalId,
        conversationId: conversationId,
        materialId: record.materialId,
      );
      if (!context.mounted) return;
      await openLearning(
        context,
        questionId,
        planItemId: planItemId,
        fromDiscussion: true,
      );
    } on CaptureCancelled {
      return;
    } catch (error, stack) {
      if (!context.mounted) return;
      showNotice(
        describeFailure(
          context,
          error,
          stack,
          action: '打开作答',
          kind: 'discussion_start_answer',
          kept: '讨论与作答记录没有改动',
          next: retryNext,
        ),
      );
    } finally {
      stream.answering = false;
      if (context.mounted) onChanged();
    }
  }

  /// 接受一条下一步建议；归属已经由页面选好。
  Future<void> acceptSuggestion(
    BuildContext context, {
    required String conversationId,
    required PendingSuggestion suggestion,
    required String? goalId,
    required bool start,
  }) async {
    try {
      final result = await AppScope.of(context).chat.discussion.acceptNextStep(
        conversationId: conversationId,
        messageId: suggestion.messageId,
        draft: suggestion.draft,
        stepId: suggestion.stepId,
        goalId: goalId,
        start: start,
      );
      if (!context.mounted) return;
      showActionToast(
        context,
        start ? '事项已开始' : '已保存为学习事项',
        label: '查看事项',
        onPressed: () => openPlanDetail(context, result.item.id),
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showNotice(
        describeFailure(
          context,
          error,
          stack,
          action: '保存这条学习事项',
          kind: 'discussion_accept_step',
          kept: '建议还在讨论里',
          next: retryNext,
        ),
      );
    }
  }

  /// 收起一条建议：只改记录状态，不删除消息。
  Future<void> dismissSuggestion(
    BuildContext context, {
    required String conversationId,
    required PendingSuggestion suggestion,
  }) async {
    try {
      await AppScope.of(context).chat.discussion.dismissNextStep(
        conversationId: conversationId,
        messageId: suggestion.messageId,
        title: suggestion.draft.title,
        stepId: suggestion.stepId,
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showNotice(
        describeFailure(
          context,
          error,
          stack,
          action: '收起这条建议',
          kind: 'discussion_dismiss_step',
          kept: '建议还在讨论里',
          next: retryNext,
        ),
      );
    }
  }

  /// 把一条题目提案收入题库：提案编号、材料、页码与题图都按记录里的字段写入。
  Future<void> acceptQuestionProposal(
    BuildContext context, {
    required String conversationId,
    required PendingQuestionProposal proposal,
  }) async {
    final key = '${proposal.messageId}:${proposal.proposalId}';
    if (!_acceptingProposals.add(key)) return;
    try {
      final chat = AppScope.of(context).chat;
      final matches = await chat.learning.duplicateCandidates(
        proposal.draft.stem,
        proposal.draft.imageHashes,
      );
      if (!context.mounted) return;
      final choice = matches.isEmpty
          ? ''
          : await chooseDuplicateQuestion(
              context,
              matches,
              proposal.draft.stem,
            );
      if (choice == null || !context.mounted) return;
      if (choice.isNotEmpty) {
        await chat.discussion.appendQuestionProposal(
          conversationId: conversationId,
          messageId: proposal.messageId,
          proposalId: proposal.proposalId,
          stem: proposal.draft.stem,
          questionId: choice,
        );
        if (context.mounted) {
          showActionToast(
            context,
            '已追加到原题',
            label: '查看题目',
            onPressed: () => openLearning(context, choice),
          );
        }
        return;
      }
      final questionId = await chat.discussion.acceptQuestionProposal(
        conversationId: conversationId,
        messageId: proposal.messageId,
        proposal: proposal.draft,
        // 没有编号的旧提案只能按题干匹配；同题干多页时用例层会拒绝歧义。
        proposalId: proposal.proposalId.isEmpty ? null : proposal.proposalId,
      );
      if (!context.mounted) return;
      showActionToast(
        context,
        '已收入题库',
        label: '查看题目',
        onPressed: () => openLearning(context, questionId),
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showNotice(
        describeFailure(
          context,
          error,
          stack,
          action: '收入这道题',
          kind: 'discussion_accept_question',
          kept: '提案还在讨论里',
          next: retryNext,
        ),
      );
    } finally {
      _acceptingProposals.remove(key);
    }
  }

  /// 把一条题目提案追加到已有题目：先选原题，再只为原题新增本次作答。
  Future<void> appendQuestionProposal(
    BuildContext context, {
    required String conversationId,
    required PendingQuestionProposal proposal,
  }) async {
    final key = '${proposal.messageId}:${proposal.proposalId}';
    if (_acceptingProposals.contains(key)) return;
    final questionId = await showQuestionPicker(
      context,
      proposalStem: proposal.draft.stem,
    );
    if (questionId == null || !context.mounted) return;
    if (!_acceptingProposals.add(key)) return;
    try {
      await AppScope.of(context).chat.discussion.appendQuestionProposal(
        conversationId: conversationId,
        messageId: proposal.messageId,
        proposalId: proposal.proposalId,
        stem: proposal.draft.stem,
        questionId: questionId,
      );
      if (!context.mounted) return;
      showActionToast(
        context,
        '已追加到原题',
        label: '查看题目',
        onPressed: () => openLearning(context, questionId),
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showNotice(
        describeFailure(
          context,
          error,
          stack,
          action: '追加到已有题目',
          kind: 'discussion_append_question',
          kept: '提案还在讨论里',
          next: retryNext,
        ),
      );
    } finally {
      _acceptingProposals.remove(key);
    }
  }

  /// 暂缓一条题目提案：记下暂缓之后卡片收起，消息与提案保留；不写回执。
  Future<void> deferQuestionProposal(
    BuildContext context, {
    required String conversationId,
    required PendingQuestionProposal proposal,
  }) async {
    try {
      await AppScope.of(context).chat.discussion.deferQuestionProposal(
        conversationId: conversationId,
        messageId: proposal.messageId,
        proposalId: proposal.proposalId,
        stem: proposal.draft.stem,
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showNotice(
        describeFailure(
          context,
          error,
          stack,
          action: '暂缓这道题',
          kind: 'discussion_defer_question',
          kept: '提案还在讨论里',
          next: retryNext,
        ),
      );
    }
  }

  /// 改一条题目提案的题干：确定之后写回消息载荷，收入题库时按新题干保存。
  Future<void> editQuestionProposalStem(
    BuildContext context, {
    required String conversationId,
    required PendingQuestionProposal proposal,
  }) async {
    final edited = await showZhixinDialog<String>(
      context: context,
      builder: (_) =>
          QuestionStemEditorDialog(initialStem: proposal.draft.stem),
    );
    if (edited == null || !context.mounted) return;
    final next = edited.trim();
    final current = proposal.draft.stem.trim();
    if (next.isEmpty || next == current) return;
    try {
      await AppScope.of(context).chat.discussion.renameQuestionProposalStem(
        conversationId: conversationId,
        messageId: proposal.messageId,
        proposalId: proposal.proposalId,
        newStem: next,
        stem: current,
      );
      if (context.mounted) showToast(context, '题干已更新');
    } catch (error, stack) {
      if (!context.mounted) return;
      showNotice(
        describeFailure(
          context,
          error,
          stack,
          action: '保存题干',
          kind: 'discussion_rename_question',
          kept: '提案还在讨论里',
          next: retryNext,
        ),
      );
    }
  }

  /// 撤销一次写入；回执里的每条改动都走这里。
  Future<void> undoChange(BuildContext context, AppliedChange change) =>
      undoCommitWithFeedback(context, change.receiptId);

  /// 记忆卡片与撤销之后由订阅更新页面，公共流程里的这次重读不再发起。
  Future<void> acceptMemory(
    BuildContext context, {
    required String conversationId,
    required MemoryItemView item,
  }) async {
    final messageId = item.messageId;
    if (messageId == null) return;
    await acceptMemoryCard(
      context: context,
      accept: () => AppScope.of(context).chat.discussion.acceptMemoryItem(
        conversationId: conversationId,
        messageId: messageId,
        itemId: item.itemId,
      ),
      scope: 'discussion',
      showNotice: showNotice,
    );
  }

  Future<void> dismissMemory(
    BuildContext context, {
    required String conversationId,
    required MemoryItemView item,
  }) async {
    final messageId = item.messageId;
    if (messageId == null) return;
    await dismissMemoryCard(
      context: context,
      dismiss: () => AppScope.of(context).chat.discussion.dismissMemoryItem(
        conversationId: conversationId,
        messageId: messageId,
        itemId: item.itemId,
      ),
      scope: 'discussion',
      showNotice: showNotice,
    );
  }

  Future<void> undoMemory(
    BuildContext context, {
    required MemoryItemView item,
  }) async {
    final receiptId = item.receiptId;
    if (receiptId == null) return;
    await undoMemoryCard(
      context: context,
      receiptId: receiptId,
      scope: 'discussion',
      showNotice: showNotice,
    );
  }
}
