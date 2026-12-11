import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

import '../app_scope.dart';
import '../application/data_version_flows.dart';
import '../application/prefetch_service.dart';
import '../application/sync_service.dart';
import '../data/backup/data_version_service.dart';
import '../domain/models/restore_point.dart';
import '../domain/models/revision_models.dart';
import '../data/revisions/revision_service.dart'
    show RevisionDetails, RevisionHistory, RevisionService;
import '../domain/models/result.dart';
import '../domain/rules/package_budget.dart';
import '../domain/rules/revision_retention.dart';
import 'after_transition_build.dart';
import 'copy.dart';
import 'data_version_watcher.dart';
import 'failure_feedback.dart';
import 'format.dart';
import 'integrity_check.dart';
import 'live_view.dart';
import 'navigation.dart';
import 'restore_flow.dart';
import 'zhixin_dialog.dart';
import 'workspace_widgets.dart';
import 'zhixin_header.dart';
import 'zhixin_icon_button.dart';
import 'zhixin_list_actions.dart';
import 'zhixin_menu.dart';
import 'zhixin_select.dart';
import 'zhixin_sheet.dart';
import 'zhixin_toast.dart';

part 'data_version_actions.dart';
part 'data_version_labels.dart';
part 'data_version_sections.dart';

/// 数据版本：提交历史、比较、命名、撤销与重做、整版恢复、留存清理与两类数据包。
///
/// 撤销一条撤销提交就是重做：提交类型仍是撤销，列表里的标签、菜单动作与确认
/// 文案按回指链的层数说清这次是撤销还是重做（方案 3.11）。
class DataVersionPage extends StatefulWidget {
  const DataVersionPage({super.key, @visibleForTesting this.revisions});

  /// 界面测试注入的版本服务；生产不传，页面走应用根上的那一份。
  ///
  /// 只用于同步冲突、写回本机值与清理阻塞这几处读取：阶段 0 里 `conflicts`、
  /// `keepLocal` 与 `historyBlockers` 还是空实现，界面测试要覆盖有冲突与
  /// 被阻止两种状态，只能由测试传入一个给出结果的替身（ADR-0039 第 3.4 节）。
  @visibleForTesting
  final RevisionService? revisions;

  @override
  State<DataVersionPage> createState() => _DataVersionPageState();
}

class _DataVersionPageState extends State<DataVersionPage>
    with
        DataVersionWatcher<DataVersionPage>,
        FailureReporting<DataVersionPage> {
  /// 页面业务流程：导出、备份、导入、命名、比较、恢复、裁剪、清理与完整性检查
  /// 的先后顺序与结果文案；State 只调它，不直接持有版本服务。
  late DataVersionFlows _flows;

  /// 一屏订阅：历史、撤销判断、存储占用与恢复点随写入更新（ADR-0014）。
  Stream<DataVersionOverview>? _stream;
  DataVersionOverview? _view;

  /// 被其他设备覆盖、还没有处理的本机修改；为空时“同步覆盖”一节不出现。
  List<RevisionConflict> _conflicts = const [];

  /// 冲突读取的序号：两次读取之间又发起了新的，前一次的结果不再回填。
  int _conflictRequest = 0;

  /// 同步服务持有的设备名册缓存：远端提交的来源按它显示别名（ADR-0048）。
  SyncService get _sync => AppScope.of(context).accountServices.sync;

  /// 名册是否已经按打开的页面拉过一次；拉取途中不重复发起。
  bool _devicesLoaded = false;
  bool _devicesRefreshing = false;

  /// 一级界面切进来时已经读好的首屏；有它就先显示内容，不再摆骨架。
  DataVersionOverview? _initial;

  bool _busy = false;

  /// 保留天数：最近这么多天的提交全部保留，更早的按字节预算裁剪；自动裁剪
  /// 与手动裁剪共用这个设置。读到设置之前先按默认 14 天显示。
  int _keepDays = revisionDefaultRetentionDays;
  bool _retentionLoaded = false;

  /// 提交历史先渲染的条数；点“读取更早的提交”再加一页。
  static const int _historyPageSize = 30;
  int _historyLimit = _historyPageSize;
  bool _onlyAiChanges = false;

  /// 整库恢复进行中的步骤说明；为空时不占位置。
  String? _restoreStatus;

  /// 第一次读取失败时的说明；重新订阅之后清除。
  String? _loadFailure;

  /// 提交历史的定位点：恢复、撤销或导入之后把新增的提交带回视野。
  final _historyKey = GlobalKey();

  /// 页面内容的滚动控制器：交给标题栏接入状态栏点击回顶；首读骨架与内容
  /// 共用它，读完原位换内容时停在同一处。
  final ScrollController _scroll = ScrollController();

  /// 下一次整屏结果到达时把提交历史滚进视野；写入追加提交之后置位。
  bool _revealHistory = false;

  void _update(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 页面一进入就订阅整屏读取，写入之后的重新读取由数据层完成。
    final scope = AppScope.of(context);
    _flows = scope.dataVersionFlows(
      revisions: widget.revisions ?? scope.data.revisions,
    );
    watchDataVersion(scope.dataVersion);
    _stream ??= _createStream();
    // 从“我的”打开时，一级界面切进来之后已经在后台读过一屏。
    _initial ??= scope.prefetch.peek<DataVersionOverview>(
      PrefetchKey.dataVersion,
    );
    _view ??= _initial;
    _loadConflicts();
    if (!_retentionLoaded) {
      _retentionLoaded = true;
      unawaited(_loadRetentionDays());
    }
    if (!_devicesLoaded) {
      _devicesLoaded = true;
      // 打开页面时拉一次名册：提交来源优先显示别名（ADR-0048）。读不到时保持
      // 现有缓存，来源退回设备标识前 8 位，不影响页面上其他内容。
      unawaited(_refreshDevices());
    }
  }

  /// 拉一次设备名册并在结果到达后重绘提交列表。
  ///
  /// 同步服务自己会吞掉读取失败并记一条诊断，这里只负责在成功与失败之后都重绘
  /// 一次，让缓存里已有的别名立即生效。
  Future<void> _refreshDevices() async {
    if (_devicesRefreshing) return;
    _devicesRefreshing = true;
    try {
      await _sync.refreshDevices();
    } finally {
      _devicesRefreshing = false;
    }
    _update(() {});
  }

  /// 读保留天数：设置读取失败时沿用默认值，不打断页面上的其他内容。
  Future<void> _loadRetentionDays() async {
    try {
      final days = await _flows.retentionDays();
      if (!mounted || days == _keepDays) return;
      _update(() => _keepDays = days);
    } catch (_) {
      // 读不到设置时按默认 14 天显示；下次打开页面再读一次。
    }
  }

  Stream<DataVersionOverview> _createStream() => _flows.watchOverview();

  /// 读取被其他设备覆盖、还没有处理的本机修改。
  ///
  /// 冲突表不在整屏订阅的几张版本表里，所以每次整屏结果到达之后单独读一次；
  /// 读不到时保留上一次的结果，下一次读取再试，不因此打断已经显示的内容。
  void _loadConflicts() {
    final request = ++_conflictRequest;
    unawaited(() async {
      try {
        final conflicts = await _flows.conflicts();
        if (!mounted || request != _conflictRequest) return;
        _update(() => _conflicts = conflicts);
      } catch (_) {
        // 冲突列表是补充信息，读不到时这一节保持原样。
      }
    }());
  }

  /// 恢复、撤销或清理之后换一条新流：预读的快照可能早于这次写入，不能继续用。
  @override
  void onDataVersionChanged() {
    _update(() {
      _initial = null;
      _view = null;
      _loadFailure = null;
      _stream = _createStream();
    });
  }

  /// 重试：换一条新流，首读失败的说明随之清除。
  void _reload() {
    _update(() {
      _loadFailure = null;
      _stream = _createStream();
    });
  }

  /// 结果到达：换掉页面上的历史与恢复点，并清掉失败说明。
  ///
  /// 恢复、撤销与导入追加的提交排在列表最前面；用户停在原来的位置时看不到
  /// 它，会以为操作没有执行，所以这些操作之后把提交历史带回视野。
  void _onView(DataVersionOverview view) {
    _view = view;
    if (_loadFailure != null) _update(() => _loadFailure = null);
    // 同步覆盖与整屏读取一起刷新：远端提交应用之后冲突会多出来或消失。
    _loadConflicts();
    _refreshDevicesIfUnknown(view);
    if (!_revealHistory) return;
    _revealHistory = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final anchor = _historyKey.currentContext;
      if (anchor == null) return;
      final motion = context.zhixin.motion;
      Scrollable.ensureVisible(
        anchor,
        alignment: 0.05,
        duration: context.motionOf(motion.standard),
        curve: motion.move,
      );
    });
  }

  /// 提交列表里出现了名册里还没有的设备时补拉一次名册。
  ///
  /// 从数据版本页同步之后新增的远端提交带着别的设备的标识，缓存里没有它时来源
  /// 只能显示前 8 位；补拉一次就能显示别名。已经缓存过的设备不重复拉取，页面
  /// 打开时的那一次由 [didChangeDependencies] 负责（ADR-0048）。
  void _refreshDevicesIfUnknown(DataVersionOverview view) {
    if (_devicesRefreshing) return;
    final known = {for (final device in _sync.devices) device.deviceId};
    final unknown = view.history.commits.any((commit) {
      if (!commit.isRemote) return false;
      final device = commit.originDevice?.trim() ?? '';
      return device.isNotEmpty && !known.contains(device);
    });
    if (!unknown) return;
    unawaited(_refreshDevices());
  }

  /// 追加提交之后换一条新流：等新结果到达再滚动，新增的提交已经在列表里。
  void _showAppendedCommit() {
    _revealHistory = true;
    _reload();
  }

  void _onViewError(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取数据版本',
    kind: 'data_version_read',
    kept: '本机数据没有改动',
    next: retryInline,
    show: (message) => _loadFailure = message,
  );

  void _report(String message) {
    if (!mounted) return;
    showToast(context, message);
  }

  @override
  Widget build(BuildContext context) {
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: ZhixinHeader(
        title: const Text('数据版本'),
        showBack: true,
        // 命名当前版本是这一页唯一的创建动作，收进标题栏之后正文从提交历史开始。
        actions: [
          ZhixinHeaderButton(
            label: '命名当前版本',
            onPressed: _busy ? null : () => _name(),
          ),
        ],
      ),
      // 正文等推入过渡落定之后再建，过渡期间先摆与首读一致的骨架。
      child: AfterTransitionBuild(
        placeholder: (context) => _loading(context),
        builder: (context) => LiveView<DataVersionOverview>(
          stream: _stream,
          initial: _initial,
          onData: _onView,
          onError: _onViewError,
          builder: (context, view, loading) {
            if (view != null) return _content(context, view);
            if (loading && _loadFailure == null) return _loading(context);
            return _failure(context);
          },
        ),
      ),
    );
  }
}
