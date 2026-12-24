import '../ai/ai_chat_service.dart';
import '../ai/buddy_prompt.dart';
import '../ai/llm_client.dart';
import '../ai/llm_config.dart';
import '../domain/models/chat_message.dart';
import '../domain/models/chat_message_payload.dart';
import 'answer_outcome.dart';
import 'buddy_answer.dart';
import 'context_service.dart';
import 'service_runtime.dart';
import 'user_failure.dart';

/// 一次回答的收尾结果：模型原始结果、统一状态、可用性判断与本轮材料页。
class AnswerRun {
  const AnswerRun({
    required this.run,
    required this.outcome,
    required this.usedPages,
  });

  final BuddyAnswerRun run;
  final AnswerOutcome outcome;

  /// 本轮真正提供过的材料页；停止、中断与截断的回答同样记下，重试时接着用。
  final List<ChatUsedPage> usedPages;

  /// 模型给出的回答；没有可发送内容、配置读取失败或调用失败时为空。
  BuddyReply? get answer => run.answer;

  /// 模型回答完整可用：下一步建议、引用与记忆卡片只在可用时取。
  bool get usable => outcome.usable;
}

/// 一次回答要交给模型的问题、历史与本轮材料。
///
/// 讨论与作答原先各自把同一组长参数交给 [runAnswer]，两边只有历史、提示词、
/// 输入标识与图片来源不同：讨论带当前讨论之前的历史与输入消息标识，作答不带
/// 历史、提示词按模式生成，图片来自题目原图。请求对象把这些差异收在一处，其余
/// 字段由两边共用。
class AnswerRequest {
  const AnswerRequest({
    required this.context,
    this.history = const [],
    required this.prompt,
    required this.text,
    this.imagePaths = const [],
    this.requiresImages = false,
    this.inputMessageId,
    this.config,
    this.onPartial,
    this.cancelToken,
  });

  /// 本轮上下文：题目、记忆、材料页与带回结论的依据都由它给出。
  final BuddyContext context;

  /// 讨论之前的历史消息；作答路径为空。
  final List<ChatMessage> history;

  /// 发给模型的提示词：讨论是用户原话，作答是当前模式的说明。
  final String prompt;

  /// 本次问题的文字内容，用于判断有没有可发送的内容。
  final String text;

  /// 本轮随问题一起发送的图片：讨论是用户所选或上一轮的图片，作答是题目原图。
  final List<String> imagePaths;

  /// 本轮必须有图片才能回答：题目只有图片且题干为空时，一张题图都没有发出去
  /// 就没有可核对的内容，这次求助按“没有可发送的内容”收尾。
  final bool requiresImages;

  /// 本轮用户消息的标识；作答路径没有这一项。
  final String? inputMessageId;

  /// 已经读到的模型配置；为空时在调用前读取。
  final LlmConfig? config;

  /// 模型正文的增量回调。
  final void Function(String text)? onPartial;

  /// 用户取消这次回答的令牌。
  final LlmCancelToken? cancelToken;
}

/// 走完一轮回答：调用模型、核对数据代次、收敛成统一状态并算出本轮材料页。
///
/// 讨论与作答原先各写一段收尾，判断条件已经分叉：讨论要求 `fromModel` 且没有
/// 截断，作答只查停止、中断与截断，还把 `modelFailed` 写死为假，`usedPages`
/// 的计算也逐字重复。三条路径（讨论、作答、系统学习）现在只有历史、图片与
/// 落库的差异，收尾状态一律从这里取。
///
/// 模型没有给出回答时不写正文：失败说明与恢复入口由界面按 [AnswerOutcome.failure]
/// 与 `notices` 给出，重试沿用原问题。
Future<AnswerRun> runAnswer({
  required BuddyAi ai,
  required String Function() filesDir,
  required ServiceRuntime runtime,
  required int requestEpoch,
  required AnswerRequest request,
}) async {
  // 组装历史和材料期间发生换库时，旧问题不再发送。
  ensureAnswerEpoch(runtime, requestEpoch);
  final onPartial = request.onPartial;
  var visible = '';
  final run = await askBuddyModel(
    ai: ai,
    filesDir: filesDir,
    context: request.context,
    history: request.history,
    prompt: request.prompt,
    text: request.text,
    imagePaths: request.imagePaths,
    requiresImages: request.requiresImages,
    inputMessageId: request.inputMessageId,
    config: request.config,
    onPartial: onPartial == null
        ? null
        : (text) {
            // 回调给出当前整段可见正文，停止时只保留最后一份。
            visible = text;
            onPartial(text);
          },
    cancelToken: request.cancelToken,
    recordFailure: runtime.recordFailure,
  );
  // 等待模型期间可能发生了整库恢复或清空：迟到的回答不再写回新数据。
  ensureAnswerEpoch(runtime, requestEpoch);
  // 无工具的普通请求取消时抛出异常，流式请求则返回 stopped。
  // 两条路径按相同的停止状态保存，保留本轮材料页供重试。
  final answer = run.cancelled
      ? BuddyReply(text: visible, stopped: true)
      : run.answer;
  final outcome = answer == null
      ? AnswerOutcome(
          text: '',
          fromModel: false,
          stopped: false,
          interrupted: false,
          modelFailed: run.modelFailed,
          notices: run.notices,
          omittedImages: run.omittedImages,
          failure: run.failure,
          quotaReason: run.quotaReason,
        )
      : interpretModelAnswer(
          answer,
          notices: run.notices,
          omittedImages: run.omittedImages,
          failure: run.cancelled ? null : run.failure,
          quotaReason: run.quotaReason,
        );
  return AnswerRun(
    run: run,
    outcome: outcome,
    usedPages: answer == null
        ? const <ChatUsedPage>[]
        : usedPagesOf(
            request.context,
            answer.providedSources,
            currentPage: request.context.materialPage?.pageKey,
          ),
  );
}

/// 回答路径共用的数据代次检查：整库恢复、导入或清空之后，旧请求不再写回。
///
/// 讨论、作答与系统学习原先各写一份，失败说明也各不相同；三处现在共用这一条，
/// 说明统一为“请重新打开这条记录后再试”。
void ensureAnswerEpoch(ServiceRuntime runtime, int expected) {
  if (runtime.dataEpoch != expected) {
    throw const UserFailure('数据已恢复或清空，请重新打开这条记录后再试。');
  }
}
