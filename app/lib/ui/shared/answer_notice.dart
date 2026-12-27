import '../../ai/llm_client.dart';
import '../../domain/models/server_models.dart' show quotaMessage;
import '../../application/answer_outcome.dart';
import '../../application/attachment_service.dart';
import '../../application/buddy_actions.dart';
import '../../domain/rules/notices.dart';

/// 把回答收尾说明与这次没有保存的记忆并成一条：回答的情况在前，跳过的记忆在后。
///
/// 超长的记忆卡片仍留在回答下面，用户点“记下”时确认入口再给一次同样的说明；
/// 发送后先在提示里说清哪一条没有保存，避免同一句话只在点击后才出现。
String? mergeAnswerNotice(String? notice, Iterable<MemorySkip> skipped) {
  final parts = <String>[
    if (notice != null && notice.trim().isNotEmpty) notice.trim(),
    for (final skip in skipped) skip.message,
  ];
  return parts.isEmpty ? null : parts.join(' ');
}

/// 把回答收尾的提示状态写成界面说明。
///
/// 状态判断只用枚举与失败类型，句子只在这里定；应用层转达的具体原因
/// （[AnswerOutcome.detail]）只补进对应句子，不参与判断。
String? answerNoticeText(AnswerOutcome outcome) => _noticeText(
  notices: outcome.notices,
  failure: outcome.failure,
  quotaReason: outcome.quotaReason,
  detail: outcome.detail,
  omittedImages: outcome.omittedImages,
  keptPartial: outcome.fromModel,
);

/// 重新打开讨论时，按保存下来的提示状态写同一条说明。
String? savedAnswerNoticeText(
  SavedAnswerStatus status, {
  bool keptPartial = false,
}) => _noticeText(
  notices: status.notices,
  failure: status.failure,
  quotaReason: status.quotaReason,
  keptPartial: keptPartial,
);

String? _noticeText({
  required List<Notice> notices,
  LlmFailure? failure,
  QuotaExhaustedReason? quotaReason,
  String? detail,
  List<AttachmentOmissionReason> omittedImages = const [],
  bool keptPartial = false,
}) {
  final context = _NoticeContext(
    notices: notices,
    failure: failure,
    quotaReason: quotaReason,
    detail: detail,
    omittedImages: omittedImages,
    keptPartial: keptPartial,
  );
  final sentences = <String>[
    for (final notice in notices) ?_sentenceOf(notice, context),
  ];
  return sentences.isEmpty ? null : sentences.join(' ');
}

class _NoticeContext {
  const _NoticeContext({
    required this.notices,
    required this.failure,
    required this.quotaReason,
    required this.detail,
    required this.omittedImages,
    required this.keptPartial,
  });

  final List<Notice> notices;
  final LlmFailure? failure;
  final QuotaExhaustedReason? quotaReason;
  final String? detail;
  final List<AttachmentOmissionReason> omittedImages;
  final bool keptPartial;

  bool has(Notice notice) => notices.contains(notice);
}

String? _sentenceOf(Notice notice, _NoticeContext context) {
  switch (notice) {
    case Notice.modelConfigReadFailed:
      return '暂时无法读取在线讲解设置。';
    case Notice.modelNotConfigured:
      // 没有可发送内容时由下一句一并说明，不重复讲一遍模型未配置。
      if (context.has(Notice.noSendableContent)) return null;
      return '尚未登录知新服务，登录后可以重新回答。';
    case Notice.noSendableContent:
      return context.has(Notice.modelNotConfigured)
          ? '尚未登录知新服务，图片未发送；登录后可以重新回答。'
          : '没有可发送的图片，请更换图片或补充文字后重试。';
    case Notice.imagesUnavailable:
      return _omittedImagesText(context.omittedImages);
    case Notice.toolsUnavailable:
      return '这次回答没有附上出处或记忆建议。';
    case Notice.modelCallFailed:
      return answerFailureText(context.failure, context.quotaReason);
    case Notice.answerTruncated:
      return '回答被截断，已保留生成的部分。';
    case Notice.userStopped:
      return context.keptPartial ? '已停止生成，保留已生成部分。' : '已停止生成。';
    case Notice.generationInterrupted:
      return '生成中断（${context.detail ?? '连接中断'}），已保留已生成的部分。';
    case Notice.memorySaveFailed:
      return '记忆保存失败，回答已保存。';
  }
}

/// 首次回答与重新回答使用同一套说明。卡片已有重试按钮，只补充重试前需要做的事。
String answerFailureText(
  LlmFailure? failure,
  QuotaExhaustedReason? quotaReason, {
  bool retrying = false,
}) {
  final reason = switch (failure) {
    LlmFailure.notConfigured => '还没有登录知新服务',
    LlmFailure.auth => '登录已失效或没有访问权限，请重新登录后再试',
    LlmFailure.contactUnverified => '登录方式尚未验证，请联系服务管理员',
    LlmFailure.offline => '网络不可用，请检查网络连接',
    LlmFailure.timeout => '等待回答超时',
    LlmFailure.busy => '服务繁忙，请稍后再试',
    LlmFailure.quotaExhausted => quotaMessage(quotaReason?.name),
    LlmFailure.taskConflict => '问题已提交，请先在账号页核对积分明细，避免重复发送',
    LlmFailure.contextLimit => '内容过长，请缩短问题或减少图片',
    LlmFailure.modelNotAllowed => '所选模型暂不可用，请联系服务管理员',
    LlmFailure.badResponse => '无法读取这次回答',
    LlmFailure.toolUnsupported || LlmFailure.toolStalled => '搭子未能完成这次操作',
    LlmFailure.server => '在线讲解服务暂时出错',
    LlmFailure.truncated => '回答被截断',
    LlmFailure.refused => '搭子无法回答这个问题，请换一种问法',
    LlmFailure.cancelled => '已停止生成',
    LlmFailure.unknown || null => null,
  };
  final action = retrying ? '重新回答失败' : '回答失败';
  return reason == null ? '$action。' : '$action，$reason。';
}

String _omittedImagesText(List<AttachmentOmissionReason> reasons) {
  if (reasons.isEmpty) return '本次有图片没有发送。';
  final distinct = reasons.toSet().toList()
    ..sort((left, right) => left.index.compareTo(right.index));
  return '${distinct.map((reason) => reason.label).join('；')}。';
}
