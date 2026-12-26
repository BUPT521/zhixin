import 'package:flutter/widgets.dart';

import '../../app_scope.dart';
import '../../application/buddy_actions.dart';
import '../../application/discussion_service.dart';
import '../../application/memory_view.dart';
import '../../application/learning_service.dart';
import '../../domain/models/chat_message.dart';
import '../../domain/models/material.dart' show MaterialSourceKind;
import '../../domain/models/memory.dart' show Memory;
import '../shared/buddy_flows.dart';
import 'discussion_cards.dart';
import 'discussion_stream.dart';
import '../shared/failure_feedback.dart';
import 'material_picker.dart';
import 'navigation.dart';
import 'question_picker.dart';
import '../shared/undo_feedback.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_toast.dart';

/// 一条题目提案的处理结果；批量收入时据此决定是否继续处理下一题并汇总提示。
enum ProposalAcceptStatus { accepted, appended, cancelled, failed }

class ProposalAcceptOutcome {
  const ProposalAcceptOutcome(this.status, {this.questionId});

  final ProposalAcceptStatus status;
  final String? questionId;

  bool get succeeded =>
      status == ProposalAcceptStatus.accepted ||
      status == ProposalAcceptStatus.appended;
}

/// 讨论页的卡片操作：开始作答、转存为笔记、记忆卡片与改动回执。
///
/// 页面原来把这些流程与 State 的 setState 写在一起，建议、记忆与回执各自拼
/// 失败说明；现在收进一个普通控制器，页面只保留确认框（选择标签）与渲染。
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

  /// 正在转存的消息：连点“转存为笔记”时只发出一次写入。
  final Set<String> _savingNotes = {};

  /// 从这条讨论开始作答：指定 [message] 时按那条消息的文字与图片建题，否则以
  /// 当时最后一条用户消息为原题。
  Future<void> startAnswering(
    BuildContext context,
    String conversationId, {
    String? planItemId,
    String? stem,
    ChatMessage? message,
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
      final String text;
      final List<String> imagePaths;
      if (message != null) {
        final existing = await scope.chat.learning.questions.ofConversation(
          conversationId,
        );
        final already = existing
            .where((question) => question.originMessageId == message.id)
            .firstOrNull;
        if (!context.mounted) return;
        if (already != null) {
          showActionToast(
            context,
            '这条消息已收入题库',
            label: '去查看',
            onPressed: () => openLearning(
              context,
              already.id,
              planItemId: planItemId,
              fromDiscussion: true,
            ),
          );
          return;
        }
        text = message.content.trim();
        imagePaths = message.imageHashes;
      } else {
        final prompt = stem?.trim() ?? '';
        text = prompt.isNotEmpty
            ? prompt
            : (record.lastUserMessage ?? record.displayTitle);
        final lastMessage = await scope.chat.learning.conversations
            .lastUserMessage(conversationId);
        imagePaths = lastMessage?.imageHashes ?? const [];
      }
      final questionId = await scope.chat.learning.capture(
        stem: text,
        imagePaths: imagePaths,
        chooseDuplicate: (matches) =>
            chooseDuplicateQuestion(context, matches, text),
        goalId: record.goalId,
        conversationId: conversationId,
        originMessageId: message?.id,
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
          next: retryNext,
        ),
      );
    } finally {
      stream.answering = false;
      if (context.mounted) onChanged();
    }
  }

  /// 把一条消息转存成笔记：先问新建一份还是追加到已有笔记，再写入并记下回执。
  ///
  /// 新建写入一份笔记与第 1 页正文；追加写进那份笔记第 1 页正文的末尾，用
  /// 分隔线隔开，消息图片并入这一页。两种方式都写 `origin` 指向这条消息。
  /// 转存成功后提示条上的“撤销”走同一条回执路径；同一消息再点一次时只提示
  /// 已经转存，并把原来那份笔记打开（清单 B12、B4）。
  Future<void> saveAsNote(
    BuildContext context, {
    required String conversationId,
    required ChatMessage message,
  }) async {
    if (!_savingNotes.add(message.id)) return;
    try {
      final scope = AppScope.of(context);
      // 已经转存且回执仍可撤销时只提示并打开原笔记，不再问一次去向。
      final saved = await scope.chat.discussion.savedNoteFor(message.id);
      if (!context.mounted) return;
      if (saved != null) {
        showActionToast(
          context,
          '这条消息已经转存为笔记',
          label: '去查看',
          onPressed: () => openMaterial(context, saved.materialId),
        );
        return;
      }
      final target = await _chooseNoteTarget(context);
      if (target == null || !context.mounted) return;
      String? noteId;
      if (target == NoteSaveTarget.append) {
        final note = await showNotePicker(context);
        if (note == null || !context.mounted) return;
        noteId = note.id;
      }
      final note = await scope.chat.discussion.saveAsNote(
        conversationId: conversationId,
        messageId: message.id,
        targetNoteId: noteId,
      );
      if (!context.mounted) return;
      if (note.created) {
        showUndoToast(context, '已转存为笔记，可在学习库 → 材料查看', note.receiptId);
        return;
      }
      if (note.appended) {
        final title = note.title.trim();
        showUndoToast(
          context,
          title.isEmpty ? '已追加到笔记' : '已追加到笔记《$title》',
          note.receiptId,
        );
        return;
      }
      showActionToast(
        context,
        '这条消息已经转存为笔记',
        label: '去查看',
        onPressed: () => openMaterial(context, note.materialId),
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showNotice(
        describeFailure(
          context,
          error,
          stack,
          action: '转存为笔记',
          kind: 'discussion_save_note',
          next: retryNext,
        ),
      );
    } finally {
      _savingNotes.remove(message.id);
    }
  }

  /// 只有确认没有笔记时才禁用追加。列表读取失败时仍可新建，也可以点追加重读。
  Future<NoteSaveTarget?> _chooseNoteTarget(BuildContext context) async {
    final bool hasNotes;
    try {
      final all = await AppScope.of(context).library.material.list();
      hasNotes = all.any(
        (item) => item.sourceKind == MaterialSourceKind.manual,
      );
    } catch (error, stack) {
      if (!context.mounted) return null;
      return showNoteSaveTarget(
        context,
        appendFailure: describeFailure(
          context,
          error,
          stack,
          action: '读取笔记列表',
          kind: 'note_picker_read',
          next: '点此重试',
        ),
      );
    }
    if (!context.mounted) return null;
    return showNoteSaveTarget(context, hasNotes: hasNotes);
  }

  /// 把一条题目提案收入题库：提案编号、材料、页码与题图都按记录里的字段写入。
  Future<ProposalAcceptOutcome> acceptQuestionProposal(
    BuildContext context, {
    required String conversationId,
    required PendingQuestionProposal proposal,
    bool notify = true,
  }) async {
    final key = '${proposal.messageId}:${proposal.proposalId}';
    if (!_acceptingProposals.add(key)) {
      return const ProposalAcceptOutcome(ProposalAcceptStatus.cancelled);
    }
    try {
      final chat = AppScope.of(context).chat;
      final matches = await chat.learning.duplicateCandidates(
        proposal.draft.stem,
        proposal.draft.imageHashes,
      );
      if (!context.mounted) {
        return const ProposalAcceptOutcome(ProposalAcceptStatus.cancelled);
      }
      final choice = matches.isEmpty
          ? ''
          : await chooseDuplicateQuestion(
              context,
              matches,
              proposal.draft.stem,
            );
      if (choice == null || !context.mounted) {
        return const ProposalAcceptOutcome(ProposalAcceptStatus.cancelled);
      }
      if (choice.isNotEmpty) {
        await chat.discussion.appendQuestionProposal(
          conversationId: conversationId,
          messageId: proposal.messageId,
          proposalId: proposal.proposalId,
          questionId: choice,
        );
        if (notify && context.mounted) {
          showActionToast(
            context,
            '已追加到原题',
            label: '查看题目',
            onPressed: () => openLearning(context, choice),
          );
        }
        return ProposalAcceptOutcome(
          ProposalAcceptStatus.appended,
          questionId: choice,
        );
      }
      final questionId = await chat.discussion.acceptQuestionProposal(
        conversationId: conversationId,
        messageId: proposal.messageId,
        proposalId: proposal.proposalId,
      );
      if (notify && context.mounted) {
        showActionToast(
          context,
          '已收入题库',
          label: '查看题目',
          onPressed: () => openLearning(context, questionId),
        );
      }
      return ProposalAcceptOutcome(
        ProposalAcceptStatus.accepted,
        questionId: questionId,
      );
    } catch (error, stack) {
      if (context.mounted) {
        showNotice(
          describeFailure(
            context,
            error,
            stack,
            action: '收入这道题',
            kind: 'discussion_accept_question',
            next: retryNext,
          ),
        );
      }
      return const ProposalAcceptOutcome(ProposalAcceptStatus.failed);
    } finally {
      _acceptingProposals.remove(key);
    }
  }

  /// 从一条题目提案里移除误挂的照片；原讨论消息图片不受影响。
  Future<void> removeQuestionProposalImage(
    BuildContext context, {
    required String conversationId,
    required PendingQuestionProposal proposal,
    required String imageHash,
  }) async {
    try {
      await AppScope.of(context).chat.discussion.removeQuestionProposalImage(
        conversationId: conversationId,
        messageId: proposal.messageId,
        proposalId: proposal.proposalId,
        imageHash: imageHash,
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showNotice(
        describeFailure(
          context,
          error,
          stack,
          action: '移除题图',
          kind: 'discussion_remove_proposal_image',
          next: retryNext,
        ),
      );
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
          next: retryNext,
        ),
      );
    }
  }

  /// 改一条题目提案的题干：确定之后写回消息载荷，收入题库时按新题干保存。
  Future<void> regroupQuestions(
    BuildContext context,
    String conversationId,
    List<PendingQuestionProposal> selected,
  ) async {
    final stems = await showZhixinDialog<List<String>>(
      context: context,
      builder: (_) => QuestionGroupingDialog(selected: selected),
    );
    if (stems == null || !context.mounted) return;
    try {
      await AppScope.of(context).chat.discussion.regroupQuestions(
        conversationId: conversationId,
        selected: selected,
        stems: stems,
      );
      if (context.mounted) showToast(context, '已调整题目划分，请核对题干和配图');
    } catch (error, stack) {
      if (context.mounted) {
        showNotice(
          describeFailure(
            context,
            error,
            stack,
            action: '调整题目划分',
            kind: 'discussion_regroup_questions',
            next: retryNext,
          ),
        );
      }
    }
  }

  Future<void> editQuestionProposalStem(
    BuildContext context, {
    required String conversationId,
    required PendingQuestionProposal proposal,
  }) async {
    final edited = await showZhixinDialog<({String title, String stem})>(
      context: context,
      builder: (_) => QuestionStemEditorDialog(
        initialTitle: proposal.draft.title,
        initialStem: proposal.draft.stem,
      ),
    );
    if (edited == null || !context.mounted) return;
    final next = edited.stem;
    final current = proposal.draft.stem.trim();
    if (next.isEmpty ||
        (next == current && edited.title == proposal.draft.title)) {
      return;
    }
    try {
      await AppScope.of(context).chat.discussion.renameQuestionProposalStem(
        conversationId: conversationId,
        messageId: proposal.messageId,
        proposalId: proposal.proposalId,
        newStem: next,
        title: edited.title,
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

  /// 记忆卡片超长时先弹出编辑框删减正文，确认后再写入并更新原卡片内容。
  Future<void> editAndAcceptMemory(
    BuildContext context, {
    required String conversationId,
    required MemoryItemView item,
  }) async {
    final messageId = item.messageId;
    if (messageId == null) return;
    final edited = await showZhixinDialog<String>(
      context: context,
      builder: (_) =>
          MemoryContentEditorDialog(initialContent: item.draft.content),
    );
    if (edited == null || !context.mounted) return;
    await acceptMemoryCard(
      context: context,
      accept: () => AppScope.of(context).chat.discussion.acceptMemoryItem(
        conversationId: conversationId,
        messageId: messageId,
        itemId: item.itemId,
        editedContent: edited,
      ),
      scope: 'discussion',
      showNotice: showNotice,
    );
  }

  /// 命中相似旧记忆时先让用户核对合并后的正文，再按修改写入并保留撤销回执。
  Future<void> mergeMemory(
    BuildContext context, {
    required String conversationId,
    required MemoryItemView item,
    required Memory target,
  }) async {
    final messageId = item.messageId;
    if (messageId == null) return;
    final edited = await showZhixinDialog<String>(
      context: context,
      builder: (_) => MemoryContentEditorDialog(
        initialContent: item.draft.content,
        title: '合并到已有记忆',
        subtitle: '将替换：${target.content}',
        confirmLabel: '保存合并',
      ),
    );
    if (edited == null || !context.mounted) return;
    await acceptMemoryCard(
      context: context,
      accept: () => AppScope.of(context).chat.discussion.acceptMemoryItem(
        conversationId: conversationId,
        messageId: messageId,
        itemId: item.itemId,
        editedContent: edited,
        mergeTargetId: target.id,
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
