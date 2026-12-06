part of 'data_version_page.dart';

/// 数据版本页的用户操作：冲突处理、命名、详情与比较、恢复、撤销与导出导入清理。
extension _DataVersionActions on _DataVersionPageState {
  /// 保存保留天数：自动裁剪与手动裁剪读同一个设置，保存失败时退回原值。
  Future<void> _setRetentionDays(int? days) async {
    if (days == null || days == _keepDays) return;
    final previous = _keepDays;
    _update(() => _keepDays = days);
    try {
      await _flows.saveRetentionDays(days);
    } catch (error, stack) {
      if (!mounted) return;
      _update(() => _keepDays = previous);
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '保存保留天数',
          kind: 'data_version_retention_days',
          kept: '保留天数仍是 $previous 天',
          next: '可以稍后再试',
        ),
      );
    }
  }

  /// 把一处被覆盖的本机修改写回：数据层生成一条普通提交，冲突随之标为已处理。
  Future<void> _keepLocal(RevisionConflict conflict) async {
    if (_busy) return;
    _update(() => _busy = true);
    try {
      final commit = await _flows.keepLocal(conflict.id);
      if (!mounted) return;
      if (commit == null) {
        _report('本机修改还没有写回，可以稍后再试');
        return;
      }
      _report('已把本机原来的值写回为一条新提交');
      _showAppendedCommit();
      _loadConflicts();
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '保留本机修改',
          kind: 'data_version_keep_local',
          kept: '本机数据没有改动',
          next: '可以再试一次',
        ),
      );
    } finally {
      _update(() => _busy = false);
    }
  }

  /// 消解一条本机已删的覆盖记录：没有可写回的本机值，确认之后直接删掉记录。
  Future<void> _dismissConflict(RevisionConflict conflict) async {
    if (_busy) return;
    _update(() => _busy = true);
    try {
      final dismissed = await _flows.dismissConflict(conflict.id);
      if (!mounted) return;
      _report(dismissed ? '已忽略这条同步覆盖记录' : '这条记录已经处理过了');
      _loadConflicts();
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '忽略同步覆盖',
          kind: 'data_version_dismiss_conflict',
          kept: '本机数据没有改动',
          next: '可以再试一次',
        ),
      );
    } finally {
      _update(() => _busy = false);
    }
  }

  Future<void> _name([int? commitId]) async {
    final target = commitId ?? _view?.history.head;
    if (target == null || _busy) return;
    final result = await showZhixinDialog<({String name, String note})>(
      context: context,
      builder: (_) => const _NameVersionDialog(),
    );
    if (result == null || !mounted) return;
    final (:name, :note) = result;
    _update(() => _busy = true);
    try {
      await _flows.name(target, label: name, note: note);
      _report('已保存命名版本“$name”');
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '保存命名版本',
          kind: 'data_version_name',
          kept: '提交历史没有改动',
          next: '可以再试一次',
        ),
      );
    } finally {
      _update(() => _busy = false);
    }
  }

  Future<void> _details(RevisionCommit commit) async {
    try {
      final details = await _flows.details(commit.id);
      if (!mounted) return;
      if (details == null) {
        _report('这条提交的明细已经不在本机，提交历史里仍然列着它。');
        return;
      }
      await _showDetails(details);
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '查看提交明细',
          kind: 'data_version_details',
          kept: '提交历史没有改动',
          next: '可以再试一次',
        ),
      );
    }
  }

  Future<void> _showDetails(RevisionDetails details) {
    final commit = details.commit;
    final theme = context.zhixin;
    return showZhixinSheet<void>(
      context: context,
      title: commit.action,
      builder: (context) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${_timeText(commit.createdAt)} · ${_actorLabel(commit.actor)} · '
            '${commit.changeCount} 处变化',
            style: theme.text.bodySmall,
          ),
          SizedBox(height: theme.space.md),
          if (details.changes.isEmpty)
            const Text('这次提交没有明细。')
          else
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final change in details.changes)
                      _changeTile(theme, change),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _compare(int head, RevisionCommit commit) async {
    final RevisionDiff diff;
    try {
      diff = await _flows.compare(commit.id, head);
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '比较当前版本',
          kind: 'data_version_compare',
          kept: '当前数据没有改动',
          next: '可以再试一次',
        ),
      );
      return;
    }
    if (!mounted) return;
    final theme = context.zhixin;
    await showZhixinSheet<void>(
      context: context,
      title: '与当前版本比较',
      builder: (context) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '新增 ${diff.insertCount} · 修改 ${diff.updateCount} · '
            '删除 ${diff.deleteCount}',
            style: theme.text.bodySmall,
          ),
          SizedBox(height: theme.space.md),
          if (diff.isEmpty)
            const Text('两个版本的业务数据一致。')
          else
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final entry in diff.entries) _diffTile(theme, entry),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _restore(RevisionCommit commit) async {
    if (_busy) return;
    _update(() => _busy = true);
    try {
      final preview = await _flows.previewRestore(commit.id);
      if (!mounted) return;
      final confirmed = await showRestoreConfirmDialog(
        context,
        prompt: _flows.versionRestorePrompt(commit: commit, preview: preview),
      );
      if (!confirmed || !mounted) return;
      final restored = await _flows.restoreVersion(
        commit.id,
        expectedHead: preview.head,
      );
      if (!mounted) return;
      _showAppendedCommit();
      _report(
        restored.cacheWarning == null
            ? '已恢复并追加一条提交'
            : '已恢复并追加一条提交；${restored.cacheWarning}',
      );
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '恢复到选中的版本',
          kind: 'data_version_restore',
          kept: '当前数据没有改动',
          next: '可以重新选择目标版本后再试',
        ),
      );
    } finally {
      _update(() => _busy = false);
    }
  }

  /// 撤销或重做一条提交。
  ///
  /// 撤销普通提交直接写入；撤销一条撤销提交就是重做，先把会发生什么讲清楚再
  /// 执行：写回它撤销掉的内容、追加一条新提交、消息里的回执不恢复。
  Future<void> _undo(RevisionCommit commit, int undoDepth) async {
    if (_busy) return;
    final label = _undoActionLabel(undoDepth);
    if (undoDepth > 0) {
      final confirmed = await _confirmUndoChain(commit, undoDepth);
      if (!confirmed || !mounted) return;
    }
    _update(() => _busy = true);
    try {
      final result = await _flows.undoCommit(commit.id);
      if (result.applied && mounted) _showAppendedCommit();
      _report(result.message);
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: label,
          kind: undoDepth.isOdd ? 'data_version_redo' : 'data_version_undo',
          kept: '原来的内容保持不变',
          next: '可以再试一次',
        ),
      );
    } finally {
      _update(() => _busy = false);
    }
  }

  /// 撤销一条撤销提交之前的确认：链上第奇数条撤销提交是重做，第偶数条是撤销
  /// 这次重做，两种动作都会追加提交，区别在于写回还是去掉内容。
  Future<bool> _confirmUndoChain(RevisionCommit commit, int undoDepth) async {
    final theme = context.zhixin;
    final redo = undoDepth.isOdd;
    final impact = redo
        ? '会把这条撤销去掉的内容按原来的样子重新写入，并追加一条新提交；'
              '之后有人改过同一项内容时不能重做。'
        : '会重新去掉这次重做写回的内容，回到撤销后的状态，并追加一条新提交；'
              '之后有人改过同一项内容时不能撤销。';
    final rollback = redo
        ? '重做之后原提交重新可以撤销；消息里的回执不会恢复，界面按提交是否仍可撤销重新判断。'
        : '撤销之后原来那条撤销提交重新可以重做；消息里的回执不会恢复。';
    return confirmZhixin(
      context: context,
      title: redo ? '重做这次撤销' : '撤销这次重做',
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '来源：${_timeText(commit.createdAt)} 的提交 #${commit.id}'
            '（${commit.action}）。',
          ),
          SizedBox(height: theme.space.xs),
          Text(impact),
          SizedBox(height: theme.space.gap),
          Text(rollback, style: theme.text.bodySmall),
        ],
      ),
      confirmLabel: redo ? '重做' : '撤销',
    );
  }

  Future<void> _exportCurrent() async {
    if (_busy) return;
    _update(() => _busy = true);
    try {
      final uri = await _flows.exportCurrent();
      _report(uri == null ? '已取消导出' : '已导出当前数据：$uri');
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '导出当前数据',
          kind: 'data_version_export',
          kept: '本机数据没有改动',
          next: '可以检查剩余存储空间后重试',
        ),
      );
    } finally {
      _update(() => _busy = false);
    }
  }

  /// 手动检查数据完整性：从检查点重放比对摘要，再核对附件；结果框说明检查范围与建议。
  ///
  /// 检查只读，不改数据；发现问题时逐条列出第几处不一致，并给出处理建议。
  Future<void> _checkIntegrity() async {
    if (_busy) return;
    _update(() => _busy = true);
    try {
      final result = await _flows.checkIntegrity();
      if (!mounted) return;
      await showIntegrityReport(context, result);
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '检查数据完整性',
          kind: 'data_version_integrity_check',
          kept: '本机数据没有改动',
          next: '可以再试一次',
        ),
      );
    } finally {
      _update(() => _busy = false);
    }
  }

  /// 导出前自动检查：通过时返回真，发现不一致时先说明再由用户决定是否继续。
  ///
  /// 检查本身失败时给出提示并返回空，调用方据此不继续导出：没有核对过的备份
  /// 不能当成完整。返回空与用户取消（假）分开，取消时给一句“已取消”。
  Future<bool?> _confirmIntegrityBeforeExport(String action) async {
    if (_busy) return null;
    _update(() => _busy = true);
    try {
      final result = await _flows.checkIntegrity();
      if (!mounted) return null;
      return await confirmExportAfterIntegrityCheck(
        context,
        result,
        action: action,
      );
    } catch (error, stack) {
      if (!mounted) return null;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '检查数据完整性',
          kind: 'data_version_integrity_check',
          kept: '本机数据没有改动',
          next: '可以稍后再试',
        ),
      );
      return null;
    } finally {
      _update(() => _busy = false);
    }
  }

  /// 备份版本库：先自动检查完整性，发现不一致时说明并让用户决定是否继续。
  Future<void> _backupRepository() async {
    if (_busy) return;
    final confirmed = await _confirmIntegrityBeforeExport('备份版本库');
    if (confirmed == null || !mounted) return;
    if (!confirmed) {
      _report('已取消备份');
      return;
    }
    _update(() => _busy = true);
    try {
      final uri = await _flows.backupRepository();
      _report(uri == null ? '已取消备份' : '已备份版本库：$uri');
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '备份版本库',
          kind: 'data_version_backup',
          kept: '本机数据没有改动',
          next: '可以检查剩余存储空间后重试',
        ),
      );
    } finally {
      _update(() => _busy = false);
    }
  }

  Future<void> _importCurrent() async {
    if (_busy) return;
    final picked = await FilePicker.pickFile(dialogTitle: '选择数据包');
    final path = picked?.path;
    if (picked == null || path == null || !mounted) return;
    // 超过上限的包不读进内存：先看文件大小，再决定是否读取。
    final size = await picked.length();
    if (!mounted) return;
    if (size != null && size > dataPackageMaxBytes) {
      _report(dataPackageTooLargeMessage(size));
      return;
    }
    final int expectedHead;
    final Uint8List bytes;
    try {
      expectedHead = await _flows.currentHead();
      bytes = await File(path).readAsBytes();
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '读取数据包',
          kind: 'data_version_import_read',
          kept: '当前数据没有改动',
          next: '可以换一个数据包再试',
        ),
      );
      return;
    }
    if (!mounted) return;
    final confirmed = await confirmZhixin(
      context: context,
      title: '导入当前数据',
      content: const Text(
        '数据包里的业务数据与附件会追加为一条提交，现有历史仍保留。'
        '导入前会重新核对当前版本，期间有新的写入时停止。确定导入？',
      ),
      confirmLabel: '导入',
    );
    if (!confirmed || !mounted) return;
    _update(() => _busy = true);
    try {
      final imported = await _flows.importCurrent(
        bytes,
        expectedHead: expectedHead,
      );
      switch (imported) {
        case Success(:final value):
          _showAppendedCommit();
          _report(value ?? '已导入当前数据');
        case Failure(:final reason):
          if (!mounted) return;
          _report(
            describeFailureReason(
              context,
              reason,
              kind: 'data_version_import',
              kept: '当前数据没有改动',
              next: '可以检查数据包后重试',
            ),
          );
      }
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '导入当前数据',
          kind: 'data_version_import',
          kept: '当前数据没有改动',
          next: '可以检查数据包后重试',
        ),
      );
    } finally {
      _update(() => _busy = false);
    }
  }

  Future<void> _restoreRepository() async {
    if (_busy) return;
    await _restorePackage();
  }

  /// 数据包与恢复点走同一条恢复流程：预检、说明影响与回退，再整库替换。
  ///
  /// 读包、校验与写入的每一步只在这一页里就地说一句，只有最终结果提示一次。
  Future<void> _restorePackage({Uint8List? preset, String? origin}) async {
    if (_busy) return;
    _update(() {
      _busy = true;
      _restoreStatus = null;
    });
    try {
      final message = await runPackageRestore(
        context,
        preset: preset,
        origin: origin,
        onStatus: (message) {
          _update(() => _restoreStatus = message);
        },
      );
      if (!mounted) return;
      _update(() => _restoreStatus = null);
      if (message != null) _report(message);
    } catch (error, stack) {
      if (!mounted) return;
      _update(() => _restoreStatus = null);
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '恢复数据包',
          kind: 'restore_apply',
          kept: '当前数据保留',
          next: '可以检查数据包后重试',
        ),
      );
    } finally {
      _update(() => _busy = false);
    }
  }

  Future<void> _restorePoint(RestorePoint point) async {
    if (_busy) return;
    final Uint8List bytes;
    try {
      bytes = await _flows.readRestorePoint(point);
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '读取恢复点',
          kind: 'data_version_restore_point_read',
          kept: '恢复点文件没有改动',
          next: '可以再试一次',
        ),
      );
      return;
    }
    if (!mounted) return;
    await _restorePackage(
      preset: bytes,
      origin: '恢复点（${_timeText(point.createdAt)}，HEAD ${point.head ?? '未知'}）',
    );
  }

  Future<void> _deletePoint(RestorePoint point) async {
    if (_busy) return;
    final confirmed = await confirmZhixin(
      context: context,
      title: '删除这份恢复点',
      content: const Text('删除后不能再从这份恢复点回到当时的数据；当前记录不受影响。'),
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    _update(() => _busy = true);
    try {
      await _flows.deleteRestorePoint(point);
      _report('已删除恢复点');
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '删除恢复点',
          kind: 'data_version_restore_point_delete',
          kept: '恢复点还在',
          next: '可以再试一次',
        ),
      );
    } finally {
      _update(() => _busy = false);
    }
  }

  /// 清理前的确认：先读历史下游读者的阻塞原因，有原因时写在框里并禁用确认。
  ///
  /// [clearing] 为真时对应“清理本机历史”，否则对应“按留存清理”。读不到原因时
  /// 不弹确认，按读取失败提示一次：不能在没有核对的情况下删提交。
  Future<bool> _confirmCleanup({
    required String title,
    required Widget content,
    required bool clearing,
    required String confirmLabel,
  }) async {
    final List<String> blockers;
    try {
      blockers = await _flows.historyBlockers(clearing: clearing);
    } catch (error, stack) {
      if (!mounted) return false;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '核对清理条件',
          kind: 'data_version_blockers',
          kept: '提交历史没有改动',
          next: '可以稍后再试',
        ),
      );
      return false;
    }
    if (!mounted) return false;
    if (blockers.isEmpty) {
      return confirmZhixin(
        context: context,
        title: title,
        content: content,
        confirmLabel: confirmLabel,
        destructive: true,
      );
    }
    final theme = context.zhixin;
    final confirmed = await showZhixinAlert<bool>(
      context: context,
      title: title,
      cancelLabel: '取消',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          content,
          SizedBox(height: theme.space.md),
          Text('现在还不能清理：', style: theme.text.labelLarge),
          for (final blocker in blockers)
            Padding(
              padding: EdgeInsets.only(top: theme.space.tight),
              child: Text('· $blocker', style: theme.text.bodySmall),
            ),
        ],
      ),
      actions: [
        // 有阻塞时数据层会拒绝执行，按钮直接禁用，用户不会点完才发现没清理。
        forui.FButton(
          variant: forui.FButtonVariant.destructive,
          mainAxisSize: MainAxisSize.min,
          onPress: null,
          child: Text(confirmLabel),
        ),
      ],
    );
    return confirmed ?? false;
  }

  Future<void> _prune() async {
    if (_busy) return;
    final total = _view?.usage.commitCount ?? 0;
    final confirmed = await _confirmCleanup(
      title: '按留存清理',
      clearing: false,
      confirmLabel: '清理',
      content: Text(
        '当前共 $total 条提交。最近 $_keepDays 天内的提交全部保留；'
        '更早的提交在字节预算之内继续保留，超出预算时从最早的开始删，'
        '当前 HEAD 与命名版本指向的提交不会被删除。'
        '被删提交对应的“撤销”不再有效，删除后无法恢复；'
        '当前数据与命名版本保留；出现失效回执时还会追加一条不可撤销的清理提交。确定清理？',
      ),
    );
    if (!confirmed || !mounted) return;
    _update(() => _busy = true);
    try {
      final result = await _flows.prune(retentionDays: _keepDays);
      final notice = result.receiptsPending
          ? '；失效回执还没有清理完，下次清理会再试'
          : result.removedCommits > 0
          ? '；更早的回执不再提供撤销入口'
          : '';
      _report(
        '已清理 ${result.removedCommits} 条提交、${result.removedCheckpoints} 个检查点、'
        '${result.removedAssets} 个附件，保留最近 $_keepDays 天内的提交与命名版本$notice',
      );
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '清理旧提交',
          kind: 'data_version_prune',
          kept: '当前数据与命名版本保留',
          next: '可以稍后再试',
        ),
      );
    } finally {
      _update(() => _busy = false);
    }
  }

  /// 删除命名版本：只去掉名称，不删提交；撤销入口由提交本身判断，不受影响。
  ///
  /// 删除会在所有设备上生效：本机写墓碑，下次同步推给云端。
  Future<void> _deleteName(RevisionRef ref) async {
    if (_busy) return;
    final confirmed = await confirmZhixin(
      context: context,
      title: '删除命名版本',
      content: Text(
        '删除命名版本“${ref.name}”之后，这个名称在所有登录了这个账号的设备上都不再出现。'
        '它不会删除任何提交，“撤销”入口仍然有效；当前数据与提交历史保持原样，'
        '仍可以从提交历史恢复到这个版本。',
      ),
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    _update(() => _busy = true);
    try {
      await _flows.deleteName(ref.name);
      _report('已删除命名版本“${ref.name}”');
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '删除命名版本',
          kind: 'data_version_name_delete',
          kept: '命名版本还在',
          next: '可以再试一次',
        ),
      );
    } finally {
      _update(() => _busy = false);
    }
  }

  Future<void> _clearHistory() async {
    if (_busy) return;
    final confirmed = await _confirmCleanup(
      title: '清理本机历史',
      clearing: true,
      confirmLabel: '清理',
      content: const Text(
        '将以当前数据为新基线，删除全部提交明细、检查点与命名版本；'
        '当前记录、附件与之后的提交保留。更早的回执会失去撤销入口。确定清理？',
      ),
    );
    if (!confirmed || !mounted) return;
    _update(() => _busy = true);
    try {
      final receiptsPending = await _flows.clearHistory();
      _report(
        receiptsPending
            ? '已清理本机历史，当前数据保留；失效回执还没有清理完，下次清理会再试'
            : '已清理本机历史，当前数据保留；更早的回执不再提供撤销入口',
      );
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '清理本机历史',
          kind: 'data_version_clear_history',
          kept: '当前数据保留',
          next: '可以再试一次',
        ),
      );
    } finally {
      _update(() => _busy = false);
    }
  }
}

/// 保存命名版本的对话框：保存按钮常亮，名称为空时就地说明并留在弹窗内。
///
/// 返回值是名称与备注；取消或点遮罩关闭时返回空，调用方据此不写提交。
class _NameVersionDialog extends StatefulWidget {
  const _NameVersionDialog();

  @override
  State<_NameVersionDialog> createState() => _NameVersionDialogState();
}

class _NameVersionDialogState extends State<_NameVersionDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _note = TextEditingController();
  String? _nameError;

  @override
  void dispose() {
    _name.dispose();
    _note.dispose();
    super.dispose();
  }

  void _save() {
    final label = _name.text.trim();
    if (label.isEmpty) {
      setState(() => _nameError = '先写一个版本名称再保存。');
      return;
    }
    Navigator.of(context).pop((name: label, note: _note.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: const Text('保存命名版本'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          forui.FTextField(
            control: .managed(
              controller: _name,
              onChange: (_) {
                if (_nameError != null) setState(() => _nameError = null);
              },
            ),
            autofocus: true,
            maxLength: 30,
            label: const Text('名称'),
            error: _nameError == null ? null : Text(_nameError!),
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(controller: _note),
            maxLength: 60,
            label: const Text('备注（可选）'),
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        forui.FButton(
          mainAxisSize: MainAxisSize.min,
          onPress: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
