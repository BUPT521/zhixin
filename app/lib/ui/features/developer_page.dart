import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../design/zhixin_switch.dart';

import '../../ai/llm_client.dart';
import '../../ai/llm_config.dart';
import '../../app_scope.dart';
import '../../application/account_service.dart';
import '../../application/embedding_settings.dart';
import 'account_dialogs.dart';
import '../shared/failure_feedback.dart';
import 'navigation.dart';
import 'settings_model_form.dart';
import 'settings_notices.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_select.dart';
import '../design/zhixin_toast.dart';

/// 开发者模式：知新服务地址、模型代理密钥、聊天模型与语义索引。
///
/// 入口默认隐藏：在“关于”页连点版本号七次把开发者模式写到这台设备之后，设置页
/// 底部才出现这一行。页面本身不做权限判断，删除与关闭都在这里；关闭之后入口
/// 收起，已经保存的地址、模型与索引配置继续生效。
///
/// 版面按“先看现在是什么状态、再改哪一项”排：顶部一张状态卡把账号、实例、
/// 模型与索引的现值列在一起，下面按“实例”“模型”两节放可以改的地方，最底下
/// 才是关闭；密钥与语义索引各自有独立页面，这里只留一行入口与现值。
class DeveloperPage extends StatefulWidget {
  const DeveloperPage({super.key});

  @override
  State<DeveloperPage> createState() => _DeveloperPageState();
}

class _DeveloperPageState extends State<DeveloperPage> {
  /// 模型配置表单：模型名、上下文上限与图片开关，保存前校验一次。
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
  bool _testing = false;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _notices.addListener(_onNoticesChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _load(AppScope.of(context));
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
  Future<void> _load(AppScopeState scope, {bool reloadConfig = true}) async {
    try {
      final read = reloadConfig ? await scope.settings.edit.config() : null;
      final configFailure = read?.failureOrNull;
      final account = await scope.accountServices.account.snapshot();
      final embedding = await _readEmbeddingSummary(scope);
      if (!mounted) return;
      // 还在推入动画里时等动画结束再填，不在过渡中途换一次版面。
      await context.afterTransition();
      if (!mounted) return;
      setState(() {
        _account = account;
        if (read != null) _form.apply(read.valueOrNull);
        _embeddingUsable = embedding.usable;
        _embeddingSources = embedding.sources;
        _loading = false;
      });
      // 服务端的模型列表用于模型名下方的一行提示，要走一次网络；不挡住首屏。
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
          next: retryAtTop,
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

  bool get _signedIn => _account?.signedIn ?? false;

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
    _notices.reportResult(context, area, message, failed: failed);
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
      if (mounted && _signedIn) _notices.clear(SettingsArea.model);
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
          next: retryNext,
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
    setState(() {
      _busy = true;
      _testing = true;
    });
    _notices.clear(SettingsArea.model);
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
      if (mounted) {
        setState(() {
          _busy = false;
          _testing = false;
        });
      }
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
          next: retryNext,
        ),
        failed: true,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 从账号页返回后刷新登录状态，保留尚未成功保存的模型配置。
  Future<void> _openAccount() async {
    final scope = AppScope.of(context);
    await openAccount(context);
    if (!mounted) return;
    await _load(scope, reloadConfig: false);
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
          next: retryNext,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: const ZhixinHeader(title: Text('开发者模式'), showBack: true),
      child: DetailLoadingView(
        loading: _loading,
        controller: _scroll,
        builder: (context) => _content(context),
      ),
    );
  }

  Widget _content(BuildContext context) {
    final theme = context.zhixin;
    final sections = <WidgetBuilder>[
      if (_notices.loadFailure case final failure?)
        (_) => InlineNotice(message: failure, onRetry: _retry),
      (_) => _statusCard(context),
      if (_notices.resultFor(context, SettingsArea.developer)
          case final notice?)
        (_) => notice,
      (_) => const SectionHeading(
        title: '实例',
        subtitle: '这台设备连哪一套知新服务，以及调用它要用的密钥。',
        first: true,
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
            subtitle: _signedIn ? '申请、查看和撤销模型代理密钥' : '登录账号后管理模型代理密钥',
            onPress: _busy
                ? null
                : _signedIn
                ? () => openModelApiKeys(context)
                : _openAccount,
          ),
        ],
      ),
      (_) => const SectionHeading(title: '模型', subtitle: '聊天模型与语义索引都只影响这台设备。'),
      (_) => _modelConfiguration(context),
      (_) => SizedBox(height: theme.space.md),
      (_) => _modelActions(context),
      if (_notices.resultFor(context, SettingsArea.model) case final notice?)
        (_) => notice,
      (_) => GroupCard(
        children: [
          GroupRow(
            icon: FLucideIcons.network,
            title: '语义索引',
            subtitle: '按意思找记录用的嵌入来源与可发送范围。',
            trailingText: _embeddingCount,
            suffix: StatusTag(
              _embeddingUsable ? '已启用' : '未启用',
              tone: _embeddingUsable ? TagTone.accent : TagTone.muted,
            ),
            onPress: _busy ? null : _openEmbedding,
          ),
        ],
      ),
      (_) => const SectionHeading(title: '关闭', subtitle: '入口收起之后，已经保存的配置继续生效。'),
      (_) => _disableRow(context),
    ];
    return ListView.builder(
      controller: _scroll,
      padding: theme.space.scrollInsets(context),
      itemCount: sections.length,
      itemBuilder: (context, index) => sections[index](context),
    );
  }

  /// 状态卡：把改在别处的几项现值收在一处，省得往下翻。
  ///
  /// 第一行是登录状态与一句结论，往下按“账号、实例、模型、索引”四行列出现值；
  /// 最后两格写模型配置与上下文上限。整张卡只读，要改的地方都在下面的分组卡片
  /// 与模型配置里。
  Widget _statusCard(BuildContext context) {
    final theme = context.zhixin;
    final muted = theme.colors.onSurfaceVariant;
    final model = _form.config?.model ?? LlmConfig.defaultModel;
    final window =
        _form.config?.contextWindowTokens ??
        LlmConfig.defaultContextWindowTokens;

    Widget line(String label, String value) => Padding(
      padding: EdgeInsets.only(top: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 36,
            child: Text(
              label,
              style: theme.text.bodySmall.copyWith(color: muted),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurface,
              ),
            ),
          ),
        ],
      ),
    );

    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.all(theme.space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    _signedIn ? '已连接知新服务' : '只在本机使用',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.text.titleSmall,
                  ),
                ),
                SizedBox(width: theme.space.sm),
                // 标签比标题短也更要紧，宽度不够时先让标题省略。
                StatusTag(
                  _signedIn ? '已登录' : '未登录',
                  tone: _signedIn ? TagTone.accent : TagTone.muted,
                ),
              ],
            ),
            SizedBox(height: theme.space.sm),
            line('账号', _signedIn ? _account!.displayLabel : '不登录时只使用本机功能'),
            line('实例', _account?.serverLabel ?? '还没有填写服务地址'),
            line('模型', model),
            line('索引', _embeddingUsable ? '已启用' : '未启用'),
            CardDivider(),
            // 两格并排，标题、现值与说明上下排；现值与说明都只占一行，窄屏上
            // 随可用宽度缩写，不把这一行挤出卡片。
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    flex: 4,
                    child: _figure(
                      context,
                      label: '模型配置',
                      value: _form.customized ? '已自定义' : '默认',
                      hint: _form.customized ? '覆盖了模型名或开关' : '与默认一致',
                    ),
                  ),
                  SizedBox(width: theme.space.md),
                  Expanded(
                    flex: 5,
                    child: _figure(
                      context,
                      label: '上下文上限',
                      value: '$window',
                      hint: 'token',
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 关闭开发者模式的一行；放在页底，与上面的配置分开。
  Widget _disableRow(BuildContext context) => GroupCard(
    children: [
      GroupRow(
        icon: FLucideIcons.eyeOff,
        title: '关闭开发者模式',
        subtitle: '设置页不再显示这个入口；要再次打开，在“关于”页连点版本号七次。',
        destructive: true,
        onPress: _busy ? null : _disable,
      ),
    ],
  );

  /// 状态卡里的一格：标题、现值与一句说明。
  Widget _figure(
    BuildContext context, {
    required String label,
    required String value,
    required String hint,
  }) {
    final theme = context.zhixin;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.text.labelSmall.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
        SizedBox(height: 2),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.text.figures.copyWith(color: theme.colors.onSurface),
        ),
        // 说明排在下面，与另一格同一处起排；两格里的说明都占一行高，并排时
        // 现值与说明各成一条水平线。
        Text(
          hint,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.text.bodySmall.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  /// 上下文上限当前选中的档位；表单里不是给出的档位时按默认值显示。
  int get _windowValue {
    final input = _form.contextWindow.text.trim();
    final window = input.isEmpty
        ? LlmConfig.defaultContextWindowTokens
        : int.tryParse(input) ?? LlmConfig.defaultContextWindowTokens;
    return _windowOptions.containsKey(window)
        ? window
        : LlmConfig.defaultContextWindowTokens;
  }

  /// 只提供表单允许保存的档位，保留已保存的自定义上限。
  Map<int, String> get _windowOptions {
    final input = int.tryParse(_form.contextWindow.text.trim());
    const smaller = LlmConfig.defaultContextWindowTokens ~/ 2;
    return {
      LlmConfig.defaultContextWindowTokens:
          '${LlmConfig.defaultContextWindowTokens}（默认）',
      smaller: '$smaller',
      if (input != null &&
          input > 0 &&
          input <= LlmConfig.maxContextWindowTokens &&
          input != LlmConfig.defaultContextWindowTokens &&
          input != smaller)
        input: '$input',
    };
  }

  /// 模型配置：模型名、服务端给出的可选模型、上下文上限、图片开关与三个动作。
  ///
  /// 上下文上限做成选项而不是输入框：能让用户改的只有本机认得的几档，手填一个
  /// 数字既难核对该填多少，填错也只会在服务端拒绝时多绕一圈。
  Widget _modelConfiguration(BuildContext context) {
    final theme = context.zhixin;
    final muted = theme.colors.onSurfaceVariant;
    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.all(theme.space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            forui.FTextField(
              enabled: !_busy,
              control: .managed(controller: _form.model),
              label: const Text('模型名'),
              description: Text('留空使用 ${LlmConfig.defaultModel}；所选模型需要支持工具调用。'),
            ),
            // 可选模型要等一次服务端读取才回来，按高度展开，下面的选择器与
            // 保存按钮不整块跳下去。
            ExpandReveal(
              visible: _serverModels.isNotEmpty,
              animateOnInit: true,
              child: Padding(
                padding: EdgeInsets.only(top: theme.space.sm),
                child: Wrap(
                  spacing: theme.space.sm,
                  runSpacing: theme.space.xs,
                  children: [
                    for (final model in _serverModels.take(4))
                      _modelChoice(model),
                  ],
                ),
              ),
            ),
            SizedBox(height: theme.space.md),
            ZhixinSelect<int>(
              value: _windowValue,
              label: '上下文上限',
              description: '按模型公布的上限选择，超出空间时先缩短本次返回的原文。',
              options: _windowOptions,
              onChange: _busy
                  ? null
                  : (value) {
                      if (value == null) return;
                      setState(() {
                        _form.contextWindow.text =
                            value == LlmConfig.defaultContextWindowTokens
                            ? ''
                            : '$value';
                      });
                    },
            ),
            SizedBox(height: theme.space.md),
            ZhixinSwitch(
              label: const Text('允许上传题目图片'),
              description: const Text('请求提示、讲解或读图时发送当前图片。'),
              value: _form.allowImages,
              onChange: _busy
                  ? null
                  : (value) => setState(() => _form.setAllowImages(value)),
            ),
            if (!_signedIn) ...[
              SizedBox(height: theme.space.sm),
              Text(
                '登录之后才能用这套配置调用模型。',
                style: theme.text.bodySmall.copyWith(color: muted),
              ),
            ],
            // 这里只留主动作，占满一行；测试连接与恢复默认放进下面的分组卡片。
            // 标签取两个字：中文按钮标签按字节算宽度，字多了在最窄的那一档会
            // 超出按钮，而这一行在说明里已经写清保存的是什么。
            SizedBox(height: theme.space.md),
            forui.FButton(
              size: forui.FButtonSizeVariant.sm,
              onPress: _busy ? null : _saveConfig,
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
  }

  /// 模型配置的另外两个动作：测试连接与恢复默认，接在模型卡片后面。
  ///
  /// 每一行带一句说明，写清这一下会发生什么；恢复默认在已经是默认配置时不可点，
  /// 说明也跟着换成“没有需要清除的覆盖项”。
  Widget _modelActions(BuildContext context) => GroupCard(
    children: [
      GroupRow(
        icon: FLucideIcons.plugZap,
        title: '测试连接',
        leading: _testing
            ? Semantics(
                label: '正在测试连接',
                child: const SizedBox.square(
                  dimension: GroupRow.iconSize,
                  child: forui.FCircularProgress(size: .sm),
                ),
              )
            : null,
        subtitle: '用当前登录账号向知新服务发一次最小请求，只测不改。',
        onPress: _busy ? null : _testConfig,
      ),
      GroupRow(
        icon: FLucideIcons.rotateCcw,
        title: '恢复默认配置',
        subtitle: _form.customized
            ? '清除本机覆盖的模型名、上下文上限与图片开关。'
            : '现在是默认配置，没有需要清除的覆盖项。',
        onPress: _busy || !_form.customized ? null : _clearConfig,
      ),
    ],
  );

  /// 服务端给出的一个聊天模型：点一下填进模型名，省得手打拼错。
  Widget _modelChoice(String model) {
    final selected = _form.model.text.trim() == model;
    return Semantics(
      button: true,
      selected: selected,
      enabled: !_busy,
      child: forui.FTappable.static(
        onPress: _busy ? null : () => setState(() => _form.model.text = model),
        child: PressFeedback.dim(
          enabled: !_busy,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            child: Center(
              widthFactor: 1,
              child: StatusTag(
                model,
                tone: selected ? TagTone.accent : TagTone.neutral,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
