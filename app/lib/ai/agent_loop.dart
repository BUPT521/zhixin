import '../domain/rules/content_identity.dart';
import 'agent_tools.dart';
import 'llm_client.dart';
import 'llm_context_budget.dart';
import 'llm_reply_reader.dart';

class AgentTurn {
  const AgentTurn.completed(this.text) : truncated = false, interruption = null;
  const AgentTurn.truncated(this.text) : truncated = true, interruption = null;
  const AgentTurn.interrupted(this.text, LlmException error)
    : truncated = false,
      interruption = error;

  final String text;
  final bool truncated;
  final LlmException? interruption;
}

/// 驱动一轮回答，每次请求只使用已完成的模型步骤。
class AgentLoop {
  const AgentLoop(this.client);

  static const _maxStalledSteps = 2;
  static const _contextLimit = LlmException(
    LlmFailure.contextLimit,
    '本轮内容超过模型上下文预算',
  );

  final LlmClient client;

  Future<AgentTurn> run({
    required String system,
    required List<LlmMessage> messages,
    required AgentToolSet tools,
    required LlmRequestBudget budget,
    required LlmContextBudget contextBudget,
    ({String name, String? Function() summary})? requiredResult,
    void Function(String text)? onText,
  }) async {
    final transcript = _AgentTranscript(messages);
    tools.reserveHistory(transcript.messages);
    final text = _TurnText(onText);
    final schemas = tools.schemas;
    final model = LlmReplyReader(
      client: client,
      system: system,
      tools: schemas,
      budget: budget,
      onTextDelta: onText == null ? null : text.addDelta,
    );
    var stalledSteps = 0;
    final failedCalls = <String>{};
    var remaining =
        contextBudget.inputLimit - contextBudget.fixedTokens(system, schemas);
    for (final message in transcript.messages) {
      remaining -= contextBudget.messageTokens(message);
    }
    var closingForContext = false;
    String? correction;
    void requestCorrection() {
      text.discardPending();
      if (correction != null || closingForContext) {
        throw const LlmException(LlmFailure.badResponse, '没有取得有效的工具判定');
      }
      correction = requiredResult!.name;
    }

    try {
      while (true) {
        budget.check();
        if (remaining < 0) throw _contextLimit;
        final stalled = stalledSteps >= _maxStalledSteps;
        closingForContext |= remaining <= contextBudget.toolHeadroom;
        final allowTools = !stalled && !closingForContext;
        final reply = await model.read(
          List<LlmMessage>.unmodifiable(transcript.messages),
          allowToolCalls: allowTools,
          forceTool: correction,
        );
        budget.check();
        if (reply.truncated) {
          text.commit(reply.text);
          throw const LlmException(LlmFailure.truncated, '模型未完成回答');
        }

        if (!allowTools || reply.toolCalls.isEmpty) {
          if (requiredResult != null) {
            requestCorrection();
            continue;
          }
          text.commit(reply.text);
          if (reply.text.trim().isNotEmpty) {
            return AgentTurn.completed(text.committed);
          }
          if (closingForContext) throw _contextLimit;
          throw allowTools
              ? const LlmException(LlmFailure.badResponse, '模型未返回所需内容')
              : const LlmException(LlmFailure.toolStalled, '模型未根据已有结果完成回答');
        }

        final calls = tools.prepare(reply.toolCalls, budget);
        final canFinishWithText =
            reply.text.trim().isNotEmpty &&
            !calls.any((entry) => entry.tool is QueryTool);
        final assistant = transcript.assistantFor(reply, calls);
        var nextRemaining = remaining - contextBudget.messageTokens(assistant);
        final extra =
            nextRemaining - tools.reservedResultTokens(calls, contextBudget);
        if (extra < 0 && !canFinishWithText) {
          // 本步无法带回完整结果时，丢弃本步草稿并沿用已提交的上下文完成正文。
          text.discardPending();
          closingForContext = true;
          continue;
        }

        if (!canFinishWithText && requiredResult == null) {
          text.commit(reply.text);
        }
        final batch = await tools.execute(
          calls,
          budget,
          extraResultTokens: extra,
        );
        if (requiredResult != null) {
          if (requiredResult.summary() case final summary?) {
            text.commit(reply.text.trim().isEmpty ? summary : reply.text);
            return AgentTurn.completed(text.committed);
          }
          // 正式批改的草稿不能作为判定。查询后可续接，缺失或无效只纠正一次。
          if (!batch.continuesTurn || correction != null) {
            requestCorrection();
          } else {
            text.discardPending();
          }
        }
        // 已经暂存的批改等结果可随正文交付，其他提案失败不应让它们依赖下一次请求。
        final retryDraft =
            canFinishWithText &&
            !batch.continuesTurn &&
            !batch.madeProgress &&
            batch.hasRecoverableError &&
            extra >= 0;
        if (requiredResult == null && canFinishWithText && !retryDraft) {
          text.commit(reply.text);
          if (!batch.continuesTurn) return AgentTurn.completed(text.committed);
        }

        final results = [for (final outcome in batch.outcomes) outcome.message];
        for (final result in results) {
          nextRemaining -= contextBudget.messageTokens(result);
        }
        if (nextRemaining < 0) {
          if (!canFinishWithText || requiredResult != null) throw _contextLimit;
          if (retryDraft) text.commit(reply.text);
          return AgentTurn.completed(text.committed);
        }
        // 自纠前的草稿只留在模型上下文，避免同一段正文重复显示。
        if (retryDraft) text.discardPending();
        transcript.commitStep(assistant, results);
        remaining = nextRemaining;
        if (batch.madeProgress) {
          stalledSteps = 0;
          failedCalls.clear();
        } else {
          // 参数或工具变了的调用是修正中的尝试，只算一次新的失败；重复提交
          // 本轮已经失败过的调用才累计，连续两步后按停滞收束。
          final signatures = {for (final entry in calls) entry.signature};
          final repeated =
              signatures.isNotEmpty && signatures.every(failedCalls.contains);
          stalledSteps = repeated ? stalledSteps + 1 : 1;
          failedCalls.addAll(signatures);
        }
      }
    } on LlmException catch (error) {
      if (error.failure == LlmFailure.truncated) {
        if (text.committed.isNotEmpty) {
          return AgentTurn.truncated(text.committed);
        }
        rethrow;
      }
      final partial = text.finishPreview();
      if (error.failure == LlmFailure.cancelled || partial.isNotEmpty) {
        return AgentTurn.interrupted(partial, error);
      }
      rethrow;
    }
  }
}

/// 续接上下文只追加完成的助手消息及其整批工具结果。
class _AgentTranscript {
  _AgentTranscript(List<LlmMessage> history)
    : messages = uniqueById(
        history,
        (message) => message.id ?? message,
      ).toList();

  final List<LlmMessage> messages;

  LlmMessage assistantFor(LlmReply reply, List<PreparedToolCall> calls) {
    return LlmMessage(
      role: 'assistant',
      content: reply.text,
      toolCalls: [for (final entry in calls) entry.call],
    );
  }

  void commitStep(LlmMessage assistant, List<LlmMessage> results) {
    messages.addAll([assistant, ...results]);
  }
}

/// 面向界面的正文预览，独立于发给模型的上下文。
///
/// 回调最多每帧一次，页面再按帧合并：服务端已经把正文增量摊到稳定节奏上
/// （ADR-0116），这里再压到 40 毫秒会让每帧合进更多字，看起来仍是一段一段的。
class _TurnText {
  _TurnText(this.onText);

  final void Function(String text)? onText;
  final _clock = Stopwatch()..start();
  static const _interval = Duration(milliseconds: 16);
  String committed = '';
  final _pending = StringBuffer();
  String _visible = '';
  Duration _lastEmit = Duration.zero;

  bool get hasVisibleText => _visible.isNotEmpty;

  void addDelta(String delta) {
    _pending.write(delta);
    if (!hasVisibleText || _clock.elapsed - _lastEmit >= _interval) {
      _emit(_join(committed, _pending.toString()));
    }
  }

  void commit(String text) {
    committed = _join(committed, text);
    _pending.clear();
    if (hasVisibleText) _emit(committed);
  }

  void discardPending() {
    _pending.clear();
    if (hasVisibleText) _emit(committed);
  }

  String finishPreview() {
    _emit(_join(committed, _pending.toString()));
    return _visible;
  }

  void _emit(String text) {
    if (text == _visible) return;
    _visible = text;
    _lastEmit = _clock.elapsed;
    onText?.call(text);
  }

  static String _join(String prefix, String suffix) {
    final body = suffix.trim();
    if (prefix.isEmpty) return body;
    return body.isEmpty ? prefix : '$prefix\n\n$body';
  }
}
