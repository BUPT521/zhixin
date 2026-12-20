import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/account_service.dart';
import '../../application/account_summary.dart';
import '../../application/sync_service.dart';
import '../../domain/models/server_models.dart' show ServerQuota;
import '../../platform/data_package_export.dart';
import '../shared/copy.dart';
import 'cloud_sync_prompts.dart';
import '../shared/failure_feedback.dart';
import '../shared/format.dart';
import '../design/haptics.dart';
import 'navigation.dart';
import 'now_widgets.dart' show dashboardMaxWidth;
import 'persona_dialog.dart';
import 'restore_flow.dart';
import '../shared/tab_aware_state.dart';
import '../design/theme.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_form.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_toast.dart';

/// 底栏“我的”（02 第 2.1 节）：账号卡在最上，下面按学习数据、备份与同步、
/// 个性与设置、关于四组列出次级入口。
///
/// 账号卡按三行排：账号（头像、账号名与同步状态标）、同步状态（上次同步时间与
/// 失败说明）、今日积分（免费额度剩余与购买余额分开写）；登录、找回密码、
/// 删除账号这些完整操作仍在账号页。设置页只管偏好配置，学习数据、备份与同步
/// 与关于从这里进入。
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

class _MinePageState extends State<MinePage> with TabAwareState<MinePage> {
  AccountSnapshot? _account;
  SyncStatus? _sync;
  ServerQuota? _quota;

  /// 额度要走网络；读完本机状态先显示，额度回来再补上。
  bool _quotaLoading = false;

  /// 读取的序号：预读还没回来、切栏又发起了完整读取时，丢掉预读的结果。
  int _loadSequence = 0;
  bool _loaded = false;
  bool? _lastNetworkAllowed;
  bool _syncing = false;
  bool _exportingBackup = false;
  bool _exportingEncryptedBackup = false;

  /// 账号卡下方失败说明；成功的同步结果走短提示，不留在页面上。
  String? _notice;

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

  /// 登录状态与同步状态没有订阅：每次切回这一栏都重读一次。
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
        _account = summary.snapshot;
        _sync = summary.sync;
        _loaded = true;
        if (!summary.signedIn) _quota = null;
        _quotaLoading = summary.signedIn && allowNetwork;
      });
      if (!summary.signedIn || !allowNetwork) {
        return;
      }
      final remaining = await reader.readQuota();
      if (!mounted || sequence != _loadSequence) return;
      setState(() {
        _quota = remaining;
        _quotaLoading = false;
      });
    } catch (error, stack) {
      if (!mounted || sequence != _loadSequence) return;
      if (keepNotice) {
        setState(() => _loaded = true);
        return;
      }
      setState(() {
        _loaded = true;
        _notice = describeFailure(
          context,
          error,
          stack,
          action: '读取账号状态',
          kind: 'mine_account_load',
          kept: '本机记录与登录状态没有改动',
          next: '可以切到别的页面再回来重试',
        );
      });
    }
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
    });
    try {
      final flow = await runCloudSync(context, services.sync);
      ZhixinHaptics.medium();
      if (!mounted) return;
      // 同步结果是这一次动作的回执，给一条短提示；页面上只留失败说明。
      showToast(context, syncResultNotice(flow));
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _notice = describeFailure(
          context,
          error,
          stack,
          action: '同步',
          kind: 'mine_sync',
          kept: '本机记录没有改动，已经同步的部分保留',
          next: retryNetwork,
        );
      });
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
    if (mounted) await _load(keepNotice: true);
  }

  Future<void> _exportBackup() async {
    if (_exportingBackup) return;
    AppScope.of(context).recordTelemetryFeature('import_export');
    setState(() => _exportingBackup = true);
    try {
      final scope = AppScope.of(context);
      final saved = await saveDataPackage(
        fileName: 'zhixin-backup.zhixin.zip',
        writePackage: scope.data.exportPackageTo,
      );
      if (!mounted) return;
      if (saved != null) {
        showToast(context, '已导出本地备份包');
      }
    } catch (error, stack) {
      if (!mounted) return;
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

  /// 口令导出认证加密包（`ZHIXIN-ENC-1`）：先设口令，再按文件流写出。
  ///
  /// 口令只用于这一次加密，应用不保存也不上传；口令不对或包被改动时，恢复入口
  /// 只能提示包已损坏，所以这里要求至少八位并二次确认，减少输错后无处找回。
  Future<void> _exportEncryptedBackup() async {
    if (_exportingEncryptedBackup) return;
    AppScope.of(context).recordTelemetryFeature('import_export');
    final password = await showEncryptedBackupPasswordDialog(context);
    if (password == null || !mounted) return;
    setState(() => _exportingEncryptedBackup = true);
    try {
      final scope = AppScope.of(context);
      final saved = await saveDataPackage(
        fileName: 'zhixin-backup.zhixin.enc',
        writePackage: (path) =>
            scope.data.exportEncryptedPackageTo(path, password: password),
      );
      if (!mounted) return;
      if (saved != null) {
        showToast(context, '已导出加密备份包');
      }
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '导出加密备份包',
          kind: 'mine_backup_export_encrypted',
          kept: '本机学习数据没有改动',
          next: retryNext,
        ),
      );
    } finally {
      if (mounted) setState(() => _exportingEncryptedBackup = false);
    }
  }

  Future<void> _restoreBackup() async {
    AppScope.of(context).recordTelemetryFeature('import_export');
    final message = await runPackageRestore(context);
    if (!mounted || message == null) return;
    showToast(context, message);
  }

  /// 横向窗口分两栏：平板横屏与手机横屏都是，左栏账号与学习数据，右栏其余
  /// 入口。手机横屏单栏一屏只看得到账号卡，分栏后不用滚就能看到大半入口。
  bool _twoColumns(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return size.width > size.height && size.width >= 720;
  }

  List<Widget> _mineSections(BuildContext context, List<Widget> items) {
    if (!_twoColumns(context)) return items;
    // Account, optional notice, and the learning-data heading and card.
    final split = (_notice == null ? 1 : 2) + 2;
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
    // 分两栏时与今天页同样放宽，两栏各有五百来点，不在 720 里挤两栏。
    if (!_twoColumns(context)) return scaffold;
    return PageWidthScope(maxWidth: dashboardMaxWidth, child: scaffold);
  }

  Widget _buildScaffold(
    BuildContext context,
    ZhixinTheme theme,
    bool signedIn,
  ) {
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
                    ? const ListSkeleton(rows: 1, rowHeight: 228)
                    : _AccountCard(
                        account: _account,
                        sync: _sync,
                        quota: _quota,
                        quotaLoading: _quotaLoading,
                        syncing: _syncing || (_sync?.syncing ?? false),
                        onSignIn: () => _push(openAccount),
                        onManage: () => _push(openAccount),
                        onSync: _syncNow,
                      ),
              ),
              if (_notice case final notice?)
                Padding(
                  padding: EdgeInsets.only(top: theme.space.sm),
                  child: InlineNotice(message: notice),
                ),
              const SectionHeading(title: '学习数据'),
              GroupCard(
                children: [
                  GroupRow(
                    icon: FLucideIcons.brain,
                    title: '学习记忆',
                    onPress: () => openMemory(context),
                  ),
                  GroupRow(
                    icon: FLucideIcons.chartBar,
                    title: '学习统计',
                    onPress: () => openStudyStats(context),
                  ),
                  GroupRow(
                    icon: FLucideIcons.trash2,
                    title: '回收站',
                    onPress: () => openTrash(context),
                  ),
                ],
              ),
              const SectionHeading(title: '备份与同步'),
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
                    onPress: _exportingBackup ? null : _exportBackup,
                  ),
                  GroupRow(
                    icon: FLucideIcons.shieldCheck,
                    title: '导出加密备份',
                    suffix: _exportingEncryptedBackup
                        ? const forui.FCircularProgress(size: .sm)
                        : null,
                    onPress: _exportingEncryptedBackup
                        ? null
                        : _exportEncryptedBackup,
                  ),
                  GroupRow(
                    icon: FLucideIcons.upload,
                    title: '从本地备份恢复',
                    onPress: _restoreBackup,
                  ),
                  GroupRow(
                    icon: FLucideIcons.userRound,
                    title: '账号与同步管理',
                    onPress: () => _push(openAccount),
                  ),
                ],
              ),
              const SectionHeading(title: '个性与设置'),
              GroupCard(
                children: [
                  GroupRow(
                    icon: FLucideIcons.sparkles,
                    title: '对话与学习风格',
                    onPress: () => showPersonaStyleSheet(context),
                  ),
                  GroupRow(
                    icon: FLucideIcons.settings,
                    title: '设置',
                    // 设置页可能改了模型来源；回来之后账号卡不受影响，不必重读。
                    onPress: () => openSettings(context),
                  ),
                ],
              ),
              const SectionHeading(title: '关于'),
              GroupCard(
                children: [
                  GroupRow(
                    icon: FLucideIcons.info,
                    title: '关于',
                    onPress: () => openAbout(context),
                  ),
                  GroupRow(
                    icon: FLucideIcons.messageCircle,
                    title: '反馈',
                    onPress: () => _push(openFeedback),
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

/// 导出加密备份前的口令设置：至少八位、两次输入一致，字段右侧可以切换明文。
///
/// 返回设置好的口令；取消返回 null。应用不保存口令，因此导出前必须让用户先
/// 确定一个记得住的口令，输错时留在对话框里提示，不关闭。
Future<String?> showEncryptedBackupPasswordDialog(BuildContext context) {
  return showZhixinDialog<String>(
    context: context,
    builder: (context) => const _EncryptedBackupPasswordDialog(),
  );
}

/// 加密备份的口令长度下限，与 01 第 7 章的口径一致。
const int _minEncryptedBackupPasswordLength = 8;

class _EncryptedBackupPasswordDialog extends StatefulWidget {
  const _EncryptedBackupPasswordDialog();

  @override
  State<_EncryptedBackupPasswordDialog> createState() =>
      _EncryptedBackupPasswordDialogState();
}

class _EncryptedBackupPasswordDialogState
    extends State<_EncryptedBackupPasswordDialog> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  String? _passwordError;
  String? _confirmError;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  /// 校验通过才关闭；口令不合法时留在对话框里，问题写在字段下方。
  void _submit() {
    final password = _password.text;
    final tooShort = password.length < _minEncryptedBackupPasswordLength;
    final mismatch = !tooShort && _confirm.text != password;
    setState(() {
      _passwordError = tooShort
          ? '口令至少 $_minEncryptedBackupPasswordLength 位'
          : null;
      _confirmError = mismatch ? '两次输入的口令不一致' : null;
    });
    if (tooShort || mismatch) return;
    Navigator.of(context).pop(password);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: const Text('导出加密备份'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '备份包会用一个口令加密，恢复时需要输入同一个口令。'
            '应用不保存这个口令，忘记之后这个包就无法打开。',
          ),
          SizedBox(height: theme.space.gap),
          ZhixinPasswordField(
            controller: _password,
            label: '口令',
            description: '至少 $_minEncryptedBackupPasswordLength 位。',
            error: _passwordError,
            autofocus: true,
            textInputAction: TextInputAction.next,
            onChanged: (_) => setState(() => _passwordError = null),
          ),
          SizedBox(height: theme.space.gap),
          ZhixinPasswordField(
            controller: _confirm,
            label: '确认口令',
            prefixIcon: FLucideIcons.lockKeyhole,
            error: _confirmError,
            onChanged: (_) => setState(() => _confirmError = null),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '导出', onPress: _submit),
      ],
    );
  }
}

/// 页首的账号卡：未登录时说明登录能多做什么并给登录按钮；登录之后按账号、
/// 同步状态、今日积分三行排，积分里免费额度剩余与购买余额分开写，给
/// “立即同步”和“账号管理”。
class _AccountCard extends StatelessWidget {
  const _AccountCard({
    required this.account,
    required this.sync,
    required this.quota,
    required this.quotaLoading,
    required this.syncing,
    required this.onSignIn,
    required this.onManage,
    required this.onSync,
  });

  final AccountSnapshot? account;
  final SyncStatus? sync;
  final ServerQuota? quota;
  final bool quotaLoading;
  final bool syncing;
  final VoidCallback onSignIn;
  final VoidCallback onManage;
  final VoidCallback onSync;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final account = this.account;
    final signedIn = account?.signedIn ?? false;
    // 账号显示的一行就是第一种登录方式的值；资料还没读到时用一句说明占位。
    final label = account?.displayLabel ?? '';
    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.all(theme.space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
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
                        style: theme.text.titleMedium,
                      ),
                      if (!signedIn) ...[
                        SizedBox(height: theme.space.xs),
                        Text(
                          '学习记录只保存在这台设备',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.text.bodySmall.copyWith(
                            fontSize: 13,
                            color: theme.colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (signedIn) ...[SizedBox(width: theme.space.sm), _syncTag()],
              ],
            ),
            if (!signedIn) ...[
              SizedBox(height: theme.space.md),
              Text(
                '登录之后可以云端备份、在多台设备之间同步，并使用知新服务的模型额度。'
                '账号可选，不登录也能完整使用。',
                style: theme.text.bodySmall.copyWith(
                  fontSize: 13,
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
              SizedBox(height: theme.space.md),
              Align(
                alignment: Alignment.centerLeft,
                child: forui.FButton(
                  mainAxisSize: MainAxisSize.min,
                  onPress: onSignIn,
                  prefix: const Icon(FLucideIcons.logIn),
                  child: const Text('登录'),
                ),
              ),
            ] else ...[
              SizedBox(height: theme.space.md),
              _Figure(label: '上次同步', value: _lastSynced()),
              SizedBox(height: theme.space.md),
              HairlineDivider(color: theme.colors.outlineVariant),
              SizedBox(height: theme.space.md),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _Figure(
                      key: const ValueKey('mine-free-quota'),
                      label: '今日免费额度剩余',
                      value: _freeRemainingText(),
                      large: true,
                    ),
                  ),
                  if (!quotaLoading && quota?.remainingPoints != null) ...[
                    SizedBox(width: theme.space.lg),
                    Expanded(
                      child: _Figure(
                        key: const ValueKey('mine-purchase-balance'),
                        label: '购买余额',
                        value: _purchaseBalanceText(),
                        large: true,
                      ),
                    ),
                  ],
                ],
              ),
              if (_purchaseNote() case final note?) ...[
                SizedBox(height: theme.space.sm),
                Text(
                  note,
                  style: theme.text.bodySmall.copyWith(
                    fontSize: 13,
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ],
              if (!account!.contactVerified) ...[
                SizedBox(height: theme.space.md),
                Text(
                  '还没有确认任何登录方式；在账号管理里确认之后，忘记密码时才能收到验证码。',
                  style: theme.text.bodySmall.copyWith(
                    fontSize: 13,
                    color: theme.colors.error,
                  ),
                ),
              ],
              if (sync?.lastError != null) ...[
                SizedBox(height: theme.space.md),
                InlineNotice(message: sync!.lastError!),
              ],
              SizedBox(height: theme.space.md),
              // 两个按钮按内容取宽并允许换行：窄屏或大字号下并排会挤到
              // FButton 内部的那一行，这里不再用固定两等分强行塞下。
              Wrap(
                spacing: theme.space.sm,
                runSpacing: theme.space.sm,
                children: [
                  forui.FButton(
                    mainAxisSize: MainAxisSize.min,
                    onPress: syncing ? null : onSync,
                    prefix: const Icon(FLucideIcons.refreshCw),
                    child: AnimatedLabel(syncing ? '正在同步' : '立即同步'),
                  ),
                  forui.FButton(
                    mainAxisSize: MainAxisSize.min,
                    variant: forui.FButtonVariant.outline,
                    onPress: onManage,
                    child: const Text('账号管理'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _syncTag() {
    final sync = this.sync;
    if (syncing) return const StatusTag('同步中', tone: TagTone.accent);
    if (sync == null) return const StatusTag('状态未知', tone: TagTone.muted);
    if (sync.lastError != null) {
      return const StatusTag('同步失败', tone: TagTone.attention);
    }
    if (sync.needsBootstrap) {
      return const StatusTag('待首次同步', tone: TagTone.neutral);
    }
    if (sync.restoreNeedsConfirmation) {
      return const StatusTag('恢复后待对齐', tone: TagTone.attention);
    }
    if (sync.pendingCommits > 0) {
      return StatusTag('待同步 ${sync.pendingCommits} 条', tone: TagTone.neutral);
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
    if (quotaLoading) return '正在读取';
    final quota = this.quota;
    if (quota == null) return '暂时无法读取';
    if (quota.freePoints <= 0) return '不限';
    final remaining = quota.freePoints > quota.usedPoints
        ? quota.freePoints - quota.usedPoints
        : 0;
    return '${groupDigits(remaining)} 积分';
  }

  /// 购买余额：服务端只在开通购买积分并给出余额副本时才有这个数，
  /// 为空时不显示这一列，也不拿 0 顶替。
  String _purchaseBalanceText() {
    final remaining = quota?.remainingPoints;
    return remaining == null ? '暂时无法读取' : '${groupDigits(remaining)} 积分';
  }

  /// 没有购买余额可显示时说明原因；正在读取与整份额度都读不到时不补说明，
  /// 对应的数值位置已经写了读取状态。
  String? _purchaseNote() {
    if (quotaLoading) return null;
    final quota = this.quota;
    if (quota == null || quota.remainingPoints != null) return null;
    if (quota.chargedPoints != null) {
      return '购买积分余额暂时无法读取，目前只显示免费额度。';
    }
    return '还没有开通购买积分，目前只显示免费额度。';
  }
}

/// 账号卡里的一组小数据：上面一行说明，下面一行等宽数字。
class _Figure extends StatelessWidget {
  const _Figure({
    super.key,
    required this.label,
    required this.value,
    this.large = false,
  });

  final String label;
  final String value;

  /// 额度这类主要读数用 24 sp 细体等宽；上次同步时间沿用 16 sp。
  final bool large;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.text.labelMedium.copyWith(
            fontSize: 13,
            color: theme.colors.onSurfaceVariant,
          ),
        ),
        SizedBox(height: theme.space.xs),
        // 额度与上次同步都要读一会儿：先显示“正在读取”，读回来之后淡入，
        // 不在一帧里换成另一段文字。大字号下数字整块缩到列宽里，不截断也不溢出。
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: AnimatedLabel(
            value,
            style: theme.text.figures.copyWith(
              fontSize: large ? 24 : 16,
              fontWeight: large ? FontWeight.w300 : FontWeight.w500,
              height: large ? 1.2 : 1.3,
              color: theme.colors.onSurface,
            ),
            alignment: Alignment.centerLeft,
          ),
        ),
      ],
    );
  }
}

/// 头像：登录后用账号显示名的首字放在主色浅底圆里，未登录用一个人形图标。
/// 以后加头像图片时，这里多一个图片来源，[label] 仍作为后缀与备用。
class _Avatar extends StatelessWidget {
  const _Avatar({this.label});

  final String? label;

  static const _size = 48.0;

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
              size: 24,
              color: theme.colors.onSurfaceVariant,
            )
          : Text(
              initial,
              style: theme.text.titleLarge.copyWith(
                color: theme.colors.onPrimaryContainer,
              ),
            ),
    );
  }
}
