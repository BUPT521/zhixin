import 'link_repository.dart' as links;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Variable;

import '../../domain/models/material.dart';
import '../../domain/models/evidence_id.dart';
import '../../domain/models/study.dart' show Tag;
import '../../domain/rules/embedding.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/text.dart';
import '../../domain/rules/uuid_v7.dart';
import '../db/write_transactions.dart';
import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../../domain/rules/uuid_v5.dart';
import '../../domain/rules/attachments.dart';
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

  /// 仅核对文件名与本轮使用过的页，未引用的页发生变化不打断回答。
  Future<bool> currentForAnswer(
    Iterable<Material> selected,
    Iterable<MaterialHit> pages,
  ) async {
    final files = {for (final item in selected) item.id: item.title};
    if (files.isNotEmpty) {
      final rows = await _db.selectGenerated(
        (db) => db.materialsForAnswer(jsonEncode(files.keys.toList())).get(),
      );
      if (rows.length != files.length ||
          rows.any((row) => files[row.id] != row.title)) {
        return false;
      }
    }
    final expected = {
      for (final hit in pages) materialPageId(hit.materialId, hit.pageNo): hit,
    };
    if (expected.isEmpty) return true;
    final rows = await _db.selectGenerated(
      (db) => db
          .evidenceMaterialPagesCurrent(jsonEncode(expected.keys.toList()))
          .get(),
    );
    if (rows.length != expected.length) return false;
    for (final row in rows) {
      final item = expected[row.id]!;
      if (item.materialTitle != row.title ||
          item.content != row.content ||
          (item.label.isNotEmpty && item.label != row.label)) {
        return false;
      }
    }
    return true;
  }

  Future<List<NoteOriginsResult>> noteOrigins(String materialId) =>
      _db.selectGenerated((db) => db.noteOrigins(materialId).get());

  Future<List<SavedMessageNotesResult>> savedMessageNotes(
    Map<String, List<String>> targets, {
    WriteTransaction? transaction,
  }) => writeExecutor(
    transaction,
    _db,
  ).selectGenerated((db) => db.savedMessageNotes(jsonEncode(targets)).get());

  /// 只供回看。按消息中明确引用的页一次取回现存正文，原回答和写入时的核对结果保持原样。
  Future<Map<String, List<Citation>>> citationsForReading(
    Map<String, List<Citation>> byMessage,
  ) async {
    final sources = <Citation, String>{};
    for (final citations in byMessage.values) {
      for (final citation in citations) {
        final ref = citation.extras['ref'];
        if (ref is! String || citation.quote.isEmpty) continue;
        final id = EvidenceId.tryParse(ref)?.pageId;
        if (id != null) sources[citation] = id;
      }
    }
    if (sources.isEmpty) return const {};
    final rows = await _db.selectGenerated(
      (db) => db
          .evidenceMaterialPagesCurrent(
            jsonEncode(sources.values.toSet().toList()),
          )
          .get(),
    );
    final pages = {
      for (final row in rows) row.id: (row, normalizeCitationText(row.content)),
    };
    final result = <String, List<Citation>>{};
    for (final entry in byMessage.entries) {
      for (final citation in entry.value) {
        final match = pages[sources[citation]];
        if (match == null) continue;
        final (page, content) = match;
        final quote = normalizeCitationText(citation.quote);
        if (quote.isEmpty) continue;
        (result[entry.key] ??= []).add(
          Citation(
            materialId: page.materialId,
            pageNo: page.pageNo,
            materialTitle: page.title,
            quote: citation.quote,
            verified: citation.verified && content.contains(quote),
            extras: citation.extras,
          ),
        );
      }
    }
    return result;
  }

  Future<bool> proposalSourceExists(
    WriteTransaction txn,
    String materialId,
    int? pageNo,
  ) => txn.executor.selectGenerated(
    (db) => db.proposalSourceExists(materialId, pageNo).getSingle(),
  );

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
  }) async {
    final text = title.trim();
    if (text.isEmpty) throw ArgumentError('材料标题不能为空');
    final now = txn.stamp;
    final id = newUuidV7();
    await txn.writeSynced(
      'material',
      id,
      (db) => db.insertMaterial(
        id,
        text,
        kind.value,
        sourceFileName ?? nullableText(sourceRef),
        sourceFileHash,
        1,
        outlineJson,
        now,
      ),
    );
    await _requireGoal(txn, goalId);
    await links.setPinned(txn, 'material', id, goalId);
    return id;
  }

  /// 归属标签必须存在；43 起没有外键兜底，删除的标签不能写成悬空关联。
  static Future<void> _requireGoal(WriteTransaction txn, String? goalId) async {
    if (goalId == null) return;
    final rows = await txn.executor.selectGenerated(
      (db) => db.activeTagId(goalId).get(),
    );

    if (rows.isEmpty) throw ArgumentError('要归属的标签已不存在');
  }

  /// 页码行的字段与领域模型同名，只补时间解析。
  static MaterialPage _pageOf(MaterialPageRow row) => MaterialPage(
    id: row.id,
    materialId: row.materialId,
    pageNo: row.pageNo,
    content: row.content,
    label: row.label,
    imageHashes: decodeStoredAttachmentPaths(row.imageHashesJson),
    imageHash: decodeStoredAttachmentPaths(row.imageHashesJson).firstOrNull,
    semanticBlocks: semanticBlocksOfContent(row.content),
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
    totalPages: r.totalPages ?? 0,
    outlineJson: r.outlineJson,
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
    totalPages: r.totalPages ?? 0,
    outlineJson: r.outlineJson,
    sourceFileName: r.sourceFileName,
    goalId: r.goalId,
    pageCount: r.pageCount,
    createdAt: r.createdAt,
    updatedAt: r.updatedAt,
  ));

  Future<MaterialByIdResult?> rowInTransaction(
    WriteTransaction txn,
    String id,
  ) => txn.executor.selectGenerated(
    (db) => db.materialById(id).getSingleOrNull(),
  );

  Future<Material?> byId(String id) async {
    final rows = await _db.selectGenerated((db) => db.materialById(id).get());
    if (rows.isEmpty) return null;
    final items = await _withTags([_materialOf(rows.first)]);
    return items.single;
  }

  Future<List<Material>> list({String? goalId}) async {
    // 不传标签表示不限范围，查询按空参数关掉标签条件。
    final rows = await _db.selectGenerated(
      (db) => db.materialList(goalId).get(),
    );
    return _withTags(rows.map(_materialOfList).toList(growable: false));
  }

  /// 给一批材料补上全部标签；列表只多一次关联查询。
  Future<List<Material>> _withTags(
    List<Material> items, {
    WriteTransaction? transaction,
  }) async {
    if (items.isEmpty) return items;
    final executor = writeExecutor(transaction, _db);
    final related = await links.relations(
      executor,
      'material',
      items.map((item) => item.id),
    );
    return [
      for (final item in items)
        item.copyWith(tags: related[item.id]?.tagItems ?? const []),
    ];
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
SELECT m.id, m.title, m.source_kind AS kind,m.source_file_hash,m.last_read_page,m.outline_json,m.source_file_name,
(SELECT t.id FROM link l JOIN tag t ON l.target_id=t.id WHERE l.source_table='material' AND l.source_id=m.id AND l.kind='tag' AND t.is_pinned=1 AND l.deleted_at IS NULL AND t.deleted_at IS NULL LIMIT 1) AS goal_id,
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
    final items = [
      for (final row in rows)
        (
          material: _material((
            id: row.read<String>('id'),
            title: row.read<String>('title'),
            kind: row.read<String>('kind'),
            sourceFileHash: row.readNullable<String>('source_file_hash'),
            lastReadPage: row.read<int>('last_read_page'),
            totalPages: row.read<int>('page_count'),
            outlineJson: row.readNullable<String>('outline_json'),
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
    final hydrated = await _withTags([for (final item in items) item.material]);
    return [
      for (final (index, item) in items.indexed)
        (
          material: hydrated[index],
          pageNo: item.pageNo,
          pageLabel: item.pageLabel,
          pageContent: item.pageContent,
        ),
    ];
  }

  Future<void> setGoal(
    String id,
    String? goalId, {
    WriteTransaction? transaction,
  }) async {
    await _write(transaction, (txn) async {
      await _requireGoal(txn, goalId);
      await links.setPinned(txn, 'material', id, goalId);
      await txn.writeSynced(
        'material',
        id,
        (db) => db.touchMaterial(txn.stamp, id),
      );
    });
  }

  /// 整体替换材料的标签列表（清单 B5）。
  Future<void> setTagList(
    String id,
    List<Tag> tags, {
    WriteTransaction? transaction,
  }) => _write(transaction, (txn) async {
    await links.replaceTagLinks(txn, 'material', id, tags);
    await txn.writeSynced(
      'material',
      id,
      (db) => db.touchMaterial(txn.stamp, id),
    );
  });

  /// 给材料补一个标签。
  Future<void> addTag(String id, Tag tag, {WriteTransaction? transaction}) =>
      _write(transaction, (txn) async {
        await links.addTagLink(txn, 'material', id, tag);
        await txn.writeSynced(
          'material',
          id,
          (db) => db.touchMaterial(txn.stamp, id),
        );
      });

  /// 解除材料与一个标签的关联；标签本身不删除。
  Future<void> removeTag(
    String id,
    String tagId, {
    WriteTransaction? transaction,
  }) => _write(transaction, (txn) async {
    await links.removeTagLink(txn, 'material', id, tagId);
    await txn.writeSynced(
      'material',
      id,
      (db) => db.touchMaterial(txn.stamp, id),
    );
  });

  /// 记下这份材料最近读到的页码。
  ///
  /// 页码没有变化时不写入，避免翻页往返或重新打开时推进 `updated_at`，
  /// 影响材料的最近更新时间；写入与其它材料更新一样登记同步。
  Future<void> setLastReadPage(
    String id,
    int pageNo, {
    WriteTransaction? transaction,
  }) {
    if (pageNo < 1) return Future.value();
    return _write(transaction, (txn) async {
      final current = await rowInTransaction(txn, id);
      if (current == null) return;
      // 首次打开就停在第 1 页时，页码和默认值一样，但 updated_at 还没有动过；
      // 仍然写一次，记录首次阅读时间。此后同一页反复打开
      // 不再推进时间，避免每次进出材料页都把续读顺序打乱。
      if (current.lastReadPage == pageNo &&
          current.updatedAt != current.createdAt) {
        return;
      }
      await txn.writeSynced(
        'material',
        id,
        (db) => db.updateMaterialReadPage(pageNo, txn.stamp, id),
      );
    });
  }

  Future<String?> delete(
    String id, {
    String? deletionId,
    WriteTransaction? transaction,
  }) => _write(transaction, (txn) async {
    if (!await links.cascade(txn, 'material', id, restore: false)) return null;
    return txn.stamp;
  });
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
  }) => links.cascade(txn, 'material', id, restore: true, expected: deletionId);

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
    List<String> imageHashes = const [],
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
        imageHashes: imageHashes,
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
    List<String> imageHashes = const [],
    List<SemanticBlock>? semanticBlocks,
    required WriteTransaction txn,
    bool allowEmpty = false,
  }) async {
    if (pageNo <= 0) throw ArgumentError('页码从 1 开始');
    final text = content.trim();
    if (!allowEmpty &&
        text.isEmpty &&
        imageHashes.isEmpty &&
        (imageHash == null || imageHash.isEmpty)) {
      throw ArgumentError('这一页还没有内容');
    }
    final existing = await txn.executor.selectGenerated(
      (db) => db.materialPageByNumber(materialId, pageNo).getSingleOrNull(),
    );
    if (existing != null) throw PageNumberTaken(pageNo);
    final now = txn.stamp;
    final id = materialPageId(materialId, pageNo);
    final images = jsonEncode(
      {
        ...imageHashes,
        if (imageHash != null && imageHash.isNotEmpty) imageHash,
      }.toList(),
    );
    await txn.writeSynced('material_page', id, (db) async {
      final written = await db.insertMaterialPage(
        id,
        materialId,
        pageNo,
        label?.trim() ?? '',
        text,
        images,
        now,
      );
      if (written.isEmpty) throw PageNumberTaken(pageNo);
      return written.length;
    });
    await txn.writeSynced(
      'material',
      materialId,
      (db) => db.touchMaterial(now, materialId),
    );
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
    final now = txn.stamp;
    await txn.writeSynced(
      'material_page',
      pageId,
      (db) => db.updateMaterialPage(text, label?.trim() ?? "", now, pageId),
    );
    await txn.writeSynced(
      'material',
      materialId,
      (db) => db.touchMaterial(now, materialId),
    );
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
      await txn.writeSynced(
        'material_page',
        pageId,
        (db) => db.replacePageContent(
          content.trim(),
          label?.trim(),
          updateImage ? jsonEncode([?imageHash]) : null,
          txn.stamp,
          pageId,
        ),
      );
      await txn.writeSynced(
        'material',
        materialId,
        (db) => db.touchMaterial(txn.stamp, materialId),
      );
    });
  }

  /// 笔记图片保存在第 1 页，空列表清除已有图片。
  Future<void> setNoteImages(
    WriteTransaction txn,
    String materialId,
    List<String> images,
  ) {
    final id = materialPageId(materialId, 1);
    final hashes = [
      for (final hash in images)
        if (hash.trim().isNotEmpty) hash.trim(),
    ];
    return txn.writeSynced(
      'material_page',
      id,
      (db) => db.setPageImages(jsonEncode(hashes), txn.stamp, id),
    );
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
    ({String name, String hash, Uint8List bytes})? sourceFile,
    ({String name, String hash, File file})? sourceDisk,
    WriteTransaction? transaction,
  }) async {
    _checkImportedPages(pages);
    // 原件拷贝与哈希校验在独占写事务之外完成，避免大文件阻塞其他读写；
    // 若后续事务回滚，内容寻址文件由孤儿清理宽限期兜底回收。
    final assetExecutor = transaction?.executor ?? _db;
    if (sourceDisk != null) {
      await _assets.putFile(assetExecutor, sourceDisk.hash, sourceDisk.file);
    }
    if (sourceFile != null) {
      await _assets.putBytes(assetExecutor, sourceFile.hash, sourceFile.bytes);
    }
    Future<String> save(WriteTransaction txn) async {
      final materialId = await _create(
        title: title,
        kind: kind,
        sourceRef: sourceRef,
        goalId: goalId,
        outlineJson: outlineJson,
        totalPages: totalPages ?? pages.length,
        txn: txn,
        sourceFileName: sourceFile?.name ?? sourceDisk?.name,
        sourceFileHash: sourceFile?.hash ?? sourceDisk?.hash,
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

  Future<File> fileForHash(String hash) => _assets.fileFor(_db, hash);

  RawExecutor get executor => _db;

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
