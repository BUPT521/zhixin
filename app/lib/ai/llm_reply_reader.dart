import 'llm_client.dart';

/// 将一次完整的模型响应交给循环，正文增量可以提前用于展示。
class LlmReplyReader {
  LlmReplyReader({
    required this.client,
    required this.system,
    required this.tools,
    required this.budget,
    this.onTextDelta,
  }) : _streaming = onTextDelta != null;

  final LlmClient client;
  final String system;
  final List<LlmTool> tools;
  final LlmRequestBudget budget;
  final void Function(String delta)? onTextDelta;
  bool _streaming;

  Future<LlmReply> read(
    List<LlmMessage> messages, {
    required bool allowToolCalls,
    String? forceTool,
  }) async {
    budget.beginStep();
    try {
      return await _request(messages, allowToolCalls, forceTool);
    } finally {
      budget.endStep();
    }
  }

  Future<LlmReply> _request(
    List<LlmMessage> messages,
    bool allowToolCalls,
    String? forceTool,
  ) async {
    final progress = budget.cancelToken?.progress;
    progress?.report(AnswerPhase.thinking);
    if (_streaming) {
      final draft = _ReplyDraft();
      try {
        await for (final delta in client.stream(
          system: system,
          messages: messages,
          tools: tools,
          forceTool: forceTool,
          allowToolCalls: allowToolCalls,
          budget: budget,
        )) {
          budget.check();
          draft.add(delta);
          if (delta.text.isNotEmpty) {
            progress?.report(AnswerPhase.writing);
            onTextDelta!(delta.text);
          }
        }
        return draft.finish();
      } on LlmException catch (error) {
        if (error.failure != LlmFailure.badResponse || draft.hasOutput) rethrow;
        // 同一个模型步骤沿用原请求，后续步骤也使用普通请求。
        _streaming = false;
      }
    }
    return client.complete(
      system: system,
      messages: messages,
      tools: tools,
      forceTool: forceTool,
      allowToolCalls: allowToolCalls,
      budget: budget,
    );
  }
}

class _ReplyDraft {
  final _text = StringBuffer();
  final _calls = <int, _CallDraft>{};
  var _truncated = false;
  var hasOutput = false;

  void add(LlmDelta delta) {
    _text.write(delta.text);
    _truncated |= delta.truncated;
    hasOutput |= delta.hasOutput || delta.truncated;
    for (final call in delta.toolCalls) {
      _calls.putIfAbsent(call.index, _CallDraft.new).add(call);
    }
  }

  LlmReply finish() {
    final indexes = _calls.keys.toList()..sort();
    // 正文里的 DSML 标记由服务端上游适配层解析成标准 function_call 事件
    // （ADR-0156 决定 5），客户端这里只按标准流式增量拼接。
    return LlmReply(
      text: _text.toString().trim(),
      toolCalls: [
        if (!_truncated)
          for (final index in indexes)
            if (_calls[index]!.name.isNotEmpty) _calls[index]!.finish(),
      ],
      truncated: _truncated,
    );
  }
}

class _CallDraft {
  String id = '';
  String name = '';
  final arguments = StringBuffer();

  void add(LlmToolCallDelta delta) {
    if (delta.id case final value? when value.isNotEmpty) id = value;
    if (delta.name case final value? when value.isNotEmpty) name = value;
    if (delta.replaceArguments) arguments.clear();
    arguments.write(delta.arguments);
  }

  LlmToolCall finish() =>
      LlmToolCall(id: id, name: name, arguments: arguments.toString());
}
