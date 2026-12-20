// 可选依赖保持具名参数：字段私有，而 Dart 不允许私有具名参数，初始化列表
// 只能逐个转交，因此这里的 prefer_initializing_formals 提示不适用于该构造。
// ignore_for_file: prefer_initializing_formals

import '../data/asset_store.dart';
import '../data/db/raw_executor.dart';
import '../data/db/sql.dart';
import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/conversation_repository.dart';
import '../data/repository/material_repository.dart';
import '../data/repository/memory_repository.dart';
import '../data/repository/question_repository.dart';
import '../data/repository/task_repository.dart';
import '../domain/rules/attachments.dart';
import '../domain/rules/time_format.dart';
import '../domain/rules/time_policy.dart';
import 'user_failure.dart';

/// 回收站里的对象类型；表名与显示名只在此处定义，列表、恢复与清理都按它分派。
enum TrashKind {
  goal('learning_goal', '目标'),
  material('material', '材料'),
  question('question', '题目'),
  planItem('plan_item', '待办'),
  memory('memory', '记忆'),
  conversation('conversation', '讨论');

  const TrashKind(this.table, this.label);

  final String table;
  final String label;
}

/// 回收站的一条记录：本机还留着正文的软删除行。
class TrashEntry {
  const TrashEntry({
    required this.kind,
    required this.id,
    required this.title,
    required this.detail,
    required this.deletedAt,
    required this.missingAttachments,
  });

  final TrashKind kind;
  final String id;
  final String title;

  /// 类型相关的补充说明，例如材料页数、讨论消息数。
  final String detail;

  final DateTime deletedAt;

  /// 本机已经找不到的附件哈希；非空时不允许还原（01 第 8.2 节）。
  final List<String> missingAttachments;

  DateTime get expiresAt => deletedAt.add(trashRetention);

  bool expiredAt(DateTime now) => !expiresAt.isAfter(now);
}

enum TrashPurgeResult { purged, deferred }

/// 本机回收站（01 第 8.2 节、02 第 3.9 节）。
///
/// 只列本机有正文的软删除行；云端墓碑只说明别处删过，不在这里出现。还原按原
/// 主键、新时间和空删除时间同步，附件缺失时先提示从备份恢复。到期或用户提前
/// 清理时先确认删除事实已经同步，再把父行改成只留删除标记的轻量墓碑、删掉回执
/// 与子行，附件由维护任务按引用回收。
class TrashService {
  TrashService(
    this._db,
    this._transactions,
    this._receipts,
    this._assets,
    this._syncActive, {
    DateTime Function() clock = systemClock,
    TaskRepository? tasks,
    MaterialRepository? materials,
    QuestionRepository? questions,
    MemoryRepository? memories,
    ConversationRepository? conversations,
  }) : _clock = clock,
       _tasks = tasks,
       _materials = materials,
       _questions = questions,
       _memories = memories,
       _conversations = conversations;

  final RawDatabase _db;
  final WriteTransactions _transactions;
  final ActionReceiptRepository _receipts;
  final AssetStore _assets;
  final DateTime Function() _clock;

  /// 已登录时才需要等删除事实同步；未启用同步的本机空间可以直接清理。
  final Future<bool> Function() _syncActive;

  final TaskRepository? _tasks;
  final MaterialRepository? _materials;
  final QuestionRepository? _questions;
  final MemoryRepository? _memories;
  final ConversationRepository? _conversations;

  /// 当前可以还原的条目，按删除时间从新到旧排列。
  Future<List<TrashEntry>> entries() async {
    final entries = <TrashEntry>[
      ...await _goalEntries(),
      ...await _itemEntries(),
      ...await _memoryEntries(),
      ...await _questionEntries(),
      ...await _materialEntries(),
      ...await _conversationEntries(),
    ]..sort((a, b) => b.deletedAt.compareTo(a.deletedAt));
    return entries;
  }

  /// 还原一条记录；缺少附件或删除时的清单时拒绝并给出可行动的说明。
  Future<void> restore(TrashEntry entry) async {
    if (entry.missingAttachments.isNotEmpty) {
      throw UserFailure(
        '本机缺少这份内容的 ${entry.missingAttachments.length} 个附件，'
        '请先从备份恢复后再还原',
      );
    }
    await _transactions.run((txn) async {
      switch (entry.kind) {
        case TrashKind.goal:
          await _require(_tasks, '目标').restoreGoal(entry.id, transaction: txn);
        case TrashKind.planItem:
          await _require(_tasks, '待办').restoreItem(entry.id, transaction: txn);
        case TrashKind.memory:
          await _require(_memories, '记忆').restore(entry.id, transaction: txn);
        case TrashKind.question:
          await _require(_questions, '题目').restore(entry.id, transaction: txn);
        case TrashKind.material:
          final restored = await _require(
            _materials,
            '材料',
          ).restore(entry.id, transaction: txn);
          if (!restored) {
            throw const UserFailure('本机缺少这次删除的页码清单，无法还原');
          }
        case TrashKind.conversation:
          final restored = await _require(
            _conversations,
            '讨论',
          ).restore(entry.id, transaction: txn);
          if (!restored) {
            throw const UserFailure('本机缺少这次删除的完整讨论，无法还原');
          }
      }
    });
  }

  /// 永久清理一条记录：子表硬删除，父行只留下轻量墓碑。
  ///
  /// 删除事实还在待推队列里且账号可用网络时先不清理，等这一轮同步确认；否则
  /// 本机清掉正文之后，另一端还没有墓碑可对齐。
  ///
  /// 父行不再物理删除：清空正文与关联列，保留 `id`、`deleted_at` 与审计列，再按
  /// 软删除的写法登记 `sync_outbox`。云端 Sync v2 的永久轻量墓碑同样只保留删除
  /// 事实，所以本机与云端对“已经清理”的理解一致；父行还在，外键
  /// `ON DELETE SET NULL` 就不会在清理时静默改写子行且不更新 `updated_at`。
  Future<TrashPurgeResult> purge(TrashEntry entry) async {
    if (await _deletePending(entry.kind.table, entry.id) &&
        await _syncActive()) {
      return TrashPurgeResult.deferred;
    }
    await _transactions.run((txn) async {
      await _receipts.deleteForTarget(
        entry.kind.table,
        entry.id,
        transaction: txn,
      );
      switch (entry.kind) {
        case TrashKind.material:
          await deleteRows(
            txn.executor,
            'material_page',
            where: 'material_id = ?',
            whereArgs: [entry.id],
          );
          txn.touchTable('material_page');
        case TrashKind.question:
          await deleteRows(
            txn.executor,
            'attempt',
            where: 'question_id = ?',
            whereArgs: [entry.id],
          );
          await deleteRows(
            txn.executor,
            'question_tag',
            where: 'question_id = ?',
            whereArgs: [entry.id],
          );
          txn.touchTable('attempt');
          txn.touchTable('question_tag');
        case TrashKind.conversation:
          await deleteRows(
            txn.executor,
            'message',
            where: 'conversation_id = ?',
            whereArgs: [entry.id],
          );
          txn.touchTable('message');
        case TrashKind.memory:
        case TrashKind.goal:
        case TrashKind.planItem:
          break;
      }
      // 墓碑只留主键、删除时间与审计列；正文与关联列清空之后，回收站列表的
      // 正文条件不再成立，界面上不会再出现这一条。
      await txn.updateValues(
        entry.kind.table,
        entry.id,
        _tombstoneValues(entry.kind),
      );
      await deleteRows(
        txn.executor,
        'app_meta',
        where: 'key = ?',
        whereArgs: ['${_manifestPrefix(entry.kind)}${entry.id}'],
      );
      txn.touchTable('app_meta');
    });
    return TrashPurgeResult.purged;
  }

  /// 墓碑要清空的列：`id`、`deleted_at` 与 `created_at` 不在其中，`updated_at`
  /// 由 [WriteTransaction.updateValues] 写成清理时刻并登记待推。
  ///
  /// 必填列回到列默认值；`material.source_kind` 没有空值且受枚举约束，保留原
  /// 值。子行已经在上面硬删除，所以页数、消息数这类计数一并归零。
  Map<String, Object?> _tombstoneValues(TrashKind kind) => switch (kind) {
    TrashKind.goal => {'title': '', 'target_date': null},
    TrashKind.material => {
      'goal_id': null,
      'title': '',
      'source_file_name': null,
      'source_file_hash': null,
      'last_read_page': 1,
      'total_pages': 0,
      'outline_json': null,
      'parse_status': 'ready',
    },
    TrashKind.question => {
      'goal_id': null,
      'conversation_id': null,
      'origin_message_id': null,
      'material_id': null,
      'page_no': null,
      'stem': '',
      'image_hashes_json': '[]',
      'reference_solution': '',
      'mastery': 'unmastered',
      'hint_level': 0,
      'interval_days': 0,
      'review_count': 0,
      'next_review_at': null,
      'last_attempted_at': null,
    },
    TrashKind.planItem => {
      'goal_id': null,
      'conversation_id': null,
      'question_id': null,
      'material_id': null,
      'page_no': null,
      'title': '',
      'note': '',
      'status': 'todo',
      'due_at': null,
      'completed_at': null,
    },
    TrashKind.memory => {
      'content': '',
      'is_pinned': false,
      'valid_until': null,
      'source_kind': 'user',
      'source_id': null,
    },
    TrashKind.conversation => {
      'goal_id': null,
      'material_id': null,
      'title': '',
      'ended_at': null,
    },
  };

  /// 清理过了保留期的记录，返回实际清理的条数；待同步确认的先跳过。
  Future<int> purgeExpired({DateTime? now}) async {
    final at = now ?? _clock();
    var purged = 0;
    for (final entry in await entries()) {
      if (!entry.expiredAt(at)) continue;
      if (await purge(entry) == TrashPurgeResult.purged) purged++;
    }
    return purged;
  }

  Future<List<TrashEntry>> _goalEntries() async {
    final rows = await selectRows(
      _db,
      'learning_goal',
      columns: ['id', 'title', 'deleted_at'],
      where: "deleted_at IS NOT NULL AND title != ''",
    );
    return [
      for (final row in rows)
        TrashEntry(
          kind: TrashKind.goal,
          id: row['id'] as String,
          title: row['title'] as String,
          detail: '学习目标',
          deletedAt: requiredDateTime(row['deleted_at'] as String),
          missingAttachments: const [],
        ),
    ];
  }

  Future<List<TrashEntry>> _itemEntries() async {
    final rows = await selectRows(
      _db,
      'plan_item',
      columns: ['id', 'title', 'deleted_at'],
      where: "deleted_at IS NOT NULL AND title != ''",
    );
    return [
      for (final row in rows)
        TrashEntry(
          kind: TrashKind.planItem,
          id: row['id'] as String,
          title: row['title'] as String,
          detail: '待办事项',
          deletedAt: requiredDateTime(row['deleted_at'] as String),
          missingAttachments: const [],
        ),
    ];
  }

  Future<List<TrashEntry>> _memoryEntries() async {
    final rows = await selectRows(
      _db,
      'memory',
      columns: ['id', 'content', 'deleted_at'],
      where: "deleted_at IS NOT NULL AND content != ''",
    );
    return [
      for (final row in rows)
        TrashEntry(
          kind: TrashKind.memory,
          id: row['id'] as String,
          title: _firstLine(row['content'] as String),
          detail: '长期记忆',
          deletedAt: requiredDateTime(row['deleted_at'] as String),
          missingAttachments: const [],
        ),
    ];
  }

  Future<List<TrashEntry>> _questionEntries() async {
    final rows = await selectRows(
      _db,
      'question',
      columns: [
        'id',
        'stem',
        'image_hashes_json',
        'material_id',
        'page_no',
        'deleted_at',
      ],
      where: 'deleted_at IS NOT NULL',
    );
    final entries = <TrashEntry>[];
    for (final row in rows) {
      final stem = (row['stem'] as String? ?? '').trim();
      final hashes = decodeStoredAttachmentPaths(
        row['image_hashes_json'] as String?,
      );
      if (stem.isEmpty && hashes.isEmpty) continue;
      final page = row['page_no'];
      entries.add(
        TrashEntry(
          kind: TrashKind.question,
          id: row['id'] as String,
          title: stem.isEmpty ? '只有题图' : _firstLine(stem),
          detail: page is int ? '第 $page 页' : '题目',
          deletedAt: requiredDateTime(row['deleted_at'] as String),
          missingAttachments: await _missing(hashes),
        ),
      );
    }
    return entries;
  }

  Future<List<TrashEntry>> _materialEntries() async {
    final rows = await selectRows(
      _db,
      'material',
      columns: ['id', 'title', 'source_file_hash', 'deleted_at'],
      where: "deleted_at IS NOT NULL AND title != ''",
    );
    final entries = <TrashEntry>[];
    for (final row in rows) {
      final id = row['id'] as String;
      final pages = await selectRows(
        _db,
        'material_page',
        columns: ['image_hash'],
        where: 'material_id = ?',
        whereArgs: [id],
      );
      final hashes = <String>{
        if (row['source_file_hash'] is String)
          row['source_file_hash'] as String,
        for (final page in pages)
          if (page['image_hash'] is String) page['image_hash'] as String,
      };
      entries.add(
        TrashEntry(
          kind: TrashKind.material,
          id: id,
          title: row['title'] as String,
          detail: pages.isEmpty ? '材料' : '${pages.length} 页',
          deletedAt: requiredDateTime(row['deleted_at'] as String),
          missingAttachments: await _missing(hashes),
        ),
      );
    }
    return entries;
  }

  Future<List<TrashEntry>> _conversationEntries() async {
    final rows = await selectRows(
      _db,
      'conversation',
      columns: ['id', 'title', 'deleted_at'],
      where: 'deleted_at IS NOT NULL',
    );
    final entries = <TrashEntry>[];
    for (final row in rows) {
      final id = row['id'] as String;
      final manifest = await selectRows(
        _db,
        'app_meta',
        columns: ['updated_at'],
        where: 'key = ?',
        whereArgs: ['conversation_delete:$id'],
      );
      if (manifest.isEmpty ||
          !sameStoredInstant(
            manifest.single['updated_at'] as String?,
            row['deleted_at'] as String?,
          )) {
        continue;
      }
      final messages = await selectRows(
        _db,
        'message',
        columns: ['image_hashes_json'],
        where: 'conversation_id = ? AND deleted_at IS NOT NULL',
        whereArgs: [id],
      );
      if (messages.isEmpty) continue;
      final hashes = <String>{
        for (final message in messages)
          ...decodeStoredAttachmentPaths(
            message['image_hashes_json'] as String?,
          ),
      };
      entries.add(
        TrashEntry(
          kind: TrashKind.conversation,
          id: id,
          title: (row['title'] as String? ?? '').trim().isEmpty
              ? '未命名讨论'
              : row['title'] as String,
          detail: '${messages.length} 条消息',
          deletedAt: requiredDateTime(row['deleted_at'] as String),
          missingAttachments: await _missing(hashes),
        ),
      );
    }
    return entries;
  }

  Future<bool> _deletePending(String table, String id) async {
    final rows = await _db.rawQuery(
      'SELECT 1 FROM sync_outbox WHERE table_name = ? AND row_id = ? LIMIT 1',
      [table, id],
    );
    return rows.isNotEmpty;
  }

  /// 本机没有文件的原件哈希；只认文件是否存在，`asset_object` 里有行但文件
  /// 已经不在了也算缺失。
  Future<List<String>> _missing(Iterable<String> hashes) async {
    final missing = <String>[];
    for (final hash in hashes) {
      if (!AssetStore.isHash(hash)) continue;
      final file = await _assets.fileFor(_db, hash);
      if (!file.existsSync()) missing.add(hash);
    }
    return missing;
  }

  T _require<T>(T? value, String label) {
    if (value == null) throw StateError('回收站缺少$label仓库');
    return value;
  }

  String _manifestPrefix(TrashKind kind) => switch (kind) {
    TrashKind.material => 'material_delete:',
    TrashKind.conversation => 'conversation_delete:',
    _ => '',
  };
}

String _firstLine(String text) {
  final trimmed = text.trim();
  final index = trimmed.indexOf('\n');
  final line = index < 0 ? trimmed : trimmed.substring(0, index);
  return line.length > 40 ? '${line.substring(0, 40)}…' : line;
}
