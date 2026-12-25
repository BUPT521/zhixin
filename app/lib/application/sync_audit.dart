part of 'sync_service.dart';

String _fingerprint(
  String updated,
  String? deleted,
  Map<String, Object?>? payload,
) {
  int instant(String date) => DateTime.parse(date).millisecondsSinceEpoch;
  final keys = payload?.keys.toList()?..sort();
  final fields = <Object?>[
    instant(updated),
    if (deleted != null) instant(deleted),
  ];
  if (keys != null && deleted == null) {
    for (final key in keys) {
      final v = payload![key];
      fields.add([
        key,
        if ((key == 'created_at' || key == 'updated_at') && v is String)
          instant(v)
        else if (v is double && v == v.truncate())
          v.toInt()
        else
          v,
      ]);
    }
  }
  return sha256.convert(utf8.encode(jsonEncode(fields))).toString();
}

extension SyncAudit on SyncService {
  /// 只在用户要求时逐页读云端，不改变游标。核对期间任何写入都会使结论失效。
  Future<String> audit() async {
    if (_paused > 0 || syncing) throw StateError('请等当前同步结束后再检查');
    final check = _guard();
    check();
    return withSyncPaused(() async {
      Future<ServerSyncState> state() async {
        check();
        final value = await account.call((c, t) {
          check();
          return c.syncState(t);
        });
        check();
        _checkSyncVersions(value);
        return value;
      }

      final base = await state();
      Future<void> stable() async {
        check();
        final cursor = await repo.cursor();
        if (cursor.generation != base.generation ||
            cursor.lastSeq != base.head ||
            await repo.pendingCount() != 0 ||
            await repo.needsRebaseline()) {
          throw StateError('本机与云端进度不同，请先同步后再检查');
        }
      }

      await stable();
      final local = <(String, String), String>{};
      await for (final row in repo.auditRows()) {
        check();
        local[(row.tableName, row.rowId)] = _fingerprint(
          row.updatedAt,
          row.deletedAt,
          row.payload,
        );
      }
      final counts = <String, int>{};
      final examples = <String>[];
      var records = 0;
      void mismatch((String, String) key) {
        counts.update(key.$1, (n) => n + 1, ifAbsent: () => 1);
        if (examples.length < 5) examples.add('${key.$1}/${key.$2}');
      }

      var after = 0;
      while (after < base.head) {
        check();
        final page = await account.call((c, t) {
          check();
          return c.pullRows(t, generation: base.generation, afterSeq: after);
        });
        check();
        if (page.resetRequired ||
            page.head != base.head ||
            page.generation != base.generation ||
            page.rows.isEmpty) {
          throw StateError('检查期间云端已变化，请同步后重新检查');
        }
        for (final row in page.rows) {
          if (row.serverSeq <= after || row.serverSeq > base.head) {
            throw const FormatException('同步分页无效');
          }
          after = row.serverSeq;
          final key = (row.tableName, row.rowId);
          final digest = local.remove(key);
          // 新设备没有可恢复的正文，远端墓碑在本机可以没有对应行。
          if (row.isDeleted && digest == null) continue;
          records++;
          if (digest !=
              _fingerprint(row.updatedAt, row.deletedAt, row.payload)) {
            mismatch(key);
          }
        }
        if (page.hasMore != (after < base.head)) {
          throw const FormatException('同步分页不完整');
        }
      }
      local.keys.forEach(mismatch);
      final hashes = await AssetStore.currentHashes(database);
      final remote = hashes.isEmpty
          ? <String>{}
          : await account.call((c, t) {
              check();
              return c.blobsExist(t, hashes);
            });
      var damaged = 0;
      for (final hash in hashes) {
        check();
        if (!await assets.verify(database, hash)) damaged++;
      }
      final end = await state();
      if (end.head != base.head || end.generation != base.generation) {
        throw StateError('云端已变化，请重新检查');
      }
      await stable();
      check();
      final differences = counts.entries
          .map((e) => '${e.key} ${e.value} 条')
          .join('、');
      return [
        '已核对 $records 条记录、${hashes.length} 个附件。',
        if (counts.isEmpty) '业务记录一致。' else '记录差异：$differences。以下最多列出 5 条。',
        ...examples,
        '本机缺失或损坏 $damaged 个附件，云端索引缺少 ${hashes.difference(remote).length} 个。',
        if (counts.isNotEmpty || damaged > 0 || remote.length != hashes.length)
          '请先保全两端数据，再核对差异。本次检查未覆盖任何记录。',
      ].join('\n');
    });
  }
}
