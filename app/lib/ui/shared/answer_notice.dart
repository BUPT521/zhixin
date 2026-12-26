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
      return '读取配置失败，请点「重试」。';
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
      return '这次回答仅包含正文，不包含引用与记忆建议。';
    case Notice.modelCallFailed:
      return '回答失败${_failureSuffix(context.failure)}。'
          '${_modelNextStep(context.failure, context.quotaReason)}';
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

String _failureSuffix(LlmFailure? failure) =>
    failure == null || failure == LlmFailure.unknown
    ? ''
    : '（${shortTextOf(failure)}）';

/// 模型失败之后重新回答的下一步；按失败类型给，不重复读异常原文。
///
/// 额度用完再按具体原因分开：账号免费额度与积分不足都有购买积分的价值，服务预算
/// 用完与余额副本同步中只能等恢复，因此这几种不给购买入口。
String _modelNextStep(LlmFailure? failure, QuotaExhaustedReason? quotaReason) =>
    switch (failure) {
      LlmFailure.notConfigured => '登录后请点「重试」。',
      LlmFailure.auth => '请先登录并确认所用模型可用，再点「重试」。',
      LlmFailure.contactUnverified => '请联系服务管理员。',
      LlmFailure.offline || LlmFailure.timeout => '请检查网络后点「重试」。',
      LlmFailure.busy => '服务繁忙，请稍后点「重试」。',
      LlmFailure.quotaExhausted =>
        quotaReason == QuotaExhaustedReason.account ||
                quotaReason == QuotaExhaustedReason.points
            ? '${quotaMessage(quotaReason?.name)}，再点「重试」。'
            : '${quotaMessage(quotaReason?.name)}。',
      LlmFailure.taskConflict => '请先在账号页核对积分明细，避免重复发送。',
      LlmFailure.contextLimit => '请缩短问题或减少图片后，再点「重试」。',
      LlmFailure.modelNotAllowed => '当前服务未启用此模型，请联系管理员后再试。',
      LlmFailure.badResponse || LlmFailure.toolUnsupported => '未返回可用结果，请点「重试」。',
      _ => '请点「重试」。',
    };

String _omittedImagesText(List<AttachmentOmissionReason> reasons) {
  if (reasons.isEmpty) return '本次有图片没有发送。';
  final distinct = reasons.toSet().toList()
    ..sort((left, right) => left.index.compareTo(right.index));
  return '${distinct.map((reason) => reason.label).join('；')}。';
}
