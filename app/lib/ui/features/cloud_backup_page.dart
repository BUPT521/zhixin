import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'dart:io';

import '../design/theme.dart';
import '../design/zhixin_form.dart';

import '../../app_scope.dart';
import '../../domain/models/server_models.dart';
import '../../domain/rules/package_budget.dart';
import '../../domain/rules/time_format.dart' show backupTimeText;
import 'account_dialogs.dart';
import '../shared/failure_feedback.dart';
import '../shared/format.dart';
import 'navigation.dart';
import 'restore_flow.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_list_actions.dart';
import '../design/zhixin_menu.dart';
import '../design/zhixin_toast.dart';
import '../shared/workspace_widgets.dart';

/// 云端备份：列出这个账号在服务端保存的整库备份，上传当前学习数据，下载后恢复到本机。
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
    var signedIn = false;
    try {
      final snapshot = await scope.accountServices.account.snapshot();
      if (!snapshot.signedIn) {
        if (!mounted) return;
        setState(() {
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
      setState(() {
        _signedIn = true;
        _backups = backups;
        _pendingUpload = pending;
        _loading = false;
        _retry = null;
        _notice = null;
      });
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        // 已经登录时列表读失败仍停在这一页，给出说明与重试；快照本身读失败
        // 才退回未登录状态。
        if (signedIn) _signedIn = true;
        _loading = false;
        // 上传或删除后的刷新也可能失败，旧列表不能代表操作后的云端状态。
        _backups = null;
        _retry = _retryList;
        _notice = describeFailure(
          context,
          error,
          stack,
          action: '读取云端备份',
          kind: 'cloud_backup_list',
          kept: completedAction ?? '本机记录没有改动',
          next: '点“重试”重新读取备份列表',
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
          kept: '本机数据与已有备份没有改动',
          next: _pendingUpload ? '点“重试”续传上次的快照，不包含之后的修改' : '点“重试”重新上传当前数据',
        ),
        retry: () => _upload(resume: _pendingUpload),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore(ServerBackup backup) async {
    if (_busy) return;
    setState(() => _busy = true);
    _setProgress('正在下载云端备份…');
    File? package;
    try {
      package = await AppScope.of(context).accountServices.backups
          .download(backup.id, expected: backup);
      if (!mounted) return;
      _setProgress('正在校验云端备份…');
      final message = await runPackageRestore(
        context,
        presetPath: package.path,
        origin:
            '云端备份（${backupTimeText(backup.createdAt)}'
            '${backup.deviceName.isEmpty ? '' : '，${backup.deviceName}'}）',
        onStatus: _setProgress,
      );
      if (!mounted) return;
      if (message != null) {
        _report(message);
      } else {
        setState(() {
          _progress = null;
          _notice = null;
        });
      }
    } on DataPackageTooLarge catch (error) {
      if (!mounted) return;
      _fail(dataPackageTooLargeMessage(error.bytes));
    } catch (error, stack) {
      if (!mounted) return;
      _fail(
        describeFailure(
          context,
          error,
          stack,
          action: '从云端备份恢复',
          kind: 'cloud_backup_restore',
          kept: '当前数据保留',
          next: '可以重试下载或选择另一份备份',
        ),
        retry: () => _restore(backup),
      );
    } finally {
      if (package != null) {
        try {
          await package.delete();
        } catch (_) {
          // 临时包删不掉不影响恢复结果，下次下载前会再清一次。
        }
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(ServerBackup backup) async {
    final password = await askDestructiveActionPassword(
      context,
      title: '删除云端备份',
      message: '删除之后不能再从这份备份恢复。本机记录与其他备份不受影响。',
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
          kept: '云端备份还在',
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
      message: '会永久删除这个账号在服务端保存的全部整库备份，账号与同步序列会保留。',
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
          kept: '云端备份没有改动',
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
          subtitle: '云端备份按账号保存；登录之后可以上传整库快照，换机时下载恢复。',
        ),
        InlineNotice(
          message: _notice ?? '还没有登录，云端备份与同步都不可用。',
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
          subtitle: '备份包含当前学习数据与附件，未加密；上传新的一份时服务端只保留最近几份。',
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
                  helper:
                      '把当前这台设备的学习数据上传到云端，'
                      '换手机或重装之后登录即可下载恢复。',
                  status: _progress ?? (_busy ? '正在处理，请稍候…' : null),
                ),
                SizedBox(height: theme.space.md),
                if (_pendingUpload) ...[
                  Text(
                    '上次的快照尚未传完。续传不包含之后的修改，上传当前数据会丢弃旧快照。',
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
                : '新的在前，共 ${backups.length} 份。',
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
        Text(
          '下载恢复会先预检包内清单、数据与附件，再让你确认；恢复失败或中途退出时会退回恢复前的数据。',
          style: theme.text.bodySmall,
        ),
      ],
    );
  }

  /// 一份云端备份：点按或右滑下载并恢复，左滑删除；长按预览给出同样两项动作。
  Widget _backupRow(ServerBackup backup) {
    final title = backupTimeText(backup.createdAt);
    final subtitle =
        '${formatBytes(backup.size)}'
        '${backup.deviceName.isEmpty ? '' : ' · ${backup.deviceName}'}'
        ' · 数据格式 ${backup.schemaVersion}';
    return ZhixinInteractiveRow(
      rowKey: ValueKey('cloud-backup-row-${backup.id}'),
      previewTitle: title,
      previewSubtitle: subtitle,
      leadingSwipe: ZhixinSwipeAction(
        label: '下载并恢复',
        icon: FLucideIcons.cloudDownload,
        onTriggered: () => _restore(backup),
      ),
      trailingSwipe: ZhixinSwipeAction(
        label: '删除这份备份',
        icon: FLucideIcons.trash2,
        destructive: true,
        onTriggered: () => _delete(backup),
      ),
      contextActions: [
        ZhixinContextAction(
          label: '下载并恢复',
          icon: FLucideIcons.cloudDownload,
          onSelected: () => _restore(backup),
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
        onPress: _busy ? null : () => _restore(backup),
        suffix: moreMenu(
          items: [
            ZhixinMenuItem(
              label: '下载并恢复',
              onSelected: _busy ? null : () => _restore(backup),
            ),
            ZhixinMenuItem(
              label: '删除这份备份',
              onSelected: _busy ? null : () => _delete(backup),
            ),
          ],
        ),
      ),
    );
  }
}
