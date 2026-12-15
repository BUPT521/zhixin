part of 'revision_engine.dart';

/// 历史字节预算：提交变更明细与检查点压缩后长度之和的默认上限。
const int revisionHistoryBudgetBytes = 256 * 1024 * 1024;

/// 自动裁剪的提交条数阈值：历史超过这么多条提交时自动裁剪一次。
const int revisionAutoRetentionCommits = 500;

/// 保留天数的设置键，写在 `app_meta` 里；开发阶段不向下兼容，改口径时直接换
/// 键名（ADR-0001）。
const String revisionRetentionDaysKey = 'revision_retention_days';

/// 上一次自动裁剪保留到的下界编号，持久化在 `app_meta` 里避免重启后重复扫描。
const String revisionAutoRetentionFromKey = 'revision_auto_retention_from';

/// 历史下游读者还没读完，清理历史被拒绝。
///
/// [reasons] 是给人看的原因，界面直接显示；清理历史会删掉全部提交，落后于
/// `HEAD` 的阻塞读取位置之后再也读不到这些提交，所以先拒绝、等读者追上。
class RevisionBlocked implements Exception {
  const RevisionBlocked(this.reasons);

  final List<String> reasons;

  @override
  String toString() =>
      reasons.isEmpty ? '暂时不能清理历史' : '暂时不能清理历史：${reasons.join('；')}';
}

/// 留存与维护：命名版本、清理历史、按时间与容量裁剪、自动留存、附件回收
/// 与核对、占用统计，以及历史下游读取位置的阻塞判断。
///
/// 拥有者：泳道 B（ADR-0039 第 3.3 节）。
mixin RevisionMaintenanceMixin {
  /// 引擎本身；字段与同库其他文件的方法都经它访问。
  RevisionEngine get self;

  /// 上一次自动裁剪留下的下界；边界没有前进时不必再裁剪一遍。
  ///
  /// 时间窗口里的历史本身就超过预算时，下界会停在窗口起点不动，这时只需要
  /// 重新算一次边界（只读、不读业务表），区间里没有新的提交可删就不用开
  /// 维护事务。
  int? _autoRetentionFrom;

  /// 命名版本，按创建时间倒序；`HEAD` 不在其中（ADR-0054 决定第 4 条）。
  Future<List<RevisionRef>> refs(RawExecutor executor) async {
    final rows = await selectRows(
      executor,
      'revision_ref',
      orderBy: 'created_at DESC',
    );
    return rows.map(RevisionRef.fromRow).toList(growable: false);
  }

  /// 本机还没推送的命名版本墓碑，按删除时间先后。
  Future<List<RevisionRefTombstone>> tombstones(RawExecutor executor) async {
    final rows = await selectRows(
      executor,
      'revision_ref_tombstone',
      orderBy: 'deleted_at',
    );
    return rows.map(RevisionRefTombstone.fromRow).toList(growable: false);
  }

  /// 推送成功之后把这条命名版本标成已同步。
  ///
  /// 同步收尾在事务里调用：按名字、指向的提交与更新时间匹配，笔记按 `IS`
  /// 比较，避免把另一台设备刚改过的行标错。条件写成查询放在数据层，应用层
  /// 不再直接拼 `UPDATE revision_ref`（A31）。
  Future<void> markRefSynced(RawExecutor txn, RevisionRef ref) => updateRow(
    txn,
    'revision_ref',
    {'sync_state': RevisionRefSyncState.clean.value},
    where: 'name = ? AND commit_uid = ? AND updated_at = ? AND note IS ?',
    whereArgs: [ref.name, ref.commitUid, ref.toRow()['updated_at'], ref.note],
  );

  /// 命名版本名与提交编号的对应；本机已经没有这条提交时值为空（只剩标签）。
  Future<Map<String, int?>> refCommitIds(RawExecutor executor) async {
    final rows = await executor.rawQuery(
      'SELECT r.name AS name, c.id AS commit_id FROM revision_ref r '
      'LEFT JOIN revision_commit c ON c.uid = r.commit_uid',
    );
    return {
      for (final row in rows) row['name']! as String: row['commit_id'] as int?,
    };
  }

  /// 登记一条提交或一份检查点引用的附件哈希。
  ///
  /// 同一个主人先删后插，重复登记不会留下重复行；提交与检查点的写入路径都
  /// 在同一个事务里调用这里，所以引用行与明细、检查点一起提交或一起回滚。
  Future<void> recordAssetRefs(
    RawExecutor txn, {
    required String ownerKind,
    required int ownerId,
    required Iterable<String> hashes,
  }) async {
    await deleteRows(
      txn,
      'revision_asset_ref',
      where: 'owner_kind = ? AND owner_id = ?',
      whereArgs: [ownerKind, ownerId],
    );
    for (final hash in hashes.toSet()) {
      await insertRow(txn, 'revision_asset_ref', {
        'owner_kind': ownerKind,
        'owner_id': ownerId,
        'hash': hash,
      }, ignore: true);
    }
  }

  /// 历史下游读者的阻塞原因；[clearing] 为真时对应“清理历史”。
  ///
  /// 裁剪不阻止：下界提前到阻塞位置之后即可，没读完的提交照样留在库里。清理
  /// 历史会删掉全部提交，阻塞的读者之后再也读不到，所以有阻塞位置落后于
  /// `HEAD` 时拒绝执行并给出原因。
  Future<List<String>> historyBlockers(
    RawExecutor executor, {
    required bool clearing,
  }) async {
    if (!clearing) return const [];
    final head = await self.headId(executor);
    final rows = await executor.rawQuery(
      'SELECT name, position FROM revision_cursor '
      'WHERE blocking = 1 AND position < ? ORDER BY position, name',
      [head],
    );
    final reasons = <String>[];
    for (final row in rows) {
      final name = row['name']! as String;
      final position = row['position']! as int;
      if (name == RevisionCursor.syncPushed) {
        final pending = await _countRows(
          executor,
          'revision_commit',
          where: 'id > ? AND origin_device IS NULL',
          whereArgs: [position],
        );
        if (pending > 0) {
          reasons.add('还有 $pending 条修改没有同步到云端，先同步再清理');
        }
      } else {
        final pending = head - position;
        reasons.add('读取位置 $name 停在 $position，还有 $pending 条修改没有处理，先处理再清理');
      }
    }
    return reasons;
  }

  /// 命名版本：只写名称与提交的指向，不立即固化检查点。
  ///
  /// 名字先做 NFC 规范化，长度按规范化之后的字符数计，每账号最多
  /// [RevisionRef.maxRefs] 个名字，两端上限一致（ADR-0054 决定第 4 条）。指向
  /// 按提交的 uid 存，查不到时就是只剩标签的名字。命名之后、裁剪之前的重建仍从
  /// 更早的检查点回放；只有裁剪跨过这个命名提交时才固化一份 `named` 检查点
  /// （见 [_pruneOnce]）。
  Future<RevisionRef> nameCommit(
    RawDatabase db,
    int commitId, {
    required String name,
    String? note,
  }) async {
    final trimmed = normalizeRefName(name);
    if (trimmed.isEmpty) throw ArgumentError('版本名称不能为空');
    if (trimmed.runes.length > RevisionRef.maxNameLength) {
      throw ArgumentError('版本名称不能超过 ${RevisionRef.maxNameLength} 个字');
    }
    final commit = await self.commitById(db, commitId);
    if (commit == null) throw RevisionCorruption('提交 $commitId 不存在');
    return db.transaction((txn) async {
      final existing = await selectRows(txn, 'revision_ref');
      final sameName = existing.any((row) => row['name'] == trimmed);
      if (!sameName && existing.length >= RevisionRef.maxRefs) {
        throw ArgumentError('最多保留 ${RevisionRef.maxRefs} 个版本名称');
      }
      final now = formatDateTime(self.clock());
      await deleteRows(
        txn,
        'revision_ref_tombstone',
        where: 'name = ?',
        whereArgs: [trimmed],
      );
      await insertRow(txn, 'revision_ref', {
        'name': trimmed,
        'commit_uid': commit.uid,
        'sync_state': RevisionRefSyncState.dirty.value,
        'note': note?.trim(),
        'created_at': now,
        'updated_at': now,
      }, replace: true);
      return RevisionRef(
        name: trimmed,
        commitUid: commit.uid,
        syncState: RevisionRefSyncState.dirty,
        note: note?.trim(),
        createdAt: self.clock(),
        updatedAt: self.clock(),
      );
    });
  }

  /// 删除命名版本：去掉名称，只处理它独占的 `named` 检查点；留下墓碑。
  ///
  /// 墓碑让别的设备也删掉这个名字，推送成功之后由同步层删行。检查点只在这个
  /// 命名提交已经固化、且没有别的名字指向它时处理：提交还在裁剪下界之后时删除，
  /// 连同它的附件引用行一起删，否则引用表会留下没有主人的行；提交已经落到下界
  /// 之前时保留，改标成 `trimmed` 作为这条提交的重建起点（见下方注释）。
  Future<void> deleteName(RawDatabase db, String name) async {
    final normalized = normalizeRefName(name);
    await db.transaction((txn) async {
      final rows = await selectRows(
        txn,
        'revision_ref',
        where: 'name = ?',
        whereArgs: [normalized],
      );
      if (rows.isEmpty) return;
      final commitUid = rows.first['commit_uid']! as String;
      await deleteRows(
        txn,
        'revision_ref',
        where: 'name = ?',
        whereArgs: [normalized],
      );
      await insertRow(txn, 'revision_ref_tombstone', {
        'name': normalized,
        'deleted_at': formatDateTime(self.clock()),
      }, replace: true);
      final others = await selectRows(
        txn,
        'revision_ref',
        where: 'commit_uid = ?',
        whereArgs: [commitUid],
      );
      if (others.isNotEmpty) return;
      final commitId = await self.commitIdByUid(txn, commitUid);
      if (commitId == null) return;
      final checkpoints = await selectRows(
        txn,
        'revision_checkpoint',
        columns: ['id'],
        where: 'kind = ? AND commit_id = ?',
        whereArgs: ['named', commitId],
      );
      // 裁剪已经跨过这条提交时，它的变更明细随下界前的历史一起删掉了，这份命名
      // 检查点是它唯一的重建起点。删除名字不能连它一起删，否则历史里仍然列着这条
      // 提交，查看、比较与恢复却都会报“之前没有可用检查点”。保留下来的检查点改成
      // `trimmed`：它不再受命名检查点的保护，下一次裁剪跨过这条提交时会连同提交行
      // 一起删除，不会长期占用空间。
      final trimmedRows = await selectRows(
        txn,
        'revision_checkpoint',
        columns: ['commit_id'],
        where: 'kind = ?',
        whereArgs: ['trimmed'],
        orderBy: 'commit_id DESC',
        limit: 1,
      );
      final trimmedFrom = trimmedRows.isEmpty
          ? null
          : trimmedRows.first['commit_id'] as int?;
      final keepAsBaseline = trimmedFrom != null && commitId < trimmedFrom;
      for (final checkpoint in checkpoints) {
        final id = checkpoint['id']! as int;
        if (keepAsBaseline) {
          await updateRow(
            txn,
            'revision_checkpoint',
            {'kind': 'trimmed'},
            where: 'id = ?',
            whereArgs: [id],
          );
          continue;
        }
        await deleteRows(
          txn,
          'revision_asset_ref',
          where: 'owner_kind = ? AND owner_id = ?',
          whereArgs: ['checkpoint', id],
        );
        await deleteRows(
          txn,
          'revision_checkpoint',
          where: 'id = ?',
          whereArgs: [id],
        );
      }
    });
  }

  /// 去掉消息里指向已删除提交或已失去撤销入口的回执编号。
  ///
  /// 清理与裁剪在维护事务里直接删历史，不经过触发器；消息如果在同一个事务里
  /// 静默改写，检查点与重建结果就和当前数据不一致。因此回执清理放在清理之后，
  /// 由调用方开一条普通提交，让触发器照常采集这次改写。没有需要清理的编号时
  /// 不更新任何消息，也不会形成提交。
  Future<int> stripDeadReceipts(RawExecutor executor) async {
    final rows = await executor.rawQuery(
      'SELECT DISTINCT commit_id FROM revision_change',
    );
    final live = {for (final row in rows) row['commit_id']! as int};
    final messages = await selectRows(
      executor,
      'message',
      columns: ['id', 'structured_json'],
      where: "structured_json LIKE '%commit_id%'",
    );
    var changed = 0;
    for (final row in messages) {
      final payload = ChatMessagePayload.decode(
        row['structured_json'] as String?,
      );
      final updated = payload?.withoutDeadReceipts(live);
      if (updated == null) continue;
      await updateRow(
        executor,
        'message',
        {'structured_json': updated.encode()},
        where: 'id = ?',
        whereArgs: [row['id']],
      );
      changed++;
    }
    return changed;
  }

  /// 清理本机历史：以当前数据为新基线，删除全部提交明细、命名版本与检查点。
  ///
  /// 有阻塞读取位置落后于 `HEAD` 时拒绝执行，抛出带原因的 [RevisionBlocked]。
  /// 提交编号只增不减：这里不再把 `next_commit` 退回 `HEAD + 1`，占过但没有
  /// 落库的编号不会被后来的提交复用。云端不受影响，下次同步会拉回云端的命名
  /// 版本，提交不在本机时显示为只剩标签；这一步不留墓碑（ADR-0056 决定第 7、8 条）。
  Future<void> clearHistory(RawDatabase db) async {
    final blockers = await self.historyBlockers(db, clearing: true);
    if (blockers.isNotEmpty) throw RevisionBlocked(blockers);
    await db.transaction((txn) async {
      final head = await self.headId(txn);
      final checkpoint = await self._buildCheckpointData(txn);
      final commit = await self.commitById(txn, head);
      if (commit == null) throw RevisionCorruption('HEAD $head 不存在');
      await deleteRows(txn, 'revision_change');
      await deleteRows(txn, 'revision_checkpoint');
      await deleteRows(txn, 'revision_asset_ref');
      // 代次推进之后旧的遮蔽行不再对应任何保留的本机提交，清空它免得下一次
      // 推送按旧格子去掉本机改动（ADR-0040）。
      await RevisionShadows(txn).clear();
      await deleteRows(
        txn,
        'app_meta',
        where: 'key = ?',
        whereArgs: [revisionAutoRetentionFromKey],
      );
      _autoRetentionFrom = null;
      await deleteRows(
        txn,
        'revision_commit',
        where: 'id != ?',
        whereArgs: [head],
      );
      // 命名版本与还没推送的墓碑一并清空：名字下次同步从云端拉回，显示为
      // 只剩标签，不在这里留下“要传播的删除”。
      await deleteRows(txn, 'revision_ref');
      await deleteRows(txn, 'revision_ref_tombstone');
      await updateRow(
        txn,
        'revision_commit',
        {
          'parent_id': null,
          // 清理之后这条提交是本机的唯一基线：摘要按当前投影整库重算，来源
          // 设备与作者时间清空（方案 3.5、3.12）。
          'state_digest': checkpoint.stateDigest,
          'generation': commit.generation + 1,
          'kind': RevisionKind.baseline.value,
          'action': '清理后保留',
          'reverted_commit_id': null,
          'restored_commit_id': null,
          'byte_length': 0,
          'server_seq': null,
          'origin_device': null,
          'authored_at': null,
        },
        where: 'id = ?',
        whereArgs: [head],
      );
      await updateRow(txn, 'revision_state', {
        'head_commit_id': head,
        'table_digests_json': jsonEncode(checkpoint.tableDigests),
      }, where: 'id = 1');
      // 检查点写入时登记它引用的附件哈希，接着按当前数据回收附件。
      await self._writeCheckpointPayload(
        txn,
        commitId: head,
        kind: 'initial',
        payload: checkpoint.payload,
        rawBytes: checkpoint.rawBytes,
        stateDigest: checkpoint.stateDigest,
        assetHashes: checkpoint.assetHashes,
      );
      await _collectGarbage(txn, checkpoint.assetHashes.toSet());
    });
  }

  /// 有界留存：按“时间优先”的口径保留最近若干天与 `HEAD`、命名版本的提交，
  /// 更早的历史先固化成基线检查点再删除。
  ///
  /// [retentionDays] 天以内创建的提交全部保留，覆盖撤销与回执的使用窗口；
  /// 更早的提交在 [maxBytes] 预算之内继续保留，放不下时从最早的开始删。下界
  /// 与 [retentionBoundary] 是同一套计算，手动裁剪与自动裁剪都从这里走。预算
  /// 与下界都只算一次，裁剪一次完成，最多执行一次页空间回收（开启增量回收
  /// 时走 `PRAGMA incremental_vacuum`，否则回退 `VACUUM`）。
  Future<RevisionRetentionResult> prune(
    RawDatabase db, {
    int retentionDays = revisionDefaultRetentionDays,
    int? maxBytes = revisionHistoryBudgetBytes,
  }) async {
    if (retentionDays < 0) throw RangeError.range(retentionDays, 0, null);
    final boundary = await retentionBoundary(
      db,
      retentionDays: retentionDays,
      maxBytes: maxBytes,
    );
    final result = await _pruneOnce(db, boundary);
    if (maxBytes == null) return result;
    final historyBytes = await _historyBytes(db);
    if (result.removedCommits == 0 &&
        result.removedCheckpoints == 0 &&
        historyBytes <= maxBytes) {
      return result;
    }
    // 删除后的页空间优先通过增量回收归还，只按历史自身体积决定是否回收。
    await _reclaimFreePages(db);
    return _withDatabaseBytes(result, await self.databaseBytes(db));
  }

  /// 自动留存：与 `git gc --auto` 相同，在空闲检查点之后判断一次是否越过阈值。
  ///
  /// [commitCount] 与 [historyBytes] 由空闲检查点那一次只读查询一并给出，没有
  /// 越过阈值时不做任何写操作；越过之后按 [retentionBoundary] 留下的下界裁剪
  /// 一次，并在有历史被删或历史本身仍超出预算时回收空闲页。自动裁剪不清失效
  /// 回执：回执清理要作为一条普通提交写入，放进维护事务会让检查点与重建结果对
  /// 不上；界面按提交是否还在判断撤销入口，失效编号留在消息里，下一次手动裁剪时
  /// 一并清掉。
  Future<RevisionRetentionResult?> autoRetention(
    RawDatabase db, {
    required int commitCount,
    required int historyBytes,
  }) async {
    if (commitCount <= self.autoRetentionCommits &&
        historyBytes <= self.autoRetentionBytes) {
      return null;
    }
    final days = await self.retentionDays(db);
    final boundary = await retentionBoundary(
      db,
      retentionDays: days,
      maxBytes: self.autoRetentionBytes,
    );
    final oldest = await _oldestCommitId(db);
    final recordedFrom = await _readAutoRetentionFrom(db);
    if (boundary <= oldest || boundary <= (recordedFrom ?? -1)) {
      if (boundary > (recordedFrom ?? -1)) {
        await _saveAutoRetentionFrom(db, boundary);
      }
      return null;
    }
    final result = await _pruneOnce(db, boundary);
    // 持久化这次实际保留的边界：进程重启后也先比边界，没有前进就不再重复扫描。
    await _saveAutoRetentionFrom(db, result.keptFrom);
    final historyAfter = await _historyBytes(db);
    if (result.removedCommits == 0 &&
        result.removedCheckpoints == 0 &&
        historyAfter <= self.autoRetentionBytes) {
      return result;
    }
    await _reclaimFreePages(db);
    return _withDatabaseBytes(result, await self.databaseBytes(db));
  }

  Future<int> _historyBytes(RawExecutor executor) async {
    final rows = await executor.rawQuery(
      'SELECT '
      '(SELECT COALESCE(SUM(byte_length), 0) FROM revision_commit) + '
      '(SELECT COALESCE(SUM(LENGTH(payload)), 0) FROM revision_checkpoint) '
      'AS bytes',
    );
    return rows.isEmpty ? 0 : (rows.first['bytes'] as int? ?? 0);
  }

  Future<int?> _readAutoRetentionFrom(RawExecutor executor) async {
    if (_autoRetentionFrom != null) return _autoRetentionFrom;
    final rows = await executor.rawQuery(
      'SELECT value FROM app_meta WHERE key = ? LIMIT 1',
      [revisionAutoRetentionFromKey],
    );
    if (rows.isEmpty) return null;
    final parsed = int.tryParse('${rows.first['value']}');
    _autoRetentionFrom = parsed;
    return parsed;
  }

  Future<void> _saveAutoRetentionFrom(
    RawExecutor executor,
    int boundary,
  ) async {
    _autoRetentionFrom = boundary;
    await insertRow(executor, 'app_meta', {
      'key': revisionAutoRetentionFromKey,
      'value': '$boundary',
      'updated_at': formatDateTime(self.clock()),
    }, replace: true);
  }

  Future<void> _reclaimFreePages(RawDatabase db) async {
    final rows = await db.rawQuery('PRAGMA auto_vacuum');
    final mode = rows.isEmpty ? 0 : (rows.first.values.first as int? ?? 0);
    if (mode == 2) {
      await db.execute('PRAGMA incremental_vacuum');
    } else {
      await db.execute('VACUUM');
    }
  }

  /// 裁剪下界：小于它的提交（`HEAD` 与命名版本指向的除外）会被删除。
  ///
  /// 时间优先：创建时间不早于 [retentionDays] 天前的提交全部保留；更早的提交
  /// 在 [maxBytes] 之内按从新到旧的顺序继续保留，放不下就从最早的开始删。
  /// 会丢数据的读取位置（`blocking = 1`）之后一律保留，因此下界最后取“时间与
  /// 预算算出的起点”与“最小阻塞位置加一”中较小的一个。
  Future<int> retentionBoundary(
    RawExecutor executor, {
    required int retentionDays,
    int? maxBytes,
  }) async {
    if (retentionDays < 0) throw RangeError.range(retentionDays, 0, null);
    final rows = await executor.rawQuery(
      'SELECT id, created_at, byte_length FROM revision_commit ORDER BY id',
    );
    if (rows.isEmpty) throw RevisionCorruption('提交历史为空');
    final ids = [for (final row in rows) row['id']! as int];
    final cutoff = formatDateTime(
      self.clock().subtract(Duration(days: retentionDays)),
    );
    // 时间窗口是提交编号的一段后缀：从最新一条往回走，第一条早于窗口起点的
    // 提交就是要删的开始；全部早于窗口时只保留 `HEAD`。
    var firstKept = rows.length;
    for (var index = rows.length - 1; index >= 0; index--) {
      final createdAt = rows[index]['created_at'];
      if (createdAt is! String || createdAt.compareTo(cutoff) < 0) break;
      firstKept = index;
    }
    if (maxBytes != null) {
      // 预算先算上窗口内的提交与裁剪之后仍在的检查点，再从窗口外由新到旧补。
      final windowStart = firstKept < rows.length
          ? ids[firstKept]
          : ids.last + 1;
      var used = 0;
      for (var index = firstKept; index < rows.length; index++) {
        used += rows[index]['byte_length'] as int? ?? 0;
      }
      used += await _keptCheckpointBytes(executor, windowStart);
      while (firstKept > 0) {
        final cost = rows[firstKept - 1]['byte_length'] as int? ?? 0;
        if (used + cost > maxBytes) break;
        used += cost;
        firstKept--;
      }
    }
    var oldest = firstKept >= rows.length ? ids.last : ids[firstKept];
    final blocking = await _minimumBlockingPosition(executor);
    if (blocking != null && blocking + 1 < oldest) oldest = blocking + 1;
    if (oldest < ids.first) oldest = ids.first;
    return oldest;
  }

  /// 裁剪之后仍会保留的检查点字节数：下界之后的检查点与命名检查点。
  Future<int> _keptCheckpointBytes(RawExecutor executor, int oldest) async {
    final rows = await executor.rawQuery(
      'SELECT COALESCE(SUM(LENGTH(payload)), 0) AS bytes '
      'FROM revision_checkpoint WHERE commit_id >= ? OR kind = ?',
      [oldest, 'named'],
    );
    return rows.isEmpty ? 0 : (rows.first['bytes'] as int? ?? 0);
  }

  Future<int> _oldestCommitId(RawExecutor executor) async {
    final rows = await executor.rawQuery(
      'SELECT MIN(id) AS id FROM revision_commit',
    );
    return rows.isEmpty ? 0 : (rows.first['id'] as int? ?? 0);
  }

  RevisionRetentionResult _withDatabaseBytes(
    RevisionRetentionResult result,
    int databaseBytes,
  ) => RevisionRetentionResult(
    removedCommits: result.removedCommits,
    removedCheckpoints: result.removedCheckpoints,
    removedAssets: result.removedAssets,
    keptFrom: result.keptFrom,
    databaseBytes: databaseBytes,
  );

  /// [oldest] 是 [retentionBoundary] 算好的下界；已经落库的提交从这里往下删。
  Future<RevisionRetentionResult> _pruneOnce(RawDatabase db, int oldest) async {
    return db.transaction((txn) async {
      final head = await self.headId(txn);
      final idRows = await selectRows(
        txn,
        'revision_commit',
        columns: ['id'],
        orderBy: 'id',
      );
      final ids = [for (final row in idRows) row['id']! as int];
      if (ids.isEmpty) throw RevisionCorruption('提交历史为空');
      // 命名版本按 uid 指向提交：本机已经没有这条提交的名字只剩标签，不参与
      // 裁剪保护，也没有可固化的检查点（ADR-0054 决定第 4 条）。
      final namedCommits = <int>{
        for (final commitId in (await self.refCommitIds(txn)).values) ?commitId,
      };
      if (oldest > head) oldest = head;
      // 下界之前的本机提交要删掉了，指向它们的遮蔽行也一并删掉；下界之后的
      // 遮蔽行还对应待推送的本机提交，留着（ADR-0040）。
      await RevisionShadows(txn).deleteBefore(oldest);
      // 下界可能落在已经被删掉的编号上（例如读取位置停在不存在的提交），
      // 检查点只能建在仍在库里的提交上。
      final boundary = ids.firstWhere(
        (id) => id >= oldest,
        orElse: () => ids.last,
      );
      if (boundary <= ids.first) {
        final currentHashes = await self._currentAssetHashes(txn);
        return RevisionRetentionResult(
          removedCommits: 0,
          removedCheckpoints: 0,
          removedAssets: await _collectGarbage(txn, currentHashes),
          keptFrom: ids.first,
          databaseBytes: await self.databaseBytes(txn),
        );
      }
      oldest = boundary;

      // 跨过下界的命名提交先固化检查点，再删除它下面的历史；已经固化过的
      // 不再重复写一份。
      final crossing = {
        for (final commitId in namedCommits)
          if (commitId < oldest) commitId,
      };
      for (final commitId in crossing) {
        final existing = await selectRows(
          txn,
          'revision_checkpoint',
          columns: ['id'],
          where: 'kind = ? AND commit_id = ?',
          whereArgs: ['named', commitId],
          limit: 1,
        );
        if (existing.isEmpty) {
          await self.materializeCheckpoint(txn, commitId, kind: 'named');
        }
      }

      final projection = await self.projectionAt(txn, oldest);
      // 下界没有前进时（例如阻塞位置停住）不重复写同一份基线检查点。
      final existingTrimmed = await selectRows(
        txn,
        'revision_checkpoint',
        columns: ['id'],
        where: 'kind = ? AND commit_id = ?',
        whereArgs: ['trimmed', oldest],
        limit: 1,
      );
      if (existingTrimmed.isEmpty) {
        await self._writeCheckpoint(
          txn,
          commitId: oldest,
          kind: 'trimmed',
          projection: projection,
        );
      }
      final verified = await self.projectionAt(txn, oldest);
      if (!projectionsEqual(projection, verified)) {
        throw RevisionCorruption('裁剪前的新基线校验失败，已取消本次清理');
      }

      final removedCommits = <int>[
        for (final id in ids)
          if (id < oldest && id != head && !namedCommits.contains(id)) id,
      ];
      // 只为计数的查询用 COUNT(*)：下界之前的非命名检查点都会被删掉。
      final removedCheckpoints = await _countRows(
        txn,
        'revision_checkpoint',
        where: 'commit_id < ? AND kind != ?',
        whereArgs: [oldest, 'named'],
      );

      // 引用表没有外键，删除提交或检查点时手工清掉对应的行；变更明细与外键
      // 级联不经过引用表。
      await deleteRows(
        txn,
        'revision_asset_ref',
        where: 'owner_kind = ? AND owner_id < ?',
        whereArgs: ['change', oldest],
      );
      await deleteRows(
        txn,
        'revision_change',
        where: 'commit_id < ?',
        whereArgs: [oldest],
      );
      await deleteRows(
        txn,
        'revision_checkpoint',
        where: 'commit_id < ? AND kind != ?',
        whereArgs: [oldest, 'named'],
      );
      for (final id in removedCommits) {
        await deleteRows(
          txn,
          'revision_commit',
          where: 'id = ?',
          whereArgs: [id],
        );
      }
      // 被删掉的中间提交不再作为父提交；保留下来的提交父指针置空，更早的
      // 历史因此不再能从下界往上追溯（ADR-0054 实施前核对第 3 条）。
      await updateRow(
        txn,
        'revision_commit',
        {'parent_id': null},
        where: 'parent_id IS NOT NULL AND parent_id < ?',
        whereArgs: [oldest],
      );
      await _purgeOrphanAssetRefs(txn);

      final currentHashes = await self._currentAssetHashes(txn);
      return RevisionRetentionResult(
        removedCommits: removedCommits.length,
        removedCheckpoints: removedCheckpoints,
        removedAssets: await _collectGarbage(txn, currentHashes),
        keptFrom: oldest,
        databaseBytes: await self.databaseBytes(txn),
      );
    });
  }

  Future<int> _countRows(
    RawExecutor executor,
    String table, {
    String? where,
    List<Object?>? whereArgs,
  }) async {
    final buffer = StringBuffer('SELECT COUNT(*) AS count FROM ');
    buffer.write(quoteSqlName(table));
    if (where != null && where.trim().isNotEmpty) buffer.write(' WHERE $where');
    final rows = await executor.rawQuery(buffer.toString(), whereArgs);
    return rows.isEmpty ? 0 : (rows.first['count'] as int? ?? 0);
  }

  /// 仍然阻塞裁剪的最小读取位置。
  ///
  /// 与 [RevisionCursors.minimumBlockingPosition] 是同一条查询；part 文件共享
  /// 主文件里的 import，这里直接查库，口径与那边保持一致。
  Future<int?> _minimumBlockingPosition(RawExecutor executor) async {
    final rows = await executor.rawQuery(
      'SELECT MIN(position) AS position FROM revision_cursor WHERE blocking = 1',
    );
    return rows.isEmpty ? null : rows.first['position'] as int?;
  }

  /// 自动裁剪与数据版本页共用的保留天数，存在 `app_meta` 里。
  ///
  /// 没有设置或值损坏时用默认的 [revisionDefaultRetentionDays] 天；超出可选
  /// 范围的值收进范围，界面与自动裁剪读到的是同一个数。
  Future<int> retentionDays(RawExecutor executor) async {
    final rows = await executor.rawQuery(
      'SELECT value FROM app_meta WHERE key = ? LIMIT 1',
      [revisionRetentionDaysKey],
    );
    final value = rows.isEmpty ? null : int.tryParse('${rows.first['value']}');
    if (value == null) return revisionDefaultRetentionDays;
    if (value < revisionRetentionDayOptions.first) {
      return revisionRetentionDayOptions.first;
    }
    if (value > revisionRetentionDayOptions.last) {
      return revisionRetentionDayOptions.last;
    }
    return value;
  }

  /// 引用表里仍有主人的附件哈希：提交行或检查点行还在，引用才算数。
  Future<Set<String>> _referencedAssetHashes(RawExecutor executor) async {
    final rows = await executor.rawQuery(
      'SELECT DISTINCT hash FROM revision_asset_ref WHERE '
      "(owner_kind = 'change' AND owner_id IN "
      '(SELECT id FROM revision_commit)) OR '
      "(owner_kind = 'checkpoint' AND owner_id IN "
      '(SELECT id FROM revision_checkpoint))',
    );
    return {for (final row in rows) row['hash']! as String};
  }

  /// 删除没有主人的引用行；删除提交或检查点之后调用。
  Future<void> _purgeOrphanAssetRefs(RawExecutor executor) async {
    await executor.execute(
      'DELETE FROM revision_asset_ref WHERE '
      "(owner_kind = 'change' AND owner_id NOT IN "
      '(SELECT id FROM revision_commit)) OR '
      "(owner_kind = 'checkpoint' AND owner_id NOT IN "
      '(SELECT id FROM revision_checkpoint))',
    );
  }

  /// 附件回收：当前投影的附件哈希加上引用表里仍有主人的哈希，其余对象删除。
  ///
  /// 引用表为空而检查点表非空时不做回收：检查点与提交都把附件清单写在引用表
  /// 里，两者都不为空却没有引用行只能说明历史不完整，这时回收会删掉仍被引用
  /// 的附件，宁可留下也不误删（审查 S2 核对时保留的判断）。
  Future<int> _collectGarbage(
    RawExecutor executor,
    Set<String> currentHashes,
  ) async {
    final objects = await self.assets.objectHashes(executor);
    final referenced = await _referencedAssetHashes(executor);
    if (referenced.isEmpty) {
      final incomplete = await executor.rawQuery(
        'SELECT 1 FROM revision_checkpoint LIMIT 1',
      );
      if (incomplete.isNotEmpty) return 0;
    }
    final keep = <String>{...currentHashes, ...referenced};
    if (objects.isEmpty) {
      await self.assets.collectOrphanFiles(executor, keep: keep);
      return 0;
    }
    return self.assets.collectGarbage(executor, keep: keep);
  }

  /// 数据库里仍在使用的全部附件哈希（当前投影 ∪ 提交与检查点引用表）。
  Future<Set<String>> allReferencedAssetHashes(RawExecutor executor) async {
    final all = <String>{...await _referencedAssetHashes(executor)};
    all.addAll(await self._currentAssetHashes(executor));
    return all;
  }

  Future<int> databaseBytes(RawExecutor executor) async {
    final page = await executor.rawQuery('PRAGMA page_count');
    final size = await executor.rawQuery('PRAGMA page_size');
    final count = page.isEmpty ? 0 : page.first.values.first! as int;
    final bytes = size.isEmpty ? 0 : size.first.values.first! as int;
    return count * bytes;
  }

  /// 检查点、变更明细与当前投影引用的附件是否都能读出并通过哈希校验。
  ///
  /// 引用来自 `revision_asset_ref` 里仍有主人的行与当前投影，不再解码全部变更
  /// 明细与检查点清单。备份时把整库带走，所以三类引用都要核对，缺任何一张都
  /// 算备份不完整。
  Future<List<String>> verifyAssets(RawExecutor executor) async {
    final all = await allReferencedAssetHashes(executor);
    final missing = <String>[];
    for (final hash in all) {
      if (!await self.assets.verify(executor, hash)) missing.add(hash);
    }
    return missing;
  }
}
