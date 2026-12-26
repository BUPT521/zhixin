import 'dart:async';

import 'package:flutter/services.dart' show TextInput;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../design/zhixin_switch.dart';
import '../design/zhixin_dialog.dart';
import '../../platform/app_paths.dart' show LocalSpace;

import '../../app_scope.dart';
import '../../application/account_actions.dart';
import '../../application/account_service.dart';
import '../../application/account_summary.dart';
import '../../application/sync_service.dart';
import '../../domain/models/account_models.dart' show AccountIdentity;
import '../../domain/models/server_models.dart' show ServerQuota;
import 'account_dialogs.dart';
import 'account_login_form.dart';
import 'navigation.dart';
import 'quota_purchase_panel.dart';
import '../shared/copy.dart' show unverifiedEmailNotice;
import '../shared/quota_text.dart';
import 'cloud_sync_prompts.dart';
import 'sync_progress.dart';
import '../shared/failure_feedback.dart';
import '../shared/format.dart';
import '../design/haptics.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_icon_button.dart';
import '../design/zhixin_sheet.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_form.dart';
import '../design/zhixin_toast.dart';

part 'account_sections.dart';

/// 账号与云同步：登录注册、同步状态与云端数据操作。
///
/// 账号是可选项：不登录时应用完全在本机运行；登录之后才开启云端备份、按提交
/// 的增量同步与“知新服务”模型来源（ADR-0008）。
class AccountPage extends StatefulWidget {
  const AccountPage({
    super.key,
    this.initialReset = false,
    this.addAccount = false,
    this.initialIdentifier = '',
  });

  /// 打开时直接显示找回密码的表单，不再显示登录卡与账号页的其他区块。
  ///
  /// 首次启动引导的“忘记密码”走这里：用户点一次就落在重设表单上，不必进了
  /// 账号页再找一次入口，也看不到设备名册、云端数据与退出登录这些与引导无关
  /// 的内容。
  final bool initialReset;
  final bool addAccount;

  /// 找回密码表单预填的邮箱；为空时留空。引导的登录页已经填过邮箱，带过来省一次
  /// 输入。
  final String initialIdentifier;

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage>
    with LiveSyncStatus<AccountPage> {
  final _identifier = TextEditingController();
  final _resetCode = TextEditingController();
  final _newPassword = TextEditingController();

  /// 账号页唯一的竖直滚动视图：详情骨架接上它，状态栏点击时可以回到顶部。
  final _scroll = ScrollController();

  AccountSnapshot? _snapshot;
  ServerQuota? _quota;
  bool _quotaStale = false;
  List<LocalSpace> _spaces = const [];
  List<SavedAccount> _savedAccounts = const [];
  int _spacesRevision = 0;
  int _loadRevision = 0;
  int _autoSyncRevision = 0;
  bool _loading = true;

  /// 登录卡与找回密码卡之间的切换；验证码发出之后在同一个位置继续输入。
  bool _showReset = false;

  /// 登录表单当前是否处于注册形态，用于同步顶栏标题。
  bool _registerMode = false;

  /// 账号操作状态，记录正在执行的操作、找回密码的验证码是否发出和重发等待时间。
  ///
  /// 状态与顺序都在应用层（[AccountActions]），页面只读 [AccountActionState] 决定
  /// 按钮可用与输入框是否出现（A30）。
  late AccountActions _actions;

  AccountActionState get _state => _actions.state;

  /// 账号操作失败时的就地说明；成功的结果交给短提示。
  String? _notice;

  /// 失败说明旁边可用的重试动作；成功说明与不需要重试的说明为空。
  VoidCallback? _noticeRetry;

  /// 当前失败说明是否来自同步操作；同步卡已经展示 `lastError` 时不再重复显示。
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
    if (_noticeFromSync && !syncActive && syncStatus?.lastError != null) {
      return null;
    }
    return notice;
  }

  /// 本机设备标识：设备一节按它给这一行标“本机”（ADR-0048）。
  String? _localDeviceId;

  bool _started = false;
  bool? _lastNetworkAllowed;

  void _update(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  @override
  void initState() {
    super.initState();
    _showReset = widget.initialReset;
    if (widget.initialIdentifier.isNotEmpty) {
      _identifier.text = widget.initialIdentifier;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final networkAllowed = NetworkAllowedScope.of(context);
    final consentRestored =
        _lastNetworkAllowed == false && networkAllowed && _started;
    _lastNetworkAllowed = networkAllowed;
    if (_started) {
      if (consentRestored) unawaited(_load());
      return;
    }
    _started = true;
    final scope = AppScope.of(context);
    _actions = AccountActions(
      account: scope.accountServices.account,
      sync: scope.accountServices.sync,
      clearAllData: (password) => scope.clearAllData(password: password),
      deleteLocalSpace: scope.deleteLocalSpace,
      onChanged: () => _update(() {}),
    );
    _load();
  }

  @override
  void dispose() {
    _actions.dispose();
    _identifier.dispose();
    _resetCode.dispose();
    _newPassword.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 账号摘要的唯一读取入口：账号页顺带核对一次登录方式并读今日额度。
  AccountSummaryReader get _reader {
    final services = AppScope.of(context).accountServices;
    return AccountSummaryReader(account: services.account, sync: services.sync);
  }

  /// 读账号摘要、本机空间并刷新页面。
  ///
  /// [keepNotice] 为真时读取失败只记诊断、不改页面提示：这类读取跟在一次操作
  /// 之后，刚给出的结论比后台读取失败更该留在页面上。
  Future<void> _load({bool keepNotice = false}) async {
    if (widget.addAccount) {
      _update(() => _loading = false);
      return;
    }
    final scope = AppScope.of(context);
    final allowNetwork = scope.networkAllowed;
    final load = ++_loadRevision;
    final autoSyncRevision = _autoSyncRevision;
    try {
      // 先显示本机登录列表。离线时切换无需等待额度、名册和目录容量统计。
      final revision = _spacesRevision;
      if (scope.managesSpaces) {
        final account = scope.accountServices.account;
        final local = await account.snapshot();
        final saved = await account.savedAccounts();
        if (!mounted || account.disposed || load != _loadRevision) return;
        _update(() {
          if (revision == _spacesRevision) _savedAccounts = saved;
          if (autoSyncRevision == _autoSyncRevision) _snapshot = local;
          _loading = false;
        });
      }
      final summary = await _reader.read(
        refresh: allowNetwork,
        withQuota: allowNetwork,
        allowNetwork: allowNetwork,
      );
      final spaces = await scope.spaces?.list() ?? const <LocalSpace>[];
      if (!mounted || load != _loadRevision) return;
      _update(() {
        if (revision == _spacesRevision) _spaces = spaces;
        final previous = _snapshot?.session;
        final current = summary.snapshot.session;
        final sameAccount =
            allowNetwork &&
            current != null &&
            current.serverOrigin == previous?.serverOrigin &&
            current.userId == previous?.userId;
        _quota = summary.quota ?? (sameAccount ? _quota : null);
        _quotaStale = _quota != null && summary.quota == null;
        _snapshot = autoSyncRevision == _autoSyncRevision
            ? summary.snapshot
            : summary.snapshot.copyWith(autoSync: _snapshot?.autoSync);
        if (!summary.sync.syncing || syncActive) syncStatus = summary.sync;
        _localDeviceId = summary.localDeviceId;
        _loading = false;
        if (!keepNotice && _noticeRetry == _load) {
          _notice = null;
          _noticeRetry = null;
          _noticeFromSync = false;
        }
      });
    } catch (error, stack) {
      if (!mounted || load != _loadRevision) return;
      if (keepNotice) {
        _update(() => _loading = false);
        return;
      }
      _update(() {
        _loading = false;
        _noticeFromSync = false;
        _noticeRetry = _load;
        _notice = describeFailure(
          context,
          error,
          stack,
          action: '读取账号状态',
          kind: 'account_load',
          kept: '本机记录与登录状态没有改动',
          next: retryInline,
        );
      });
    }
  }

  void _report(
    String message, {
    bool failed = false,
    VoidCallback? retry,
    bool fromSync = false,
  }) {
    // 一次性的结果只给短提示：它不占版面，也不会在页面上留到下一次操作。
    if (!failed) {
      _update(() {
        _notice = null;
        _noticeRetry = null;
        _noticeFromSync = false;
      });
      showToast(context, message);
      return;
    }
    _update(() {
      _notice = message;
      _noticeRetry = retry;
      _noticeFromSync = fromSync;
    });
  }

  /// 登录表单成功之后收尾：本机模式下登录会换空间，整棵子树重建，这一页随之
  /// 卸载，不再改它的状态；不换空间时报告成功并重读账号。
  Future<void> _signedIn(
    AccountSnapshot result, {
    required bool register,
  }) async {
    if (!mounted) return;
    if (widget.addAccount) {
      // 登录的是当前账号时无需换库，直接返回并刷新原页面。
      if (result.session?.spaceId == AppScope.of(context).spaceId) {
        Navigator.of(context).pop();
      }
      return;
    }
    if (AppScope.of(context).managesSpaces) return;
    _actions.clearCode();
    _showReset = false;
    _registerMode = false;
    final identifier = _identifier.text.trim();
    _report(
      '${register ? '注册并登录' : '登录'}成功：${result.displayLabel.isEmpty ? identifier : result.displayLabel}；'
      '云端备份与知新服务已经可用，需要时点“立即同步”把本机记录同步到这个账号',
    );
    await _load();
  }

  /// 一次账号操作的收尾：操作状态、成功说明与统一的失败说明。
  ///
  /// 业务顺序与影响说明都在应用层（[AccountActions]），页面只在这里渲染结果；
  /// [retry] 是失败说明旁边可以再点一次的动作。
  Future<void> _run(
    AccountAction action,
    Future<AccountActionResult?> Function() body, {
    VoidCallback? retry,
  }) async {
    if (_state.busy) return;
    _actions.begin(action);
    try {
      final result = await body();
      if (!mounted || result == null) return;
      _report(
        result.message,
        failed: result.failed,
        retry: result.failed ? retry : null,
        fromSync: action == AccountAction.sync,
      );
      if (result.reload) await _load(keepNotice: true);
    } catch (error, stack) {
      if (!mounted) return;
      final copy = accountActionCopy(action);
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: copy.action,
          kind: copy.kind,
          kept: copy.kept,
          next: copy.next,
        ),
        failed: true,
        retry: retry,
        fromSync: action == AccountAction.sync,
      );
      // 发送验证码被限流时要按服务端给的秒数继续禁用按钮。
      _actions.cooldownFrom(error);
    } finally {
      _actions.end();
    }
  }

  Future<void> _sendResetCode() => _run(
    AccountAction.sendResetCode,
    () => _actions.sendResetCode(identifier: _identifier.text.trim()),
  );

  Future<void> _resetPassword() => _run(AccountAction.resetPassword, () async {
    final result = await _actions.resetPassword(
      identifier: _identifier.text.trim(),
      code: _resetCode.text.trim(),
      password: _newPassword.text,
    );
    // 成功之后清掉两个输入框并回到登录卡；失败时留在原处，输入的内容不丢。
    // 系统的密码管理器在这里收到“提交完成”，可以提示保存新密码。
    if (!result.failed) {
      TextInput.finishAutofillContext();
      _newPassword.clear();
      _resetCode.clear();
      _showReset = false;
      _registerMode = false;
    }
    return result;
  });

  Future<void> _audit() async {
    final confirmed = await showZhixinDialog<bool>(
      context: context,
      builder: (context) => ZhixinDialogLayout(
        title: const Text('检查两端数据'),
        content: const Text(
          '将逐页读取云端记录、核对本机附件和云端附件索引。大库需要较长时间并消耗下载额度，检查期间请暂停编辑。',
        ),
        actions: [
          cancelZhixinButton(context),
          forui.FButton(
            onPress: () => Navigator.of(context).pop(true),
            child: const Text('开始检查'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _run(AccountAction.sync, () async {
      final report = await AppScope.of(context).accountServices.sync.audit();
      if (!mounted) return null;
      await showZhixinDialog<void>(
        context: context,
        builder: (context) => ZhixinDialogLayout(
          title: const Text('同步检查结果'),
          content: Text(report),
          actions: [
            forui.FButton(
              onPress: () => Navigator.of(context).pop(),
              child: const Text('完成'),
            ),
          ],
        ),
      );
      return null;
    });
  }

  Future<void> _openSyncTools() async {
    final canSync =
        !_state.busy && NetworkAllowedScope.of(context) && !syncActive;
    final action = await showZhixinSheet<String>(
      context: context,
      title: '同步排查',
      builder: (sheetContext) => ZhixinSheetList(
        children: [
          GroupCard(
            children: [
              GroupRow(
                icon: FLucideIcons.searchCheck,
                title: '检查两端数据',
                subtitle: '逐页核对云端记录与附件索引',
                onPress: canSync
                    ? () => Navigator.of(sheetContext).pop('audit')
                    : null,
              ),
              GroupRow(
                icon: FLucideIcons.fileText,
                title: '查看正文副本',
                subtitle: '查看近 72 小时被覆盖的正文',
                onPress: _state.busy
                    ? null
                    : () => Navigator.of(sheetContext).pop('drafts'),
              ),
            ],
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'audit') await _audit();
    if (action == 'drafts') await _viewDrafts();
  }

  Future<void> _viewDrafts() => _run(AccountAction.sync, () async {
    final scope = AppScope.of(context);
    final sync = scope.accountServices.sync;
    final drafts = await sync.repo.drafts();
    if (!mounted) return null;
    if (drafts.isEmpty) return AccountActionResult.ok('近 72 小时没有被覆盖的正文');
    var i = 0;
    final chosen = await showZhixinDialog<int>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final draft = drafts[i];
          return ZhixinDialogLayout(
            title: Text('本机正文副本 ${i + 1}/${drafts.length}'),
            content: Text(
              '${draft.label} · ${shortTime(draft.savedAt)}\n仅在本机保留 72 小时，另存为笔记不会覆盖原记录。\n\n${draft.text}',
            ),
            actions: [
              cancelZhixinButton(context),
              if (drafts.length > 1)
                forui.FButton(
                  variant: forui.FButtonVariant.secondary,
                  onPress: () => update(() => i = (i + 1) % drafts.length),
                  child: const Text('下一条'),
                ),
              forui.FButton(
                onPress: () => Navigator.of(context).pop(i),
                child: const Text('另存为笔记'),
              ),
            ],
          );
        },
      ),
    );
    if (!mounted || chosen == null || scope.accountServices.sync != sync) {
      return null;
    }
    final selected = drafts[chosen];
    final current = await sync.repo.drafts();
    if (!mounted ||
        !current.contains(selected) ||
        scope.accountServices.sync != sync) {
      return null;
    }
    await scope.library.material.writeNote(
      title: '${selected.label} · 同步前的正文',
      content: selected.text,
    );
    return AccountActionResult.ok('正文副本已另存为笔记', reload: true);
  });

  Future<void> _syncNow() => _run(AccountAction.sync, () async {
    final result = await runCloudSync(
      context,
      AppScope.of(context).accountServices.sync,
    );
    if (!mounted) return null;
    ZhixinHaptics.medium();
    return AccountActionResult.ok(syncResultNotice(result), reload: true);
  }, retry: _syncNow);

  Future<void> _logout() async {
    if (_state.busy) return;
    final scope = AppScope.of(context);
    final managesSpaces = scope.managesSpaces;
    final deleteSpace = !managesSpaces
        ? false
        : await showZhixinDialog<bool>(
            context: context,
            builder: (context) => ZhixinDialogLayout(
              title: const Text('退出登录'),
              content: Text(
                '退出后打开本机空间。可以保留这个账号在此设备上的数据，或在退出时一起删除。'
                '${_savedAccounts.isEmpty ? '' : '其他账号仍可免密切换，如需交还设备，请一并移除其他登录。'}',
              ),
              actions: [
                cancelZhixinButton(context),
                forui.FButton(
                  variant: forui.FButtonVariant.destructive,
                  onPress: () => Navigator.of(context).pop(true),
                  child: const Text('退出并删除本机数据'),
                ),
                forui.FButton(
                  onPress: () => Navigator.of(context).pop(false),
                  child: const Text('退出并保留数据'),
                ),
              ],
            ),
          );
    if (deleteSpace == null || !mounted) return;
    await _run(
      AccountAction.logout,
      () => _actions.logout(
        deleteSpace: deleteSpace,
        managesSpaces: managesSpaces,
      ),
    );
  }

  Future<void> _clearAllData() async {
    if (_state.busy) return;
    final password = await askDestructiveActionPassword(
      context,
      title: '清除全部数据',
      message:
          '会清空当前本机空间的记录、附件、历史和设置，并删除该账号的云端同步记录、附件和全部云端备份。'
          '账号与登录状态保留。如需保留本机数据，请先导出数据包。\n\n'
          '其他设备上的本地记录会保留。已同步过的设备检测到云端清空后会暂停自动同步，'
          '再次同步时需确认备份本机数据并接收云端记录。',
      confirmLabel: '清除',
    );
    if (password == null || !mounted) return;
    final managesSpaces = AppScope.of(context).managesSpaces;
    await _run(
      AccountAction.clearAllData,
      () =>
          _actions.clearData(password: password, managesSpaces: managesSpaces),
      retry: _clearAllData,
    );
  }

  Future<void> _deleteAccount() async {
    if (_state.busy) return;
    // 即刻收按账号标识记余额，删号之后这份积分无人可用：确认删除之前先读一次
    // 余额；读不到按未知处理，不拿 0 去说明剩余积分，也不阻塞删除。
    final balancePoints = await _actions.remainingPointsBeforeDelete(
      contactVerified: _snapshot?.contactVerified ?? false,
    );
    if (!mounted) return;
    final password = await askDeleteAccountPassword(
      context,
      remainingPoints: balancePoints,
    );
    if (password == null || !mounted) return;
    final managesSpaces = AppScope.of(context).managesSpaces;
    await _run(
      AccountAction.deleteAccount,
      () => _actions.deleteAccount(
        password: password,
        managesSpaces: managesSpaces,
      ),
    );
  }

  Future<void> _setAutoSync(bool value) async {
    if (value) {
      final confirmed = await confirmEnableAutoSync(
        context,
        accountLabel: _snapshot?.displayLabel ?? '',
      );
      if (!confirmed || !mounted) return;
    }
    final account = AppScope.of(context).accountServices.account;
    try {
      // 快照由服务保存之后给出：页面不再自己拼一份，登录方式与额度入口都还在。
      final snapshot = await account.withAutoSync(value);
      if (!mounted) return;
      _update(() {
        _autoSyncRevision++;
        _snapshot = snapshot;
      });
      if (value) {
        await AppScope.of(context).accountServices.sync
            .schedule(delay: const Duration(seconds: 1));
      }
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '保存自动同步设置',
          kind: 'account_autosync',
          kept: '自动同步保持原样',
          next: retryNext,
        ),
        failed: true,
      );
    }
  }

  Future<void> _addAccount([String identifier = '']) async {
    await openAccount(context, addAccount: true, identifier: identifier);
    if (mounted) await _load();
  }

  Future<void> _switchAccount(SavedAccount saved) async {
    if (saved.expired) return _addAccount(saved.label);
    final account = AppScope.of(context).accountServices.account;
    await _run(AccountAction.switchAccount, () async {
      try {
        await account.switchAccount(saved.spaceId);
      } on AccountConfigException catch (error) {
        if (mounted) await _load(keepNotice: true);
        return AccountActionResult.rejected(error.message);
      }
      return null;
    });
  }

  void _removeSaved(String spaceId) {
    _spacesRevision++;
    _savedAccounts = _savedAccounts.where((a) => a.spaceId != spaceId).toList();
  }

  Future<void> _forgetAccount(SavedAccount saved) async {
    final account = AppScope.of(context).accountServices.account;
    final confirmed = await confirmZhixin(
      context: context,
      title: '移除登录',
      content: Text(
        '移除“${_savedLabel(saved)}”在此设备上保存的登录凭据。学习记录仍保留在原空间，下次需要重新登录。',
      ),
      confirmLabel: '移除登录',
      destructive: true,
    );
    if (!mounted || !confirmed) return;
    await _run(AccountAction.forgetAccount, () async {
      await account.forgetAccount(saved.spaceId);
      _update(() => _removeSaved(saved.spaceId));
      return const AccountActionResult.ok('已移除登录，本机记录已保留');
    });
  }

  Future<void> _deleteLocalSpace(LocalSpace space) async {
    final scope = AppScope.of(context);
    final confirmed = await confirmZhixin(
      context: context,
      title: '删除本机空间',
      content: Text(
        '删除“${space.label}”在这台设备上的记录、历史、附件与设置。'
        '${_savedAccounts.any((a) => a.spaceId == space.id) ? '同时移除此账号保存的登录凭据。' : ''}请先导出需要保留的数据包。',
      ),
      confirmLabel: '删除本机空间',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _run(AccountAction.deleteLocalSpace, () async {
      final result = await _actions.deleteLocalSpaceById(
        spaceId: space.id,
        label: space.label,
      );
      // 删除其他空间不影响当前账号。直接移除该行，避免联网或重算容量失败后仍可点击。
      if (mounted && !result.failed && space.id != scope.spaceId) {
        _update(() {
          _removeSaved(space.id);
          _spaces = _spaces.where((item) => item.id != space.id).toList();
        });
      }
      return result;
    });
  }

  /// 改一台设备的别名：输入 0–64 个字符，确定之后保存并刷新列表。
  ///
  /// 取消不改动；失败按统一的失败说明提示，同步缓存保持原样（ADR-0048）。
  Future<void> _renameDevice(SyncRosterDevice device) async {
    if (_state.busy) return;
    final alias = await promptDeviceAlias(
      context,
      currentAlias: device.trimmedAlias,
    );
    if (alias == null || !mounted) return;
    // 改名接口已经替换缓存里这一行，结论给出后的重绘就带出新别名。
    await _run(
      AccountAction.renameDevice,
      () => _actions.renameDevice(deviceId: device.deviceId, alias: alias),
    );
  }

  /// 从引导直接打开找回密码：只留这一张卡，不显示本机空间、账号状态与页尾说明。
  bool get _focusedReset => widget.initialReset && !_isSignedIn;

  bool get _isSignedIn => _snapshot?.signedIn ?? false;

  /// 从引导直接打开时标题跟着卡片走；正常从“我的”进来，未登录时标题就是“登录”，
  /// 登录之后才是账号与云同步；未登录时切到找回密码，标题也跟着换。
  String get _title {
    if (widget.addAccount && !_showReset && !_registerMode) return '添加账号';
    if (!_isSignedIn) {
      return _showReset ? '找回密码' : (_registerMode ? '注册' : '登录');
    }
    return '账号与云同步';
  }

  @override
  Widget build(BuildContext context) {
    return DetailScaffold(
      header: ZhixinHeader(title: Text(_title), showBack: true),
      primaryScrollController: _scroll,
      // 首读期间保留标题栏，内容用与卡片同高的骨架占位；读完之后内容淡入，
      // 骨架与正文的替换不在同一帧里整块换掉。
      child: DetailLoadingView(
        loading: _loading,
        controller: _scroll,
        bottom: 96,
        builder: (context) => _content(context),
      ),
    );
  }
}
