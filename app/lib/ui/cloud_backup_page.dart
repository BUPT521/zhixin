import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'dart:io';

import 'theme.dart';

import '../app_scope.dart';
import '../application/prefetch_service.dart';
import '../application/repository_integrity.dart';
import '../domain/models/server_models.dart';
import '../domain/rules/package_budget.dart';
import 'account_dialogs.dart';
import 'failure_feedback.dart';
import 'format.dart';
import 'integrity_check.dart';
import 'navigation.dart';
import 'restore_flow.dart';
import 'zhixin_dialog.dart';
import 'zhixin_header.dart';
import 'zhixin_list_actions.dart';
import 'zhixin_menu.dart';
import 'zhixin_toast.dart';
import 'workspace_widgets.dart';

/// 云端备份：列出这个账号在服务端保存的整库备份，上传当前版本库，下载后恢复到本机。
///
/// 服务端每份备份是“备份版本库”生成的 zip，保留最近若干份；恢复走本机已有的
/// 预检、确认与恢复点流程，下载的字节与文件包一样先校验再替换（ADR-0008 第一步）。
class CloudBackupPage extends StatefulWidget {
  const CloudBackupPage({super.key});

  @override
  State<CloudBackupPage> createState() => _CloudBackupPageState();
}

class _CloudBackupPageState extends State<CloudBackupPage> {
  List<ServerBackup>? _backups;
  bool _signedIn = false;
  bool _loading = true;
  bool _busy = false;

  /// 正在做的一步；一次长时间的下载、校验或上传期间留在页面上。
  String? _progress;

  /// 失败时的就地说明；上传、下载与删除的结论走短提示。
  String? _notice;

  /// 这一次显示的是不是列表读取失败；重试成功之后据此收起旧说明，别的失败
  /// （上传、下载、删除）不受影响。
  bool _listFailed = false;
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
    // 进入“我的”时已经在后台读过一次列表；先用这一份，读完再刷新。
    final prewarm = AppScope.of(context).prefetch
        .take<List<ServerBackup>>(PrefetchKey.cloudBackups);
    if (prewarm != null) {
      _backups = prewarm;
      _signedIn = true;
      _loading = false;
    }
    _load();
  }

  Future<void> _load() async {
    final scope = AppScope.of(context);
    var signedIn = false;
    try {
      final snapshot = await scope.accountServices.account.snapshot();
      if (!snapshot.signedIn) {
        if (!mounted) return;
        final hadListFailure = _listFailed;
        setState(() {
          _signedIn = false;
          _loading = false;
          _listFailed = false;
          if (hadListFailure) _notice = null;
        });
        return;
      }
      signedIn = true;
      final backups = await scope.accountServices.backups.list();
      if (!mounted) return;
      final hadListFailure = _listFailed;
      setState(() {
        _signedIn = true;
        _backups = backups;
        _loading = false;
        _listFailed = false;
        if (hadListFailure) _notice = null;
      });
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        // 已经登录时列表读失败仍停在这一页，给出说明与重试；快照本身读失败
        // 才退回未登录状态。
        if (signedIn) _signedIn = true;
        _loading = false;
        _listFailed = true;
        _notice = describeFailure(
          context,
          error,
          stack,
          action: '读取云端备份',
          kind: 'cloud_backup_list',
          kept: '本机记录与云端备份没有改动',
          next: '可以检查网络与服务地址后重试',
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
      _listFailed = false;
    });
    showToast(context, message);
  }

  /// 正在做的一步：留在页面上，直到这一步结束或被结论替换。
  void _setProgress(String message) {
    if (!mounted) return;
    setState(() {
      _progress = message;
      _listFailed = false;
    });
  }

  /// 失败说明：就地显示，带上可以重试的入口。
  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _progress = null;
      _notice = message;
      _listFailed = false;
    });
  }

  /// 上传前先做一次完整性检查：上传的字节与“备份版本库”生成的是同一份快照，
  /// 发现不一致时先说明，再由用户决定是否继续（方案 3.10）。
  Future<void> _upload() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final revisions = AppScope.of(context).data.revisions;
      final integrity = await checkRepositoryIntegrity(revisions);
      if (!mounted) return;
      final confirmed = await confirmExportAfterIntegrityCheck(
        context,
        integrity,
        action: '上传云端备份',
      );
      if (!confirmed || !mounted) {
        if (mounted) _report('已取消上传');
        return;
      }
      _setProgress('正在生成并上传版本库备份…');
      final backup = await AppScope.of(context).accountServices.backups
          .upload();
      _report(
        '已上传备份：${formatBytes(backup.size)}'
        '${backup.createdAt == null ? '' : '，${shortTime(backup.createdAt!)}'}',
      );
      await _load();
    } catch (error, stack) {
      if (!mounted) return;
      _fail(
        describeFailure(
          context,
          error,
          stack,
          action: '上传云端备份',
          kind: 'cloud_backup_upload',
          kept: '本机数据与已有备份没有改动',
          next: '可以检查网络后重试',
        ),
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
          .download(backup.id);
      if (!mounted) return;
      _setProgress('正在校验云端备份…');
      final bytes = await package.readAsBytes();
      if (!mounted) return;
      final message = await runPackageRestore(
        context,
        preset: bytes,
        origin:
            '云端备份（${backup.createdAt == null ? '时间未知' : shortTime(backup.createdAt!)}'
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
          next: '可以重新选择另一份备份',
        ),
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
    final confirmed = await confirmZhixin(
      context: context,
      title: '删除云端备份',
      content: const Text('删除之后不能再从这份备份恢复；本机记录与其他备份不受影响。'),
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted || _busy) return;
    setState(() => _busy = true);
    try {
      await AppScope.of(context).accountServices.backups.delete(backup.id);
      _report('已删除这份云端备份');
      await _load();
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
      await _load();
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
          next: '可以检查网络后重试',
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: const ZhixinHeader(title: Text('云端备份'), showBack: true),
      // 首读期间保留标题栏，内容用与卡片同高的骨架占位；读完之后内容淡入，
      // 骨架与正文的替换不在同一帧里整块换掉。
      child: Builder(
        builder: (context) => FadeIn(
          trigger: _loading,
          playOnInit: false,
          rise: false,
          child: _loading
              ? ListView(
                  controller: _scroll,
                  padding: theme.space.scrollInsets(context, bottom: 96),
                  children: const [ListSkeleton(rows: 3, rowHeight: 96)],
                )
              : _signedIn
              ? _content(context)
              : _signedOut(context),
        ),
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
          onRetry: _busy ? null : _load,
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: forui.FButton(
            mainAxisSize: MainAxisSize.min,
            onPress: () => openAccount(context),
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
          subtitle: '备份包含提交历史、命名版本与附件；上传新的一份时服务端只保留最近几份。',
          action: backups.isEmpty
              ? null
              : SectionLink(
                  label: '全部删除',
                  onPressed: _busy ? null : _deleteAll,
                ),
        ),
        if (_progress != null)
          InlineNotice(message: _progress!, tone: NoticeTone.info),
        if (_notice != null)
          InlineNotice(message: _notice!, onRetry: _busy ? null : _load),
        forui.FCard(
          child: Padding(
            padding: EdgeInsets.all(theme.space.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AnimatedLabel(
                  _busy
                      ? '正在处理，请稍候…'
                      : '把当前这台设备的版本库上传到云端，'
                            '换手机或重装之后登录即可下载恢复。',
                  maxLines: 4,
                  alignment: Alignment.centerLeft,
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
                SizedBox(height: theme.space.md),
                Align(
                  alignment: Alignment.centerLeft,
                  child: forui.FButton(
                    mainAxisSize: MainAxisSize.min,
                    onPress: _busy ? null : _upload,
                    prefix: const Icon(FLucideIcons.cloudUpload),
                    child: AnimatedLabel(
                      backups.isEmpty ? '上传当前版本库' : '再上传一份备份',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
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
        SizedBox(height: theme.space.md),
        Text(
          '下载恢复会先预检包内 HEAD、历史与附件，再让你确认；恢复前自动保存一份本机恢复点。',
          style: theme.text.bodySmall,
        ),
      ],
    );
  }

  /// 一份云端备份：点按或右滑下载并恢复，左滑删除；长按预览给出同样两项动作。
  Widget _backupRow(ServerBackup backup) {
    final title = backup.createdAt == null
        ? '时间未知'
        : shortTime(backup.createdAt!);
    final subtitle =
        '${formatBytes(backup.size)}'
        '${backup.deviceName.isEmpty ? '' : ' · ${backup.deviceName}'}'
        ' · schema ${backup.schemaVersion}';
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
