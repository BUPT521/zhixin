import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../design/zhixin_switch.dart';

import '../../app_scope.dart';
import '../../application/settings_service.dart';
import '../../application/update_check_service.dart';
import '../../platform/app_info.dart';
import '../design/accent_picker.dart';
import '../shared/failure_feedback.dart';
import 'navigation.dart';
import '../shared/live_view.dart';
import 'settings_notices.dart';
import 'study_surface.dart';
import 'update_notice.dart';
import '../design/zhixin_dialog.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_header.dart';

/// 设置：外观、学习偏好、隐私与更新、危险操作。
///
/// 只放日常偏好；对话与学习风格、账号与备份入口在底栏“我的”。服务地址、
/// 模型代理密钥、模型与语义索引留在开发者模式里，解锁之后才在页底出现一行。
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, this.updates});

  /// 手动检查更新用的服务；测试注入固定清单，生产使用当前知新服务地址。
  final UpdateCheckService? updates;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage>
    with WidgetsBindingObserver {
  /// 每段操作的失败说明与首读失败的说明；呈现交给 [InlineNotice]。
  final SettingsNotices _notices = SettingsNotices();

  final ScrollController _scroll = ScrollController();

  /// 开发者模式是否已经解锁；解锁之后页底才出现入口。
  bool? _developerMode;

  /// 本页当前显示的深浅色与主题色：点选之后先换这两个字段，滑块与色块的对勾
  /// 立刻响应，控制器在动效走完之后才换主题，应用根那时才重建。
  ThemeMode _themeMode = ThemeMode.system;
  ZhixinAccent _themeAccent = kDefaultAccent;

  bool _reporting = false;
  NotificationStatus? _notificationStatus;

  /// 手动检查更新进行中：按钮禁用，行尾箭头换成进度指示。
  bool _checkingUpdates = false;
  bool _loading = true;

  bool _started = false;

  /// 首屏已经从预读结果填过；设置项的订阅第一次回来之前不再摆骨架。
  final bool _prewarmed = false;

  /// 库里设置项的订阅：拍照方式随写入更新（ADR-0014）。
  Stream<SettingsView>? _stream;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final scope = AppScope.of(context);
    _themeMode = scope.themeMode.value;
    _themeAccent = scope.themeAccent.value;
    _stream = scope.settings.edit.watchSettings();
    _loadLocal(scope);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _notices.addListener(_onNoticesChanged);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notices.removeListener(_onNoticesChanged);
    _notices.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshNotificationStatus());
    }
  }

  Future<void> _refreshNotificationStatus() async {
    if (!StudySurface.supported) return;
    final status = await StudySurface.notificationStatus();
    if (!mounted) return;
    setState(() => _notificationStatus = status);
  }

  void _onNoticesChanged() {
    if (mounted) setState(() {});
  }

  /// 重新订阅设置项：拍照方式写在 app_meta 里，保存不形成提交、没有表通知，
  /// 因此保存之后换一条新流重读（ADR-0014）。
  void _reloadSettings() {
    _notices.clear(SettingsArea.learning);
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
      if (mounted) _notices.clear(SettingsArea.appearance);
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
          next: retryReselect,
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
      if (mounted) _notices.clear(SettingsArea.appearance);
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
          next: retryReselect,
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
      next: retryAtTop,
    );
    _notices.setLoadFailure(message);
  }

  /// 读本机保存的诊断设置与开发者模式是否已经解锁。
  Future<void> _loadLocal(AppScopeState scope) async {
    try {
      // 匿名使用统计与崩溃与诊断上报共用一个开关，默认关闭（ADR-0154 决定 4）。
      final reporting = await scope.accountServices.activeReport.enabled();
      final developerMode = await scope.accountServices.account.developerMode();
      final notificationStatus = await StudySurface.notificationStatus();
      if (!mounted) return;
      // 还没有预读结果且仍在推入动画里时，等过渡结束再填。
      if (!_prewarmed) await context.afterTransition();
      if (!mounted) return;
      setState(() {
        _developerMode = developerMode;
        _reporting = reporting;
        _notificationStatus = notificationStatus;
        _loading = false;
      });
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
          next: retryAtTop,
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

  /// 打开开发者模式；返回之后重读解锁状态，关闭时不留下入口。
  Future<void> _openDeveloper() async {
    final scope = AppScope.of(context);
    await openDeveloperSettings(context);
    if (!mounted) return;
    await _loadLocal(scope);
  }

  /// 手动检查更新：与启动检查走同一套流程，结果就地说明；有更新时另弹提示。
  ///
  /// 同意用户须知之前应用不发出网络请求（02 第 3.1 节），启动检查已经按这个
  /// 开关跳过，手动检查也要挡住；入口在未同意时本来就是不可点的，这里防的是
  /// 按下之后、请求发出之前撤销同意或者界面状态变化。
  Future<void> _checkUpdates() async {
    if (_checkingUpdates) return;
    if (!NetworkAllowedScope.of(context)) {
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
    _notices.reportResult(context, area, message, failed: failed);
  }

  Future<void> _resetAll() async {
    final confirmed = await confirmZhixin(
      context: context,
      title: '清空全部记录',
      content: const Text(
        '将删除本机的标签、题目、作答、待办、记忆、讨论记录、材料和附件，'
        '以及本机语义索引，且无法撤销。模型配置与外观会保留，人格等设置回到'
        '默认。确定清空？',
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
          kept: '已经删除的内容不会恢复，没有删掉的记录仍在原处',
          next: '可以再试一次清空',
        ),
        failed: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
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
          child: DetailLoadingView(
            loading: waiting,
            controller: _scroll,
            builder: (context) => _content(context, settings),
          ),
        );
      },
    );
  }

  Widget _content(BuildContext context, SettingsView? settings) {
    final theme = context.zhixin;
    // 未同意用户须知时应用不联网，更新检查的入口一并停用（02 第 3.1 节）。
    final networkAllowed = NetworkAllowedScope.of(context);
    final systemCamera = settings?.useSystemCamera ?? false;
    final progressNotification = settings?.progressNotification ?? true;
    final notificationStatus = _notificationStatus;
    final sections = <WidgetBuilder>[
      if (_notices.loadFailure != null)
        (_) => InlineNotice(message: _notices.loadFailure!, onRetry: _retry),
      (_) => const SectionHeading(title: '外观', first: true),
      (_) => forui.FCard(
        child: Padding(
          padding: EdgeInsets.all(theme.space.lg),
          child: AppearanceEditor(
            title: '深浅色',
            mode: _themeMode,
            onModeChanged: _selectThemeMode,
            accent: _themeAccent,
            onAccentChanged: _selectThemeAccent,
          ),
        ),
      ),
      if (_notices.resultFor(context, SettingsArea.appearance)
          case final notice?)
        (_) => notice,
      (_) => const SectionHeading(title: '学习'),
      (_) => forui.FCard(
        child: Padding(
          padding: EdgeInsets.all(theme.space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ZhixinSwitch(
                label: const Text('拍照使用系统相机'),
                description: const Text('关闭时使用应用内框选拍摄'),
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
                        next: retryReselect,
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
              const CardDivider(),
              ZhixinSwitch(
                label: const Text('回答进度通知'),
                description: const Text('在通知栏显示生成进度'),
                value: progressNotification,
                onChange: (value) async {
                  try {
                    await AppScope.of(context).settings.edit
                        .setProgressNotification(value);
                  } catch (error, stack) {
                    if (!mounted || !context.mounted) return;
                    _report(
                      SettingsArea.learning,
                      describeFailure(
                        context,
                        error,
                        stack,
                        action: '保存回答进度通知',
                        kind: 'settings_progress_notification',
                        kept: '回答进度通知保持原样',
                        next: retryReselect,
                      ),
                      failed: true,
                    );
                    return;
                  }
                  StudySurface.setEnabled(value);
                  if (!mounted) return;
                  _reloadSettings();
                  if (value) unawaited(_refreshNotificationStatus());
                },
              ),
              if (progressNotification &&
                  notificationStatus?.needsSystemSettings == true) ...[
                const CardDivider(),
                GroupRow(
                  icon: FLucideIcons.bellOff,
                  title: '系统通知未开启',
                  subtitle: '前往系统设置开启',
                  onPress: () =>
                      unawaited(StudySurface.openNotificationSettings(context)),
                ),
              ] else if (progressNotification &&
                  notificationStatus?.needsPromotionSettings == true) ...[
                const CardDivider(),
                GroupRow(
                  icon: FLucideIcons.bellRing,
                  title: '实时更新（流体云）',
                  subtitle: '在状态栏与流体云显示进度',
                  onPress: () =>
                      unawaited(StudySurface.openPromotionSettings(context)),
                ),
              ],
            ],
          ),
        ),
      ),
      if (_notices.resultFor(context, SettingsArea.learning) case final notice?)
        (_) => notice,
      (_) => const SectionHeading(title: '隐私与更新'),
      (_) => forui.FCard(
        child: Padding(
          padding: EdgeInsets.all(theme.space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 一个开关同时控制匿名使用统计与崩溃报告：默认关闭，
              // 完整口径留在首次说明与《隐私政策》里（ADR-0154 决定 4）。
              ZhixinSwitch(
                label: const Text('匿名使用统计与崩溃报告'),
                description: const Text('仅含匿名活跃与崩溃摘要，不含学习内容，详见隐私政策'),
                value: _reporting,
                onChange: (value) async {
                  final previous = _reporting;
                  setState(() => _reporting = value);
                  try {
                    await AppScope.of(context).accountServices.activeReport
                        .setEnabled(value);
                    if (mounted) _notices.clear(SettingsArea.diagnostics);
                  } catch (_) {
                    if (!context.mounted) return;
                    setState(() => _reporting = previous);
                    _report(
                      SettingsArea.diagnostics,
                      '设置没有保存，可以再试一次',
                      failed: true,
                    );
                  }
                },
              ),
              const CardDivider(),
              GroupRow(
                icon: FLucideIcons.shieldCheck,
                title: '用户须知与隐私政策',
                subtitle: networkAllowed ? null : '未同意，仅可使用本机功能',
                trailingText: networkAllowed ? '已同意' : null,
                onPress: () => openUserTerms(context),
              ),
              const CardDivider(gap: 0),
              GroupRow(
                icon: FLucideIcons.refreshCw,
                title: '检查更新',
                subtitle: networkAllowed ? null : '同意用户须知后可用',
                trailingText: networkAllowed ? appVersionLabel : null,
                mutedWhenDisabled: !networkAllowed,
                suffix: _checkingUpdates
                    ? Semantics(
                        container: true,
                        excludeSemantics: true,
                        label: '正在检查更新',
                        liveRegion: true,
                        child: const SizedBox.square(
                          dimension: 16,
                          child: forui.FCircularProgress(size: .sm),
                        ),
                      )
                    : null,
                onPress: !networkAllowed || _checkingUpdates
                    ? null
                    : _checkUpdates,
              ),
            ],
          ),
        ),
      ),
      if (_notices.resultFor(context, SettingsArea.diagnostics)
          case final notice?)
        (_) => notice,
      if (_notices.resultFor(context, SettingsArea.updates) case final notice?)
        (_) => notice,
      (_) => const SectionHeading(title: '危险操作'),
      (_) => GroupCard(
        children: [
          GroupRow(
            icon: FLucideIcons.trash2,
            title: '清空全部记录',
            subtitle: '保留账号与外观，清空后无法撤销',
            destructive: true,
            onPress: _resetAll,
          ),
        ],
      ),
      if (_notices.resultFor(context, SettingsArea.danger) case final notice?)
        (_) => notice,
      // 开发者模式解锁之后只在页底留一行入口，服务与模型的设置在它自己的页面里。
      if (_developerMode == true) ...[
        (_) => const SectionHeading(title: '开发'),
        (_) => GroupCard(
          children: [
            GroupRow(
              icon: FLucideIcons.terminal,
              title: '开发者模式',
              subtitle: '服务地址、密钥、模型与语义索引',
              onPress: _openDeveloper,
            ),
          ],
        ),
      ],
    ];
    return ListView.builder(
      controller: _scroll,
      padding: theme.space.scrollInsets(context),
      itemCount: sections.length,
      itemBuilder: (context, index) => sections[index](context),
    );
  }
}
