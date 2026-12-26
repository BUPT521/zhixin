import '../ai/ai_chat_service.dart';
import '../ai/buddy_prompt.dart';
import '../ai/llm_client.dart';
import '../ai/llm_config.dart';
import '../domain/models/chat_message.dart';
import '../domain/rules/notices.dart';
import 'attachment_service.dart';
import 'service_runtime.dart';
import 'user_failure.dart';

/// 读配置、备图并调用模型之后的结果。
///
/// 状态由 [notices] 给出，界面按枚举写说明；不再用提示文案的子串判断这次
/// 能不能重试、要不要去设置。
class BuddyAnswerRun {
  const BuddyAnswerRun({
    required this.config,
    required this.answer,
    this.notices = const [],
    this.omittedImages = const [],
    this.failure,
    this.quotaReason,
    this.notSent = false,
  });

  final LlmConfig? config;

  /// 模型给出的回答；没有可发送的内容、调用失败或模型没配置好时为空。
  final BuddyReply? answer;

  /// 配置读取、图片准备与调用失败合成的情况。
  final List<Notice> notices;

  /// 没有发送的图片原因。
  final List<AttachmentOmissionReason> omittedImages;

  /// 调用失败的类型；配置读取失败与没有可发送内容时为空。
  final LlmFailure? failure;

  /// 额度用完的具体原因；只有 [failure] 是 [LlmFailure.quotaExhausted] 时可能非空，
  /// 界面按它决定提示购买积分还是只说稍后再试。
  final QuotaExhaustedReason? quotaReason;

  /// 没有可发送的内容，本次没有调用模型。
  final bool notSent;

  /// 模型不可用：没有配置、配置读取失败或调用失败；界面据此给出重试入口。
  bool get modelFailed =>
      notices.contains(Notice.modelCallFailed) ||
      notices.contains(Notice.modelConfigReadFailed);

  /// 这次调用被用户停止：不算失败，调用方应停止后续批次，不再补发请求。
  bool get cancelled => failure == LlmFailure.cancelled;
}

/// 读取模型配置；读取失败按“未配置”处理，并给出统一的状态。
///
/// 讨论、作答、系统学习与重答原先各自 catch 配置读取失败，有的按未配置处理、
/// 有的把异常抛给界面；现在从这一处取，失败一律落成未配置与同一条状态。
Future<({LlmConfig? config, List<Notice> notices})> readModelConfig(
  BuddyAi ai, {
  ModelFailureRecorder? recordFailure,
}) async {
  final read = await ai.config();
  final failure = read.failureOrNull;
  if (failure != null) {
    recordFailure?.call(failure, StackTrace.current, kind: 'model_config_read');
    return (config: null, notices: const [Notice.modelConfigReadFailed]);
  }
  return (config: read.valueOrNull, notices: const <Notice>[]);
}

Future<BuddyAnswerRun> askBuddyModel({
  required BuddyAi ai,
  required String Function() filesDir,
  required BuddyContext context,
  required List<ChatMessage> history,
  required String prompt,
  required String text,
  required List<String> imagePaths,
  String? inputMessageId,
  LlmConfig? config,
  void Function(String text)? onPartial,
  LlmCancelToken? cancelToken,
  ModelFailureRecorder? recordFailure,
  bool requiresImages = false,
}) async {
  var current = config;
  var notices = <Notice>[];
  if (current == null) {
    final read = await readModelConfig(ai, recordFailure: recordFailure);
    current = read.config;
    notices.addAll(read.notices);
  }
  final configReadFailed = notices.contains(Notice.modelConfigReadFailed);
  final prepared = await AttachmentService(filesDir: filesDir).prepare(
    imagePaths,
    enabled: current?.allowImages ?? false,
    maxImages: context.attempt == null ? 2 : 6,
  );
  if (prepared.omitted.isNotEmpty) notices.add(Notice.imagesUnavailable);
  final modelReady = current?.isConfigured ?? false;

  // 有图但一张都发不出去、又没有可问的内容时不调用模型。作答依据检查只带
  // 一段固定的检查说明，题目本身只有图片时，没有一张图片发出去就没有可检查
  // 的内容，[requiresImages] 因此要求至少有一张图片。
  if ((context.mode == BuddyMode.grade && prepared.omitted.isNotEmpty) ||
      (prepared.images.isEmpty && (text.trim().isEmpty || requiresImages))) {
    if (!modelReady && !configReadFailed) {
      notices.add(Notice.modelNotConfigured);
    }
    notices.add(Notice.noSendableContent);
    return BuddyAnswerRun(
      config: current,
      answer: null,
      notices: notices,
      omittedImages: prepared.omitted,
      notSent: true,
    );
  }

  try {
    final answer = await ai.ask(
      context: context,
      history: history,
      text: prompt,
      inputMessageId: inputMessageId,
      images: prepared.images,
      onText: onPartial,
      cancelToken: cancelToken,
      configSnapshot: LlmConfigSnapshot(current),
    );
    return BuddyAnswerRun(
      config: current,
      answer: answer,
      notices: notices,
      omittedImages: prepared.omitted,
    );
  } on BuddySourcesChanged {
    throw const UserFailure('本轮资料或授权已变化，已停止继续发送，未保存回答。请核对后再试。');
  } on LlmException catch (error, stack) {
    // 取消是用户自己停下的，不算需要排障的失败。
    if (error.failure != LlmFailure.cancelled) {
      recordFailure?.call(error, stack, kind: 'model_call');
    }
    // 失败一律按调用失败说明：这次没有正文，说明与重试都在界面同一处。配置
    // 读取失败已经有自己的一条说明，不重复加；它的原因也不是“没有登录”。
    if (!configReadFailed && error.failure != LlmFailure.cancelled) {
      notices.add(Notice.modelCallFailed);
    }
    return BuddyAnswerRun(
      config: current,
      answer: null,
      notices: notices,
      omittedImages: prepared.omitted,
      failure: configReadFailed ? null : error.failure,
      quotaReason: error.quotaReason,
    );
  } catch (error, stack) {
    recordFailure?.call(error, stack, kind: 'model_call');
    notices.add(Notice.modelCallFailed);
    return BuddyAnswerRun(
      config: current,
      answer: null,
      notices: notices,
      omittedImages: prepared.omitted,
      failure: LlmFailure.unknown,
    );
  }
}
