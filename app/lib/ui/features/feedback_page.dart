/// 应用内反馈页：正文必填，联系邮箱可选，可以附带本机诊断摘要；不要求登录。
///
/// 字段长度与格式先按服务端口径在本地核对一次，最终以服务端为准；成功后显示
/// 回执编号与时间，限流与网络失败保留已填写的内容并给重试。诊断摘要只提交
/// 用户在页面上看过的几行（启动次数与最近几条错误的来源、时间与摘要），不自动
/// 上传整份诊断记录（ADR-0025）。
///
/// 未同意当前版本的《用户须知》与《隐私政策》时页面不联网：提交按钮停用并说明
/// 原因，可以打开用户须知；已经填写的内容留在页面上，同意之后可以继续提交。
library;

import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/feedback_service.dart';
import '../../domain/models/server_models.dart';
import '../../domain/models/diagnostics.dart';
import '../../domain/rules/text.dart';
import '../../domain/rules/time_format.dart';
import '../../platform/app_info.dart';
import '../shared/failure_feedback.dart';
import 'navigation.dart';
import '../design/theme.dart';
import '../design/zhixin_form.dart';
import '../design/zhixin_switch.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_header.dart';

/// 反馈正文与服务端口径一致：去掉两端空白后 1 至 4000 字。
const int feedbackContentLimit = 4000;

/// 诊断摘要只包含最近几条错误，服务端按 65536 字节限制长度。
const int feedbackDiagnosticsEntries = 5;

class FeedbackPage extends StatefulWidget {
  const FeedbackPage({super.key, this.submit});

  /// 提交实现；测试换成固定回执或固定异常，生产走账号服务里的反馈入口。
  final FeedbackSubmitter? submit;

  @override
  State<FeedbackPage> createState() => _FeedbackPageState();
}

class _FeedbackPageState extends State<FeedbackPage> {
  final _content = TextEditingController();
  final _contact = TextEditingController();
  final ScrollController _scroll = ScrollController();

  bool _includeDiagnostics = false;
  bool _sending = false;
  Timer? _cooldown;

  /// 最近一次提交没通过时就地说明；[retryable] 为真时给“重试”按钮。
  String? _error;
  String? _contentError;
  String? _contactError;
  bool _retryable = false;

  /// 成功之后的回执；提交新的一条之前一直显示。
  ServerFeedbackReceipt? _receipt;

  CrashSummary? _summary;
  bool _summaryLoaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_summaryLoaded) return;
    _summaryLoaded = true;
    try {
      _summary = AppScope.of(context).crashLog.summary();
    } catch (_) {
      // 读不到本机诊断时按没有摘要处理，反馈本身照常可以提交。
    }
  }

  @override
  void dispose() {
    _cooldown?.cancel();
    _content.dispose();
    _contact.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 页面上预览、开关打开时提交的那几行诊断摘要。
  String get _diagnosticsText {
    final summary = _summary;
    if (summary == null) return '';
    final lines = <String>['启动次数：${summary.launches}'];
    if (summary.crashes.isEmpty) {
      lines.add('本机诊断里没有记录到错误。');
      return lines.join('\n');
    }
    lines.add(
      '最近 ${summary.crashes.length} 条错误（最多带 $feedbackDiagnosticsEntries 条）：',
    );
    for (final entry in summary.crashes.take(feedbackDiagnosticsEntries)) {
      final message = truncateCodePoints(entry.message, 120);
      lines.add('${formatDateTime(entry.at)} · ${entry.kind} · $message');
    }
    return lines.join('\n');
  }

  String? _validateContent() {
    final length = _content.text.trim().runes.length;
    if (length == 0) return '请先写反馈内容';
    if (length > feedbackContentLimit) {
      return '反馈内容最多 $feedbackContentLimit 字，请精简之后再提交';
    }
    return null;
  }

  Future<void> _submit() async {
    if (_sending || _cooldown != null) return;
    if (!NetworkAllowedScope.of(context)) {
      setState(() {
        _error = null;
        _retryable = false;
      });
      return;
    }
    final contact = _contact.text.trim();
    setState(() {
      _contentError = _validateContent();
      _contactError = contact.isNotEmpty && !looksLikeEmailAddress(contact)
          ? '联系邮箱格式不正确，请检查或留空'
          : null;
      _error = null;
      _retryable = false;
      _sending = _contentError == null && _contactError == null;
      // 新反馈开始提交后，上一条的成功回执不再代表当前结果。
      if (_sending) _receipt = null;
    });
    if (!_sending) return;
    final draft = FeedbackDraft(
      content: _content.text.trim(),
      contact: _contact.text.trim(),
      diagnostics: _includeDiagnostics ? _diagnosticsText : '',
      appVersion: appVersion,
    );
    try {
      final receipt = await (widget.submit ?? _defaultSubmit)(draft);
      if (!mounted) return;
      setState(() {
        _receipt = receipt;
        _error = null;
        // 提交成功之后清空输入，回执留在页面上；联系邮箱也清掉，避免带到下一条。
        _content.clear();
        _contact.clear();
      });
    } on FeedbackConsentRequired catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '${error.userMessage}。已经填写的内容还在';
        _retryable = false;
      });
    } on ServerProblem catch (error) {
      if (!mounted) return;
      setState(() {
        _error = _problemMessage(error);
        _retryable = error.code == 'offline';
        final seconds = error.retryAfterSeconds ?? 0;
        if (error.code == 'rate_limited' && seconds > 0) {
          _startCooldown(seconds);
        }
      });
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _error = describeFailure(
          context,
          error,
          stack,
          action: '提交反馈',
          kind: 'feedback_submit',
          kept: '已经填写的内容还在',
          next: retryNext,
        );
        _retryable = true;
      });
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<ServerFeedbackReceipt> _defaultSubmit(FeedbackDraft draft) =>
      AppScope.of(context).accountServices.feedback.submit(draft);

  void _startCooldown(int seconds) {
    _error = _cooldownMessage(seconds);
    _cooldown = Timer.periodic(const Duration(seconds: 1), (timer) {
      final remaining = seconds - timer.tick;
      setState(() {
        if (remaining <= 0) {
          timer.cancel();
          _cooldown = null;
          _error = null;
        } else {
          _error = _cooldownMessage(remaining);
        }
      });
    });
  }

  String _cooldownMessage(int seconds) => '提交过于频繁，请 $seconds 秒后再试。已经填写的内容还在';

  /// 服务端拒绝时按契约的 `code` 说明；限流带上服务端给的等待秒数。
  String _problemMessage(ServerProblem error) => switch (error.code) {
    'rate_limited' => '提交过于频繁，可以稍后再试。已经填写的内容还在',
    'offline' => '无法连接服务端，反馈没有提交。已经填写的内容还在，检查网络后可以重试',
    'invalid_request' => '服务端没有接受这次反馈，请检查正文与联系邮箱',
    'payload_too_large' => '反馈内容超过服务端允许的大小，请精简之后再提交',
    'unavailable' || 'upstream_failed' => '服务端暂时不可用，反馈没有提交。可以稍后再试',
    _ => '服务端没有完成这次提交。已经填写的内容还在',
  };

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final networkAllowed = NetworkAllowedScope.of(context);
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: const ZhixinHeader(title: Text('反馈'), showBack: true),
      child: Builder(
        builder: (context) => ListView(
          controller: _scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: theme.space.scrollInsets(context, top: theme.space.lg),
          children: [
            // 回执卡插在列表第一位，按高度展开，提交之后标题与表单不整块下移。
            ExpandReveal(
              visible: _receipt != null,
              animateOnInit: true,
              child: _receipt == null
                  ? const SizedBox.shrink()
                  : _receiptCard(theme, _receipt!),
            ),
            SectionHeading(
              title: '问题与建议',
              subtitle: '写清遇到的情况与期望的结果；不要求登录，也不绑定账号。',
              // 回执卡出现时标题不再算页面第一节，上方留白跟着换成节间的一档。
              first: _receipt == null,
            ),
            forui.FCard(
              child: Padding(
                padding: EdgeInsets.all(theme.space.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    forui.FTextField(
                      control: .managed(
                        controller: _content,
                        onChange: (_) {
                          if (_contentError != null) {
                            setState(() => _contentError = null);
                          }
                        },
                      ),
                      enabled: !_sending,
                      minLines: 5,
                      maxLines: 12,
                      label: ZhixinFieldLabel('正文', error: _contentError),
                      error: fieldErrorMarker(_contentError),
                      hint: '例如：在题目页按“下一步”没有反应，重开之后仍然一样',
                    ),
                    SizedBox(height: theme.space.gap),
                    forui.FTextField(
                      control: .managed(
                        controller: _contact,
                        onChange: (_) {
                          if (_contactError != null) {
                            setState(() => _contactError = null);
                          }
                        },
                      ),
                      enabled: !_sending,
                      keyboardType: TextInputType.emailAddress,
                      label: const Text('联系邮箱（可选）'),
                      hint: 'you@example.com',
                      description: FormMessage(
                        error: _contactError,
                        helper: '可以不填，填写时只用于回复这条反馈。',
                      ),
                      error: fieldErrorMarker(_contactError),
                    ),
                    SizedBox(height: theme.space.gap),
                    ZhixinSwitch(
                      label: const Text('附带本机诊断摘要'),
                      description: const Text(
                        '只提交下面预览的几行：启动次数与最近几条错误的来源、时间与摘要；'
                        '不含学习内容、文件路径与密钥，也不上传整份诊断记录。',
                      ),
                      value: _includeDiagnostics,
                      onChange: (value) {
                        if (_sending) return;
                        setState(() => _includeDiagnostics = value);
                      },
                    ),
                    // 打开开关后预览按高度展开，提交按钮与版本说明不整块跳下去。
                    ExpandReveal(
                      visible: _includeDiagnostics,
                      child: Padding(
                        padding: EdgeInsets.only(top: theme.space.sm),
                        child: DecoratedBox(
                          decoration: ShapeDecoration(
                            color: theme.colors.surfaceContainerHigh,
                            shape: RoundedSuperellipseBorder(
                              borderRadius: theme.radius.control,
                            ),
                          ),
                          child: Padding(
                            padding: EdgeInsets.all(theme.space.md),
                            child: Text(
                              _diagnosticsText,
                              style: theme.text.bodySmall,
                            ),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(height: theme.space.md),
                    Text(
                      '提交时会自动附带版本 $appVersionLabel 与平台 android。',
                      style: theme.text.bodySmall.copyWith(
                        color: theme.colors.onSurfaceVariant,
                      ),
                    ),
                    if (!networkAllowed) ...[
                      SizedBox(height: theme.space.md),
                      InlineNotice(
                        message: '同意《用户须知》与《隐私政策》之后才能提交反馈。已经填写的内容还在。',
                        tone: NoticeTone.info,
                        margin: EdgeInsets.zero,
                        actions: [
                          forui.FButton(
                            variant: forui.FButtonVariant.secondary,
                            size: forui.FButtonSizeVariant.sm,
                            mainAxisSize: MainAxisSize.min,
                            onPress: () => openUserTerms(context),
                            child: const Text('查看用户须知'),
                          ),
                        ],
                      ),
                    ],
                    SizedBox(height: theme.space.md),
                    forui.FButton(
                      onPress: _sending || _cooldown != null || !networkAllowed
                          ? null
                          : _submit,
                      child: Text(
                        _sending
                            ? '正在提交'
                            : _retryable
                            ? '重试'
                            : '提交反馈',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(height: theme.space.md),
            FormMessage(
              error: _error,
              helper: '反馈由维护者按保留期查看。反馈不关联账号，删除账号后仍会保留。',
            ),
          ],
        ),
      ),
    );
  }

  /// 提交成功的回执：编号与时间，下面说明维护者怎么处理。
  Widget _receiptCard(
    ZhixinTheme theme,
    ServerFeedbackReceipt receipt,
  ) => forui.FCard(
    child: Padding(
      padding: EdgeInsets.all(theme.space.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(FLucideIcons.circleCheck, color: theme.colors.primary),
              SizedBox(width: theme.space.sm),
              Text('反馈已提交', style: theme.text.titleSmall),
            ],
          ),
          SizedBox(height: theme.space.sm),
          Text('回执编号：${receipt.id}', style: theme.text.bodyMedium),
          Text(
            '提交时间：${receipt.createdAt == null ? '服务端暂未给出' : formatDateTime(receipt.createdAt!)}',
            style: theme.text.bodyMedium,
          ),
          SizedBox(height: theme.space.sm),
          Text(
            '如果填了联系邮箱，维护者可能按这个地址追问；没有填时只作为记录保留。',
            style: theme.text.bodySmall.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    ),
  );
}
