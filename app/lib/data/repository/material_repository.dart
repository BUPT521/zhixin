import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Variable;

import '../../domain/models/material.dart';
import '../../domain/rules/embedding.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/text.dart';
import '../../domain/rules/uuid_v7.dart';
import '../db/write_transactions.dart';
import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/sql.dart';
import '../asset_store.dart';
import 'literal_match.dart';

/// 材料查找的一行：材料本身与命中的一页。
///
/// 标题或来源命中的材料不带命中页，两项为空；页标签或正文命中的材料带回
/// 页码最小的一页，正文片段由调用方按查询截取。
typedef MaterialSearchRow = ({
  Material material,
  int? pageNo,
  String? pageLabel,
  String? pageContent,
});

/// 材料查询结果行的公共列：三条查询挑的列相同，映射按名字转交，不看位置。
///
/// `sourceRef`、`sourceFileName`、`goalId` 都是可空的字符串，位置相邻时写错
/// 顺序编译器看不出来；具名记录把每一列写清楚。
typedef MaterialColumns = ({
  String id,
  String title,
  String kind,
  String? sourceFileHash,
  int lastReadPage,
  int totalPages,
  String? outlineJson,
  String parseStatus,
  String? sourceFileName,
  String? goalId,
  int pageCount,
  String createdAt,
  String updatedAt,
});

/// 材料与页码（01 `material` / `material_page`）。
///
/// 一页一条记录，页码从 1 开始；引用先按页码找到原文，再核对摘录是否存在，
/// 用户纠正页内文字时直接更新这一页，旧引用随之失效。添加一页只新增，
/// 页码已存在时拒绝写入，避免静默覆盖已经校对过的原文。
class MaterialRepository {
  MaterialRepository(this._db, {this._clock = systemClock, AssetStore? assets})
    : _assets = assets ?? AssetStore();

  final RawDatabase _db;
  final Clock _clock;
  final AssetStore _assets;

  Future<T> _write<T>(
    WriteTransaction? txn,
    Future<T> Function(WriteTransaction) action,
  ) => txn == null
      ? WriteTransactions(_db, clock: _clock).run(action)
      : action(txn);

  Future<String> create({
    required String title,
    MaterialSourceKind kind = MaterialSourceKind.text,
    String? sourceRef,
    String? goalId,
    String? outlineJson,
    int totalPages = 0,
    MaterialParseStatus parseStatus = MaterialParseStatus.ready,
    WriteTransaction? transaction,
  }) {
    return _write(
      transaction,
      (txn) => _create(
        title: title,
        kind: kind,
        sourceRef: sourceRef,
        goalId: goalId,
        outlineJson: outlineJson,
        totalPages: totalPages,
        parseStatus: parseStatus,
        txn: txn,
      ),
    );
  }

  Future<String> _create({
    required String title,
    required MaterialSourceKind kind,
    required String? sourceRef,
    required String? goalId,
    required WriteTransaction txn,
    String? sourceFileName,
    String? sourceFileHash,
    String? outlineJson,
    int totalPages = 0,
    MaterialParseStatus parseStatus = MaterialParseStatus.ready,
  }) async {
    final text = title.trim();
    if (text.isEmpty) throw ArgumentError('材料标题不能为空');
    final now = formatDateTime(_clock());
    final id = newUuidV7();
    await txn.executor.writeGenerated(
      (db) => db.insertMaterial(
        id,
        goalId,
        text,
        kind.value,
        sourceFileName ?? nullableText(sourceRef),
        sourceFileHash,
        1,
        totalPages,
        outlineJson,
        parseStatus.value,
        now,
      ),
    );
    await txn.enqueueOutbox("material", id);
    return id;
  }

  /// 页码行的字段与领域模型同名，只补时间解析。
  static MaterialPage _pageOf(MaterialPageRow row) => MaterialPage(
    id: row.id,
    materialId: row.materialId,
    pageNo: row.pageNo,
    content: row.content,
    label: row.label,
    imageHash: row.imageHash,
    semanticBlocks: decodeSemanticBlocks(row.semanticBlocksJson),
    createdAt: requiredDateTime(row.createdAt),
    updatedAt: requiredDateTime(row.updatedAt),
  );

  /// 材料的两条查询挑的列相同，按同一组字段还原成领域模型。
  static Material _material(MaterialColumns row) => Material(
    id: row.id,
    title: row.title,
    sourceKind: MaterialSourceKind.fromValue(row.kind),
    sourceFileHash: row.sourceFileHash,
    lastReadPage: row.lastReadPage,
    totalPages: row.totalPages,
    outlineJson: row.outlineJson,
    parseStatus: MaterialParseStatus.fromValue(row.parseStatus),
    sourceFileName: row.sourceFileName,
    goalId: row.goalId,
    pageCount: row.pageCount,
    createdAt: requiredDateTime(row.createdAt),
    updatedAt: requiredDateTime(row.updatedAt),
  );

  static Material _materialOf(MaterialByIdResult r) => _material((
    id: r.id,
    title: r.title,
    kind: r.sourceKind,
    sourceFileHash: r.sourceFileHash,
    lastReadPage: r.lastReadPage,
    totalPages: r.totalPages,
    outlineJson: r.outlineJson,
    parseStatus: r.parseStatus,
    sourceFileName: r.sourceFileName,
    goalId: r.goalId,
    pageCount: r.pageCount,
    createdAt: r.createdAt,
    updatedAt: r.updatedAt,
  ));

  static Material _materialOfList(MaterialListResult r) => _material((
    id: r.id,
    title: r.title,
    kind: r.sourceKind,
    sourceFileHash: r.sourceFileHash,
    lastReadPage: r.lastReadPage,
    totalPages: r.totalPages,
    outlineJson: r.outlineJson,
    parseStatus: r.parseStatus,
    sourceFileName: r.sourceFileName,
    goalId: r.goalId,
    pageCount: r.pageCount,
    createdAt: r.createdAt,
    updatedAt: r.updatedAt,
  ));

  Future<Material?> byId(String id) async {
    final rows = await _db.selectGenerated((db) => db.materialById(id).get());
    return rows.isEmpty ? null : _materialOf(rows.first);
  }

  Future<List<Material>> list({String? goalId}) async {
    // 不传目标表示不限范围，查询按空参数关掉目标条件。
    final rows = await _db.selectGenerated(
      (db) => db.materialList(goalId).get(),
    );
    return rows.map(_materialOfList).toList(growable: false);
  }

  /// 材料查找的一页：标题、来源、页标签或页内正文任一命中，符合查询的材料各
  /// 占一行，按最近修改倒序排列，顺序与 [list] 一致。
  ///
  /// 一份材料最多一行，页内命中取页码最小的一页；翻页按这一份顺序执行，较早
  /// 的命中也能翻到。边界规则与记录检索共用 `literal_match.dart` 的条件生成器，
  /// 与 `domain/rules/search_terms.dart` 的 `literalMatchIndex` 是同一条规则，
  /// “例 3-2”不会命中“例 3-20”，首处被近似写法挡住时继续找后续位置。
  Future<List<MaterialSearchRow>> search(
    String query, {
    required int limit,
    int offset = 0,
  }) async {
    final text = query.trim();
    if (text.isEmpty || limit <= 0) return const [];
    final titleMatch = literalMatchSql('m.title', text);
    final sourceMatch = literalMatchSql(
      "COALESCE(m.source_file_name, '')",
      text,
    );
    final labelMatch = literalMatchSql("COALESCE(p.label, '')", text);
    final contentMatch = literalMatchSql('p.content', text);
    // 绑定参数的顺序按 SQL 里占位符出现的先后：页内条件在 JOIN 里，标题与
    // 来源条件在 WHERE 里。
    final args = <Object>[
      ...labelMatch.values,
      ...contentMatch.values,
      ...titleMatch.values,
      ...sourceMatch.values,
    ];
    final rows = await _db.selectGenerated(
      (db) => db
          .customSelect(
            '''
SELECT m.id, m.title, m.source_kind AS kind,m.source_file_hash,m.last_read_page,m.total_pages,m.outline_json,m.parse_status, m.source_file_name, m.goal_id,
  m.created_at, m.updated_at,
  (SELECT COUNT(*) FROM material_page c WHERE c.material_id = m.id AND c.deleted_at IS NULL)
    AS page_count,
  hp.page_no AS hit_page_no, hp.label AS hit_label,
  hp.content AS hit_content
FROM material m
LEFT JOIN material_page hp
  ON hp.material_id = m.id AND hp.deleted_at IS NULL
  AND hp.page_no = (
    SELECT MIN(p.page_no) FROM material_page p
    WHERE p.material_id = m.id AND p.deleted_at IS NULL AND (${labelMatch.sql} OR ${contentMatch.sql})
  )
WHERE m.deleted_at IS NULL AND (${titleMatch.sql} OR ${sourceMatch.sql} OR hp.material_id IS NOT NULL)
ORDER BY m.updated_at DESC, m.id DESC
LIMIT ? OFFSET ?
''',
            variables: [
              for (final value in args) Variable(value),
              Variable<int>(limit),
              Variable<int>(offset),
            ],
          )
          .get(),
    );
    return [
      for (final row in rows)
        (
          material: _material((
            id: row.read<String>('id'),
            title: row.read<String>('title'),
            kind: row.read<String>('kind'),
            sourceFileHash: row.readNullable<String>('source_file_hash'),
            lastReadPage: row.read<int>('last_read_page'),
            totalPages: row.read<int>('total_pages'),
            outlineJson: row.readNullable<String>('outline_json'),
            parseStatus: row.read<String>('parse_status'),
            sourceFileName: row.readNullable<String>('source_file_name'),
            goalId: row.readNullable<String>('goal_id'),
            pageCount: row.read<int>('page_count'),
            createdAt: row.read<String>('created_at'),
            updatedAt: row.read<String>('updated_at'),
          )),
          pageNo: row.readNullable<int>('hit_page_no'),
          pageLabel: row.readNullable<String>('hit_label'),
          pageContent: row.readNullable<String>('hit_content'),
        ),
    ];
  }

  Future<void> setGoal(
    String id,
    String? goalId, {
    WriteTransaction? transaction,
  }) async {
    final stamp = formatDateTime(_clock());
    await _write(transaction, (txn) async {
      await txn.executor.writeGenerated(
        (db) => db.setMaterialGoal(goalId, stamp, id),
      );
      await txn.enqueueOutbox('material', id);
    });
  }

  /// 记下这份材料最近读到的页码。
  ///
  /// 页码没有变化时不写入，避免翻页往返或重新打开时推进 `updated_at`，
  /// 让“接着来”里的材料续读反复改时间；写入与其它材料更新一样登记同步。
  Future<void> setLastReadPage(
    String id,
    int pageNo, {
    WriteTransaction? transaction,
  }) {
    if (pageNo < 1) return Future.value();
    return _write(transaction, (txn) async {
      final current = await txn.executor.selectGenerated(
        (db) => db.materialById(id).getSingleOrNull(),
      );
      if (current == null) return;
      // 首次打开就停在第 1 页时，页码和默认值一样，但 updated_at 还没有动过；
      // 仍然写一次，让“接着来”能认出这份材料已经读过。此后同一页反复打开
      // 不再推进时间，避免每次进出材料页都把续读顺序打乱。
      if (current.lastReadPage == pageNo &&
          current.updatedAt != current.createdAt) {
        return;
      }
      await txn.updateValues('material', id, {'last_read_page': pageNo});
    });
  }

  /// 软删除一份材料，并把本次连带隐藏的页一起置删除时间。
  ///
  /// 页编号清单记在 `app_meta`：恢复时只还原这一次实际隐藏的页，材料删除
  /// 之前就单独删除的页保持删除（01 第 8.2 节）。
  Future<String?> delete(
    String id, {
    String? deletionId,
    WriteTransaction? transaction,
  }) async {
    return _write(transaction, (txn) async {
      final material = await txn.executor.selectGenerated(
        (db) => db.materialByIdAny(id).getSingleOrNull(),
      );
      if (material == null || material.deletedAt != null) return null;
      final pages = await txn.executor.selectGenerated(
        (db) => db.pagesOfMaterial(id).get(),
      );
      final pageIds = [for (final page in pages) page.id];
      final deletion = deletionId ?? newUuidV7();
      await txn.executor.execute(
        'INSERT OR REPLACE INTO app_meta (key,value,updated_at) VALUES (?,?,?)',
        [
          'material_delete:$id',
          jsonEncode({'id': deletion, 'pages': pageIds}),
          txn.stamp,
        ],
      );
      txn.touchTable('app_meta');
      for (final pageId in pageIds) {
        await updateRow(
          txn.executor,
          'material_page',
          {'deleted_at': txn.stamp, 'updated_at': txn.stamp},
          where: 'id = ?',
          whereArgs: [pageId],
        );
      }
      txn.touchTable('material_page');
      await txn.enqueueOutboxBatch('material_page', pageIds);
      await txn.executor.writeGenerated(
        (db) => db.softDeleteMaterial(txn.stamp, id),
      );
      await txn.enqueueOutbox('material', id);
      return deletion;
    });
  }

  /// 还原一次材料删除；缺少这次删除的页清单或页记录不一致时拒绝。
  Future<bool> restore(
    String id, {
    String? deletionId,
    WriteTransaction? transaction,
  }) => _write(
    transaction,
    (txn) => restoreDeleted(txn, id, deletionId: deletionId),
  );

  static Future<bool> restoreDeleted(
    WriteTransaction txn,
    String id, {
    String? deletionId,
  }) async {
    final record = (await txn.executor.rawQuery(
      'SELECT a.value, a.updated_at AS manifest_at, m.deleted_at '
      'FROM app_meta a JOIN material m ON m.id = ? '
      'WHERE a.key = ?',
      [id, 'material_delete:$id'],
    )).singleOrNull;
    if (record == null) return false;
    // 同步回写会把已删除的 material 与页码的 deleted_at 规范成本机时区文本，
    // 而本机清单保留写入时的 UTC 文本；两者必须是同一时刻，不能按字符串相等。
    final manifestAt = record['manifest_at'] as String?;
    if (!sameStoredInstant(manifestAt, record['deleted_at'] as String?)) {
      return false;
    }
    final decoded = jsonDecode(record['value'] as String);
    if (decoded is! Map) return false;
    if (deletionId != null && decoded['id'] != deletionId) return false;
    final ids = ((decoded['pages'] as List?) ?? const [])
        .whereType<String>()
        .toSet();
    if (ids.isEmpty) return false;
    final rows = await txn.executor.rawQuery(
      'SELECT id, deleted_at FROM material_page '
      'WHERE material_id = ? AND deleted_at IS NOT NULL',
      [id],
    );
    final matching = rows
        .map((row) => row['id'] as String)
        .where(ids.contains)
        .where(
          (pageId) => rows.any(
            (row) =>
                row['id'] == pageId &&
                sameStoredInstant(manifestAt, row['deleted_at'] as String?),
          ),
        )
        .toList();
    if (matching.length != ids.length) return false;
    await txn.executor.writeGenerated(
      (db) => db.restoreMaterial(txn.stamp, id),
    );
    await txn.enqueueOutbox('material', id);
    for (final pageId in matching) {
      await updateRow(
        txn.executor,
        'material_page',
        {'deleted_at': null, 'updated_at': txn.stamp},
        where: 'id = ?',
        whereArgs: [pageId],
      );
    }
    txn.touchTable('material_page');
    await txn.enqueueOutboxBatch('material_page', matching);
    await txn.executor.execute('DELETE FROM app_meta WHERE key = ?', [
      'material_delete:$id',
    ]);
    txn.touchTable('app_meta');
    return true;
  }

  Future<List<MaterialPage>> pages(String materialId) async {
    final rows = await _db.selectGenerated(
      (db) => db.pagesOfMaterial(materialId).get(),
    );
    return rows.map(_pageOf).toList(growable: false);
  }

  /// 材料里某一页范围；做学习计划与带入原文时只读选中范围。
  ///
  /// [pageFrom]、[pageTo] 为空表示这一端不设限，两端都为空时等同全部页面。
  Future<List<MaterialPage>> pagesBetween(
    String materialId, {
    int? pageFrom,
    int? pageTo,
  }) async {
    final rows = await _db.selectGenerated(
      (db) => db.pagesInRange(materialId, pageFrom, pageTo).get(),
    );
    return rows.map(_pageOf).toList(growable: false);
  }

  Future<({int? first, int? last})> pageBounds(String materialId) async {
    final rows = await _db.selectGenerated(
      (db) => db.materialPageBounds(materialId).get(),
    );
    if (rows.isEmpty) return (first: null, last: null);
    return (first: rows.single.firstPage, last: rows.single.lastPage);
  }

  Future<MaterialPage?> page(String materialId, int pageNo) async {
    final row = await _db.selectGenerated(
      (db) => db.materialPageByNumber(materialId, pageNo).getSingleOrNull(),
    );
    return row == null ? null : _pageOf(row);
  }

  /// 按页编号取这一页；更正时在同一个事务里读修改前的整行。
  Future<MaterialPage?> pageById(
    String pageId, {
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.pageById(pageId).getSingleOrNull(),
    );
    return row == null ? null : _pageOf(row);
  }

  /// 新增一页；同一材料同一页码已有原文时抛出 [PageNumberTaken]，不覆盖。
  Future<String> addPage({
    required String materialId,
    required int pageNo,
    required String content,
    String? label,
    String? imageHash,
    List<SemanticBlock>? semanticBlocks,
    WriteTransaction? transaction,
  }) {
    return _write(
      transaction,
      (txn) => _addPage(
        materialId: materialId,
        pageNo: pageNo,
        content: content,
        label: label,
        imageHash: imageHash,
        semanticBlocks: semanticBlocks,
        txn: txn,
      ),
    );
  }

  Future<String> _addPage({
    required String materialId,
    required int pageNo,
    required String content,
    required String? label,
    String? imageHash,
    List<SemanticBlock>? semanticBlocks,
    required WriteTransaction txn,
    bool allowEmpty = false,
  }) async {
    if (pageNo <= 0) throw ArgumentError('页码从 1 开始');
    final text = content.trim();
    if (!allowEmpty &&
        text.isEmpty &&
        (imageHash == null || imageHash.isEmpty)) {
      throw ArgumentError('这一页还没有内容');
    }
    final existing = await txn.executor.selectGenerated(
      (db) => db.materialPageByNumber(materialId, pageNo).getSingleOrNull(),
    );
    if (existing != null) throw PageNumberTaken(pageNo);
    final now = formatDateTime(_clock());
    final id = newUuidV7();
    await txn.executor.writeGenerated(
      (db) => db.insertMaterialPage(
        id,
        materialId,
        pageNo,
        label?.trim() ?? "",
        text,
        semanticBlocks == null || semanticBlocks.isEmpty
            ? null
            : encodeSemanticBlocks(semanticBlocks),
        imageHash,
        now,
      ),
    );
    await txn.enqueueOutbox('material_page', id);
    await txn.executor.execute(
      'UPDATE material SET total_pages = MAX(total_pages, ?), updated_at = ? WHERE id = ?',
      [pageNo, now, materialId],
    );
    await txn.enqueueOutbox("material", materialId);

    return id;
  }

  /// 更正已有的一页；这一页不存在时抛出 [StateError]。
  Future<void> correctPage({
    required String pageId,
    required String content,
    String? label,
    WriteTransaction? transaction,
  }) {
    return _write(
      transaction,
      (txn) => _correctPage(
        pageId: pageId,
        content: content,
        label: label,
        txn: txn,
      ),
    );
  }

  Future<void> _correctPage({
    required String pageId,
    required String content,
    required String? label,
    required WriteTransaction txn,
  }) async {
    final text = content.trim();
    if (text.isEmpty) throw ArgumentError('这一页还没有内容');
    final materialId = await txn.executor.selectGenerated(
      (db) => db.pageMaterialId(pageId).getSingleOrNull(),
    );
    if (materialId == null) throw StateError('这一页已不存在');
    final now = formatDateTime(_clock());
    await txn.executor.writeGenerated(
      (db) =>
          db.updateMaterialPage(text, label?.trim() ?? "", null, now, pageId),
    );
    await txn.enqueueOutbox('material_page', pageId);
    await txn.updateValues("material", materialId, {"updated_at": now});
  }

  /// 精细解析替换已有页的正文；传入时一并更新页图与标签，原页码不变。
  Future<void> replacePageContent({
    required String pageId,
    required String content,
    String? label,
    String? imageHash,
    bool updateImage = false,
    WriteTransaction? transaction,
  }) {
    return _write(transaction, (txn) async {
      final materialId = await txn.executor.selectGenerated(
        (db) => db.pageMaterialId(pageId).getSingleOrNull(),
      );
      if (materialId == null) throw StateError('这一页已不存在');
      await txn.updateValues('material_page', pageId, {
        'content': content.trim(),
        'semantic_blocks_json': null,
        if (label != null) 'label': label.trim(),
        if (updateImage) 'image_hash': imageHash,
      });
      await txn.updateValues('material', materialId, {
        "updated_at": formatDateTime(_clock()),
      });
    });
  }

  /// 创建材料与导入的全部页码；传入 [transaction] 时整批落在同一个提交里。
  ///
  /// 导入前先检查页码：同一批出现重复页码时整批拒绝，不写入任何一页。
  Future<String> createWithPages({
    required String title,
    required List<MaterialPageDraft> pages,
    MaterialSourceKind kind = MaterialSourceKind.text,
    String? sourceRef,
    String? goalId,
    String? outlineJson,
    int? totalPages,
    MaterialParseStatus parseStatus = MaterialParseStatus.ready,
    ({String name, String hash, Uint8List bytes})? sourceFile,
    WriteTransaction? transaction,
  }) async {
    _checkImportedPages(pages);
    Future<String> save(WriteTransaction txn) async {
      if (sourceFile != null) {
        await _assets.putBytes(txn.executor, sourceFile.hash, sourceFile.bytes);
      }
      final materialId = await _create(
        title: title,
        kind: kind,
        sourceRef: sourceRef,
        goalId: goalId,
        outlineJson: outlineJson,
        totalPages: totalPages ?? pages.length,
        parseStatus: parseStatus,
        txn: txn,
        sourceFileName: sourceFile?.name,
        sourceFileHash: sourceFile?.hash,
      );
      for (final page in pages) {
        await _addPage(
          materialId: materialId,
          pageNo: page.pageNo,
          content: page.content,
          label: page.label,
          imageHash: page.imageHash,
          semanticBlocks: page.semanticBlocks,
          txn: txn,
          allowEmpty: true,
        );
      }
      return materialId;
    }

    return _write(transaction, save);
  }

  Future<Uint8List?> sourceFileBytes(String materialId) async {
    final hash = await _db.selectGenerated(
      (db) => db.materialFileHash(materialId).getSingleOrNull(),
    );
    return hash == null ? null : _assets.readBytes(_db, hash);
  }

  void _checkImportedPages(List<MaterialPageDraft> pages) {
    final seen = <int>{};
    for (final page in pages) {
      if (page.pageNo <= 0) throw ArgumentError('页码从 1 开始');
      if (!seen.add(page.pageNo)) throw ArgumentError('第 ${page.pageNo} 页重复');
    }
  }
}
