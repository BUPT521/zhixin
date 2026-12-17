import '../../domain/rules/time_format.dart';
import '../db/raw_executor.dart';

/// 首页“接着来”需要的两条只读查询：未提交的草稿与读过页码的材料。
///
/// 只做 SELECT，不碰写入路径：草稿读 `attempt` 中 `submitted_at IS NULL` 且有
/// 内容的行并关联 `question`；续读读 `material.last_read_page` 已推进到第 2 页
/// 之后、或 `updated_at` 在创建之后变动过的材料。作答与材料页码仍分别由
/// `LearningService` 与 `MaterialService` 写入。
class ContinueQueries {
  ContinueQueries(this._db);

  final RawExecutor _db;

  /// 最近写过内容、还没有提交的草稿，按最后保存时间倒序。
  Future<List<ContinueDraft>> drafts({int limit = 3}) async {
    if (limit <= 0) return const [];
    final rows = await _db.rawQuery(
      '''
SELECT a.id AS attempt_id, a.question_id, a.updated_at AS draft_updated_at,
  CASE
    WHEN TRIM(q.stem) <> '' THEN TRIM(q.stem)
    WHEN q.image_hashes_json IS NOT NULL
      AND TRIM(q.image_hashes_json) NOT IN ('', '[]') THEN '图片题目'
    ELSE '未命名题目'
  END AS title
FROM attempt a
JOIN question q ON q.id = a.question_id
WHERE a.deleted_at IS NULL
  AND a.submitted_at IS NULL
  AND q.deleted_at IS NULL
  AND (
    TRIM(a.draft_text) <> ''
    OR TRIM(a.solution_note) <> ''
    OR TRIM(a.feedback) <> ''
    OR TRIM(COALESCE(a.user_basis, '')) <> ''
    OR a.is_correct IS NOT NULL
  )
ORDER BY a.updated_at DESC, a.id DESC
LIMIT ?
''',
      [limit],
    );
    return [
      for (final row in rows)
        ContinueDraft(
          attemptId: _text(row['attempt_id']),
          questionId: _text(row['question_id']),
          title: _text(row['title']),
          updatedAt: _date(row['draft_updated_at']),
        ),
    ];
  }

  /// 读到第 2 页之后或打开/翻页推进过 `updated_at` 的材料，按最近阅读倒序。
  ///
  /// 仅导入、从未打开的材料 `last_read_page` 还是默认的 1，且
  /// `updated_at == created_at`，因此不出现在“接着来”。
  Future<List<ContinueMaterial>> continuedMaterials({int limit = 3}) async {
    if (limit <= 0) return const [];
    final rows = await _db.rawQuery(
      '''
SELECT m.id, m.title, m.last_read_page, m.updated_at,
  CASE
    WHEN m.total_pages > 0 THEN m.total_pages
    ELSE (
      SELECT COUNT(*) FROM material_page p
      WHERE p.material_id = m.id AND p.deleted_at IS NULL
    )
  END AS total_pages
FROM material m
WHERE m.deleted_at IS NULL
  AND (m.last_read_page > 1 OR m.updated_at <> m.created_at)
ORDER BY m.updated_at DESC, m.id DESC
LIMIT ?
''',
      [limit],
    );
    return [
      for (final row in rows)
        ContinueMaterial(
          materialId: _text(row['id']),
          title: _text(row['title']),
          pageNo: _int(row['last_read_page'], fallback: 1),
          totalPages: _int(row['total_pages'], fallback: 0),
          updatedAt: _date(row['updated_at']),
        ),
    ];
  }

  /// 整库是否还没有任何学习内容：题目、材料、讨论、事项、目标与学习记录都为空。
  Future<bool> isLibraryEmpty() async {
    final rows = await _db.rawQuery('''
SELECT
  EXISTS(SELECT 1 FROM question WHERE deleted_at IS NULL) AS has_question,
  EXISTS(SELECT 1 FROM material WHERE deleted_at IS NULL) AS has_material,
  EXISTS(SELECT 1 FROM conversation WHERE deleted_at IS NULL) AS has_conversation,
  EXISTS(SELECT 1 FROM plan_item WHERE deleted_at IS NULL) AS has_plan,
  EXISTS(SELECT 1 FROM learning_goal WHERE deleted_at IS NULL) AS has_goal,
  EXISTS(SELECT 1 FROM study_log) AS has_log
''');
    if (rows.isEmpty) return false;
    final row = rows.first;
    return !_flag(row['has_question']) &&
        !_flag(row['has_material']) &&
        !_flag(row['has_conversation']) &&
        !_flag(row['has_plan']) &&
        !_flag(row['has_goal']) &&
        !_flag(row['has_log']);
  }

  static String _text(Object? value) => value is String ? value : '';

  static int _int(Object? value, {required int fallback}) => switch (value) {
    int number => number,
    num number => number.toInt(),
    String text => int.tryParse(text) ?? fallback,
    _ => fallback,
  };

  static DateTime _date(Object? value) {
    if (value is String && value.trim().isNotEmpty) {
      return requiredDateTime(value);
    }
    return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  }

  static bool _flag(Object? value) => switch (value) {
    bool flag => flag,
    num number => number != 0,
    String text => text == '1' || text.toLowerCase() == 'true',
    _ => false,
  };
}

/// 一条未提交的草稿：作答行与关联题目的摘要。
class ContinueDraft {
  const ContinueDraft({
    required this.attemptId,
    required this.questionId,
    required this.title,
    required this.updatedAt,
  });

  final String attemptId;
  final String questionId;

  /// 题干首行摘要；纯图题写“图片题目”，两者都没有时写“未命名题目”。
  final String title;
  final DateTime updatedAt;
}

/// 一份读过页码的材料：书名、当前页、总页数与最近阅读时间。
class ContinueMaterial {
  const ContinueMaterial({
    required this.materialId,
    required this.title,
    required this.pageNo,
    required this.totalPages,
    required this.updatedAt,
  });

  final String materialId;
  final String title;
  final int pageNo;

  /// 有效总页数：优先取材料记录的总页数，没有时取已录入的页数。
  final int totalPages;
  final DateTime updatedAt;
}
