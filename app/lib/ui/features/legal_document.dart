import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_scope.dart';
import '../../application/failure_notice.dart';
import '../../application/legal_document_service.dart';
import '../../platform/legal_assets.dart';
import '../../platform/onboarding_store.dart' show kTermsVersion;
import '../shared/failure_feedback.dart';
import 'legal_links.dart';
import '../shared/markdown_text.dart';
import 'navigation.dart';
import '../design/theme.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_toast.dart';

/// 应用内的用户须知或隐私政策正文。
///
/// 联网时优先从当前知新实例的 `/legal` 页面读取，改文案不用发版；请求失败时
/// 回退随包内置副本，离线或没有配置服务地址时也能读到全文（ADR-0154 决定 4）。
/// 两个出口都读不到时这一页才显示“重新加载”与“用浏览器打开”。读取发生在
/// 同意之前，请求不带账号与安装标识（ADR-0110）。
class LegalDocumentPage extends StatefulWidget {
  const LegalDocumentPage._({
    required this.kind,
    required this.allowAgree,
    required this.showsPrivacyLink,
    this.source,
  });

  /// 用户须知；用户还没有同意时页底给一个同意入口。
  factory LegalDocumentPage.terms({
    Key? key,
    bool allowAgree = true,
    LegalDocumentSource? source,
  }) => LegalDocumentPage._(
    kind: LegalDocumentKind.terms,
    allowAgree: allowAgree,
    showsPrivacyLink: true,
    source: source,
  );

  /// 隐私政策；这一页不再往下跳，也不在页底给同意入口。
  factory LegalDocumentPage.privacy({Key? key, LegalDocumentSource? source}) =>
      LegalDocumentPage._(
        kind: LegalDocumentKind.privacy,
        allowAgree: false,
        showsPrivacyLink: false,
        source: source,
      );

  final LegalDocumentKind kind;

  /// 还没同意时是否在页底给同意入口；引导的同意对话框自己带勾选框，打开文档时为假。
  final bool allowAgree;

  /// 用户须知页底部给一个跳到隐私政策的文字链。
  final bool showsPrivacyLink;

  /// 测试注入的正文来源；为空时按当前实例的服务地址读取。
  final LegalDocumentSource? source;

  @override
  State<LegalDocumentPage> createState() => _LegalDocumentPageState();
}

class _LegalDocumentPageState extends State<LegalDocumentPage> {
  final ScrollController _scroll = ScrollController();

  LegalDocumentSource? _source;
  bool _ownsSource = false;
  bool _loading = true;
  String? _text;
  String? _error;

  bool _agreeing = false;
  bool _agreedNow = false;
  String? _agreeError;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_source != null) return;
    final injected = widget.source;
    if (injected != null) {
      _source = injected;
    } else {
      final service = LegalDocumentService(
        minimumVersion: kTermsVersion,
        serverBaseUrl: AppScope.of(context).serverBaseUrl,
        bundled: loadBundledLegalDocument,
      );
      _source = service;
      _ownsSource = true;
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    _scroll.dispose();
    final source = _source;
    if (_ownsSource && source is LegalDocumentService) source.dispose();
    super.dispose();
  }

  /// 读一次正文；失败时留在这一页，由用户点“重新加载”再试。
  Future<void> _load() async {
    final source = _source;
    if (source == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final text = await source.load(widget.kind);
      if (!mounted) return;
      setState(() {
        _text = text;
        _loading = false;
      });
    } on LegalDocumentUnavailable catch (error) {
      if (!mounted) return;
      final uri = source.lastUri;
      setState(() {
        _error = failureNotice(
          error,
          action: '打开${widget.kind.title}',
          next: error.needsServerAddress
              ? '请检查服务地址后重新加载'
              : uri == null
              ? '请重新加载'
              : '请重新加载，或用浏览器打开',
        );
        _text = null;
        _loading = false;
      });
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _text = null;
        _error = describeFailure(
          context,
          error,
          stack,
          action: '打开${widget.kind.title}',
          kind: 'legal_document',
          next: '请检查网络后重新加载',
        );
      });
    }
  }

  /// 正文打不开时交给系统浏览器：应用里读不到，不代表这条地址也打不开。
  Future<void> _openInBrowser() async {
    final uri = _source?.lastUri;
    if (uri == null) return;
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        showToast(context, '没有可打开网页的应用，请复制地址到浏览器打开。');
      }
    } catch (error, stack) {
      if (!mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '用浏览器打开${widget.kind.title}',
        kind: 'legal_document_browser',
        next: '请复制地址到浏览器打开',
      );
    }
  }

  Future<void> _agree() async {
    if (_agreeing) return;
    setState(() {
      _agreeing = true;
      _agreeError = null;
    });
    try {
      await AppScope.of(context).agreeToTerms();
      if (!mounted) return;
      setState(() => _agreedNow = true);
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _agreeError = describeFailure(
          context,
          error,
          stack,
          action: '保存同意状态',
          kind: 'onboarding_consent',
          next: '请再点一次同意',
        );
      });
    } finally {
      if (mounted) setState(() => _agreeing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: ZhixinHeader(title: Text(widget.kind.title), showBack: true),
      child: Builder(
        builder: (context) => _loading
            ? ListView(
                controller: _scroll,
                padding: theme.space.scrollInsets(context, bottom: 48),
                children: const [DelayedListSkeleton(rows: 4)],
              )
            : _text == null
            ? _unavailable(context)
            : _document(context),
      ),
    );
  }

  /// 网页读不到时的整页说明：给出原因、这条地址与重新加载，不摆一份旧正文。
  Widget _unavailable(BuildContext context) {
    final theme = context.zhixin;
    final uri = _source?.lastUri;
    return ListView(
      controller: _scroll,
      padding: theme.space.scrollInsets(context, bottom: 48),
      children: [
        forui.FCard(
          child: Padding(
            padding: EdgeInsets.all(theme.space.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(
                  FLucideIcons.cloudOff,
                  size: 28,
                  color: theme.colors.onSurfaceVariant,
                ),
                SizedBox(height: theme.space.sm),
                Text('这一页暂时打不开', style: theme.text.titleMedium),
                SizedBox(height: theme.space.xs),
                Text(
                  _error ?? '请重新加载。',
                  style: theme.text.bodyMedium.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
                if (uri != null) ...[
                  SizedBox(height: theme.space.sm),
                  SelectableText(
                    uri.toString(),
                    style: theme.text.bodySmall.copyWith(
                      color: theme.colors.onSurfaceVariant,
                    ),
                  ),
                ],
                SizedBox(height: theme.space.md),
                forui.FButton(onPress: _load, child: const Text('重新加载')),
                if (uri != null) ...[
                  SizedBox(height: theme.space.xs),
                  Center(
                    child: forui.FButton(
                      variant: forui.FButtonVariant.ghost,
                      mainAxisSize: MainAxisSize.min,
                      onPress: _openInBrowser,
                      child: const Text('用浏览器打开'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _document(BuildContext context) {
    final theme = context.zhixin;
    final canAgree = widget.allowAgree && !NetworkAllowedScope.of(context);
    return ListView(
      controller: _scroll,
      // 正文从标题栏下面让出一档空白：标题由顶栏给出，正文原来开头的那行同名
      // 一级标题已经去掉，第一行直接贴到顶栏下面会像被截断了一截。
      padding: theme.space.scrollInsets(
        context,
        top: theme.space.lg,
        bottom: 48,
      ),
      children: [
        if (_source case LegalDocumentService(usingBundled: true))
          Padding(
            padding: EdgeInsets.only(bottom: theme.space.sm),
            child: Text(
              '当前显示应用内置的第 $kTermsVersion 版。',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ),
        MarkdownText(_withoutRepeatedTitle(_text!, widget.kind.title)),
        if (widget.showsPrivacyLink) ...[
          SizedBox(height: theme.space.lg),
          Center(
            child: LegalTextLink(
              label: '查看《隐私政策》',
              onPressed: () => openPrivacyPolicy(context),
            ),
          ),
        ],
        if (canAgree) ...[
          SizedBox(height: theme.space.lg),
          forui.FCard(
            child: Padding(
              padding: EdgeInsets.all(theme.space.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _agreedNow
                        ? '已同意当前版本，联网功能已恢复。'
                        : '当前仅在本机使用，同意后可恢复登录、检查更新与统计等联网功能。',
                    style: theme.text.bodyMedium,
                  ),
                  if (_agreeError case final error?) ...[
                    SizedBox(height: theme.space.sm),
                    InlineNotice(message: error),
                  ],
                  if (!_agreedNow) ...[
                    SizedBox(height: theme.space.md),
                    forui.FButton(
                      mainAxisSize: MainAxisSize.max,
                      onPress: _agreeing ? null : _agree,
                      child: AnimatedLabel(_agreeing ? '正在保存…' : '同意并恢复联网'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 去掉正文开头与这一页标题相同的一级标题。
///
/// 应用内的页面标题由顶栏给出，正文再写一行同名字会出现两个标题，一个在顶栏、
/// 一个在正文开头；浏览器直接打开同一份 Markdown 时没有顶栏，那一行就是页面的
/// 正文标题，所以只在应用内跳过，不在服务端删掉。首行不是一级标题、或者文字与
/// 页名不同时原样返回，章节标题与其它层级不受影响。
String _withoutRepeatedTitle(String markdown, String title) {
  final lines = markdown.split('\n');
  var index = 0;
  while (index < lines.length && lines[index].trim().isEmpty) {
    index += 1;
  }
  if (index == lines.length) return markdown;
  final heading = lines[index].trim();
  if (!heading.startsWith('# ')) return markdown;
  if (heading.substring(2).trim() != title) return markdown;
  return lines.skip(index + 1).join('\n');
}
