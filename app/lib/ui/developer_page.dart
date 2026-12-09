import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'zhixin_switch.dart';

import '../ai/llm_client.dart';
import '../ai/llm_config.dart';
import '../app_scope.dart';
import '../application/account_service.dart';
import '../application/embedding_settings.dart';
import 'account_dialogs.dart';
import 'failure_feedback.dart';
import 'navigation.dart';
import 'settings_model_form.dart';
import 'settings_notices.dart';
import 'workspace_widgets.dart';
import 'zhixin_dialog.dart';
import 'zhixin_header.dart';
import 'zhixin_toast.dart';

/// 开发者模式：知新服务地址、模型代理密钥、语义索引与聊天模型配置。
///
/// 入口默认隐藏：在“关于”页连点版本号七次把开发者模式写到这台设备之后，设置页
/// 底部才出现这一行。页面本身不做权限判断，删除与关闭都在这里；关闭之后入口
/// 收起，已经保存的地址、模型与索引配置继续生效。
class DeveloperPage extends StatefulWidget {
  const DeveloperPage({super.key});

  @override
  State<DeveloperPage> createState() => _DeveloperPageState();
}

class _DeveloperPageState extends State<DeveloperPage> {
  /// 模型配置表单：两个输入框、图片开关与保存前的一次校验。
  final SettingsModelForm _form = SettingsModelForm();

  /// 每段操作的失败说明与首读失败的说明；呈现交给 [InlineNotice]。
  final SettingsNotices _notices = SettingsNotices();

  final ScrollController _scroll = ScrollController();

  AccountSnapshot? _account;

  /// 服务端允许的模型；登录且读得到时显示，作为模型名的参照。
  List<String> _serverModels = const [];

  /// 语义索引入口的副标题：没有可用来源时写“未启用”，否则写来源条数。
  bool _embeddingUsable = false;
  int? _embeddingSources;

  bool _loading = true;
  bool _busy = false;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _load(AppScope.of(context));
  }

  @override
  void initState() {
    super.initState();
    _notices.addListener(_onNoticesChanged);
  }

  @override
  void dispose() {
    _notices.removeListener(_onNoticesChanged);
    _notices.dispose();
    _form.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onNoticesChanged() {
    if (mounted) setState(() {});
  }

  /// 读本机保存的模型配置、账号与语义索引的规模。
  Future<void> _load(AppScopeState scope) async {
    try {
      final read = await scope.settings.edit.config();
      final config = read.valueOrNull;
      final configFailure = read.failureOrNull;
      final account = await scope.accountServices.account.snapshot();
      final embedding = await _readEmbeddingSummary(scope);
      if (!mounted) return;
      // 还在推入动画里时等动画结束再填，不在过渡中途换一次版面。
      await context.afterTransition();
      if (!mounted) return;
      setState(() {
        _account = account;
        _form.apply(config);
        _embeddingUsable = embedding.usable;
        _embeddingSources = embedding.sources;
        _loading = false;
      });
      // 服务端的模型列表用于字段下方的提示，要走一次网络；不挡住首屏。
      if (account.signedIn) unawaited(_loadServerModels(scope));
      if (configFailure != null && mounted) {
        _notices.setLoadFailure(
          describeFailureReason(
            context,
            configFailure,
            kind: 'settings_config_read',
            kept: '其他设置照常显示',
            next: '可以重新保存一次模型配置',
          ),
        );
      }
    } catch (error, stack) {
      if (!mounted) return;
      setState(() => _loading = false);
      _notices.setLoadFailure(
        describeFailure(
          context,
          error,
          stack,
          action: '读取开发者设置',
          kind: 'developer_read',
          kept: '现有设置没有改动',
          next: '可以点页面顶部重试',
        ),
      );
    }
  }

  /// 读服务端允许的聊天模型，只用于模型名下方的一行提示。
  Future<void> _loadServerModels(AppScopeState scope) async {
    var models = const <String>[];
    try {
      models = [
        // 嵌入模型给语义索引用，回答选不了，不放进这里的提示。
        for (final model in await scope.accountServices.account.models())
          if (model.isChat) model.id,
      ];
    } catch (_) {
      // 读不到时保持空，不影响地址、密钥与模型配置本身。
    }
    if (!mounted) return;
    setState(() => _serverModels = models);
  }

  Future<void> _retry() async {
    _notices.clearLoadFailure();
    setState(() => _loading = true);
    await _load(AppScope.of(context));
  }

  /// 语义索引是否可用与来源条数；读取失败时按没有索引状态处理。
  Future<EmbeddingSummary> _readEmbeddingSummary(AppScopeState scope) =>
      scope.settings.embedding.summary();

  /// 语义索引入口右侧的条数：索引没有开启时不写，开启但读不到时说明读取失败。
  String? get _embeddingCount {
    if (!_embeddingUsable) return null;
    final sources = _embeddingSources;
    return sources == null ? '读取失败' : '$sources 条来源';
  }

  Future<void> _openEmbedding() async {
    final scope = AppScope.of(context);
    await openEmbeddingSettings(context);
    if (!mounted) return;
    final embedding = await _readEmbeddingSummary(scope);
    if (!mounted) return;
    setState(() {
      _embeddingUsable = embedding.usable;
      _embeddingSources = embedding.sources;
    });
  }

  /// 失败留在触发操作的那一段卡片下方；一次性的结果只给短提示。
  void _report(SettingsArea area, String message, {bool failed = false}) {
    if (!mounted) return;
    if (!failed) {
      _notices.clear(area);
      showToast(context, message);
      return;
    }
    _notices.report(area, message);
  }

  Widget? _resultFor(SettingsArea area) {
    final result = _notices.widgetFor(area);
    if (result == null) return null;
    return Padding(
      padding: EdgeInsets.only(top: context.zhixin.space.sm),
      child: result,
    );
  }

  Future<void> _editServerAddress() async {
    final scope = AppScope.of(context);
    final saved = await editZhixinServerAddress(
      context,
      serverBaseUrl: _account?.serverBaseUrl ?? '',
      onSave: scope.configureServerBaseUrl,
    );
    if (!mounted || saved != true) return;
    await _load(scope);
    _report(SettingsArea.developer, '知新服务地址已保存');
  }

  /// 保存模型配置：只存模型名、上下文上限与图片开关，先确认已经登录。
  Future<void> _saveConfig() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final config = _form.read();
      await AppScope.of(context).settings.edit.saveConfig(config);
      if (!mounted) return;
      setState(() => _form.apply(config));
      _report(SettingsArea.model, '模型配置已保存，可以回到原来的讨论或题目重试');
    } on AccountSignedOut catch (error) {
      // 没有登录时先说明原因，再带着这次填的模型名去账号页；回来之后表单还在。
      if (!mounted) return;
      _report(SettingsArea.model, error.userMessage, failed: true);
      await _openAccount();
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        SettingsArea.model,
        describeFailure(
          context,
          error,
          stack,
          action: '保存模型配置',
          kind: 'settings_model_save',
          kept: '原来的配置没有改动',
          next: '可以再试一次',
        ),
        failed: true,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 测试连接：用当前登录账号的地址与令牌向知新服务发一次最小请求。
  Future<void> _testConfig() async {
    if (_busy) return;
    setState(() => _busy = true);
    _notices.report(SettingsArea.model, '正在测试连接…', tone: NoticeTone.info);
    try {
      final duration = await AppScope.of(context).settings.edit
          .testConfig(_form.read());
      if (!mounted) return;
      _report(SettingsArea.model, '连接成功，用时 ${duration.inSeconds} 秒');
    } on LlmException catch (error, stack) {
      if (!mounted) return;
      _report(
        SettingsArea.model,
        describeFailure(
          context,
          error,
          stack,
          action: '测试模型连接',
          kind: 'settings_connection',
          kept: '已保存的配置没有改动',
          next: error.failure == LlmFailure.modelNotAllowed
              ? '请选择服务端已启用的聊天模型后重试'
              : '可以检查登录状态与网络后重试',
        ),
        failed: true,
      );
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        SettingsArea.model,
        describeFailure(
          context,
          error,
          stack,
          action: '测试模型连接',
          kind: 'settings_connection',
          kept: '已保存的配置没有改动',
          next: '可以检查网络与登录状态后重试',
        ),
        failed: true,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearConfig() async {
    final confirmed = await confirmZhixin(
      context: context,
      title: '恢复默认模型配置',
      content: const Text('将清除本机覆盖的模型名、上下文上限与图片开关，恢复默认配置。'),
      confirmLabel: '恢复默认',
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    try {
      await AppScope.of(context).settings.edit.clearConfig();
      if (!mounted) return;
      setState(() => _form.apply(null));
      _report(SettingsArea.model, '已恢复默认模型 ${LlmConfig.defaultModel}');
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        SettingsArea.model,
        describeFailure(
          context,
          error,
          stack,
          action: '恢复默认模型配置',
          kind: 'settings_model_clear',
          kept: '原来的配置没有改动',
          next: '可以再试一次',
        ),
        failed: true,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 打开账号页；返回之后重新读登录状态，模型是否可用跟着变。
  Future<void> _openAccount() async {
    final scope = AppScope.of(context);
    await openAccount(context);
    if (!mounted) return;
    await _load(scope);
  }

  /// 关闭开发者模式：入口从设置页收起，已经保存的配置继续生效。
  Future<void> _disable() async {
    final confirmed = await confirmZhixin(
      context: context,
      title: '关闭开发者模式',
      content: const Text(
        '关闭之后，设置页不再显示开发者模式入口；已经保存的服务地址、模型与语义索引配置继续生效。'
        '要再次打开，可以在“关于”页连点版本号七次。',
      ),
      confirmLabel: '关闭',
    );
    if (!confirmed || !mounted) return;
    try {
      await AppScope.of(context).accountServices.account
          .setDeveloperMode(false);
      if (!mounted) return;
      showToast(context, '已关闭开发者模式');
      Navigator.of(context).maybePop();
    } catch (error, stack) {
      if (!mounted) return;
      // 关闭失败只是这一次没写成，用短提示即可，不在页顶另留一条说明。
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '关闭开发者模式',
          kind: 'developer_disable',
          kept: '开发者模式仍然打开',
          next: '可以再试一次',
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: const ZhixinHeader(title: Text('开发者模式'), showBack: true),
      child: Builder(
        builder: (context) => FadeIn(
          trigger: _loading,
          playOnInit: false,
          rise: false,
          child: _loading
              ? ListView(
                  controller: _scroll,
                  padding: theme.space.scrollInsets(context),
                  children: const [ListSkeleton(rows: 3, rowHeight: 96)],
                )
              : _content(context),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    final theme = context.zhixin;
    final signedIn = _account?.signedIn ?? false;
    final sections = <WidgetBuilder>[
      if (_notices.loadFailure case final failure?)
        (_) => InlineNotice(message: failure, onRetry: _retry),
      (_) => SectionHeading(
        title: '服务与密钥',
        subtitle: '这台设备连哪一套知新实例，以及账号的模型代理密钥。',
        first: true,
        // 登录状态决定这一节能不能改密钥，标题右侧先给出当前状态。
        action: StatusTag(
          signedIn ? '已登录' : '未登录',
          tone: signedIn ? TagTone.accent : TagTone.muted,
        ),
      ),
      (_) => GroupCard(
        children: [
          GroupRow(
            icon: FLucideIcons.globe,
            title: '知新服务地址',
            subtitle: _account?.serverLabel ?? '',
            onPress: _busy ? null : _editServerAddress,
          ),
          GroupRow(
            icon: FLucideIcons.keyRound,
            title: '知新 API Key',
            subtitle: signedIn ? '申请、查看和撤销模型代理密钥' : '登录账号后管理模型代理密钥',
            onPress: _busy
                ? null
                : signedIn
                ? () => openModelApiKeys(context)
                : _openAccount,
          ),
        ],
      ),
      if (_resultFor(SettingsArea.developer) case final notice?) (_) => notice,
      (_) => const SectionHeading(
        title: '模型与索引',
        subtitle: '聊天模型与语义索引都只影响这台设备；索引关闭时检索只按关键词与字面命中。',
      ),
      (_) => GroupCard(
        children: [
          GroupRow(
            icon: FLucideIcons.network,
            title: '语义索引',
            trailingText: _embeddingCount,
            suffix: StatusTag(
              _embeddingUsable ? '已启用' : '未启用',
              tone: _embeddingUsable ? TagTone.accent : TagTone.muted,
            ),
            onPress: _busy ? null : _openEmbedding,
          ),
        ],
      ),
      // 语义索引与模型配置同属这一节：两张卡片之间留一档间距，摆得开又看得出
      // 是一组，不贴着排。
      (_) => SizedBox(height: theme.space.md),
      (_) => _modelConfiguration(signedIn: signedIn),
      if (_resultFor(SettingsArea.model) case final notice?) (_) => notice,
      (_) => const SectionHeading(title: '关闭', subtitle: '入口收起之后，已经保存的配置继续生效。'),
      (_) => GroupCard(
        children: [
          GroupRow(
            icon: FLucideIcons.eyeOff,
            title: '关闭开发者模式',
            subtitle: '设置页不再显示这个入口；要再次打开，在“关于”页连点版本号七次。',
            destructive: true,
            onPress: _busy ? null : _disable,
          ),
        ],
      ),
    ];
    return ListView.builder(
      controller: _scroll,
      padding: theme.space.scrollInsets(context),
      itemCount: sections.length,
      itemBuilder: (context, index) => sections[index](context),
    );
  }

  /// 模型配置：当前模型与调用地址、两个输入框、图片开关与三个动作。
  ///
  /// 一张卡片从上到下按“现在用的是什么、改哪几项、改完做什么”排：标题行给出
  /// 模型与上下文上限的现值，调用地址装进一块浅底面板方便选中复制，中间是输入
  /// 框与开关，底部三个动作与上面的字段用一条分隔线隔开。
  Widget _modelConfiguration({required bool signedIn}) {
    final theme = context.zhixin;
    final muted = theme.text.bodySmall.copyWith(
      color: theme.colors.onSurfaceVariant,
    );
    final customized = _form.config != null;
    final model = _form.config?.model ?? LlmConfig.defaultModel;
    final window =
        _form.config?.contextWindowTokens ??
        LlmConfig.defaultContextWindowTokens;
    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.all(theme.space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                LeadingIcon(
                  FLucideIcons.cpu,
                  tone: customized ? TagTone.accent : TagTone.neutral,
                ),
                SizedBox(width: theme.space.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('模型配置', style: theme.text.titleSmall),
                      SizedBox(height: 2),
                      Text(
                        '当前 $model · 上下文 $window token',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: muted,
                      ),
                    ],
                  ),
                ),
                SizedBox(width: theme.space.sm),
                StatusTag(
                  customized ? '已自定义' : '默认模型',
                  tone: customized ? TagTone.accent : TagTone.neutral,
                ),
              ],
            ),
            if (signedIn) ...[
              SizedBox(height: theme.space.md),
              _endpointPanel(
                AccountService.responsesEndpoint(_account!.serverBaseUrl),
              ),
            ] else ...[
              SizedBox(height: theme.space.md),
              Align(
                alignment: Alignment.centerLeft,
                child: forui.FButton(
                  variant: forui.FButtonVariant.outline,
                  mainAxisSize: MainAxisSize.min,
                  onPress: _busy ? null : _openAccount,
                  prefix: const Icon(FLucideIcons.logIn),
                  child: const Text('登录或注册'),
                ),
              ),
            ],
            CardDivider(),
            forui.FTextField(
              control: .managed(controller: _form.model),
              label: const Text('模型名'),
              description: const Text(
                '留空使用 ${LlmConfig.defaultModel}，所选模型需要支持工具调用。',
              ),
            ),
            SizedBox(height: theme.space.md),
            forui.FTextField(
              control: .managed(controller: _form.contextWindow),
              keyboardType: TextInputType.number,
              label: const Text('模型上下文上限（token）'),
              description: const Text('按模型公布的上限填写，留空使用 65536。'),
            ),
            SizedBox(height: theme.space.gap),
            ZhixinSwitch(
              label: const Text('允许上传题目图片'),
              description: const Text('请求提示、讲解或读图时发送当前图片。'),
              value: _form.allowImages,
              onChange: (value) => setState(() => _form.setAllowImages(value)),
            ),
            if (_serverModels.isNotEmpty) ...[
              SizedBox(height: theme.space.sm),
              Text('服务端允许的模型：${_serverModels.join('、')}', style: muted),
            ],
            CardDivider(),
            Wrap(
              spacing: theme.space.sm,
              runSpacing: theme.space.sm,
              children: [
                forui.FButton(
                  mainAxisSize: MainAxisSize.min,
                  onPress: _busy ? null : _saveConfig,
                  child: const Text('保存'),
                ),
                forui.FButton(
                  variant: forui.FButtonVariant.outline,
                  mainAxisSize: MainAxisSize.min,
                  onPress: _busy ? null : _testConfig,
                  child: const Text('测试连接'),
                ),
                if (_form.config != null)
                  forui.FButton(
                    variant: forui.FButtonVariant.ghost,
                    mainAxisSize: MainAxisSize.min,
                    onPress: _busy ? null : _clearConfig,
                    child: const Text('恢复默认'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 调用地址：装进一块浅底面板，文字可以长按选中复制，与脚本里填的地址一字不差。
  Widget _endpointPanel(String url) {
    final theme = context.zhixin;
    final muted = theme.colors.onSurfaceVariant;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: theme.colors.surfaceContainerHigh,
        shape: RoundedSuperellipseBorder(borderRadius: theme.radius.control),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: theme.space.md,
          vertical: theme.space.sm,
        ),
        child: Row(
          children: [
            Icon(FLucideIcons.terminal, size: 16, color: muted),
            SizedBox(width: theme.space.sm),
            Expanded(
              child: SelectableText(
                url,
                maxLines: 1,
                style: theme.text.bodySmall.copyWith(color: muted),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
