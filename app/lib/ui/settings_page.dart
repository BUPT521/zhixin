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
import '../application/prefetch_results.dart';
import '../application/prefetch_service.dart';
import '../application/settings_service.dart';
import '../application/update_check_service.dart';
import '../domain/rules/time_policy.dart';
import '../platform/app_info.dart';
import 'accent_picker.dart';
import 'account_dialogs.dart';
import 'failure_feedback.dart';
import 'navigation.dart';
import 'live_view.dart';
import 'settings_model_form.dart';
import 'settings_notices.dart';
import 'update_notice.dart';
import 'zhixin_dialog.dart';
import 'workspace_widgets.dart';
import 'zhixin_form.dart';
import 'zhixin_header.dart';
import 'zhixin_segmented.dart';
import 'zhixin_select.dart';
import 'zhixin_toast.dart';

/// 设置：学习、外观、开发者模式、诊断与危险操作。
///
/// 只放偏好配置；服务地址、模型代理密钥、模型与语义索引统一收在默认关闭的
/// 开发者模式里，账号、记忆、人格、插件、数据版本与关于从底栏“我的”进入。
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, this.updates});

  /// 手动检查更新用的服务；测试注入固定清单，生产使用当前知新服务地址。
  final UpdateCheckService? updates;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  /// 模型配置表单：两个输入框、图片开关与保存前的一次校验。
  final SettingsModelForm _form = SettingsModelForm();

  /// 每段操作的失败说明与首读失败的说明；呈现交给 [InlineNotice]。
  final SettingsNotices _notices = SettingsNotices();

  final ScrollController _scroll = ScrollController();

  AccountSnapshot? _account;
  bool? _developerMode;

  /// 服务端允许的模型；登录且读得到时显示，作为模型名的参照。
  List<String> _serverModels = const [];

  /// 本页当前显示的深浅色与主题色：点选之后先换这两个字段，滑块与色块的对勾
  /// 立刻响应，控制器在动效走完之后才换主题，应用根那时才重建。
  ThemeMode _themeMode = ThemeMode.system;
  ZhixinAccent _themeAccent = kDefaultAccent;

  bool _reportCrashes = true;
  bool _reportUsage = true;

  /// 手动检查更新进行中：按钮禁用，副标题改成读取状态。
  bool _checkingUpdates = false;
  bool _loading = true;
  bool _busy = false;

  /// 语义索引入口的副标题：没有可用来源时写“未启用”，否则写来源条数。
  bool _embeddingUsable = false;
  int? _embeddingSources;

  bool _started = false;

  /// 首屏已经从预读结果填过；设置项的订阅第一次回来之前不再摆骨架。
  bool _prewarmed = false;

  /// 库里设置项的订阅：截止小时与拍照方式随写入更新（ADR-0014）。
  Stream<SettingsView>? _stream;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final scope = AppScope.of(context);
    _themeMode = scope.themeMode.value;
    _themeAccent = scope.themeAccent.value;
    // 从“我的”打开时，一级界面切进来之后已经在后台读过这一页的首屏；
    // 先填上，再让下面这一次完整读取刷新。
    final prewarm = scope.prefetch.take<SettingsPagePrewarm>(
      PrefetchKey.settings,
    );
    if (prewarm != null) {
      _account = prewarm.account;
      _serverModels = prewarm.models;
      _form.apply(prewarm.config.valueOrNull);
      _reportCrashes = prewarm.reportCrashes;
      _reportUsage = prewarm.reportUsage;
      _embeddingUsable = prewarm.embedding.usable;
      _embeddingSources = prewarm.embedding.sources;
      _loading = false;
      _prewarmed = true;
    }
    _stream = scope.settings.edit.watchSettings();
    _loadLocal(scope);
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

  /// 重新订阅设置项：拍照方式写在 app_meta 里，保存不形成提交、没有表通知，
  /// 因此保存之后换一条新流重读（ADR-0014）。
  void _reloadSettings() {
    _notices.clearLoadFailure();
    setState(() {
      _stream = AppScope.of(context).settings.edit.watchSettings();
    });
  }

  void _onSettings(SettingsView settings) {
    if (_notices.loadFailure == null) return;
    _notices.clearLoadFailure();
  }

  /// 点选深浅色：本页的选中态与滑块立刻换，整棵树等这两下动效走完再换主题。
  ///
  /// 换主题那一帧要重建整页，和滑块落位、按下回弹挤在一起就能看出卡；控制器
  /// 延后一段再改值，应用根到那时才重建，点选的反馈仍在按下的那一帧。写文件
  /// 失败时选中态退回控制器当前的值，由 [SettingsArea.appearance] 就地说明。
  Future<void> _selectThemeMode(ThemeMode value) async {
    if (value == _themeMode) return;
    final scope = AppScope.of(context);
    final delay = context.motionOf(const ZhixinMotion().standard);
    setState(() => _themeMode = value);
    try {
      await scope.themeMode.select(value, delay: delay);
    } catch (error, stack) {
      if (!mounted || !context.mounted) return;
      setState(() => _themeMode = scope.themeMode.value);
      _report(
        SettingsArea.appearance,
        describeFailure(
          context,
          error,
          stack,
          action: '保存外观',
          kind: 'settings_theme',
          kept: '当前外观没有改动',
          next: '可以再选一次',
        ),
        failed: true,
      );
    }
  }

  /// 点选主题色：对勾与描边立刻换到新色块，整棵树等对勾淡入之后再换色。
  Future<void> _selectThemeAccent(ZhixinAccent accent) async {
    if (accent == _themeAccent) return;
    final scope = AppScope.of(context);
    final delay = context.motionOf(const ZhixinMotion().standard);
    setState(() => _themeAccent = accent);
    try {
      await scope.themeAccent.select(accent, delay: delay);
    } catch (error, stack) {
      if (!mounted || !context.mounted) return;
      setState(() => _themeAccent = scope.themeAccent.value);
      _report(
        SettingsArea.appearance,
        describeFailure(
          context,
          error,
          stack,
          action: '保存主题色',
          kind: 'settings_accent',
          kept: '当前主题色没有改动',
          next: '可以再选一次',
        ),
        failed: true,
      );
    }
  }

  void _onSettingsError(Object error, StackTrace stack) {
    if (!mounted) return;
    final message = describeFailure(
      context,
      error,
      stack,
      action: '读取设置',
      kind: 'settings_read',
      kept: '现有设置没有改动',
      next: '可以在页面顶部重试',
    );
    _notices.setLoadFailure(message);
  }

  /// 读本机保存的模型配置与诊断设置，以及语义索引的规模。
  Future<void> _loadLocal(AppScopeState scope) async {
    try {
      final read = await scope.settings.edit.config();
      final config = read.valueOrNull;
      final configFailure = read.failureOrNull;
      final account = await scope.accountServices.account.snapshot();
      final developerMode = await scope.accountServices.account.developerMode();
      var serverModels = const <String>[];
      if (developerMode && account.signedIn) {
        try {
          serverModels = [
            // 嵌入模型给语义索引用，回答选不了，不放进这里的提示。
            for (final model in await scope.accountServices.account.models())
              if (model.isChat) model.id,
          ];
        } catch (_) {
          // 模型列表只用于提示；读不到时保持空，不打断设置页。
        }
      }
      final reportCrashes = await scope.settings.edit.crashReporting();
      final reportUsage = await scope.accountServices.activeReport.enabled();
      final embedding = await _readEmbeddingSummary(scope);
      if (!mounted) return;
      // 还没有预读结果且仍在推入动画里时，等过渡结束再填。
      if (!_prewarmed) await context.afterTransition();
      if (!mounted) return;
      setState(() {
        _account = account;
        _developerMode = developerMode;
        _serverModels = serverModels;
        _form.apply(config);
        _reportCrashes = reportCrashes;
        _reportUsage = reportUsage;
        _embeddingUsable = embedding.usable;
        _embeddingSources = embedding.sources;
        _loading = false;
      });
      if (configFailure != null && mounted) {
        _notices.setLoadFailure(
          describeFailureReason(
            context,
            configFailure,
            kind: 'settings_config_read',
            kept: '其他设置照常显示',
            next: '可以在开发者模式中重新保存模型配置',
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
          action: '读取设置',
          kind: 'settings_read',
          kept: '现有设置没有改动',
          next: '可以在页面顶部重试',
        ),
      );
    }
  }

  /// 顶部说明失败之后的重试：重新订阅库里设置项，并把本机配置再读一次。
  Future<void> _retry() async {
    _notices.clearLoadFailure();
    setState(() {
      _loading = true;
      _stream = AppScope.of(context).settings.edit.watchSettings();
    });
    await _loadLocal(AppScope.of(context));
  }

  /// 语义索引是否可用与来源条数；读取失败时按没有索引状态处理，不影响整页。
  Future<EmbeddingSummary> _readEmbeddingSummary(AppScopeState scope) =>
      scope.settings.embedding.summary();

  String get _embeddingSubtitle {
    if (!_embeddingUsable) return '未启用';
    final sources = _embeddingSources;
    return sources == null ? '索引状态暂时无法读取' : '$sources 条来源';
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

  /// 手动检查更新：与启动检查走同一套流程，结果就地说明；有更新时另弹提示。
  ///
  /// 同意用户须知之前应用不发出网络请求（02 第 3.1 节），启动检查已经按这个
  /// 开关跳过，手动检查也要挡住；入口在未同意时本来就是不可点的，这里防的是
  /// 按下之后、请求发出之前撤销同意或者界面状态变化。
  Future<void> _checkUpdates() async {
    if (_checkingUpdates) return;
    if (!AppScope.of(context).networkAllowed) {
      _report(SettingsArea.updates, '同意用户须知之后才能检查更新', failed: true);
      return;
    }
    setState(() => _checkingUpdates = true);
    _notices.clear(SettingsArea.updates);
    try {
      final service =
          widget.updates ?? AppScope.of(context).accountServices.updates;
      final result = await service.check();
      if (!mounted) return;
      switch (result.status) {
        case UpdateCheckStatus.upToDate:
          _report(
            SettingsArea.updates,
            result.noRelease ? '服务端还没有发布清单，暂时无法检查更新' : '已经是最新版本（$appVersion）',
          );
        case UpdateCheckStatus.failed:
          _report(SettingsArea.updates, result.failureMessage, failed: true);
        case UpdateCheckStatus.updateAvailable:
          final release = result.release!;
          _report(
            SettingsArea.updates,
            '有新版本 ${release.version}（构建号 ${release.build}），可以打开下载地址更新。',
          );
          await showUpdateNotice(context, result);
      }
    } finally {
      if (mounted) setState(() => _checkingUpdates = false);
    }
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

  /// 一段操作的结果：与上面那张卡片之间留一档，失败时才有的描边说明不会贴住
  /// 触发操作的控件；成功的一行小字同样与卡片分开。
  Widget? _resultFor(SettingsArea area) {
    final result = _notices.widgetFor(area);
    if (result == null) return null;
    return Padding(
      padding: EdgeInsets.only(top: context.zhixin.space.sm),
      child: result,
    );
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
    await _loadLocal(scope);
  }

  Future<void> _setDeveloperMode(bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    _notices.clear(SettingsArea.developer);
    try {
      final scope = AppScope.of(context);
      await scope.accountServices.account.setDeveloperMode(enabled);
      if (!mounted) return;
      setState(() => _developerMode = enabled);
      if (enabled) await _loadLocal(scope);
    } catch (_) {
      _report(SettingsArea.developer, '开发者模式设置未保存，请重试', failed: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editServerAddress() async {
    final scope = AppScope.of(context);
    final saved = await editZhixinServerAddress(
      context,
      serverBaseUrl: _account?.serverBaseUrl ?? '',
      onSave: scope.configureServerBaseUrl,
    );
    if (!mounted || saved != true) return;
    await _loadLocal(scope);
    _report(SettingsArea.developer, '知新服务地址已保存');
  }

  Future<void> _resetAll() async {
    final confirmed = await confirmZhixin(
      context: context,
      title: '清空全部记录',
      content: const Text(
        '将删除目标、题目、作答、事项、记忆、讨论记录、图片和保存的版本，'
        '以及本机语义索引，且无法撤销。模型配置与外观会保留，人格、截止时间'
        '等设置回到默认。确定清空？',
      ),
      confirmLabel: '清空',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    try {
      await AppScope.of(context).settings.edit.resetAllData();
      if (!mounted) return;
      _report(SettingsArea.danger, '本机记录已清空');
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        SettingsArea.danger,
        describeFailure(
          context,
          error,
          stack,
          action: '清空全部记录',
          kind: 'settings_reset',
          kept: '本机数据没有改动',
          next: '可以再试一次',
        ),
        failed: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return LiveView<SettingsView>(
      stream: _stream,
      onData: _onSettings,
      onError: _onSettingsError,
      builder: (context, settings, loading) {
        // 首读期间保留标题栏，内容用与卡片同高的骨架占位；预读结果已经填过
        // 首屏时直接显示，设置项的订阅回来再补。
        final waiting =
            _loading ||
            (loading && !_prewarmed && _notices.loadFailure == null);
        return DetailScaffold(
          primaryScrollController: _scroll,
          header: const ZhixinHeader(title: Text('设置'), showBack: true),
          child: Builder(
            builder: (context) => FadeIn(
              trigger: waiting,
              playOnInit: false,
              rise: false,
              child: waiting
                  ? ListView(
                      controller: _scroll,
                      padding: theme.space.scrollInsets(context),
                      children: const [ListSkeleton(rows: 3, rowHeight: 96)],
                    )
                  : _content(context, settings),
            ),
          ),
        );
      },
    );
  }

  Widget _modelConfiguration({required bool signedIn}) {
    final theme = context.zhixin;
    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.all(theme.space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text('模型配置', style: theme.text.titleSmall)),
                StatusTag(
                  _form.config == null ? '默认模型' : '已自定义',
                  tone: _form.config == null ? TagTone.muted : TagTone.accent,
                ),
              ],
            ),
            SizedBox(height: theme.space.sm),
            Text(
              signedIn
                  ? '当前模型为 ${_form.config?.model ?? LlmConfig.defaultModel}；请求发往知新服务。'
                  : '登录后可以通过当前知新服务调用模型。',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
            if (signedIn)
              Padding(
                padding: EdgeInsets.only(top: theme.space.xs),
                child: Text(
                  AccountService.responsesEndpoint(_account!.serverBaseUrl),
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ),
            if (!signedIn) ...[
              SizedBox(height: context.zhixin.space.sm),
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
            if (signedIn && _serverModels.isNotEmpty) ...[
              SizedBox(height: context.zhixin.space.xs),
              Text(
                '服务端允许的模型：${_serverModels.join('、')}',
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            ],
            SizedBox(height: context.zhixin.space.gap),
            forui.FTextField(
              control: .managed(controller: _form.model),
              label: const Text('模型名'),
              description: const Text(
                '留空使用 ${LlmConfig.defaultModel}，所选模型需要支持工具调用。',
              ),
            ),
            SizedBox(height: context.zhixin.space.gap),
            forui.FTextField(
              control: .managed(controller: _form.contextWindow),
              keyboardType: TextInputType.number,
              label: const Text('模型上下文上限（token）'),
              description: const Text('按模型公布的上限填写，留空使用 65536。'),
            ),
            SizedBox(height: context.zhixin.space.gap),
            ZhixinSwitch(
              label: const Text('允许上传题目图片'),
              description: const Text('请求提示、讲解或读图时发送当前图片。'),
              value: _form.allowImages,
              onChange: (value) => setState(() => _form.setAllowImages(value)),
            ),
            SizedBox(height: context.zhixin.space.md),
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

  Widget _content(BuildContext context, SettingsView? settings) {
    final theme = context.zhixin;
    final signedIn = _account?.signedIn ?? false;
    // 未同意用户须知时应用不联网，更新检查的入口一并停用（02 第 3.1 节）。
    final networkAllowed = AppScope.of(context).networkAllowed;
    // 首读失败时按默认值显示，原因写在页面顶部的就地说明里。
    final cutoff = settings?.cutoffHour ?? defaultDayCutoffHour;
    final systemCamera = settings?.useSystemCamera ?? false;
    final sections = <WidgetBuilder>[
      if (_notices.loadFailure != null)
        (_) => InlineNotice(message: _notices.loadFailure!, onRetry: _retry),
      (_) => const SectionHeading(
        title: '学习',
        subtitle: '每天的截止时间与拍照方式影响记录与拍题。',
        first: true,
      ),
      (_) => forui.FCard(
        child: Padding(
          padding: EdgeInsets.all(theme.space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ZhixinSelect<int>(
                value: cutoff,
                label: '每天的截止时间',
                description: '截止时刻前的凌晨记录计入前一天；保存后立即生效，可在数据版本页撤销。',
                options: {
                  for (var hour = 0; hour <= 6; hour++) hour: '$hour 点',
                },
                onChange: (value) async {
                  if (value == null) return;
                  try {
                    // 截止小时保存成一条提交，订阅随这次提交重读，界面不另外改值。
                    await AppScope.of(context).settings.edit
                        .saveCutoffHour(value);
                    _report(SettingsArea.learning, '每日截止时间已保存');
                  } catch (error, stack) {
                    if (!mounted || !context.mounted) return;
                    _report(
                      SettingsArea.learning,
                      describeFailure(
                        context,
                        error,
                        stack,
                        action: '保存每日截止时间',
                        kind: 'settings_cutoff',
                        kept: '截止时间保持原样',
                        next: '可以再选一次',
                      ),
                      failed: true,
                    );
                  }
                },
              ),
              SizedBox(height: theme.space.gap),
              ZhixinSwitch(
                label: const Text('拍照使用系统相机'),
                description: const Text(
                  '关闭时用应用内预览，按下快门直接进入框选；打开后画质交给相机应用，'
                  '部分机型拍完要多确认一次。',
                ),
                value: systemCamera,
                onChange: (value) async {
                  try {
                    await AppScope.of(context).settings.edit
                        .setUseSystemCamera(value);
                  } catch (error, stack) {
                    if (!mounted || !context.mounted) return;
                    _report(
                      SettingsArea.learning,
                      describeFailure(
                        context,
                        error,
                        stack,
                        action: '保存拍照方式',
                        kind: 'settings_camera',
                        kept: '拍照方式保持原样',
                        next: '可以再选一次',
                      ),
                      failed: true,
                    );
                    return;
                  }
                  if (!mounted) return;
                  // 拍照方式写在 app_meta 里，不形成提交、没有表通知；
                  // 保存成功之后换一条新流，开关随读到的新值更新。
                  _reloadSettings();
                },
              ),
            ],
          ),
        ),
      ),
      if (_resultFor(SettingsArea.learning) case final notice?) (_) => notice,
      (_) => const SectionHeading(title: '外观', subtitle: '深浅色与主题色立即生效，只保存在本机。'),
      (_) => forui.FCard(
        child: Padding(
          padding: EdgeInsets.all(theme.space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ZhixinFormField(
                label: '深浅色',
                child: ZhixinSegmented<ThemeMode>(
                  selected: _themeMode,
                  onChanged: _selectThemeMode,
                  segments: const [
                    ZhixinSegment(value: ThemeMode.system, label: '跟随系统'),
                    ZhixinSegment(value: ThemeMode.light, label: '浅色'),
                    ZhixinSegment(value: ThemeMode.dark, label: '深色'),
                  ],
                ),
              ),
              const CardDivider(),
              AccentPicker(
                selected: _themeAccent,
                onSelected: _selectThemeAccent,
              ),
            ],
          ),
        ),
      ),
      if (_resultFor(SettingsArea.appearance) case final notice?) (_) => notice,
      (_) => const SectionHeading(
        title: '开发者模式',
        subtitle: '服务地址、模型代理密钥、模型与语义索引只在这里显示；关闭后入口收起，已经保存的设置继续生效。',
      ),
      (_) => forui.FCard(
        child: Padding(
          padding: EdgeInsets.all(theme.space.lg),
          child: ZhixinSwitch(
            label: const Text('启用开发者模式'),
            description: const Text('按设备保存；日常使用不需要打开。'),
            value: _developerMode ?? false,
            onChange: _busy || _developerMode == null
                ? null
                : _setDeveloperMode,
          ),
        ),
      ),
      if (_resultFor(SettingsArea.developer) case final notice?) (_) => notice,
      // 开发者模式打开之后多出来的几组按高度展开，关掉时同样平滑收起：这几组
      // 插在“诊断与隐私”前面，直接增删会让下面的内容整块跳一下。
      (_) => ExpandReveal(
        visible: _developerMode == true,
        child: _developerMode != true
            ? const SizedBox.shrink()
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(height: theme.space.sm),
                  GroupCard(
                    children: [
                      GroupRow(
                        icon: FLucideIcons.network,
                        title: '语义索引',
                        trailingText: _embeddingSubtitle,
                        onPress: _busy ? null : _openEmbedding,
                      ),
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
                  SizedBox(height: theme.space.md),
                  _modelConfiguration(signedIn: signedIn),
                  ?_resultFor(SettingsArea.model),
                ],
              ),
      ),
      (_) => const SectionHeading(title: '诊断与隐私'),
      (_) => forui.FCard(
        child: Padding(
          padding: EdgeInsets.all(theme.space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ZhixinSwitch(
                label: const Text('发送崩溃报告'),
                description: const Text(
                  '错误类型、分类与代码位置；不含学习内容。关闭之后立即停止上报，'
                  '本机诊断记录仍单独保存。',
                ),
                value: _reportCrashes,
                onChange: (value) async {
                  final previous = _reportCrashes;
                  final settings = AppScope.of(context).settings.edit;
                  setState(() => _reportCrashes = value);
                  try {
                    await settings.setCrashReporting(value);
                  } catch (_) {
                    if (!context.mounted) return;
                    setState(() => _reportCrashes = previous);
                    _report(
                      SettingsArea.diagnostics,
                      '设置没有保存，可以再试一次',
                      failed: true,
                    );
                  }
                },
              ),
              const CardDivider(),
              ZhixinSwitch(
                label: const Text('匿名使用统计'),
                description: const Text(
                  '每天最多一次安装标识、应用版本与平台，不含学习内容，也不与账号关联；'
                  '登录之后由服务端按请求日期统计。关闭之后不再上报。',
                ),
                value: _reportUsage,
                onChange: (value) async {
                  final previous = _reportUsage;
                  setState(() => _reportUsage = value);
                  try {
                    await AppScope.of(context).accountServices.activeReport
                        .setEnabled(value);
                  } catch (_) {
                    if (!context.mounted) return;
                    setState(() => _reportUsage = previous);
                    _report(
                      SettingsArea.diagnostics,
                      '设置没有保存，可以再试一次',
                      failed: true,
                    );
                  }
                },
              ),
            ],
          ),
        ),
      ),
      if (_resultFor(SettingsArea.diagnostics) case final notice?)
        (_) => notice,
      (_) => SizedBox(height: theme.space.sm),
      (_) => GroupCard(
        children: [
          GroupRow(
            icon: FLucideIcons.shieldCheck,
            title: '用户须知与隐私政策',
            subtitle: AppScope.of(context).networkAllowed
                ? '已同意当前版本；登录、云同步与自动检查更新可用。'
                : '现在只在本机使用；同意之后恢复匿名上报、更新检查与登录。',
            onPress: () => openUserTerms(context),
          ),
        ],
      ),
      (_) => const SectionHeading(title: '更新'),
      (_) => GroupCard(
        children: [
          GroupRow(
            icon: FLucideIcons.refreshCw,
            title: '检查更新',
            subtitle: !networkAllowed
                ? '同意用户须知之后才能检查更新'
                : _checkingUpdates
                ? '正在读取发布清单…'
                : null,
            trailingText: networkAllowed && !_checkingUpdates
                ? appVersionLabel
                : null,
            suffix: _checkingUpdates
                ? const forui.FCircularProgress(size: .sm)
                : null,
            onPress: !networkAllowed || _busy || _checkingUpdates
                ? null
                : _checkUpdates,
          ),
        ],
      ),
      if (_resultFor(SettingsArea.updates) case final notice?) (_) => notice,
      (_) => const SectionHeading(title: '危险操作'),
      (_) => GroupCard(
        children: [
          GroupRow(
            icon: FLucideIcons.trash2,
            title: '清空全部记录',
            subtitle: '删除本机学习记录、图片与语义索引；保留账号、模型配置与外观。',
            destructive: true,
            onPress: _busy ? null : _resetAll,
          ),
        ],
      ),
      if (_resultFor(SettingsArea.danger) case final notice?) (_) => notice,
    ];
    return ListView.builder(
      controller: _scroll,
      padding: theme.space.scrollInsets(context),
      itemCount: sections.length,
      itemBuilder: (context, index) => sections[index](context),
    );
  }
}
