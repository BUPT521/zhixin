/// 应用内反馈：不要求登录，提交到当前知新服务地址（没有登录或没有
/// 自定义时是编译时的默认地址），服务端据此限流与保存（ADR-0025）。
///
/// 版本名与平台由页面从应用信息填入；字段长度与格式的服务端口径见
/// server/README.md 的“应用内反馈”，客户端先做一次同样的轻量核对，改动仍在
/// 服务端，两处不一致时以服务端为准。
library;

import '../data/cloud/server_client.dart';
import '../domain/models/server_models.dart';

/// 一条待提交的反馈：正文必填，联系邮箱、诊断摘要可选。
class FeedbackDraft {
  const FeedbackDraft({
    required this.content,
    required this.appVersion,
    this.contact = '',
    this.platform = 'android',
    this.diagnostics = '',
  });

  final String content;
  final String contact;
  final String diagnostics;
  final String appVersion;
  final String platform;
}

/// 还没有同意当前版本的《用户须知》与《隐私政策》时提交反馈会被拒绝。
///
/// 反馈属于要联网的功能，未同意之前应用不发出任何请求（02 第 3.1 节）；
/// [userMessage] 可以直接显示给用户，[FeedbackService] 在请求发出之前抛出它。
class FeedbackConsentRequired implements Exception {
  const FeedbackConsentRequired();

  String get userMessage => '同意《用户须知》与《隐私政策》之后才能提交反馈';

  @override
  String toString() => userMessage;
}

/// 提交反馈的入口；测试可以把它换成固定回执或固定异常。
typedef FeedbackSubmitter = Future<ServerFeedbackReceipt> Function(
  FeedbackDraft draft,
);

class FeedbackService {
  FeedbackService({
    required this.serverBaseUrl,
    this.clientFactory,
    this.timeout = const Duration(seconds: 30),
    bool Function()? networkAllowed,
  }) : _allowNetwork = networkAllowed;

  /// 当前知新服务地址，登录与否都可用。
  final Future<String> Function() serverBaseUrl;

  final ServerClientFactory? clientFactory;
  final Duration timeout;

  /// 是否已经同意当前版本的用户须知；没有传入时按允许处理，页面另有开关。
  final bool Function()? _allowNetwork;

  /// 当前是否允许联网；测试与组合根通过它接上同意状态。
  bool get networkAllowed => _allowNetwork?.call() ?? true;

  /// 提交一条反馈；网络与格式问题原样抛出，由页面按 [ServerProblem] 说明。
  ///
  /// 未同意须知时抛出 [FeedbackConsentRequired]，不发请求也不读服务地址。
  Future<ServerFeedbackReceipt> submit(FeedbackDraft draft) async {
    if (!networkAllowed) throw const FeedbackConsentRequired();
    final baseUrl = await serverBaseUrl();
    // 等地址的间隙里可能撤销了同意，发请求之前再核对一次。
    if (!networkAllowed) throw const FeedbackConsentRequired();
    return withServerClient(
      baseUrl,
      (client) => client.sendFeedback(
        content: draft.content,
        contact: draft.contact,
        appVersion: draft.appVersion,
        platform: draft.platform,
        diagnostics: draft.diagnostics,
      ),
      clientFactory: clientFactory,
      timeout: timeout,
    );
  }
}
