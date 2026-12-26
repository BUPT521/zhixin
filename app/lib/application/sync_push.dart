part of 'sync_service.dart';

/// 表顺序与 schema 43 的外键顺序相同。父行须等待原件时，子行和关联也要等。
Iterable<(String, String)> _parents(SyncPushRowInput row) sync* {
  final fields = row.payload;
  if (fields == null) return;
  for (final table in const [
    'material',
    'question',
    'attempt',
    'conversation',
  ]) {
    if (fields['${table}_id'] case final String id) yield (table, id);
  }
  if (row.tableName == 'link') {
    for (final side in const ['source', 'target']) {
      yield (fields['${side}_table'] as String, fields['${side}_id'] as String);
    }
  }
}

class _PushRound {
  _PushRound(this.sync, this.columns, this.device, this.generation, this.check);
  final SyncService sync;
  final AttachmentColumns columns;
  final String device;
  final int generation;
  final void Function() check;
  final ready = <String>{};
  final echoes = <int, (String, String, String, String?)>{};
  int pushed = 0;
  bool sent = false;

  /// 有些本机附件在云端已存在。无论是本轮刚上传成功，还是服务端已确认，
  /// 都只允许引用已就绪哈希的记录出队。
  Future<void> pushReady(
    List<SyncPushRowInput> plan, {
    bool silent = false,
  }) async {
    final blocked = <(String, String)>{};
    final eligible = <SyncPushRowInput>[];
    for (final row in plan) {
      final data = row.payload;
      if (data != null &&
          (columns
                  .inPayload(row.tableName, data)
                  .where(AssetStore.isHash)
                  .any((hash) => !ready.contains(hash)) ||
              _parents(row).any(blocked.contains))) {
        blocked.add((row.tableName, row.rowId));
      } else {
        eligible.add(row);
      }
    }
    if (eligible.isEmpty) return;
    var completed = 0;
    void report() {
      if (!silent) {
        sync._report(
          SyncProgress(
            SyncPhase.pushing,
            completed: completed,
            total: eligible.length,
          ),
        );
      }
    }

    report();
    for (var start = 0; start < eligible.length; start += 200) {
      check();
      final rows = await sync.repo.readPlanned(
        eligible.sublist(start, (start + 200).clamp(0, eligible.length)),
      );
      for (var i = 0; i < rows.length;) {
        final batch = <SyncPushRowInput>[];
        final encoded = <Uint8List>[];
        var size = 128;
        while (i < rows.length) {
          final bytes = utf8.encode(jsonEncode(rows[i].toJson()));
          if (size + bytes.length + 1 > 16 << 20) {
            if (batch.isEmpty) throw _SyncStateError('记录超过同步大小限制');
            break;
          }
          size += bytes.length + 1;
          batch.add(rows[i++]);
          encoded.add(bytes);
        }
        check();
        final ack = await sync.account.call((client, token) {
          check();
          return client.pushRowsEncoded(
            token,
            generation: generation,
            encodedRows: encoded,
            cancelToken: sync._transferCancel,
            deviceId: device,
          );
        });
        check();
        await sync.repo.acknowledge(
          batch,
          ack,
          generation: generation,
          checkIdentity: check,
        );
        sent = true;
        for (var j = 0; j < batch.length; j++) {
          final accepted = ack.rows[j];
          if (!accepted.accepted) continue;
          final row = batch[j];
          echoes[accepted.serverSeq] = (
            row.tableName,
            row.rowId,
            row.updatedAt,
            row.deletedAt,
          );
          pushed++;
        }
        completed += batch.length;
        report();
      }
    }
  }

  /// 文件传输期间仍可响应本机新增记录的排期。回执串行处理，拉取前等最后一批收尾。
  Future<T> duringTransfers<T>(Future<T> Function() transfer) async {
    Future<void>? active;
    Object? failure;
    StackTrace? trace;
    Future<void> drain() async {
      try {
        check();
        await pushReady(await sync.repo.pushPlan(), silent: true);
      } catch (error, stack) {
        failure = error;
        trace = stack;
      }
    }

    sync._drainReady = () =>
        active ??= drain().whenComplete(() => active = null);
    try {
      final result = await transfer();
      sync._drainReady = null;
      await active;
      if (failure != null) Error.throwWithStackTrace(failure!, trace!);
      return result;
    } finally {
      sync._drainReady = null;
      await active;
    }
  }
}
