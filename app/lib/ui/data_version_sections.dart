part of 'data_version_page.dart';

/// 数据版本页的内容区块与列表行构建。
extension _DataVersionSections on _DataVersionPageState {
  /// 提交列表里的时间与来源：远端提交写“来自另一台设备 别名 · 某时某分”，
  /// 本机提交只写时间。
  ///
  /// 时间取作者时间（服务端没有带来时退回落库时间）；来源优先显示名册里的别名，
  /// 没有别名时显示设备标识前 8 位，不把整串设备标识放到界面上（ADR-0048）。
  String _commitTimeAndSource(RevisionCommit commit) {
    final time = _timeText(commit.displayAuthoredAt);
    if (!commit.isRemote) return time;
    final alias = _sync.deviceAlias(commit.originDevice ?? '');
    if (alias != null) return '来自另一台设备 $alias · $time';
    final device = maskedDeviceId(commit.originDevice);
    return device.isEmpty ? '来自另一台设备 · $time' : '来自另一台设备 $device · $time';
  }

  /// 首读时标题栏已经就位，内容用与提交行同高的骨架占位。
  Widget _loading(BuildContext context) {
    final theme = context.zhixin;
    return SingleChildScrollView(
      controller: _scroll,
      padding: theme.space.scrollInsets(context, bottom: 96),
      child: const ListSkeleton(rows: 4),
    );
  }

  /// 首次读取失败时的说明与重试入口；页面的其它入口留在导航栏上。
  ///
  /// 重试只留说明块里的那一个：说明块自己带重试按钮，下面不再另放一颗。
  Widget _failure(BuildContext context) {
    final theme = context.zhixin;
    return SafeArea(
      bottom: false,
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(theme.space.page),
          child: InlineNotice(
            message: _loadFailure ?? '暂时无法读取数据版本。',
            onRetry: _reload,
          ),
        ),
      ),
    );
  }

  /// 再显示一页提交：滚到底部时由 [AutoLoadMore] 自动调用，底部的
  /// “读取更早的提交”按钮也走这里，读取失败或不想等时可以手动点。
  void _loadMoreHistory() {
    final total = _view?.history.commits.length ?? 0;
    if (_historyLimit >= total) return;
    _update(() => _historyLimit += _DataVersionPageState._historyPageSize);
  }

  Widget _content(BuildContext context, DataVersionOverview view) {
    final theme = context.zhixin;
    final history = view.history;
    final usage = view.usage;
    final commits = history.commits;
    final filtered = _onlyAiChanges
        ? commits.where((commit) => commit.isAiChange).toList(growable: false)
        : commits;
    final shown = filtered.take(_historyLimit).toList(growable: false);
    // 撤销链的层数要看回指的提交，列表里的提交按编号建一份索引给每条提交用。
    final commitsById = {for (final commit in commits) commit.id: commit};
    return AutoLoadMore(
      // 滚到提交历史底部时自动读更早的提交；底部的按钮留给读取失败或不想等时。
      enabled: filtered.length > shown.length,
      onLoadMore: _loadMoreHistory,
      child: SingleChildScrollView(
        controller: _scroll,
        padding: theme.space.scrollInsets(context, bottom: 96),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 已经显示的内容保留时，读取失败在顶上说明一次并就地重试。
            if (_loadFailure != null)
              InlineNotice(message: _loadFailure!, onRetry: _reload),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Text(
                    '这一页保存每次改动，可以回到之前的版本，也可以导出成文件保存。',
                    style: theme.text.bodyMedium,
                  ),
                ),
                SizedBox(width: theme.space.sm),
                forui.FButton(
                  mainAxisSize: MainAxisSize.min,
                  onPress: _busy ? null : () => _name(),
                  prefix: const Icon(FLucideIcons.bookmarkPlus),
                  child: const Text('命名当前版本'),
                ),
              ],
            ),
            ..._exportBackupSection(context, theme),
            ..._importRestoreSection(theme),
            // 只有被其他设备覆盖过、还没处理时才占位置；平时这一节不出现。同步、
            // 命名版本与恢复之后才冒出来的这几节都按高度展开，下面的提交历史
            // 不会整块跳下去。
            ExpandReveal(
              visible: _conflicts.isNotEmpty,
              child: _conflicts.isEmpty
                  ? const SizedBox.shrink()
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: _conflictsSection(theme),
                    ),
            ),
            ..._retentionSection(theme, history, usage),
            ExpandReveal(
              visible: history.refs.isNotEmpty,
              child: history.refs.isEmpty
                  ? const SizedBox.shrink()
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: _namedRefsSection(theme, history),
                    ),
            ),
            // 没有恢复点时这一节不占位置：它只在恢复过一次之后才有内容可看。
            ExpandReveal(
              visible: view.restorePoints.isNotEmpty,
              child: view.restorePoints.isEmpty
                  ? const SizedBox.shrink()
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: _restorePointsSection(view),
                    ),
            ),
            ..._historySection(theme, view, filtered, shown, commitsById),
          ],
        ),
      ),
    );
  }

  /// 导出与备份的静态入口：同类入口共用一张卡片，行间由卡片画发丝分隔线。
  List<Widget> _exportBackupSection(BuildContext context, ZhixinTheme theme) =>
      [
        const SectionHeading(title: '导出与备份'),
        GroupCard(
          children: [
            GroupRow(
              icon: FLucideIcons.shieldCheck,
              title: '检查数据完整性',
              subtitle: '从检查点重放到当前版本并比对摘要，核对附件；备份版本库与上传云端备份前也会自动检查。',
              onPress: _busy ? null : _checkIntegrity,
            ),
            GroupRow(
              icon: FLucideIcons.download,
              title: '导出当前数据',
              subtitle: '业务数据与仍在使用的图片。',
              onPress: _busy ? null : _exportCurrent,
            ),
            GroupRow(
              icon: FLucideIcons.package,
              title: '备份版本库',
              subtitle: '整库快照，含历史与附件。',
              onPress: _busy ? null : _backupRepository,
            ),
            GroupRow(
              icon: FLucideIcons.cloud,
              title: '云端备份',
              subtitle: '登录后把版本库上传到服务端，换机时下载恢复。',
              onPress: _busy ? null : () => openCloudBackup(context),
            ),
          ],
        ),
      ];

  /// 导入与恢复的静态入口；恢复进行中的说明留在卡片外面，按结果提示更新。
  List<Widget> _importRestoreSection(ZhixinTheme theme) => [
    const SectionHeading(title: '导入与恢复'),
    GroupCard(
      children: [
        GroupRow(
          icon: FLucideIcons.upload,
          title: '导入当前数据',
          subtitle: '业务数据追加成一条提交。',
          onPress: _busy ? null : _importCurrent,
        ),
        GroupRow(
          icon: FLucideIcons.rotateCcw,
          title: '从版本库恢复',
          subtitle: '用版本库备份替换当前数据；恢复前自动保存恢复点。',
          onPress: _busy ? null : _restoreRepository,
        ),
      ],
    ),
    if (_restoreStatus case final status?)
      Padding(
        padding: EdgeInsets.only(top: theme.space.sm),
        child: InlineNotice(message: status, tone: NoticeTone.info),
      ),
  ];

  List<Widget> _conflictsSection(ZhixinTheme theme) => [
    const SectionHeading(
      title: '同步覆盖',
      subtitle: '其他设备的修改覆盖了本机内容；可以把本机原来的值写回为一条新提交。',
    ),
    GroupCard(
      // 行首是 36 见方的 LeadingIcon，分隔线让开图标与图标后的间距。
      dividerIndent: theme.space.lg + theme.space.md + LeadingIcon.defaultSize,
      children: [
        for (final conflict in _conflicts) _conflictRow(theme, conflict),
      ],
    ),
  ];

  List<Widget> _retentionSection(
    ZhixinTheme theme,
    RevisionHistory history,
    RevisionStorageUsage usage,
  ) => [
    SectionHeading(
      title: '留存',
      subtitle:
          '共 ${usage.commitCount} 条保留提交 · '
          '${formatBytes(usage.databaseBytes)} · HEAD ${history.head}',
      action: SectionLink(
        label: '清理本机历史',
        icon: FLucideIcons.eraser,
        onPressed: _busy ? null : _clearHistory,
      ),
    ),
    Text(
      '附件 ${formatBytes(usage.assetBytes)}（${usage.assetCount} 个） · '
      '检查点 ${usage.checkpointCount} 个 · '
      '命名 ${usage.namedCount} 个',
      style: theme.text.bodySmall,
    ),
    SizedBox(height: theme.space.md),
    Row(
      children: [
        Expanded(
          child: ZhixinSelect<int>(
            key: const ValueKey('data-version-retention-days'),
            value: _keepDays,
            label: '保留天数',
            options: {
              for (final days in {
                ...revisionRetentionDayOptions,
                _keepDays,
              }.toList()..sort())
                days: '$days 天',
            },
            onChange: _busy ? null : _setRetentionDays,
          ),
        ),
        SizedBox(width: theme.space.sm),
        forui.FButton(
          variant: forui.FButtonVariant.outline,
          mainAxisSize: MainAxisSize.min,
          onPress: _busy ? null : _prune,
          child: const Text('按留存清理'),
        ),
      ],
    ),
  ];

  List<Widget> _namedRefsSection(
    ZhixinTheme theme,
    RevisionHistory history,
  ) => [
    const SectionHeading(
      title: '命名版本',
      subtitle: '命名后在清理本机历史时保留；删除名称不会删除提交，仍可从提交历史恢复到这个版本。',
    ),
    GroupCard(
      // 行首是 36 见方的 LeadingIcon，分隔线让开图标与图标后的间距。
      dividerIndent: theme.space.lg + theme.space.md + LeadingIcon.defaultSize,
      children: [for (final ref in history.refs) _namedRefRow(history, ref)],
    ),
  ];

  /// 一份命名版本：名称右侧的删除按钮、左滑删除名称，右滑恢复到这个版本，
  /// 长按预览给出同样两项动作。
  Widget _namedRefRow(RevisionHistory history, RevisionRef ref) {
    final subtitle =
        '${ref.note?.trim().isNotEmpty == true ? '${ref.note} · ' : ''}'
        '${history.refCommitIds[ref.name] == null ? '该版本的历史不在本机，需要长期保留时请导出版本库备份' : '提交 #${history.refCommitIds[ref.name]}'}';
    return ZhixinInteractiveRow(
      rowKey: ValueKey('named-ref-row-${ref.name}'),
      previewTitle: ref.name,
      previewSubtitle: subtitle,
      clipRadius: BorderRadius.zero,
      leadingSwipe: ZhixinSwipeAction(
        label: '恢复到这个版本',
        icon: FLucideIcons.rotateCcw,
        onTriggered: () => _restoreNamedRef(history, ref),
      ),
      trailingSwipe: ZhixinSwipeAction(
        label: '删除名称',
        icon: FLucideIcons.x,
        destructive: true,
        onTriggered: () => _deleteName(ref),
      ),
      contextActions: [
        ZhixinContextAction(
          label: '恢复到这个版本',
          icon: FLucideIcons.rotateCcw,
          onSelected: () => _restoreNamedRef(history, ref),
        ),
        ZhixinContextAction(
          label: '删除命名',
          icon: FLucideIcons.x,
          destructive: true,
          onSelected: () => _deleteName(ref),
        ),
      ],
      child: GroupRow(
        leading: const LeadingIcon(FLucideIcons.bookmark),
        title: ref.name,
        titleWidget: Text(
          ref.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: subtitle,
        suffix: ZhixinIconButton(
          tooltip: '删除命名',
          onPressed: _busy ? null : () => _deleteName(ref),
          icon: FLucideIcons.x,
        ),
        onPress: null,
        mutedWhenDisabled: false,
      ),
    );
  }

  /// 命名版本指向的提交恢复到本机：历史不在本机时只说明一声，不打开恢复流程。
  void _restoreNamedRef(RevisionHistory history, RevisionRef ref) {
    final commitId = history.refCommitIds[ref.name];
    if (commitId == null) {
      _report('这个命名版本的历史不在本机，需要长期保留时请导出版本库备份');
      return;
    }
    for (final commit in history.commits) {
      if (commit.id == commitId) {
        _restore(commit);
        return;
      }
    }
    _report('这个命名版本指向的提交已经不在本机，可以导出备份后再核对');
  }

  List<Widget> _restorePointsSection(DataVersionOverview view) => [
    SectionHeading(
      title: '恢复点',
      subtitle:
          '恢复前自动保存一份，最多保留最近 ${view.restorePointKeep} 份；'
          '卸载应用或清空全部记录会一起删除。',
    ),
    GroupCard(
      children: [for (final point in view.restorePoints) _pointRow(point)],
    ),
  ];

  List<Widget> _historySection(
    ZhixinTheme theme,
    DataVersionOverview view,
    List<RevisionCommit> filtered,
    List<RevisionCommit> shown,
    Map<int, RevisionCommit> commitsById,
  ) => [
    SectionHeading(
      key: _historyKey,
      title: '提交历史',
      action: SectionLink(
        label: _onlyAiChanges ? '显示全部' : '筛选 AI 改动',
        onPressed: () => _update(() {
          _onlyAiChanges = !_onlyAiChanges;
          _historyLimit = _DataVersionPageState._historyPageSize;
        }),
      ),
    ),
    if (_onlyAiChanges && shown.isEmpty)
      const InlineNotice(message: '没有 AI 改动。'),
    if (shown.isNotEmpty)
      GroupCard(
        children: [
          for (final commit in shown)
            _commitRow(theme, view, commit, commitsById),
        ],
      ),
    // 滚到底部会自动读更早的提交；这一行留给读取失败或不想等时手动点。
    if (filtered.length > shown.length)
      LoadMoreFooter(
        label: '读取更早的提交',
        loading: false,
        onPressed: _loadMoreHistory,
      ),
  ];

  Widget _commitRow(
    ZhixinTheme theme,
    DataVersionOverview view,
    RevisionCommit commit,
    Map<int, RevisionCommit> commitsById,
  ) {
    final history = view.history;
    final names = history.refsByCommit[commit.id] ?? const <RevisionRef>[];
    final current = commit.id == history.head;
    final undoReason = view.undoReasons[commit.id];
    // 撤销提交按它在回指链上的层数显示：奇数是撤销、偶数是重做。
    final undoDepth = _undoDepth(commit, commitsById);
    final undoLabel = _undoActionLabel(undoDepth);
    final title = '${_kindLabel(commit, undoDepth)}${current ? '（HEAD）' : ''}';
    final subtitle =
        '${commit.action} · ${_commitTimeAndSource(commit)} · '
        '${_actorLabel(commit.actor)} · ${commit.changeCount} 处'
        '${names.isEmpty ? '' : ' · ${names.map((ref) => ref.name).join('、')}'}';
    return ZhixinInteractiveRow(
      rowKey: ValueKey('commit-row-${commit.id}'),
      previewTitle: title,
      previewSubtitle: subtitle,
      clipRadius: BorderRadius.zero,
      // 右滑看明细，左滑恢复到这个版本；HEAD 没有可恢复的目标，不给左滑。
      leadingSwipe: ZhixinSwipeAction(
        label: '查看明细',
        icon: FLucideIcons.fileText,
        onTriggered: () => _details(commit),
      ),
      trailingSwipe: current
          ? null
          : ZhixinSwipeAction(
              label: '恢复到这个版本',
              icon: FLucideIcons.rotateCcw,
              onTriggered: () => _restore(commit),
            ),
      contextActions: [
        ZhixinContextAction(
          label: '查看明细',
          icon: FLucideIcons.fileText,
          onSelected: () => _details(commit),
        ),
        if (!current)
          ZhixinContextAction(
            label: '与当前比较',
            icon: FLucideIcons.arrowLeftRight,
            onSelected: () => _compare(history.head, commit),
          ),
        ZhixinContextAction(
          label: '保存命名版本',
          icon: FLucideIcons.bookmarkPlus,
          onSelected: () => _name(commit.id),
        ),
        if (!current)
          ZhixinContextAction(
            label: '恢复到这个版本',
            icon: FLucideIcons.rotateCcw,
            onSelected: () => _restore(commit),
          ),
        // 不能撤销时不复制成一项看似可点的动作：原因仍写在“更多”菜单里，
        // 长按预览只给当前能执行的动作。
        if (undoReason == null)
          ZhixinContextAction(
            label: undoLabel,
            icon: undoDepth.isOdd ? FLucideIcons.redo2 : FLucideIcons.undo2,
            onSelected: () => _undo(commit, undoDepth),
          ),
      ],
      child: GroupRow(
        // 图标与标题都按提交类型来；动作文案只作说明，放在副标题最前面。
        // 来自另一台设备的提交用云下载图标，来源与类型分开显示（审查 S23）。
        icon: _kindIcon(
          commit.kind,
          undoDepth: undoDepth,
          isRemote: commit.isRemote,
        ),
        iconColor: current ? theme.colors.primary : null,
        title: title,
        titleWidget: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: subtitle,
        suffix: moreMenu(
          items: [
            ZhixinMenuItem(label: '查看明细', onSelected: () => _details(commit)),
            if (!current)
              ZhixinMenuItem(
                label: '与当前比较',
                onSelected: () => _compare(history.head, commit),
              ),
            ZhixinMenuItem(label: '保存命名版本', onSelected: () => _name(commit.id)),
            if (!current)
              ZhixinMenuItem(
                label: '恢复到这个版本',
                onSelected: () => _restore(commit),
              ),
            if (undoReason == null)
              ZhixinMenuItem(
                label: undoLabel,
                onSelected: () => _undo(commit, undoDepth),
              )
            else
              ZhixinMenuItem(
                label: undoLabel,
                subtitle: undoReason,
                enabled: false,
              ),
          ],
        ),
        onPress: () => _details(commit),
      ),
    );
  }

  /// 一处被远端覆盖的本机修改：写明哪项内容的哪个字段、本机原来的值与现在的值。
  Widget _conflictRow(ZhixinTheme theme, RevisionConflict conflict) {
    final lines = _conflictLines(conflict);
    final title =
        '${_conflictTableLabel(conflict.table)} · '
        '${_conflictFieldLabel(conflict)}';
    return GroupRow(
      leading: const LeadingIcon(FLucideIcons.cloudDownload),
      title: title,
      titleWidget: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitleWidget: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final line in lines) Text(line, style: theme.text.bodySmall),
        ],
      ),
      suffix: switch (conflict.reason) {
        // 本机已经删掉这一行，或者远端这一行撞上了本机占着的唯一键：都没有
        // 可以写回的本机值，用户确认之后把这条说明删掉即可（审查 S18）。
        RevisionConflict.deletedLocally ||
        RevisionConflict.uniqueKeyTaken => forui.FButton(
          variant: forui.FButtonVariant.outline,
          size: forui.FButtonSizeVariant.sm,
          mainAxisSize: MainAxisSize.min,
          onPress: _busy ? null : () => _dismissConflict(conflict),
          child: const Text('知道了'),
        ),
        _ => forui.FButton(
          variant: forui.FButtonVariant.outline,
          size: forui.FButtonSizeVariant.sm,
          mainAxisSize: MainAxisSize.min,
          onPress: _busy ? null : () => _keepLocal(conflict),
          child: const Text('保留本机修改'),
        ),
      },
      onPress: null,
      mutedWhenDisabled: false,
    );
  }

  Widget _pointRow(RestorePoint point) {
    final title = '${_timeText(point.createdAt)} · HEAD ${point.head ?? '未知'}';
    final subtitle =
        '${point.commitCount} 条提交 · ${point.namedCount} 个命名 · '
        '${formatBytes(point.size)}'
        '${point.reason.isEmpty ? '' : ' · ${point.reason}'}';
    return ZhixinInteractiveRow(
      rowKey: ValueKey('restore-point-row-${point.path}'),
      previewTitle: title,
      previewSubtitle: subtitle,
      clipRadius: BorderRadius.zero,
      // 右滑恢复到这里，左滑删除；长按预览给出同样两项动作。
      leadingSwipe: ZhixinSwipeAction(
        label: '恢复到这里',
        icon: FLucideIcons.rotateCcw,
        onTriggered: () => _restorePoint(point),
      ),
      trailingSwipe: ZhixinSwipeAction(
        label: '删除',
        icon: FLucideIcons.trash2,
        destructive: true,
        onTriggered: () => _deletePoint(point),
      ),
      contextActions: [
        ZhixinContextAction(
          label: '恢复到这里',
          icon: FLucideIcons.rotateCcw,
          onSelected: () => _restorePoint(point),
        ),
        ZhixinContextAction(
          label: '删除这份恢复点',
          icon: FLucideIcons.trash2,
          destructive: true,
          onSelected: () => _deletePoint(point),
        ),
      ],
      child: GroupRow(
        icon: FLucideIcons.rotateCcw,
        title: title,
        titleWidget: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: subtitle,
        suffix: moreMenu(
          items: [
            ZhixinMenuItem(
              label: '恢复到这里',
              onSelected: () => _restorePoint(point),
            ),
            ZhixinMenuItem(
              label: '删除这份恢复点',
              onSelected: () => _deletePoint(point),
            ),
          ],
        ),
        onPress: null,
        mutedWhenDisabled: false,
      ),
    );
  }

  /// 一条净变化：字段名换成中文，映射不到的内部字段不显示。
  Widget _changeTile(ZhixinTheme theme, RevisionChange change) {
    final before = change.before;
    final after = change.after;
    final keys = <String>{
      ...?before?.keys,
      ...?after?.keys,
    }.where(_fieldLabels.containsKey).toList()..sort();
    return Padding(
      padding: EdgeInsets.only(bottom: theme.space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${tableLabel(change.table)} · ${_opLabel(change.op)}',
            style: theme.text.labelLarge,
          ),
          for (final key in keys) _changeLine(theme, change, key),
        ],
      ),
    );
  }

  /// 明细里的一行：更新写前后值，新增与删除只写一侧。
  Widget _changeLine(ZhixinTheme theme, RevisionChange change, String key) {
    final before = _fieldText(change.table, key, change.before?[key]);
    final after = _fieldText(change.table, key, change.after?[key]);
    final text = change.isUpdate
        ? '${_fieldLabels[key]}：$before → $after'
        : '${_fieldLabels[key]}：${change.isDelete ? before : after}';
    return Text(text, style: theme.text.bodySmall);
  }

  /// 比较结果的一行：表与动作之外，只列映射得到中文名的字段。
  Widget _diffTile(ZhixinTheme theme, RevisionDiffEntry entry) {
    final columns = entry.columns
        .map((column) => _fieldLabels[column])
        .whereType<String>()
        .toList(growable: false);
    return Padding(
      padding: EdgeInsets.only(bottom: theme.space.tight),
      child: Text(
        '${tableLabel(entry.table)} · ${_opLabel(entry.op)} · ${entry.rowKey}'
        '${columns.isEmpty ? '' : '（${columns.join('、')}）'}',
        style: theme.text.bodySmall,
      ),
    );
  }
}
