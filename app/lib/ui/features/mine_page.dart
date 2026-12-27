import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart' show appBuildName;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/account_service.dart';
import '../../application/account_summary.dart';
import '../../application/persona_catalog.dart';
import '../../application/sync_service.dart';
import '../../domain/models/server_models.dart' show ServerQuota;
import '../../platform/data_package_export.dart';
import '../shared/copy.dart';
import 'cloud_sync_prompts.dart';
import '../shared/failure_feedback.dart';
import '../shared/format.dart';
import '../shared/quota_text.dart' show pointAmount;
import 'navigation.dart';
import 'now_widgets.dart' show dashboardMaxWidth;
import 'persona_dialog.dart';
import 'restore_flow.dart';
import 'sync_conflicts_sheet.dart';
import 'sync_progress.dart';
import '../shared/tab_aware_state.dart';
import '../design/theme.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_toast.dart';

/// 底栏“我的”（02 第 2.1 节）：账号卡在最上，下面按常用、数据与备份、其他
/// 三组列出次级入口。
///
/// 账号卡按账号信息、同步状态与进度、今日积分面板与快捷操作四段排布；同步进行
/// 时直接在卡片内显示实时进度条并可进入传输管理，账号与同步管理也从这里进入，
/// 不再在下方重复列出一行。
class MinePage extends StatefulWidget {
  const MinePage({
    super.key,
    required this.activeTab,
    this.tabIndex = 3,
    this.preload,
  });

  final ValueListenable<int> activeTab;
  final int tabIndex;

  /// 底栏放行预读时为真：先在后台读本机的登录与同步状态，额度也一起读好，
  /// 第一次切过来账号卡已经就位，不再等网络。
  final ValueListenable<bool>? preload;

  @override
  State<MinePage> createState() => _MinePageState();
}

class _MinePageState extends State<MinePage>
    with TabAwareState<MinePage>, LiveSyncStatus<MinePage> {
  AccountSnapshot? _account;
  ServerQuota? _quota;

  /// 额度要走网络；读完本机状态先显示，额度回来再补上。
  bool _quotaLoading = false;
  bool _quotaStale = false;

  /// 读取的序号：预读还没回来、切栏又发起了完整读取时，丢掉预读的结果。
  int _loadSequence = 0;
  bool _loaded = false;
  bool? _lastNetworkAllowed;
  bool _syncing = false;
  bool _exportingBackup = false;
  bool _exportingReadingCopy = false;
  bool _restoringBackup = false;
  String? _activeStyleLabel;

  /// 账号卡下方失败说明；成功的同步结果走短提示，不留在页面上。
  String? _notice;
  VoidCallback? _noticeRetry;
  bool _noticeFromSync = false;

  @override
  void onSyncStarted() {
    if (!_noticeFromSync) return;
    _notice = null;
    _noticeRetry = null;
    _noticeFromSync = false;
  }

  String? get _visibleNotice {
    final notice = _notice;
    if (notice == null) return null;
    if (_noticeFromSync &&
        !(_syncing || syncActive) &&
        syncStatus?.lastError != null) {
      return null;
    }
    return notice;
  }

  final _scroll = ScrollController();

  @override
  ValueListenable<int>? get tabActiveListenable => widget.activeTab;

  @override
  int get tabIndex => widget.tabIndex;

  @override
  ValueListenable<bool>? get tabPreloadListenable => widget.preload;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final networkAllowed = NetworkAllowedScope.of(context);
    final consentRestored =
        _lastNetworkAllowed == false && networkAllowed && _loaded;
    _lastNetworkAllowed = networkAllowed;
    // 未显示的页面等底栏放行预读再读；切到“我的”时还没放行的，当场读。
    // 预读与切栏读同一份内容，额度也一起读好，切过来不再看到“正在读取”。
    if ((!_loaded && shouldReadTab) || consentRestored) {
      _load();
    }
  }

  /// 切回时一并核对登录状态、待推记录和额度。
  @override
  void onTabBecameActive() => _load();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 预读与切栏读同一份内容：登录状态、同步状态与今日额度一起读好。
  @override
  void onTabPreloadReady() {
    if (_loaded || isTabActive) return;
    if (widget.preload?.value ?? false) _load();
  }

  /// 读登录状态、同步状态与今日额度；后一次读取会丢掉前一次还没回来的结果。
  ///
  /// 读法走账号摘要的唯一入口：先读本机就能拿到的账号与同步状态，账号卡立刻
  /// 出现，额度这一步要走网络，回来再补上。
  ///
  /// [keepNotice] 为真时读取失败只记诊断、不改账号卡下方的说明：这类读取跟在
  /// 一次操作之后，刚给出的结论比后台读取失败更该留在页面上。
  Future<void> _load({bool keepNotice = false}) async {
    final scope = AppScope.of(context);
    final allowNetwork = scope.networkAllowed;
    final services = scope.accountServices;
    final reader = AccountSummaryReader(
      account: services.account,
      sync: services.sync,
    );
    final sequence = ++_loadSequence;
    try {
      final summary = await reader.read(allowNetwork: allowNetwork);
      if (!mounted || sequence != _loadSequence) return;
      setState(() {
        final previous = _account?.session;
        final current = summary.snapshot.session;
        if (current == null ||
            previous?.serverOrigin != current.serverOrigin ||
            previous?.userId != current.userId ||
            !allowNetwork) {
          _quota = null;
          _quotaStale = false;
        }
        _account = summary.snapshot;
        if (!summary.sync.syncing || syncActive) syncStatus = summary.sync;
        _loaded = true;
        _quotaLoading = _quota == null && summary.signedIn && allowNetwork;
        if (!keepNotice && _noticeRetry == _load) {
          _notice = null;
          _noticeRetry = null;
          _noticeFromSync = false;
        }
      });
      unawaited(_refreshStyleLabel(scope, sequence));
      if (!summary.signedIn || !allowNetwork) {
        return;
      }
      final remaining = await reader.readQuota();
      if (!mounted || sequence != _loadSequence) return;
      setState(() {
        _quotaStale = remaining == null && _quota != null;
        _quota = remaining ?? _quota;
        _quotaLoading = false;
      });
    } catch (error, stack) {
      if (!mounted || sequence != _loadSequence) return;
      if (keepNotice) {
        setState(() {
          _loaded = true;
          _quotaLoading = false;
        });
        return;
      }
      setState(() {
        _loaded = true;
        _quotaLoading = false;
        _noticeFromSync = false;
        _noticeRetry = _load;
        _notice = describeFailure(
          context,
          error,
          stack,
          action: '读取账号状态',
          kind: 'mine_account_load',
          kept: '本机记录与登录状态没有改动',
          next: retryInline,
        );
      });
    }
  }

  /// 读取当前对话与学习风格标签；读取失败时静默留空，不阻塞账号卡。
  Future<void> _refreshStyleLabel(AppScopeState scope, int sequence) async {
    try {
      final personas = scope.settings.personas;
      await personas.load();
      if (!mounted || sequence != _loadSequence) return;
      setState(() => _activeStyleLabel = _styleLabel(personas));
    } catch (_) {
      // 人格清单读取失败不影响“我的”页其余入口，打开风格面板时会说明原因。
    }
  }

  static String _styleLabel(PersonaCatalog personas) =>
      personas.problem != null ? '人格清单异常' : (personas.active?.name ?? '默认语气');

  Future<void> _editStyle() async {
    final personas = AppScope.of(context).settings.personas;
    await showPersonaStyleSheet(context);
    if (!mounted) return;
    setState(() => _activeStyleLabel = _styleLabel(personas));
  }

  /// 推入一页，回来之后重读登录与同步状态：账号页可能登录、退出或同步过。
  Future<void> _push(Future<void> Function(BuildContext) open) async {
    await open(context);
    if (!mounted) return;
    await _load();
  }

  Future<void> _syncNow() async {
    if (_syncing) return;
    AppScope.of(context).recordTelemetryFeature('sync_backup');
    final services = AppScope.of(context).accountServices;
    setState(() {
      _syncing = true;
      _notice = null;
      _noticeRetry = null;
      _noticeFromSync = false;
    });
    try {
      final notice = await runCloudSyncNotice(context, services.sync);
      if (!mounted) return;
      // 同步结果是这一次动作的回执，给一条短提示；页面上只留失败说明。
      showToast(context, notice);
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _noticeFromSync = true;
        _noticeRetry = _syncNow;
        _notice = describeFailure(
          context,
          error,
          stack,
          action: '同步',
          kind: 'mine_sync',
          kept: '已接收的记录仍可使用，未完成的部分可再次同步',
          next: retryNetwork,
        );
      });
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
    if (mounted) await _load(keepNotice: true);
  }

  /// 打开冲突面板；处理之后重读账号卡，条数与同步位置都以库里的结果为准。
  Future<void> _openSyncConflicts() async {
    final services = AppScope.of(context).accountServices;
    final summary = await () async {
      try {
        return await services.sync.conflicts();
      } catch (error, stack) {
        if (!mounted) return null;
        showFailureToast(
          context,
          error,
          stack,
          action: '读取同步冲突',
          kind: 'mine_sync_conflicts_read',
          kept: '同步冲突记录与本机学习数据没有改动',
          next: retryNext,
        );
        return null;
      }
    }();
    if (!mounted || summary == null) return;
    if (summary.items.isEmpty) {
      await _load(keepNotice: true);
      return;
    }
    final action = await showSyncConflictsSheet(context, summary: summary);
    if (!mounted || action == null) return;
    try {
      if (action == SyncConflictsAction.retry) {
        final result = await services.sync.retryConflicts();
        if (!mounted) return;
        showToast(
          context,
          result.moved
              ? (result.scheduled ? '正在重新下载冲突记录和之后的更新' : '下次同步会重新下载冲突记录和之后的更新')
              : '冲突记录已经清空',
        );
      } else {
        await services.sync.ignoreConflicts();
        if (!mounted) return;
        showToast(context, '已清空冲突列表，本机和云端数据未变');
      }
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '处理同步冲突',
          kind: 'mine_sync_conflicts',
          kept: '同步冲突记录与本机学习数据没有改动',
          next: retryNext,
        ),
      );
    }
    if (mounted) await _load(keepNotice: true);
  }

  bool get _fileBusy =>
      _exportingBackup || _exportingReadingCopy || _restoringBackup;

  Future<void> _exportBackup() async {
    if (_fileBusy) return;
    AppScope.of(context).recordTelemetryFeature('import_export');
    final scope = AppScope.of(context);
    final version = scope.dataVersion.value;
    setState(() => _exportingBackup = true);
    try {
      final saved = await saveDataPackage(
        fileName: 'zhixin-backup.zhixin.zip',
        beforeSave: () async => mounted && scope.isCurrentData(version),
        writePackage: scope.data.exportPackageTo,
      );
      if (!mounted || !scope.isCurrentData(version)) return;
      if (saved != null) {
        showToast(context, '已导出本地备份包');
      }
    } catch (error, stack) {
      if (!mounted || !scope.isCurrentData(version)) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '导出本地备份包',
          kind: 'mine_backup_export',
          kept: '本机学习数据没有改动',
          next: retryNext,
        ),
      );
    } finally {
      if (mounted) setState(() => _exportingBackup = false);
    }
  }

  Future<void> _exportReadingCopy() async {
    if (_fileBusy) return;
    final scope = AppScope.of(context);
    final version = scope.dataVersion.value;
    bool currentSpace() => mounted && scope.isCurrentData(version);
    setState(() => _exportingReadingCopy = true);
    var missing = 0;
    try {
      final saved = await saveDataPackage(
        fileName: 'zhixin-reading.zip',
        writePackage: (path) async {
          missing = await scope.data.exportReadingCopyTo(path);
        },
        beforeSave: () async {
          if (!currentSpace()) return false;
          if (missing == 0) return true;
          final proceed = await confirmZhixin(
            context: context,
            title: '有 $missing 个附件不在本机',
            content: const Text(
              '可以先在“传输管理”中核对下载，也可以只保存已有的正文和附件。缺少原件的位置会在网页中注明。',
            ),
            confirmLabel: '只保存已有内容',
          );
          return proceed && currentSpace();
        },
      );
      if (saved != null && mounted && currentSpace()) {
        showToast(context, '已另存阅读副本，解压后打开 index.html');
      }
    } catch (error, stack) {
      if (!mounted || !currentSpace()) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '另存阅读副本',
          kind: 'mine_reading_export',
          kept: '本机学习数据没有改动',
          next: retryNext,
        ),
      );
    } finally {
      if (mounted) setState(() => _exportingReadingCopy = false);
    }
  }

  Future<void> _restoreBackup() async {
    if (_fileBusy) return;
    AppScope.of(context).recordTelemetryFeature('import_export');
    setState(() => _restoringBackup = true);
    try {
      final message = await runPackageRestore(context);
      if (!mounted || message == null) return;
      showToast(context, message);
    } finally {
      if (mounted) setState(() => _restoringBackup = false);
    }
  }

  /// 横向窗口分两栏：平板横屏与手机横屏都是，左栏账号与常用，右栏数据与备份、
  /// 其他。手机横屏单栏一屏只看得到账号卡，分栏后不用滚就能看到大半入口。
  bool _twoColumns(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return size.width > size.height && size.width >= 720;
  }

  List<Widget> _mineSections(BuildContext context, List<Widget> items) {
    if (!_twoColumns(context)) return items;
    // Account, optional notice, and the first heading and card ("常用").
    final split = (_visibleNotice == null ? 1 : 2) + 2;
    final right = items.sublist(split);
    // 右栏的第一个节标题与左栏的账号卡顶边对齐，不再留节与节之间的空。
    if (right.firstOrNull case SectionHeading(
      :final title,
      :final subtitle,
      :final action,
    )) {
      right[0] = SectionHeading(
        title: title,
        subtitle: subtitle,
        action: action,
        first: true,
      );
    }
    return [
      Row(
        key: const ValueKey('mine-tablet-columns'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: items.sublist(0, split),
            ),
          ),
          const SizedBox(width: 28),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: right,
            ),
          ),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final signedIn = _account?.signedIn ?? false;
    final scaffold = _buildScaffold(context, theme, signedIn);
    // 分两栏时与对话页同样放宽，两栏各有五百来点，不在 720 里挤两栏。
    if (!_twoColumns(context)) return scaffold;
    return PageWidthScope(maxWidth: dashboardMaxWidth, child: scaffold);
  }

  Widget _buildScaffold(
    BuildContext context,
    ZhixinTheme theme,
    bool signedIn,
  ) {
    final stackStyle = MediaQuery.textScalerOf(context).scale(14) > 18;
    return TabScaffold(
      primaryScrollController: _scroll,
      header: const ZhixinHeader(nested: false, title: Text(tabMine)),
      child: PageWidth(
        child: Builder(
          builder: (context) => ListView(
            controller: _scroll,
            padding: theme.space.scrollInsets(
              context,
              bottom: theme.space.page,
              includeBottom: true,
            ),
            children: _mineSections(context, [
              FadeIn(
                trigger: _loaded,
                playOnInit: false,
                rise: false,
                child: !_loaded
                    ? SizedBox(
                        height: 244 + theme.space.sm,
                        child: const DelayedListSkeleton(
                          rows: 1,
                          rowHeight: 244,
                        ),
                      )
                    : _AccountCard(
                        account: _account,
                        sync: syncStatus,
                        quota: _quota,
                        quotaLoading: _quotaLoading,
                        quotaStale: _quotaStale,
                        syncing: _syncing || syncActive,
                        onSignIn: () => _push(openAccount),
                        onManage: () => _push(openAccount),
                        onSync: _syncNow,
                        onTransfers: () => _push(openTransfers),
                        onConflicts: _openSyncConflicts,
                      ),
              ),
              if (_visibleNotice case final notice?)
                Padding(
                  padding: EdgeInsets.only(top: theme.space.sm),
                  child: InlineNotice(message: notice, onRetry: _noticeRetry),
                ),
              const SectionHeading(title: '常用'),
              GroupCard(
                children: [
                  GroupRow(
                    icon: FLucideIcons.brain,
                    title: '学习记忆',
                    onPress: () => openMemory(context),
                  ),
                  GroupRow(
                    icon: FLucideIcons.sparkles,
                    title: '对话与学习风格',
                    subtitle: stackStyle ? _activeStyleLabel : null,
                    trailingText: stackStyle ? null : _activeStyleLabel,
                    onPress: _editStyle,
                  ),
                  GroupRow(
                    icon: FLucideIcons.settings,
                    title: '设置',
                    onPress: () => openSettings(context),
                  ),
                ],
              ),
              const SectionHeading(
                title: '数据与备份',
                subtitle: '备份和阅读副本均未加密，请妥善保存',
              ),
              GroupCard(
                children: [
                  // 登录状态是读回来的：这一行按登录状态展开收起，不整行插进去，
                  // 下面的备份入口不会在读完账号之后跳一下。
                  GroupReveal(
                    visible: signedIn,
                    child: GroupRow(
                      icon: FLucideIcons.cloud,
                      title: '云端备份',
                      onPress: () => _push(openCloudBackup),
                    ),
                  ),
                  GroupRow(
                    icon: FLucideIcons.download,
                    title: '导出本地备份',
                    suffix: _exportingBackup
                        ? const forui.FCircularProgress(size: .sm)
                        : null,
                    onPress: _fileBusy ? null : _exportBackup,
                  ),
                  GroupRow(
                    icon: FLucideIcons.upload,
                    title: '从本地备份恢复',
                    suffix: _restoringBackup
                        ? const forui.FCircularProgress(size: .sm)
                        : null,
                    onPress: _fileBusy ? null : _restoreBackup,
                  ),
                  GroupRow(
                    icon: FLucideIcons.bookOpen,
                    title: '另存阅读副本',
                    subtitle: '含讨论、材料与笔记、题目与作答（含草稿）及本机原件。解压后用浏览器阅读，不能用于恢复。',
                    suffix: _exportingReadingCopy
                        ? const forui.FCircularProgress(size: .sm)
                        : null,
                    onPress: _fileBusy ? null : _exportReadingCopy,
                  ),
                  GroupRow(
                    icon: FLucideIcons.trash2,
                    title: '回收站',
                    onPress: () => openTrash(context),
                  ),
                ],
              ),
              const SectionHeading(title: '其他'),
              GroupCard(
                children: [
                  GroupRow(
                    icon: FLucideIcons.messageCircle,
                    title: '反馈',
                    onPress: () => _push(openFeedback),
                  ),
                  GroupRow(
                    icon: FLucideIcons.info,
                    title: '关于',
                    trailingText: (appBuildName?.isNotEmpty ?? false)
                        ? appBuildName
                        : null,
                    onPress: () => openAbout(context),
                  ),
                ],
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// 页首的账号卡：未登录时给出简洁说明与全宽登录按钮；登录后依次呈现账号信息
/// （可点进账号管理）、同步状态与实时进度（同步中或有待同步附件时可点进传输
/// 管理）、带剩余比例刻度的积分面板以及“立即同步”和“账号管理”操作栏。
class _AccountCard extends StatelessWidget {
  const _AccountCard({
    required this.account,
    required this.sync,
    required this.quota,
    required this.quotaLoading,
    required this.quotaStale,
    required this.syncing,
    required this.onSignIn,
    required this.onManage,
    required this.onSync,
    required this.onTransfers,
    required this.onConflicts,
  });

  final AccountSnapshot? account;
  final SyncStatus? sync;
  final ServerQuota? quota;
  final bool quotaLoading;
  final bool quotaStale;
  final bool syncing;
  final VoidCallback onSignIn;
  final VoidCallback onManage;
  final VoidCallback onSync;
  final VoidCallback onTransfers;
  final VoidCallback onConflicts;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final account = this.account;
    final signedIn = account?.signedIn ?? false;
    // 账号显示的一行就是第一种登录方式的值；资料还没读到时用一句说明占位。
    final label = account?.displayLabel ?? '';
    final unverified = signedIn && account!.profile?.contactVerified == false;
    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.all(theme.space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildIdentityHeader(
              theme,
              signedIn: signedIn,
              label: label,
              unverified: unverified,
            ),
            if (!signedIn) ...[
              SizedBox(height: theme.space.lg),
              forui.FButton(
                mainAxisSize: MainAxisSize.max,
                onPress: onSignIn,
                prefix: const Icon(FLucideIcons.logIn),
                child: const Text('登录'),
              ),
            ] else ...[
              SizedBox(height: theme.space.md),
              HairlineDivider(color: theme.colors.outlineVariant),
              SizedBox(height: theme.space.md),
              _buildSyncSection(context, theme),
              SizedBox(height: theme.space.md),
              _buildQuotaPanel(context, theme),
              SizedBox(height: theme.space.md),
              _buildActions(context, theme),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildIdentityHeader(
    ZhixinTheme theme, {
    required bool signedIn,
    required String label,
    required bool unverified,
  }) {
    final content = Row(
      children: [
        _Avatar(label: signedIn ? label : null),
        SizedBox(width: theme.space.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                signedIn ? (label.isEmpty ? '已登录的账号' : label) : '未登录',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.text.titleMedium.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (!signedIn) ...[
                const SizedBox(height: 2),
                Text(
                  '登录后可云同步与使用模型额度',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.text.caption.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ] else if (unverified) ...[
                const SizedBox(height: 2),
                Text(
                  unverifiedEmailNotice,
                  style: theme.text.caption.copyWith(color: theme.colors.error),
                ),
              ],
            ],
          ),
        ),
        if (signedIn) ...[SizedBox(width: theme.space.sm), _syncTag()],
      ],
    );
    if (!signedIn) return content;
    return ClipRSuperellipse(
      borderRadius: theme.radius.control,
      child: PressFeedback.tint(
        color: theme.colors.pressed,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            onTap: onManage,
            child: content,
          ),
        ),
      ),
    );
  }

  Widget _buildSyncSection(BuildContext context, ZhixinTheme theme) {
    final pendingAssets = sync?.pendingAssets ?? 0;
    final conflictCount = sync?.conflictCount ?? 0;
    final lastError = sync?.lastError;
    final restorePaused = !syncing && sync?.restoreNeedsConfirmation == true;
    final muted = theme.colors.onSurfaceVariant;
    final compact = MediaQuery.textScalerOf(context).scale(13) > 17;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (syncing)
          Semantics(
            button: true,
            label: '查看传输管理',
            child: ClipRSuperellipse(
              borderRadius: theme.radius.inline,
              child: PressFeedback.tint(
                color: theme.colors.pressed,
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    key: const ValueKey('mine-sync-progress'),
                    splashFactory: NoSplash.splashFactory,
                    highlightColor: Colors.transparent,
                    onTap: onTransfers,
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: theme.space.xs),
                      child: Row(
                        children: [
                          const Expanded(
                            child: SyncProgressLine(margin: EdgeInsets.zero),
                          ),
                          SizedBox(width: theme.space.xs),
                          Icon(
                            FLucideIcons.chevronRight,
                            size: 16,
                            color: muted,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          )
        else if (restorePaused)
          DecoratedBox(
            decoration: ShapeDecoration(
              color: theme.colors.attentionContainer,
              shape: RoundedSuperellipseBorder(
                borderRadius: theme.radius.control,
              ),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: theme.space.md,
                vertical: theme.space.sm + 2,
              ),
              child: Row(
                children: [
                  Icon(
                    FLucideIcons.circleAlert,
                    size: 16,
                    color: theme.colors.onAttentionContainer,
                  ),
                  SizedBox(width: theme.space.sm),
                  Expanded(
                    child: Text(
                      '备份已恢复，同步已暂停',
                      style: theme.text.bodySmall.copyWith(
                        color: theme.colors.onAttentionContainer,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          )
        else if (compact)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(FLucideIcons.clock, size: 14, color: muted),
                  SizedBox(width: theme.space.xs + 2),
                  Text(
                    '上次同步',
                    style: theme.text.caption.copyWith(color: muted),
                  ),
                ],
              ),
              SizedBox(height: theme.space.xs),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: AnimatedLabel(
                  _lastSynced(),
                  style: theme.text.figureSmall.copyWith(
                    color: theme.colors.onSurface,
                  ),
                  alignment: Alignment.centerLeft,
                ),
              ),
            ],
          )
        else
          Row(
            children: [
              Icon(FLucideIcons.clock, size: 14, color: muted),
              SizedBox(width: theme.space.xs + 2),
              Text('上次同步', style: theme.text.caption.copyWith(color: muted)),
              SizedBox(width: theme.space.sm),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: AnimatedLabel(
                      _lastSynced(),
                      style: theme.text.figureSmall.copyWith(
                        color: theme.colors.onSurface,
                      ),
                      alignment: Alignment.centerRight,
                    ),
                  ),
                ),
              ),
            ],
          ),
        if (!syncing && pendingAssets > 0) ...[
          SizedBox(height: theme.space.xs),
          ClipRSuperellipse(
            borderRadius: theme.radius.inline,
            child: PressFeedback.tint(
              color: theme.colors.pressed,
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  key: const ValueKey('mine-pending-assets'),
                  splashFactory: NoSplash.splashFactory,
                  highlightColor: Colors.transparent,
                  onTap: onTransfers,
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: theme.space.xs),
                    child: Row(
                      children: [
                        Icon(FLucideIcons.paperclip, size: 14, color: muted),
                        SizedBox(width: theme.space.xs + 2),
                        Expanded(
                          child: Text(
                            '$pendingAssets 个附件待同步',
                            style: theme.text.bodySmall.copyWith(color: muted),
                          ),
                        ),
                        Icon(FLucideIcons.chevronRight, size: 14, color: muted),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
        if (conflictCount > 0) ...[
          SizedBox(height: theme.space.sm),
          forui.FButton(
            key: const ValueKey('mine-sync-conflicts'),
            mainAxisSize: MainAxisSize.max,
            variant: forui.FButtonVariant.secondary,
            onPress: onConflicts,
            prefix: const Icon(FLucideIcons.triangleAlert),
            child: Text('$conflictCount 条同步冲突待处理'),
          ),
        ],
        if (!syncing && lastError != null) ...[
          SizedBox(height: theme.space.sm),
          InlineNotice(message: lastError, onRetry: onSync),
        ],
      ],
    );
  }

  Widget _buildQuotaPanel(BuildContext context, ZhixinTheme theme) {
    final showPurchase =
        quotaLoading ||
        quota?.remainingPoints != null ||
        quota?.chargedPoints != null;
    final showFreeBar =
        quotaLoading || (quota != null && quota!.freePoints > 0);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final hairline = dpr > 0 ? 1.0 / dpr : 0.5;
    final dividerHeight = MediaQuery.textScalerOf(context).scale(48.0);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: theme.colors.surfaceContainerHigh,
        shape: RoundedSuperellipseBorder(borderRadius: theme.radius.control),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: theme.space.md + 2,
          vertical: theme.space.md,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _Figure(
                key: const ValueKey('mine-free-quota'),
                label: quotaStale ? '上次免费额度剩余' : '今日免费额度剩余',
                value: _freeRemainingText(),
                large: true,
                showProgress: showFreeBar,
                progress: _freeRemainingRatio(),
              ),
            ),
            if (showPurchase) ...[
              Padding(
                padding: EdgeInsets.symmetric(horizontal: theme.space.md),
                child: SizedBox(
                  width: hairline,
                  height: dividerHeight,
                  child: ColoredBox(color: theme.colors.outlineVariant),
                ),
              ),
              Expanded(
                child: _Figure(
                  key: const ValueKey('mine-purchase-balance'),
                  label: quotaStale ? '上次购买余额' : '购买余额',
                  value: _purchaseBalanceText(),
                  large: true,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildActions(BuildContext context, ZhixinTheme theme) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact =
            constraints.maxWidth < 260 ||
            MediaQuery.textScalerOf(context).scale(14) > 18;
        final syncButton = forui.FButton(
          mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
          onPress: syncing ? null : onSync,
          prefix: const Icon(FLucideIcons.refreshCw),
          child: AnimatedLabel(syncing ? '正在同步' : '立即同步'),
        );
        final manageButton = forui.FButton(
          mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
          variant: forui.FButtonVariant.secondary,
          onPress: onManage,
          child: const Text('账号管理'),
        );
        if (compact) {
          return Wrap(
            spacing: theme.space.sm,
            runSpacing: theme.space.sm,
            children: [syncButton, manageButton],
          );
        }
        return Row(
          children: [
            Expanded(child: syncButton),
            SizedBox(width: theme.space.sm),
            Expanded(child: manageButton),
          ],
        );
      },
    );
  }

  Widget _syncTag() {
    final sync = this.sync;
    if (syncing) return const StatusTag('同步中', tone: TagTone.accent);
    if (sync == null) return const StatusTag('状态未知', tone: TagTone.muted);
    if (sync.offline) return const StatusTag('等待联网', tone: TagTone.attention);
    if (sync.lastError != null) {
      return const StatusTag('同步失败', tone: TagTone.attention);
    }
    if (sync.restoreNeedsConfirmation) {
      return const StatusTag('恢复后待对齐', tone: TagTone.attention);
    }
    if (sync.needsBootstrap) {
      return const StatusTag('待首次同步', tone: TagTone.neutral);
    }
    if (sync.conflictCount > 0) {
      return const StatusTag('有冲突', tone: TagTone.attention);
    }
    if (sync.pendingCommits > 0) {
      return StatusTag('待同步 ${sync.pendingCommits} 条', tone: TagTone.neutral);
    }
    if (sync.pendingAssets > 0) {
      return const StatusTag('附件待同步', tone: TagTone.neutral);
    }
    if ((sync.serverHead ?? 0) > sync.localHead) {
      return const StatusTag('云端有更新', tone: TagTone.neutral);
    }
    return const StatusTag('已同步', tone: TagTone.accent);
  }

  String _lastSynced() {
    final sync = this.sync;
    if (sync == null) return '暂时无法读取';
    final last = sync.lastSyncedAt;
    return last == null ? '还没有同步过' : shortTime(last);
  }

  /// 今日免费额度还剩多少：每日免费积分减去已结算用量，最低为 0；
  /// 服务端以 0 表示不限，这时直接写“不限”，不把它算成已经用完。
  String _freeRemainingText() {
    if (quotaLoading) return '—';
    final quota = this.quota;
    if (quota == null) return '暂时无法读取';
    if (quota.freePoints <= 0) return '不限';
    if (quota.freeRemaining case final value?) {
      return '${pointAmount(value)} 积分';
    }
    final remaining = quota.freePoints > quota.usedPoints
        ? quota.freePoints - quota.usedPoints
        : 0;
    return '${groupDigits(remaining)} 积分';
  }

  /// 今日免费额度剩余比例；读不到或不限时返回空。
  double? _freeRemainingRatio() {
    final quota = this.quota;
    if (quotaLoading || quota == null || quota.freePoints <= 0) return null;
    final remaining = quota.freePoints > quota.usedPoints
        ? quota.freePoints - quota.usedPoints
        : 0;
    return ((quota.freeRemaining ?? remaining) / quota.freePoints).clamp(
      0.0,
      1.0,
    );
  }

  /// 购买余额：服务端只在开通购买积分时才给这一列；已开通但暂时拿不到余额副本
  /// 时在原位说明暂时无法读取，不抽掉这一列破坏两列布局，也不拿 0 顶替。
  String _purchaseBalanceText() {
    if (quotaLoading) return '—';
    final remaining = quota?.remainingPoints;
    return remaining == null ? '暂时无法读取' : '${groupDigits(remaining)} 积分';
  }
}

/// 账号卡里的一组小数据：上面一行说明，下面一行等宽数字，可选底部细刻度条。
class _Figure extends StatelessWidget {
  const _Figure({
    super.key,
    required this.label,
    required this.value,
    this.large = false,
    this.showProgress = false,
    this.progress,
  });

  final String label;
  final String value;

  /// 额度这类主要读数用 24 sp 细体等宽；上次同步时间沿用 16 sp。
  final bool large;

  /// 为真时在数字下方预留一条细刻度条，避免读取完成后高度跳变。
  final bool showProgress;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.text.caption.copyWith(
            height: 1.33,
            color: theme.colors.onSurfaceVariant,
          ),
        ),
        SizedBox(height: theme.space.xs),
        // 额度与上次同步都要读一会儿：先预留读数位置，读回来之后只做淡入淡出，
        // 避免嵌套在固定高度分割线旁的尺寸动画逐帧重算布局。
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: _buildValue(context, theme),
        ),
        if (showProgress) ...[
          SizedBox(height: theme.space.sm),
          SizedBox(
            height: 3,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(1.5),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: ColoredBox(
                      color: theme.colors.outlineVariant.withValues(alpha: 0.6),
                    ),
                  ),
                  if (progress case final ratio?)
                    FractionallySizedBox(
                      widthFactor: ratio,
                      heightFactor: 1,
                      child: ColoredBox(color: theme.colors.primary),
                    ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildValue(BuildContext context, ZhixinTheme theme) {
    final style = (large ? theme.text.figureLarge : theme.text.figureMedium)
        .copyWith(color: theme.colors.onSurface);
    final label = Text(
      value,
      key: ValueKey(value),
      style: style,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final duration = context.motionOf(theme.motion.standard);
    if (duration == Duration.zero) return label;
    return AnimatedSwitcher(
      duration: duration,
      switchInCurve: theme.motion.enter,
      switchOutCurve: theme.motion.exit,
      layoutBuilder: (current, previous) => current ?? const SizedBox.shrink(),
      transitionBuilder: (child, animation) =>
          FadeTransition(opacity: animation, child: child),
      child: label,
    );
  }
}

/// 头像：登录后用账号显示名的首字放在主色浅底圆里，未登录用一个人形图标。
/// 以后加头像图片时，这里多一个图片来源，[label] 仍作为后缀与备用。
class _Avatar extends StatelessWidget {
  const _Avatar({this.label});

  final String? label;

  static const _size = 44.0;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final label = this.label;
    final initial = label == null || label.isEmpty
        ? null
        : label.characters.first.toUpperCase();
    return Container(
      width: _size,
      height: _size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: initial == null
            ? theme.colors.surfaceContainerHigh
            : theme.colors.primaryContainer,
      ),
      child: initial == null
          ? Icon(
              FLucideIcons.userRound,
              size: 22,
              color: theme.colors.onSurfaceVariant,
            )
          : Text(
              initial,
              style: theme.text.titleMedium.copyWith(
                fontWeight: FontWeight.w600,
                color: theme.colors.onPrimaryContainer,
              ),
            ),
    );
  }
}
