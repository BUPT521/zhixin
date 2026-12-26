import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../design/zhixin_form.dart';

import '../../app_scope.dart';
import '../../application/account_service.dart';
import '../../domain/models/server_models.dart';
import '../../domain/rules/package_budget.dart';
import '../../domain/rules/schema_version.dart';
import '../../domain/rules/time_format.dart' show backupTimeText;
import '../../platform/data_package_export.dart';
import 'account_dialogs.dart';
import '../shared/failure_feedback.dart';
import '../shared/format.dart';
import 'navigation.dart';
import 'restore_flow.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_list_actions.dart';

import '../design/zhixin_toast.dart';
import '../shared/workspace_widgets.dart';

enum _DownloadAction { save, restore }

/// 云端备份：上传当前学习数据，另存选中的原包，或在确认后恢复到本机。
///
/// 服务端每份备份是“备份数据”生成的 zip，保留最近若干份；恢复走本机已有的
/// 预检、确认与失败回滚流程，下载的字节与文件包一样先校验再替换（ADR-0008 第一步）。
class CloudBackupPage extends StatefulWidget {
  const CloudBackupPage({super.key});

  @override
  State<CloudBackupPage> createState() => _CloudBackupPageState();
}

class _CloudBackupPageState extends State<CloudBackupPage> {
  List<ServerBackup>? _backups;
  (AccountService, int)? _listedOwner;

  (AccountService, int) get _owner {
    final account = AppScope.of(context).accountServices.account;
    return (account, account.identityEpoch);
  }

  bool get _canSave => defaultTargetPlatform == TargetPlatform.android;

  bool _signedIn = false;
  bool _loading = true;
  bool _pendingUpload = false;
  bool _busy = false;

  /// 正在做的一步；一次长时间的下载、校验或上传期间留在页面上。
  String? _progress;

  /// 失败时的就地说明；上传、下载与删除的结论走短提示。
  String? _notice;

  /// 重试只保存动作与目标备份。删除仍要重新输入密码，恢复仍要预检和确认。
  VoidCallback? _retry;
  bool _started = false;

  /// 页面内容的滚动控制器：交给标题栏接入状态栏点击回顶；首读骨架、未登录
  /// 说明与备份列表共用它，读完之后原位换内容时停在同一处。
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    AppScope.of(context).recordTelemetryFeature('sync_backup');
    _load();
  }

  Future<void> _goToLogin() async {
    if (_busy) return;
    await openAccount(context);
    // 登录未触发空间切换时，返回的仍是原来的备份页，需要重读登录状态和列表。
    if (mounted) await _retryList();
  }

  Future<void> _retryList() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _load({String? completedAction}) async {
    final scope = AppScope.of(context);
    final owner = _owner;
    var signedIn = false;
    try {
      final snapshot = await scope.accountServices.account.snapshot();
      if (!mounted) return;
      if (owner != _owner) return await _load();
      if (!snapshot.signedIn) {
        setState(() {
          _backups = null;
          _listedOwner = null;
          _pendingUpload = false;
          _signedIn = false;
          _loading = false;
          _retry = null;
          _notice = null;
        });
        return;
      }
      signedIn = true;
      final backups = await scope.accountServices.backups.list();
      final pending = await scope.accountServices.backups.hasPendingUpload();
      if (!mounted) return;
      if (owner != _owner) return await _load();
      setState(() {
        _listedOwner = owner;
        _signedIn = true;
        _backups = backups;
        _pendingUpload = pending;
        _loading = false;
        _retry = null;
        _notice = null;
      });
    } catch (error, stack) {
      if (!mounted) return;
      if (owner != _owner) return _load();
      setState(() {
        // 已经登录时列表读失败仍停在这一页，给出说明与重试；快照本身读失败
        // 才退回未登录状态。
        if (signedIn) _signedIn = true;
        _loading = false;
        // 上传或删除后的刷新也可能失败，旧列表不能代表操作后的云端状态。
        _backups = null;
        _listedOwner = null;
        _retry = _retryList;
        _notice = describeFailure(
          context,
          error,
          stack,
          action: '读取云端备份',
          kind: 'cloud_backup_list',
          kept: completedAction,
          next: '点“重试”重新读取',
        );
      });
    }
  }

  /// 一次动作的结论：只给短提示，不写进页面状态。
  void _report(String message) {
    if (!mounted) return;
    setState(() {
      _progress = null;
      _notice = null;
      _retry = null;
    });
    showToast(context, message);
  }

  /// 正在做的一步：留在页面上，直到这一步结束或被结论替换。
  void _setProgress(String message) {
    if (!mounted) return;
    setState(() {
      _progress = message;
      _notice = null;
      _retry = null;
    });
  }

  /// 失败说明：就地显示，带上可以重试的入口。
  void _fail(String message, {VoidCallback? retry}) {
    if (!mounted) return;
    setState(() {
      _progress = null;
      _notice = message;
      _retry = retry;
    });
  }

  /// 上传前先做一次完整性检查：上传的字节与“备份数据”生成的是同一份快照，
  /// 发现不一致时先说明，再由用户决定是否继续（方案 3.10）。
  Future<void> _upload({bool resume = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      _setProgress(resume ? '正在续传上次的备份…' : '正在生成并上传整库备份…');
      final backup = await AppScope.of(context).accountServices.backups
          .upload(resume: resume);
      _report(
        '已上传备份：${formatBytes(backup.size)}'
        '${backup.createdAt == null ? '' : '，${shortTime(backup.createdAt!)}'}',
      );
      await _load(completedAction: '备份已上传，无需重复上传');
    } catch (error, stack) {
      if (!mounted) return;
      _pendingUpload = await AppScope.of(context).accountServices.backups
          .hasPendingUpload();
      if (!mounted) return;
      _fail(
        describeFailure(
          context,
          error,
          stack,
          action: '上传云端备份',
          kind: 'cloud_backup_upload',
          next: _pendingUpload ? '点“重试”续传上次快照（不含后续修改）' : '点“重试”重新上传',
        ),
        retry: () => _upload(resume: _pendingUpload),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _download(ServerBackup backup, _DownloadAction action) async {
    if (_busy || !mounted) return;
    // 菜单和重试按钮可能来自上一个账号的列表。
    if (_listedOwner != _owner || _backups?.contains(backup) != true) {
      await _retryList();
      return;
    }
    final save = action == _DownloadAction.save;
    setState(() => _busy = true);
    _setProgress('正在下载并校验云端备份…');
    try {
      final scope = AppScope.of(context);
      final version = scope.dataVersion.value;
      final backups = scope.accountServices.backups;
      final message = await backups.withDownloadedPackage(backup, (path) async {
        if (!mounted ||
            !scope.isCurrentData(version) ||
            _listedOwner != _owner) {
          return null;
        }
        if (save) {
          _setProgress('请选择保存位置，备份包未加密。');
          final stamp = backup.createdAt == null
              ? ''
              : '-${backupTimeText(backup.createdAt).replaceAll(':', '').replaceAll(' ', '-')}';
          final saved = await saveExistingDataPackage(
            path: path,
            fileName: 'zhixin-backup$stamp.zhixin.zip',
          );
          return saved == null ? null : '已另存备份包，当前学习数据没有改动';
        }
        _setProgress('正在检查能否恢复…');
        return runPackageRestore(
          context,
          presetPath: path,
          origin:
              '云端备份（${backupTimeText(backup.createdAt)}'
              '${backup.deviceName.isEmpty ? '' : '，${backup.deviceName}'}）',
          onStatus: _setProgress,
        );
      });
      if (!mounted) return;
      if (_listedOwner != _owner) return await _load();
      if (message != null) _report(message);
    } on DataPackageTooLarge catch (error) {
      if (!mounted) return;
      _fail(dataPackageTooLargeMessage(error.bytes));
    } catch (error, stack) {
      if (!mounted) return;
      if (_listedOwner != _owner) return await _load();
      _fail(
        describeFailure(
          context,
          error,
          stack,
          action: save ? '另存云端备份' : '从云端备份恢复',
          kind: save ? 'cloud_backup_save' : 'cloud_backup_restore',
          kept: save ? '本机数据和云端备份没有改动' : null,
          next: save ? '点“重试”重新下载并另存' : '可重试或换一份备份',
        ),
        retry: () => _download(backup, action),
      );
    } finally {
      if (mounted) {
        setState(() {
          _progress = null;
          _busy = false;
        });
      }
    }
  }

  Future<void> _delete(ServerBackup backup) async {
    final password = await askDestructiveActionPassword(
      context,
      title: '删除云端备份',
      message: '删除后无法恢复，不影响本机记录与其他备份。',
      confirmLabel: '删除',
    );
    if (password == null || !mounted || _busy) return;
    setState(() => _busy = true);
    try {
      await AppScope.of(context).accountServices.backups
          .delete(backup.id, password: password);
      _report('已删除这份云端备份');
      await _load(completedAction: '这份备份已删除');
    } catch (error, stack) {
      if (!mounted) return;
      _fail(
        describeFailure(
          context,
          error,
          stack,
          action: '删除云端备份',
          kind: 'cloud_backup_delete',
          next: retryNext,
        ),
        retry: () => _delete(backup),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteAll() async {
    final password = await askDestructiveActionPassword(
      context,
      title: '删除全部云端备份',
      message: '将永久删除云端全部备份，保留账号与同步记录。',
      confirmLabel: '全部删除',
    );
    if (password == null || !mounted || _busy) return;
    setState(() => _busy = true);
    try {
      await AppScope.of(context).accountServices.backups
          .deleteAll(password: password);
      _report('已删除全部云端备份');
      await _load(completedAction: '全部备份已删除');
    } catch (error, stack) {
      if (!mounted) return;
      _fail(
        describeFailure(
          context,
          error,
          stack,
          action: '删除全部云端备份',
          kind: 'cloud_backup_delete_all',
          next: '重试时需重新输入密码',
        ),
        retry: _deleteAll,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: const ZhixinHeader(title: Text('云端备份'), showBack: true),
      // 首读期间保留标题栏，内容用与卡片同高的骨架占位；读完之后内容淡入，
      // 骨架与正文的替换不在同一帧里整块换掉。
      child: DetailLoadingView(
        loading: _loading,
        controller: _scroll,
        bottom: 96,
        builder: (context) =>
            _signedIn ? _content(context) : _signedOut(context),
      ),
    );
  }

  Widget _signedOut(BuildContext context) {
    final theme = context.zhixin;
    return ListView(
      controller: _scroll,
      padding: theme.space.scrollInsets(context, bottom: 96),
      children: [
        SectionHeading(
          title: '需要登录',
          first: true,
          subtitle: '登录后可上传整库备份，换机时下载恢复。',
        ),
        InlineNotice(
          message: _notice ?? '登录后可使用云端备份与同步。',
          onRetry: _busy ? null : _retryList,
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: forui.FButton(
            mainAxisSize: MainAxisSize.min,
            onPress: _busy ? null : _goToLogin,
            child: const Text('去登录'),
          ),
        ),
      ],
    );
  }

  Widget _content(BuildContext context) {
    final theme = context.zhixin;
    final backups = _backups ?? const <ServerBackup>[];
    return ListView(
      controller: _scroll,
      padding: theme.space.scrollInsets(context, bottom: 96),
      children: [
        SectionHeading(
          title: '整库快照',
          first: true,
          subtitle: '备份包包含学习记录和附件，未加密，请妥善保存。云端仅保留最近几份。',
          action: backups.isEmpty
              ? null
              : SectionLink(
                  label: '全部删除',
                  onPressed: _busy ? null : _deleteAll,
                ),
        ),
        forui.FCard(
          child: Padding(
            padding: EdgeInsets.all(theme.space.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FormMessage(
                  helper: '上传当前设备的学习数据，换机或重装后可下载恢复。',
                  status: _progress ?? (_busy ? '正在处理，请稍候…' : null),
                ),
                SizedBox(height: theme.space.md),
                if (_pendingUpload) ...[
                  Text(
                    '上次备份未传完；续传不含后续修改，重新上传将覆盖。',
                    style: theme.text.bodySmall,
                  ),
                  forui.FButton(
                    onPress: _busy ? null : () => _upload(resume: true),
                    child: const Text('续传上次的备份'),
                  ),
                  SizedBox(height: theme.space.md),
                ],
                Align(
                  alignment: Alignment.centerLeft,
                  child: forui.FButton(
                    mainAxisSize: MainAxisSize.min,
                    onPress: _busy ? null : _upload,
                    prefix: const Icon(FLucideIcons.cloudUpload),
                    child: AnimatedLabel(
                      backups.isEmpty ? '上传当前数据' : '再上传一份备份',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_notice != null)
          InlineNotice(message: _notice!, onRetry: _busy ? null : _retry),
        if (_backups == null)
          SectionHeading(
            title: '云端备份',
            subtitle: '暂时无法显示备份列表。',
            action: _retry == _retryList
                ? null
                : SectionLink(
                    label: '重新读取',
                    onPressed: _busy ? null : _retryList,
                  ),
          )
        else ...[
          SectionHeading(
            title: '云端备份',
            subtitle: backups.isEmpty
                ? '服务端还没有这个账号的备份。'
                : '新的在前，共 ${backups.length} 份。下载会使用网络流量。'
                      '${_canSave ? '在“更多”中另存原包不会替换本机数据。' : ''}',
          ),
          if (backups.isEmpty)
            const EmptyCard(
              icon: FLucideIcons.cloud,
              title: '还没有云端备份',
              description: '上传之后这里会按时间列出，可以下载恢复或删除。',
            )
          else
            GroupCard(
              children: [for (final backup in backups) _backupRow(backup)],
            ),
        ],
        SizedBox(height: theme.space.md),
        Text('恢复前会先校验并确认；失败或中断会保留原数据。', style: theme.text.bodySmall),
      ],
    );
  }

  /// 只看数据结构版本。未标明版本时仍交给恢复预检判断。
  Widget _backupRow(ServerBackup backup) {
    final incompatible =
        backup.schemaVersion > 0 && backup.schemaVersion != zhixinSchemaVersion;
    void save() => _download(backup, _DownloadAction.save);
    void restore() => _download(backup, _DownloadAction.restore);
    final title = backupTimeText(backup.createdAt);
    final subtitle = [
      formatBytes(backup.size),
      if (incompatible) _canSave ? '数据版本不同，仅可另存' : '数据版本不同，可在 Android 设备另存',
      if (backup.deviceName.isNotEmpty) backup.deviceName,
    ].join(' · ');
    return ZhixinInteractiveRow(
      rowKey: ValueKey('cloud-backup-row-${backup.id}'),
      previewTitle: title,
      previewSubtitle: subtitle,
      contextActions: _busy
          ? const []
          : [
              if (_canSave)
                ZhixinContextAction(
                  label: '另存到设备',
                  icon: FLucideIcons.download,
                  onSelected: save,
                ),
              if (!incompatible)
                ZhixinContextAction(
                  label: '下载并恢复',
                  icon: FLucideIcons.cloudDownload,
                  onSelected: restore,
                ),
              ZhixinContextAction(
                label: '删除这份备份',
                icon: FLucideIcons.trash2,
                destructive: true,
                onSelected: () => _delete(backup),
              ),
            ],
      child: GroupRow(
        icon: FLucideIcons.cloud,
        title: title,
        subtitle: subtitle,
        onPress: _busy || (incompatible && !_canSave)
            ? null
            : incompatible
            ? save
            : restore,
        suffix: _busy ? null : const ZhixinRowMenuButton(label: '更多'),
      ),
    );
  }
}
