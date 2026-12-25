// 可选依赖保持具名参数：字段私有，而 Dart 不允许私有具名参数，初始化列表
// 只能逐个转交，因此这里的 prefer_initializing_formals 提示不适用于该构造。
// ignore_for_file: prefer_initializing_formals

import '../domain/models/question.dart' show QuestionText;
import '../data/asset_store.dart';
import '../data/db/raw_executor.dart';
import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/conversation_repository.dart';
import '../data/repository/material_repository.dart';
import '../data/repository/memory_repository.dart';
import '../data/repository/question_repository.dart';
import '../data/repository/task_repository.dart';
import '../data/repository/trash_repository.dart';
import '../domain/rules/attachments.dart';
import '../domain/rules/text.dart';
import '../domain/rules/time_format.dart';
import '../domain/rules/time_policy.dart';
import 'user_failure.dart';

/// 回收站里的对象类型；表名与显示名只在此处定义，列表、恢复与清理都按它分派。
enum TrashKind {
  goal('tag', '标签'),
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
    Iterable<String> attachmentHashes = const [],
  }) : _attachmentHashes = attachmentHashes;

  final TrashKind kind;
  final String id;
  final String title;

  /// 类型相关的补充说明，例如材料页数、讨论消息数。
  final String detail;

  final DateTime deletedAt;

  /// 本机已经找不到的附件哈希；非空时不允许还原（01 第 8.2 节）。
  final List<String> missingAttachments;
  final Iterable<String> _attachmentHashes;

  DateTime get expiresAt => deletedAt.add(trashRetention);

  bool expiredAt(DateTime now) => !expiresAt.isAfter(now);
}

enum TrashPurgeResult { purged, deferred, stale }

/// 本机回收站（01 第 8.2 节、02 第 3.9 节）。
///
/// 只列本机有正文的软删除行；云端墓碑只说明别处删过，不在这里出现。归属链
/// 级联软删时子行与父行写同一个 `deleted_at`（B3），还原时按这个时间只恢复
/// 同一次删除的子行。到期或用户提前清理时先确认删除事实已经同步，再把父行
/// 改成只留删除标记的轻量墓碑、删掉子行与指向它们的关联，附件由维护任务按
/// 引用回收。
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
  late final _trash = TrashRepository(_db);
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
  Future<List<TrashEntry>> entries() => _entries(checkAttachments: true);

  Future<List<TrashEntry>> _entries({required bool checkAttachments}) async {
    final entries = <TrashEntry>[
      ...await _goalEntries(),
      ...await _itemEntries(),
      ...await _memoryEntries(),
      ...await _questionEntries(checkAttachments: checkAttachments),
      ...await _materialEntries(checkAttachments: checkAttachments),
      ...await _conversationEntries(checkAttachments: checkAttachments),
    ]..sort((a, b) => b.deletedAt.compareTo(a.deletedAt));
    return entries;
  }

  /// 还原一条记录；缺少附件时拒绝并给出可行动的说明。
  Future<void> restore(TrashEntry entry) async {
    if (entry.missingAttachments.isNotEmpty) {
      throw UserFailure(
        '本机缺少这份内容的 ${entry.missingAttachments.length} 个附件，'
        '请先从备份恢复后再还原',
      );
    }
    // 列表只检查文件是否存在。用户选择还原后，再在写事务外流式校验这一条的原件。
    for (final hash
        in entry._attachmentHashes.where(AssetStore.isHash).toSet()) {
      if (!await _assets.verify(_db, hash)) {
        throw const UserFailure('本机附件缺失或损坏，请先从备份恢复后再还原');
      }
    }
    await _transactions.run((txn) async {
      if (!await _trash.current(
        txn,
        entry.kind.table,
        entry.id,
        entry.deletedAt,
      )) {
        throw const UserFailure('这条记录已变化，请刷新回收站');
      }
      switch (entry.kind) {
        case TrashKind.goal:
          await _require(_tasks, '标签').restoreGoal(entry.id, transaction: txn);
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

  /// 永久清理一条记录：子行物理删除，父行只留下轻量墓碑。
  ///
  /// 启用同步时，等父行与子行的删除事实都确认后才清理，避免待推记录失去对应的业务行。
  ///
  /// 未启用同步的空间（本机空间，或退出登录后保留的账号空间）没有可确认的对象，
  /// 直接清理，并清掉子行对应的待推条目。
  Future<TrashPurgeResult> purge(TrashEntry entry) async {
    final syncActive = await _syncActive();
    final table = entry.kind.table;
    final id = entry.id;
    return _transactions.run((txn) async {
      if (!await _trash.current(txn, table, id, entry.deletedAt)) {
        return TrashPurgeResult.stale;
      }
      if (!await _trash.clear(txn, table, id, syncActive: syncActive)) {
        return TrashPurgeResult.deferred;
      }
      await _receipts.deleteForTarget(table, id, transaction: txn);
      return TrashPurgeResult.purged;
    });
  }

  /// 清理过了保留期的记录，返回实际清理的条数；待同步确认的先跳过。
  Future<int> purgeExpired({DateTime? now}) async {
    final at = now ?? _clock();
    var purged = 0;
    // 清理只核对删除时间与同步状态，无需逐个访问附件文件。
    for (final entry in await _entries(checkAttachments: false)) {
      if (!entry.expiredAt(at)) continue;
      if (await purge(entry) == TrashPurgeResult.purged) purged++;
    }
    return purged;
  }

  Future<List<TrashEntry>> _goalEntries() async {
    final rows = await _trash.trashedTags();

    return [
      for (final row in rows)
        TrashEntry(
          kind: TrashKind.goal,
          id: row.id,
          title: row.name,
          detail: '标签',
          deletedAt: requiredDateTime(row.deletedAt!),
          missingAttachments: const [],
        ),
    ];
  }

  Future<List<TrashEntry>> _itemEntries() async {
    final rows = await _trash.trashedItems();

    return [
      for (final row in rows)
        TrashEntry(
          kind: TrashKind.planItem,
          id: row.id,
          title: row.title,
          detail: '待办',
          deletedAt: requiredDateTime(row.deletedAt!),
          missingAttachments: const [],
        ),
    ];
  }

  Future<List<TrashEntry>> _memoryEntries() async {
    final rows = await _trash.trashedMemories();

    return [
      for (final row in rows)
        TrashEntry(
          kind: TrashKind.memory,
          id: row.id,
          title: _firstLine(row.content),
          detail: '长期记忆',
          deletedAt: requiredDateTime(row.deletedAt!),
          missingAttachments: const [],
        ),
    ];
  }

  Future<List<TrashEntry>> _questionEntries({
    required bool checkAttachments,
  }) async {
    final rows = await _trash.trashedQuestions();
    final images = checkAttachments && rows.isNotEmpty
        ? await _trash.trashQuestionImages([for (final row in rows) row.id])
        : const <String, List<String>>{};

    final entries = <TrashEntry>[];
    for (final row in rows) {
      final body = QuestionText.decode(row.stem);
      final stem = body.title.isNotEmpty ? body.title : body.stem.trim();
      final direct = decodeStoredAttachmentPaths(row.imageHashesJson);
      if (stem.isEmpty && direct.isEmpty) continue;
      final hashes = <String>{
        ...direct,
        for (final json in images[row.id] ?? const <String>[])
          ...decodeStoredAttachmentPaths(json),
      };
      entries.add(
        TrashEntry(
          kind: TrashKind.question,
          id: row.id,
          title: stem.isEmpty ? '只有题图' : _firstLine(stem),
          detail: '题目',
          deletedAt: requiredDateTime(row.deletedAt!),
          attachmentHashes: hashes,
          missingAttachments: checkAttachments
              ? await _missing(hashes)
              : const [],
        ),
      );
    }
    return entries;
  }

  Future<List<TrashEntry>> _materialEntries({
    required bool checkAttachments,
  }) async {
    final rows = await _trash.trashedMaterials();
    if (rows.isEmpty) return [];
    final byParent = await _trash.trashPages([
      for (final item in rows) item.id,
    ]);

    final entries = <TrashEntry>[];
    for (final row in rows) {
      final id = row.id;
      final pages = byParent[id] ?? const [];

      final hashes = <String>{
        if (row.sourceFileHash != null) row.sourceFileHash!,
        for (final page in pages)
          ...decodeStoredAttachmentPaths(page.imageHashesJson),
      };
      entries.add(
        TrashEntry(
          kind: TrashKind.material,
          id: id,
          title: row.title,
          detail: pages.isEmpty ? '材料' : '${pages.length} 页',
          deletedAt: requiredDateTime(row.deletedAt!),
          attachmentHashes: hashes,
          missingAttachments: checkAttachments
              ? await _missing(hashes)
              : const [],
        ),
      );
    }
    return entries;
  }

  Future<List<TrashEntry>> _conversationEntries({
    required bool checkAttachments,
  }) async {
    // 求助线程随题目一起进回收站与恢复，不单独列出（B3）；自由讨论的判据是
    // 标题非空，或至少有与讨论同一次删除的消息。
    final rows = await _trash.trashedConversations();
    if (rows.isEmpty) return [];
    final byParent = await _trash.trashMessages([
      for (final item in rows) item.id,
    ]);

    final entries = <TrashEntry>[];
    for (final row in rows) {
      final id = row.id;
      final deletedAt = row.deletedAt!;
      final title = row.title.trim();
      final messages = byParent[id] ?? const [];

      final sameDeletion = [
        for (final message in messages)
          if (sameStoredInstant(message.deletedAt, deletedAt)) message,
      ];
      if (title.isEmpty && sameDeletion.isEmpty) continue;
      final hashes = <String>{
        for (final message in sameDeletion)
          ...decodeStoredAttachmentPaths(message.imageHashesJson),
      };
      entries.add(
        TrashEntry(
          kind: TrashKind.conversation,
          id: id,
          title: title.isEmpty ? '未命名讨论' : title,
          detail: '${sameDeletion.length} 条消息',
          deletedAt: requiredDateTime(deletedAt),
          attachmentHashes: hashes,
          missingAttachments: checkAttachments
              ? await _missing(hashes)
              : const [],
        ),
      );
    }
    return entries;
  }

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
}

String _firstLine(String text) {
  final trimmed = text.trim();
  final index = trimmed.indexOf(RegExp(r'[\r\n]'));
  final line = index < 0 ? trimmed : trimmed.substring(0, index);
  return truncateCodePoints(line, 40);
}
