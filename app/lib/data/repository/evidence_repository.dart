import 'dart:convert' show jsonEncode;

import 'package:drift/drift.dart' show Variable;

import '../db/raw_executor.dart';
import '../db/drift/app_database.dart';
import '../db/drift/queries/evidence_scope.dart';
import 'answer_text.dart';
import 'attempt_mapping.dart';
import 'literal_match.dart';

import '../../domain/models/evidence.dart';
import '../../domain/models/evidence_id.dart';
import '../../domain/models/material.dart';
import '../../domain/models/question.dart';
import '../../domain/models/score.dart';
import '../../domain/models/zhixin_link.dart';
import '../../domain/rules/content_identity.dart';
import '../../domain/rules/embedding.dart';
import '../../domain/rules/search_terms.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/score_weights.dart';

/// 站内链接里的会话主键；没有链接或指向其他目标时为空。
String? conversationIdOfLink(Object? raw) =>
    raw is String ? ZhixinLink.tryParse(raw)?.conversationId : null;

/// 站内链接里的消息主键。
String? messageIdOfLink(Object? raw) =>
    raw is String ? ZhixinLink.tryParse(raw)?.messageId : null;

/// 题目来源讨论的链接文本，供手写 SQL 与调试验证共用。
const String _questionOriginSql =
    "(SELECT 'zhixin://conversation/' || COALESCE(msg.conversation_id || '#' || "
    "msg.id, l.target_id) FROM link l LEFT JOIN message msg ON "
    "l.target_table = 'message' AND msg.id = l.target_id AND msg.deleted_at IS NULL "
    "WHERE l.source_table = 'question' AND l.source_id = q.id AND l.deleted_at IS NULL "
    "AND l.kind = 'origin' AND (l.target_table = 'conversation' OR msg.id IS NOT NULL) "
    'ORDER BY l.created_at DESC, l.id LIMIT 1)';

/// 题目关联材料的编号；关联到某一页时取该页所属材料。
const String _questionMaterialSql =
    '(SELECT COALESCE(p.material_id, l.target_id) FROM link l '
    "LEFT JOIN material_page p ON l.target_table = 'material_page' AND p.id = l.target_id "
    "AND p.deleted_at IS NULL WHERE l.source_table = 'question' AND l.source_id = q.id "
    "AND l.deleted_at IS NULL AND l.kind = 'about' "
    "AND (l.target_table = 'material' OR p.id IS NOT NULL) "
    'ORDER BY l.created_at DESC, l.id LIMIT 1)';

/// 题目关联材料页的页码；关联整份材料时为空。
const String _questionPageSql =
    '(SELECT p.page_no FROM link l '
    "LEFT JOIN material_page p ON l.target_table = 'material_page' AND p.id = l.target_id "
    "AND p.deleted_at IS NULL WHERE l.source_table = 'question' AND l.source_id = q.id "
    "AND l.deleted_at IS NULL AND l.kind = 'about' "
    "AND (l.target_table = 'material' OR p.id IS NOT NULL) "
    'ORDER BY l.created_at DESC, l.id LIMIT 1)';

/// 讨论关联材料的编号；关联到某一页时取该页所属材料。
const String _conversationMaterialSql =
    '(SELECT COALESCE(p.material_id, l.target_id) FROM link l '
    "LEFT JOIN material_page p ON l.target_table = 'material_page' AND p.id = l.target_id "
    "AND p.deleted_at IS NULL WHERE l.source_table = 'conversation' AND l.source_id = c.id "
    "AND l.deleted_at IS NULL AND l.kind = 'about' "
    "AND (l.target_table = 'material' OR p.id IS NOT NULL) "
    'ORDER BY l.created_at DESC, l.id LIMIT 1)';

/// 一条跨次作答：作答本身、所属题目、可选讨论与出处。
class ThreadAttempt {
  const ThreadAttempt({
    required this.attempt,
    required this.questionId,
    this.conversationId,
    required this.stem,
    this.materialId,
    this.pageNo,
    this.goalId,
  });

  final Attempt attempt;
  final String questionId;
  final String? conversationId;
  final String stem;
  final String? materialId;
  final int? pageNo;
  final String? goalId;
}

/// 可进入语义索引的一条来源：定位、用于嵌入的正文与读取时的来源版本。
class SemanticSource {
  const SemanticSource({
    required this.locator,
    required this.content,
    required this.sourceVersion,
    this.updatedAt,
    this.semanticBlocks,
  });

  final SemanticLocator locator;
  final String content;
  final String sourceVersion;
  final DateTime? updatedAt;

  /// 解析器保留的页内语义块；没有块的来源按整段正文切片。
  final List<SemanticBlock>? semanticBlocks;
}

/// 一条来源的轻量版本戳：定位与只由时间字段、正文与语义块长度算出的戳。
class SemanticSourceStamp {
  const SemanticSourceStamp({
    required this.locator,
    required this.stamp,
    this.contentBytes = 0,
  });

  final SemanticLocator locator;
  final String stamp;

  /// 正文的 UTF-8 字节数；刷新按它安排正文读取与分块的窗口大小。
  final int contentBytes;
}

/// 来源的轻量版本戳：只由行的时间字段与正文、语义块列的长度算出。
///
/// 索引刷新先用它判断哪些来源需要读正文：时间字段或任一正文列的长度变了，
/// 戳就随之改变。它只用于跳过未变化的来源，不替代 [evidenceSourceVersion]，
/// 索引里保存的来源版本与回库核对仍按内容哈希比较。戳取哈希的前 24 位十六
/// 进制，让状态文件里的戳表保持紧凑；正文改写既没有改变长度、也没有更新任何
/// 时间字段时戳不变，这是轻量判断接受的代价。
String evidenceSourceStamp({
  required List<Object?> times,
  required List<int> lengths,
}) => contentHash(
  'evidence-source-stamp-v1\n${times.join('|')}\n${lengths.join(',')}'
      .codeUnits,
).substring(0, 24);

/// 材料页的排序键：`(material_id DESC, page_no ASC)`，续读用同一组键。
typedef MaterialPageSortKey = ({String materialId, int pageNo});

/// 已提交作答的排序键：`(submitted_at DESC, id DESC)`，续读用同一组键。
typedef AnswerSortKey = ({DateTime submittedAt, String attemptId});

/// 一批用户查找候选继续向后读取的位置；每种来源分别记排序键或主键。
///
/// 一项为空表示这一类这一批没有读到过任何记录：查询因此不再加“往后读”的条件，
/// 也不会重复读到已经返回的记录。某类先读完时沿用上一批的位置，不再用空字符串
/// 与 `'0000'` 这类哨兵表示“已读完”，时间是 [DateTime] 而不是本地格式文本。
class SearchCursor {
  const SearchCursor({
    this.materialPage,
    this.messageId,
    this.questionId,
    this.answer,
  });

  final MaterialPageSortKey? materialPage;

  /// 消息与题目按主键倒序读出。
  final String? messageId;
  final String? questionId;

  final AnswerSortKey? answer;
}

/// 一批用户查找候选；[cursor] 为空表示四类来源都已经读完。
class EvidenceSearchPage {
  const EvidenceSearchPage({required this.hits, this.cursor});

  final List<EvidenceHit> hits;
  final SearchCursor? cursor;

  bool get hasMore => cursor != null;
}

/// 字面查找用带绑定参数的 `instr`，范围条件在 SQL 中执行。
///
/// 字面查找覆盖材料页、讨论消息、题目与已提交作答；`instr` 不对通配符做特殊
/// 处理，因此 `a_b`、`f(x)` 只会命中同样的字符序列。按词切分的查找不在这里：
/// 关键词与语义候选由索引一次给出，见 `SearchIndexService`。读取命中之后还
/// 可以按记录标识重新读一次当前记录，核对范围、版本与删除状态，供语义索引的
/// 迟到结果使用。
///
/// 按记录编号读回的查询与语义索引的候选读取走 `queries/` 下的生成查询；四类
/// 字面命中查询带上下标判断，生成查询表达不了，保留手写 SQL，但范围条件由
/// [EvidenceScopeRule] 这一份规则渲染进来。
class EvidenceRepository {
  EvidenceRepository(this._db);

  final RawDatabase _db;

  /// 生成查询挂在 drift 连接上；只读副本没有连接，遇到时说明用法错了。
  ///
  /// 按原样查找字面文本；`limitPerKind` 限制每类来源的条数，结果合并后再排序。
  Future<List<EvidenceHit>> literal(
    String query, {
    required EvidenceScope scope,
    int limitPerKind = 20,
    String? excludeConversationId,
    (String, int)? excludePage,
  }) async {
    final text = query.trim();
    if (text.isEmpty) return const [];
    final pages = await _pages(
      text,
      scope,
      limit: limitPerKind,
      excludePage: excludePage,
    );
    final messages = await _messages(
      text,
      scope,
      limit: limitPerKind,
      excludeConversationId: excludeConversationId,
    );
    final questions = await _questions(text, scope, limit: limitPerKind);
    final answers = await _answers(
      text,
      scope,
      limit: limitPerKind,
      excludeConversationId: excludeConversationId,
    );
    return [
      ...pages.hits,
      ...messages.hits,
      ...questions.hits,
      ...answers.hits,
    ];
  }

  /// 分批读取用户查找的候选：每类来源最多读 [batchSize] 条，从 [after] 之后
  /// 继续，返回这一批命中和下一次继续的位置。
  ///
  /// 四类来源共用同一个游标对象，但各自按自己的排序键向后读：材料页按
  /// `(material_id DESC, page_no ASC)`，消息与题目按主键倒序，已提交作答按
  /// `(submitted_at DESC, id DESC)`。续读位置取这一批实际返回的最后一条的排序
  /// 键；某一类这一批没有记录时沿用上一批的位置，因此不会重复读到已经返回过的
  /// 记录，也不再用空字符串、`'0000'` 或 `('', 0)` 表示“这一类已读完”。只有
  /// 至少一类还有更多候选时才返回游标，四类都读完时游标为空。
  Future<EvidenceSearchPage> searchBatch(
    String query, {
    required EvidenceScope scope,
    int batchSize = 100,
    SearchCursor? after,
    String? excludeConversationId,
    (String, int)? excludePage,
  }) async {
    final text = query.trim();
    if (text.isEmpty) return const EvidenceSearchPage(hits: []);
    final pages = await _pages(
      text,
      scope,
      limit: batchSize + 1,
      excludePage: excludePage,
      after: after,
    );
    final messages = await _messages(
      text,
      scope,
      limit: batchSize + 1,
      excludeConversationId: excludeConversationId,
      after: after,
    );
    final questions = await _questions(
      text,
      scope,
      limit: batchSize + 1,
      after: after,
    );
    final answers = await _answers(
      text,
      scope,
      limit: batchSize + 1,
      excludeConversationId: excludeConversationId,
      after: after,
    );

    var more = false;
    List<EvidenceHit> take(List<EvidenceHit> rows) {
      if (rows.length <= batchSize) return rows;
      more = true;
      return rows.sublist(0, batchSize);
    }

    final pagedPages = take(pages.hits);
    final pagedMessages = take(messages.hits);
    final pagedQuestions = take(questions.hits);
    final pagedAnswers = take(answers.hits);
    final hits = <EvidenceHit>[
      ...pagedPages,
      ...pagedMessages,
      ...pagedQuestions,
      ...pagedAnswers,
    ];
    if (!more) return EvidenceSearchPage(hits: hits);
    return EvidenceSearchPage(
      hits: hits,
      cursor: SearchCursor(
        materialPage: pagedPages.isEmpty
            ? after?.materialPage
            : pages.keys[pagedPages.length - 1],
        messageId: pagedMessages.isEmpty
            ? after?.messageId
            : messages.keys[pagedMessages.length - 1],
        questionId: pagedQuestions.isEmpty
            ? after?.questionId
            : questions.keys[pagedQuestions.length - 1],
        answer: pagedAnswers.isEmpty
            ? after?.answer
            : answers.keys[pagedAnswers.length - 1],
      ),
    );
  }

  /// 按原样读出全部命中：按主键或提交时间分批继续读，不预先按类别截断。
  ///
  /// 用户查找要看到全部命中并把排序交给完整候选，因此这里一直读到游标为空；
  /// 每批的条数有限，不会一次把所有记录读进内存。
  Future<List<EvidenceHit>> allLiteral(
    String query, {
    required EvidenceScope scope,
    String? excludeConversationId,
    (String, int)? excludePage,
    int batchSize = 200,
  }) {
    return _loadAll(
      query,
      scope: scope,
      excludeConversationId: excludeConversationId,
      excludePage: excludePage,
      batchSize: batchSize,
    );
  }

  Future<List<EvidenceHit>> _loadAll(
    String query, {
    required EvidenceScope scope,
    String? excludeConversationId,
    (String, int)? excludePage,
    required int batchSize,
  }) async {
    final hits = <EvidenceHit>[];
    SearchCursor? cursor;
    // 游标只会在至少一类来源还没读完时返回，因此循环次数受命中总数限制。
    do {
      final page = await searchBatch(
        query,
        scope: scope,
        batchSize: batchSize,
        after: cursor,
        excludeConversationId: excludeConversationId,
        excludePage: excludePage,
      );
      hits.addAll(page.hits);
      cursor = page.hasMore ? page.cursor : null;
    } while (cursor != null);
    return hits;
  }

  /// 按来源标识读取一条记录的当前版本；记录已删除时返回空。
  ///
  /// 语义索引会落后于业务库，使用索引结果之前必须先过这一关。批量核对见
  /// [verify]，这条单条读取只给“按标识加入本次回答”这类一次一条的调用使用。
  Future<EvidenceHit?> current(EvidenceHit hit) async {
    final rows = await _currentRows([hit]);
    return _currentHit(hit, rows);
  }

  /// 成批核对检索候选：按来源种类一次读回当前行，再逐条比版本与范围。
  ///
  /// 语义索引会落后于业务库，候选在使用之前必须核对：记录已删除、内容或更新
  /// 时间与命中时的版本不一致、归属已经超出本次范围，都不再使用。逐条核对时
  /// 每条候选要两次单行查询，一次读当前行、一次判范围，融合后的候选最多四百条
  /// 就是接近八百次查询；这里按来源种类把候选标识放进一条 `IN` 查询，查询次数
  /// 只随出现的来源种类增长，不随候选条数增长。
  ///
  /// 版本仍按 [evidenceSourceVersion] 逐条比较，摘要只在走进那一条候选时才算，
  /// 凑够 [limit] 条之后不再为后面的候选计算。返回的 [hits] 按候选顺序排列，
  /// [rejected] 是凑够 [limit] 条之前被排除的候选数。
  Future<({List<EvidenceHit> hits, int rejected})> verify(
    List<EvidenceHit> candidates, {
    required EvidenceScope scope,
    required int limit,
  }) async {
    if (candidates.isEmpty) return (hits: const <EvidenceHit>[], rejected: 0);
    final rows = await _currentRows(candidates);
    final inScope = await _db.selectGenerated(
      (db) => hitsInScope(db, candidates, scope),
    );
    final hits = <EvidenceHit>[];
    var rejected = 0;
    final seen = <String>{};
    for (final candidate in candidates) {
      // 同一来源只认排在最前的那一条候选：索引按片段给候选，长来源会连着
      // 出现好几段，按片段计满 [limit] 会在同一个来源上重复占位。
      if (!seen.add(candidate.identity)) continue;
      final fresh = inScope.contains(candidate.identity)
          ? _currentHit(candidate, rows)
          : null;
      if (fresh == null || fresh.sourceVersion != candidate.sourceVersion) {
        rejected++;
        continue;
      }
      hits.add(fresh);
      if (hits.length >= limit) break;
    }
    return (hits: hits, rejected: rejected);
  }

  /// 按来源种类一次读回一批候选的当前行。
  ///
  /// 行在这里只按命中标识存放，变成 [EvidenceHit] 并计算版本摘要发生在取用的
  /// 时候，因此没有核对到的候选不用算摘要。记录已删除时读不回来，取用时得到空。
  Future<_CurrentRows> _currentRows(List<EvidenceHit> candidates) async {
    final pageKeys = <String>[];
    final materialIds = <String>{};
    final messageIds = <String>{};
    final questionIds = <String>{};
    final attemptIds = <String>{};
    for (final candidate in candidates) {
      final parsed = EvidenceId.tryParse(candidate.identity);
      final primary = parsed?.primaryId;
      if (parsed == null || primary == null) continue;
      switch (parsed.kind) {
        case 'material_page':
          if (parsed.pageNo == null) continue;
          pageKeys.add(candidate.identity);
          materialIds.add(primary);
        case 'message':
          messageIds.add(primary);
        case 'question':
          questionIds.add(primary);
        case 'attempt':
          attemptIds.add(primary);
      }
    }
    final pages = <String, EvidenceMaterialPagesCurrentResult>{};
    if (pageKeys.isNotEmpty) {
      final rows = await _db.selectGenerated(
        (db) => db
            .evidenceMaterialPagesCurrent(
              jsonEncode(materialIds.toList()),
              jsonEncode(pageKeys),
            )
            .get(),
      );
      for (final row in rows) {
        pages[EvidenceId.materialPage(row.materialId, row.pageNo).value] = row;
      }
    }
    final messages = <String, EvidenceMessagesCurrentResult>{};
    if (messageIds.isNotEmpty) {
      final rows = await _db.selectGenerated(
        (db) =>
            db.evidenceMessagesCurrent(jsonEncode(messageIds.toList())).get(),
      );
      for (final row in rows) {
        messages[EvidenceId.message(row.id).value] = row;
      }
    }
    final questions = <String, EvidenceQuestionsCurrentResult>{};
    if (questionIds.isNotEmpty) {
      final rows = await _db.selectGenerated(
        (db) =>
            db.evidenceQuestionsCurrent(jsonEncode(questionIds.toList())).get(),
      );
      for (final row in rows) {
        questions[EvidenceId.question(row.id).value] = row;
      }
    }
    final answers = <String, EvidenceAnswersCurrentResult>{};
    if (attemptIds.isNotEmpty) {
      final rows = await _db.selectGenerated(
        (db) =>
            db.evidenceAnswersCurrent(jsonEncode(attemptIds.toList())).get(),
      );
      for (final row in rows) {
        answers[EvidenceId.attempt(row.id).value] = row;
      }
    }
    return _CurrentRows(
      pages: pages,
      messages: messages,
      questions: questions,
      answers: answers,
    );
  }

  /// 把一条候选换成核对后的命中；这一行已经不在了就返回空。
  ///
  /// 版本摘要在这里才算，成批核对没有走到的候选因此不用摘要。记录已删除时
  /// 批量读取读不回来，这里得到空，调用方按删除处理。
  EvidenceHit? _currentHit(EvidenceHit candidate, _CurrentRows rows) {
    final parsed = EvidenceId.tryParse(candidate.identity);
    if (parsed == null) return null;
    switch (parsed.kind) {
      case 'material_page':
        final row = rows.pages[candidate.identity];
        return row == null ? null : _materialPageHit(candidate, row);
      case 'message':
        final row = rows.messages[candidate.identity];
        return row == null ? null : _messageHit(candidate, row);
      case 'question':
        final row = rows.questions[candidate.identity];
        return row == null ? null : _questionHit(candidate, row);
      case 'attempt':
        final row = rows.answers[candidate.identity];
        return row == null ? null : _answerHit(candidate, row);
      default:
        return null;
    }
  }

  /// 一条材料页的当前内容与材料标题。
  static EvidenceHit _materialPageHit(
    EvidenceHit hit,
    EvidenceMaterialPagesCurrentResult row,
  ) {
    final content = row.content;
    return EvidenceHit(
      kind: EvidenceKind.materialPage,
      identity: hit.identity,
      title: '《${row.title}》${materialPosition(row.pageNo)}',
      snippet: hit.snippet,
      matchedText: hit.matchedText,
      literal: hit.literal,
      semantic: hit.semantic,
      score: hit.score,
      location: EvidenceLocation(
        materialId: row.materialId,
        pageNo: row.pageNo,
        offset: hit.location.offset,
      ),
      sourceVersion: evidenceSourceVersion(content, row.updatedAt),
      createdAt: hit.createdAt,
      materialTitle: row.title,
      text: content,
      semanticBlocks: semanticBlocksOfContent(content),
    );
  }

  /// 一条消息的当前内容与所属讨论。
  static EvidenceHit _messageHit(
    EvidenceHit hit,
    EvidenceMessagesCurrentResult row,
  ) {
    final content = row.content;
    return EvidenceHit(
      kind: EvidenceKind.message,
      identity: hit.identity,
      title: hit.title,
      snippet: hit.snippet,
      matchedText: hit.matchedText,
      literal: hit.literal,
      semantic: hit.semantic,
      score: hit.score,
      location: EvidenceLocation(
        conversationId: row.conversationId,
        messageId: row.id,
        offset: hit.location.offset,
      ),
      sourceVersion: evidenceSourceVersion(content, row.createdAt),
      createdAt: requiredDateTime(row.createdAt),
      text: content,
    );
  }

  /// 一道题目的当前题干、参考解法与出处。
  static EvidenceHit _questionHit(
    EvidenceHit hit,
    EvidenceQuestionsCurrentResult row,
  ) {
    final content = questionText(row.stem, row.referenceSolution);
    return EvidenceHit(
      kind: EvidenceKind.question,
      identity: hit.identity,
      title: _questionTitle(row.stem, row.imageHashesJson),
      snippet: hit.snippet,
      matchedText: hit.matchedText,
      literal: hit.literal,
      semantic: hit.semantic,
      score: hit.score,
      location: EvidenceLocation(
        questionId: row.id,
        conversationId: conversationIdOfLink(row.originLink),
        messageId: messageIdOfLink(row.originLink),
        materialId: row.materialId,
        pageNo: row.pageNo,
        offset: hit.location.offset,
      ),
      sourceVersion: evidenceSourceVersion(content, row.updatedAt),
      createdAt: optionalDateTime(row.createdAt),
      text: content,
    );
  }

  /// 一次已提交作答的当前正文与所属题目/讨论。
  static EvidenceHit _answerHit(
    EvidenceHit hit,
    EvidenceAnswersCurrentResult row,
  ) {
    final text = answerText(row.answerText, row.approach, row.feedback);
    return EvidenceHit(
      kind: EvidenceKind.answer,
      identity: hit.identity,
      title: _answerTitle(row.id),
      snippet: hit.snippet,
      text: text,
      matchedText: hit.matchedText,
      literal: hit.literal,
      semantic: hit.semantic,
      score: hit.score,
      location: EvidenceLocation(
        questionId: row.questionId,
        conversationId: conversationIdOfLink(row.originLink),
        materialId: row.materialId,
        pageNo: row.pageNo,
        attemptId: row.id,
        offset: hit.location.offset,
      ),
      sourceVersion: evidenceSourceVersion(text, row.submittedAt),
      createdAt: optionalDateTime(row.submittedAt),
    );
  }

  /// 按来源标识读取当前记录，供用户从查找结果“加入本次回答”的来源使用。
  ///
  /// 这类来源由用户明确指定，读取不依赖关键词或语义命中：记录已删除、页码
  /// 不在时返回空，读到的正文与版本始终是库里当前那份。摘要按原文开头填，
  /// 提示词与界面因此有可显示的摘录。
  Future<EvidenceHit?> currentByIdentity(String identity) async {
    final parsed = EvidenceId.tryParse(identity);
    final primary = parsed?.primaryId;
    if (parsed == null || primary == null) return null;
    final kind = switch (parsed.kind) {
      'material_page' => EvidenceKind.materialPage,
      'message' => EvidenceKind.message,
      'question' => EvidenceKind.question,
      'attempt' => EvidenceKind.answer,
      _ => null,
    };
    final location = switch (kind) {
      EvidenceKind.materialPage => EvidenceLocation(
        materialId: primary,
        pageNo: parsed.pageNo,
      ),
      EvidenceKind.message => EvidenceLocation(messageId: primary),
      EvidenceKind.question => EvidenceLocation(questionId: primary),
      EvidenceKind.answer => EvidenceLocation(attemptId: primary),
      _ => null,
    };
    if (kind == null || location == null) return null;
    final stub = EvidenceHit(
      kind: kind,
      identity: identity,
      title: '',
      snippet: '',
      matchedText: '',
      literal: false,
      score: Score.one,
      location: location,
    );
    final current = await this.current(stub);
    if (current == null) return null;
    if (current.snippet.isNotEmpty) return current;
    return current.copyWith(
      snippet: searchSnippet(current.text, const <String>[], limit: 80),
    );
  }

  /// 沿同一道题、同一份材料页或用户选定的标签找齐作答。
  ///
  /// [conversationId] 限定当前讨论，[stem] 匹配跨记录的同题首条消息，[goalId]
  /// 取用户明确选择的标签；[from] 与 [to] 是显式时间条件。先按提交时间倒序取
  /// 最近的 [limit] 次，再反转成时间正序，回答据此区分当时用了什么帮助、后来
  /// 是否独立完成；同一道题超过 [limit] 次作答时，“上次”因此是本次之前最近
  /// 的一次，不会退回到最早几次。只读已提交的作答。
  Future<List<ThreadAttempt>> threadAttempts({
    String? questionId,
    String? conversationId,
    String? stem,
    String? goalId,
    bool includeUnassigned = false,
    String? materialId,
    int? pageNo,
    DateTime? from,
    DateTime? to,
    int limit = 8,
  }) async {
    final trimmed = stem?.trim();
    final rows = await _db.selectGenerated(
      (db) => db
          .evidenceThreadAttempts(
            questionId,
            conversationId,
            trimmed == null || trimmed.isEmpty ? null : trimmed,
            materialId,
            pageNo,
            goalId,
            includeUnassigned ? 1 : 0,
            from == null ? null : formatDateTime(from),
            to == null ? null : formatDateTime(to),
            limit,
          )
          .get(),
    );
    // 查询按提交时间倒序取最近的若干次，这里反转成时间正序；截断仍发生在
    // 时间正序之前，调用方拿到的“上次”是本次之前最近的一次。
    return [
      for (final row in rows.reversed)
        ThreadAttempt(
          attempt: attemptFromFields(
            id: row.id,
            questionId: row.questionId,
            answerText: row.answerText,
            imageHashesJson: row.imageHashesJson,
            approach: row.approach,
            isCorrect: row.isCorrect,
            usedHint: row.usedHint,
            feedback: row.feedback,
            gradingJson: row.gradingJson,
            submittedAt: row.submittedAt,
            createdAt: row.createdAt,
            updatedAt: row.updatedAt,
            deletedAt: row.deletedAt,
          ),
          questionId: row.questionId,
          conversationId: conversationIdOfLink(row.threadOriginLink),
          stem: row.threadStem,
          materialId: row.threadMaterialId,
          pageNo: row.threadPageNo,
          goalId: row.threadGoalId,
        ),
    ];
  }

  /// 语义索引可用的全部来源：材料页、独立题目、讨论消息与已提交作答。
  ///
  /// 读取顺序按最近更新倒序，后台可以分批处理；索引只保存可重建的数据，
  /// 范围与有效性在查询时再按业务记录核对。
  Future<List<SemanticSource>> semanticSources({int? limit}) async {
    final result = <SemanticSource>[];
    final pages = await _db.selectGenerated(
      (db) => db.evidenceMaterialPageSources().get(),
    );
    for (final row in pages) {
      final content = row.content;
      result.add(
        SemanticSource(
          locator: SemanticLocator(
            kind: EvidenceKind.materialPage.value,
            sourceKey: EvidenceId.materialPage(
              row.materialId,
              row.pageNo,
            ).value,
            materialId: row.materialId,
            pageNo: row.pageNo,
          ),
          content: content,
          sourceVersion: evidenceSourceVersion(content, row.updatedAt),
          updatedAt: optionalDateTime(row.updatedAt),
          semanticBlocks: semanticBlocksOfContent(content),
        ),
      );
    }
    final questions = await _db.selectGenerated(
      (db) => db.evidenceQuestionSources().get(),
    );
    for (final row in questions) {
      final content = questionText(row.stem, row.referenceSolution);
      if (content.trim().isEmpty) continue;
      result.add(
        SemanticSource(
          locator: SemanticLocator(
            kind: EvidenceKind.question.value,
            sourceKey: EvidenceId.question(row.id).value,
            questionId: row.id,
            conversationId: conversationIdOfLink(row.originLink),
            materialId: row.materialId,
            pageNo: row.pageNo,
          ),
          content: content,
          sourceVersion: evidenceSourceVersion(content, row.updatedAt),
          updatedAt: optionalDateTime(row.updatedAt),
        ),
      );
    }
    final messages = await _db.selectGenerated(
      (db) => db.evidenceMessageSources().get(),
    );
    for (final row in messages) {
      final content = row.content;
      result.add(
        SemanticSource(
          locator: SemanticLocator(
            kind: EvidenceKind.message.value,
            sourceKey: EvidenceId.message(row.id).value,
            conversationId: row.conversationId,
            materialId: row.materialId,
            messageId: row.id,
          ),
          content: content,
          sourceVersion: evidenceSourceVersion(content, row.createdAt),
          updatedAt: optionalDateTime(row.createdAt),
        ),
      );
    }
    final answers = await _db.selectGenerated(
      (db) => db.evidenceAnswerSources().get(),
    );
    for (final row in answers) {
      final content = answerText(row.answerText, row.approach, row.feedback);
      if (content.trim().isEmpty) continue;
      result.add(
        SemanticSource(
          locator: SemanticLocator(
            kind: EvidenceKind.answer.value,
            sourceKey: EvidenceId.attempt(row.id).value,
            questionId: row.questionId,
            conversationId: conversationIdOfLink(row.originLink),
            materialId: row.materialId,
            attemptId: row.id,
          ),
          content: content,
          sourceVersion: evidenceSourceVersion(content, row.submittedAt),
          updatedAt: optionalDateTime(row.submittedAt),
        ),
      );
    }
    if (limit != null && result.length > limit) {
      return result.take(limit).toList(growable: false);
    }
    return result;
  }

  /// 语义索引来源的轻量扫描：只取定位、时间字段与正文、语义块长度。
  ///
  /// 返回顺序与 [semanticSources] 一致，刷新先拿它逐条判断哪些来源需要读正文，
  /// 再对需要的来源调用 [semanticSourcesFor]。四段查询的行筛选与 [semanticSources]
  /// 背后的 `evidence*Sources` 查询一致：材料页要求页与材料都未删除，题目、消息
  /// 与作答同时排除已删除行，作答只收已提交的记录，消息只收有正文的记录；题目
  /// 与作答的空正文在这里按 ASCII 空白排除，随后读正文时再按 Dart 的 trim 口径
  /// 复核。戳由 [evidenceSourceStamp] 计算，不读取正文。
  Future<List<SemanticSourceStamp>> semanticSourceStamps() async {
    final result = <SemanticSourceStamp>[];
    final pages = await _db.rawQuery(
      'SELECT mp.material_id, mp.page_no, mp.updated_at, '
      'length(mp.content) AS content_length, '
      'length(CAST(mp.content AS BLOB)) AS content_bytes '
      'FROM material_page mp JOIN material m ON m.id = mp.material_id '
      'WHERE mp.deleted_at IS NULL AND m.deleted_at IS NULL '
      "AND trim(mp.content, char(9, 10, 11, 12, 13, 32)) <> '' "
      'ORDER BY mp.updated_at DESC, mp.material_id, mp.page_no',
    );
    for (final row in pages) {
      final materialId = row['material_id'] as String;
      final pageNo = row['page_no'] as int;
      final updatedAt = row['updated_at'] as String?;
      result.add(
        SemanticSourceStamp(
          locator: SemanticLocator(
            kind: EvidenceKind.materialPage.value,
            sourceKey: EvidenceId.materialPage(materialId, pageNo).value,
            materialId: materialId,
            pageNo: pageNo,
          ),
          stamp: evidenceSourceStamp(
            times: [updatedAt],
            lengths: [row['content_length'] as int? ?? 0],
          ),
          contentBytes: row['content_bytes'] as int? ?? 0,
        ),
      );
    }
    final questions = await _db.rawQuery(
      'SELECT q.id, $_questionOriginSql AS origin_link, '
      '$_questionMaterialSql AS material_id, $_questionPageSql AS page_no, '
      'q.updated_at, '
      'length(q.stem) AS stem_length, '
      'length(q.reference_solution) AS solution_length, '
      'length(CAST(q.stem AS BLOB)) AS stem_bytes, '
      'length(CAST(q.reference_solution AS BLOB)) AS solution_bytes '
      'FROM question q '
      'WHERE q.deleted_at IS NULL '
      "AND (trim(coalesce(q.stem, ''), char(9, 10, 11, 12, 13, 32)) <> '' "
      "OR trim(coalesce(q.reference_solution, ''), char(9, 10, 11, 12, 13, 32)) <> '') "
      'ORDER BY q.updated_at DESC, q.id DESC',
    );
    for (final row in questions) {
      final id = row['id'] as String;
      result.add(
        SemanticSourceStamp(
          locator: SemanticLocator(
            kind: EvidenceKind.question.value,
            sourceKey: EvidenceId.question(id).value,
            questionId: id,
            conversationId: conversationIdOfLink(row['origin_link']),
            materialId: row['material_id'] as String?,
            pageNo: row['page_no'] as int?,
          ),
          stamp: evidenceSourceStamp(
            times: [row['updated_at']],
            lengths: [
              row['stem_length'] as int? ?? 0,
              row['solution_length'] as int? ?? 0,
            ],
          ),
          contentBytes:
              (row['stem_bytes'] as int? ?? 0) +
              (row['solution_bytes'] as int? ?? 0),
        ),
      );
    }
    final messages = await _db.rawQuery(
      'SELECT m.id, m.conversation_id, $_conversationMaterialSql AS material_id, '
      'm.created_at, m.updated_at, length(m.content) AS content_length, '
      'length(CAST(m.content AS BLOB)) AS content_bytes '
      'FROM message m JOIN conversation c ON c.id = m.conversation_id '
      "WHERE m.deleted_at IS NULL AND c.deleted_at IS NULL AND m.content <> '' "
      'ORDER BY m.created_at DESC, m.id DESC',
    );
    for (final row in messages) {
      final id = row['id'] as String;
      result.add(
        SemanticSourceStamp(
          locator: SemanticLocator(
            kind: EvidenceKind.message.value,
            sourceKey: EvidenceId.message(id).value,
            conversationId: row['conversation_id'] as String,
            materialId: row['material_id'] as String?,
            messageId: id,
          ),
          stamp: evidenceSourceStamp(
            times: [row['created_at'], row['updated_at']],
            lengths: [row['content_length'] as int? ?? 0],
          ),
          contentBytes: row['content_bytes'] as int? ?? 0,
        ),
      );
    }
    final answers = await _db.rawQuery(
      'SELECT a.id, a.question_id, $_questionOriginSql AS origin_link, '
      '$_questionMaterialSql AS material_id, '
      'a.submitted_at, a.updated_at, '
      'length(a.answer_text) AS answer_length, '
      'length(a.approach) AS solution_length, '
      'length(a.feedback) AS feedback_length, '
      'length(CAST(a.answer_text AS BLOB)) AS answer_bytes, '
      'length(CAST(a.approach AS BLOB)) AS solution_bytes, '
      'length(CAST(a.feedback AS BLOB)) AS feedback_bytes '
      'FROM attempt a JOIN question q ON q.id = a.question_id '
      'WHERE a.deleted_at IS NULL AND q.deleted_at IS NULL '
      'AND a.submitted_at IS NOT NULL '
      "AND (trim(coalesce(a.answer_text, ''), char(9, 10, 11, 12, 13, 32)) <> '' "
      "OR trim(coalesce(a.approach, ''), char(9, 10, 11, 12, 13, 32)) <> '' "
      "OR trim(coalesce(a.feedback, ''), char(9, 10, 11, 12, 13, 32)) <> '') "
      'ORDER BY a.submitted_at DESC, a.id DESC',
    );
    for (final row in answers) {
      final id = row['id'] as String;
      result.add(
        SemanticSourceStamp(
          locator: SemanticLocator(
            kind: EvidenceKind.answer.value,
            sourceKey: EvidenceId.attempt(id).value,
            questionId: row['question_id'] as String,
            conversationId: conversationIdOfLink(row['origin_link']),
            materialId: row['material_id'] as String?,
            attemptId: id,
          ),
          stamp: evidenceSourceStamp(
            times: [row['submitted_at'], row['updated_at']],
            lengths: [
              row['answer_length'] as int? ?? 0,
              row['solution_length'] as int? ?? 0,
              row['feedback_length'] as int? ?? 0,
            ],
          ),
          contentBytes:
              (row['answer_bytes'] as int? ?? 0) +
              (row['solution_bytes'] as int? ?? 0) +
              (row['feedback_bytes'] as int? ?? 0),
        ),
      );
    }
    return result;
  }

  /// 按定位成批读取来源正文与内容版本；已经不是来源的定位不出现在结果里。
  ///
  /// 索引刷新只对版本戳变化、索引里缺失、需要补向量或需要去掉向量的来源调用
  /// 这里，读回内容、版本与 [SemanticSource] 的其他字段；结果以来源键索引，
  /// 调用方按自己的来源顺序取用。四类来源各发一条批量查询，查询次数不随来源
  /// 条数增长。材料页与题目、消息、作答的当前行筛选与 [semanticSources] 一致：
  /// 已删除行与失效的父行不返回，空正文的题目、消息与作答按空结果处理。
  Future<Map<String, SemanticSource>> semanticSourcesFor(
    List<SemanticLocator> locators,
  ) async {
    final result = <String, SemanticSource>{};
    if (locators.isEmpty) return result;
    final materialIds = <String>{};
    final pageKeys = <String>[];
    final questionIds = <String>{};
    final messageIds = <String>{};
    final attemptIds = <String>{};
    for (final locator in locators) {
      switch (locator.kind) {
        case 'material_page':
          final materialId = locator.materialId;
          final pageNo = locator.pageNo;
          if (materialId == null || pageNo == null) continue;
          materialIds.add(materialId);
          pageKeys.add(locator.sourceKey);
        case 'question':
          final questionId = locator.questionId;
          if (questionId == null) continue;
          questionIds.add(questionId);
        case 'message':
          final messageId = locator.messageId;
          if (messageId == null) continue;
          messageIds.add(messageId);
        case 'answer':
          final attemptId = locator.attemptId;
          if (attemptId == null) continue;
          attemptIds.add(attemptId);
      }
    }
    if (pageKeys.isNotEmpty) {
      final rows = await _db.selectGenerated(
        (db) => db
            .evidenceMaterialPagesCurrent(
              jsonEncode(materialIds.toList()),
              jsonEncode(pageKeys),
            )
            .get(),
      );
      for (final row in rows) {
        final content = row.content;
        final locator = SemanticLocator(
          kind: EvidenceKind.materialPage.value,
          sourceKey: EvidenceId.materialPage(row.materialId, row.pageNo).value,
          materialId: row.materialId,
          pageNo: row.pageNo,
        );
        result[locator.sourceKey] = SemanticSource(
          locator: locator,
          content: content,
          sourceVersion: evidenceSourceVersion(content, row.updatedAt),
          updatedAt: optionalDateTime(row.updatedAt),
          semanticBlocks: semanticBlocksOfContent(content),
        );
      }
    }
    if (questionIds.isNotEmpty) {
      final rows = await _db.selectGenerated(
        (db) =>
            db.evidenceQuestionsCurrent(jsonEncode(questionIds.toList())).get(),
      );
      for (final row in rows) {
        final content = questionText(row.stem, row.referenceSolution);
        if (content.trim().isEmpty) continue;
        final locator = SemanticLocator(
          kind: EvidenceKind.question.value,
          sourceKey: EvidenceId.question(row.id).value,
          questionId: row.id,
          conversationId: conversationIdOfLink(row.originLink),
          materialId: row.materialId,
          pageNo: row.pageNo,
        );
        result[locator.sourceKey] = SemanticSource(
          locator: locator,
          content: content,
          sourceVersion: evidenceSourceVersion(content, row.updatedAt),
          updatedAt: optionalDateTime(row.updatedAt),
        );
      }
    }
    if (messageIds.isNotEmpty) {
      final rows = await _db.selectGenerated(
        (db) =>
            db.evidenceMessagesCurrent(jsonEncode(messageIds.toList())).get(),
      );
      for (final row in rows) {
        final content = row.content;
        if (content.isEmpty) continue;
        final locator = SemanticLocator(
          kind: EvidenceKind.message.value,
          sourceKey: EvidenceId.message(row.id).value,
          conversationId: row.conversationId,
          materialId: row.materialId,
          messageId: row.id,
        );
        result[locator.sourceKey] = SemanticSource(
          locator: locator,
          content: content,
          sourceVersion: evidenceSourceVersion(content, row.createdAt),
          updatedAt: optionalDateTime(row.createdAt),
        );
      }
    }
    if (attemptIds.isNotEmpty) {
      final rows = await _db.selectGenerated(
        (db) =>
            db.evidenceAnswersCurrent(jsonEncode(attemptIds.toList())).get(),
      );
      for (final row in rows) {
        final content = answerText(row.answerText, row.approach, row.feedback);
        if (content.trim().isEmpty) continue;
        final locator = SemanticLocator(
          kind: EvidenceKind.answer.value,
          sourceKey: EvidenceId.attempt(row.id).value,
          questionId: row.questionId,
          conversationId: conversationIdOfLink(row.originLink),
          materialId: row.materialId,
          attemptId: row.id,
        );
        result[locator.sourceKey] = SemanticSource(
          locator: locator,
          content: content,
          sourceVersion: evidenceSourceVersion(content, row.submittedAt),
          updatedAt: optionalDateTime(row.submittedAt),
        );
      }
    }
    return result;
  }

  /// 按定位批量读取当前来源版本；已经不存在的来源不出现在结果里。
  ///
  /// 全量刷新写文本前要核对每条来源是否仍是读到的那个版本：逐条调用
  /// [semanticSource] 时一轮重建要发上万次单行查询，这里按来源种类各发一条
  /// `IN` 查询，查询次数只随出现的种类增长，不随来源条数增长。
  Future<Map<String, String>> semanticSourceVersions(
    List<SemanticLocator> locators,
  ) async {
    final versions = <String, String>{};
    if (locators.isEmpty) return versions;
    final materialIds = <String>{};
    final pageKeys = <String>[];
    final questionIds = <String>{};
    final messageIds = <String>{};
    final attemptIds = <String>{};
    for (final locator in locators) {
      switch (locator.kind) {
        case 'material_page':
          final materialId = locator.materialId;
          final pageNo = locator.pageNo;
          if (materialId == null || pageNo == null) continue;
          materialIds.add(materialId);
          pageKeys.add(locator.sourceKey);
        case 'question':
          final questionId = locator.questionId;
          if (questionId == null) continue;
          questionIds.add(questionId);
        case 'message':
          final messageId = locator.messageId;
          if (messageId == null) continue;
          messageIds.add(messageId);
        case 'answer':
          final attemptId = locator.attemptId;
          if (attemptId == null) continue;
          attemptIds.add(attemptId);
      }
    }
    if (pageKeys.isNotEmpty) {
      final rows = await _db.selectGenerated(
        (db) => db
            .evidenceMaterialPagesCurrent(
              jsonEncode(materialIds.toList()),
              jsonEncode(pageKeys),
            )
            .get(),
      );
      for (final row in rows) {
        versions[EvidenceId.materialPage(row.materialId, row.pageNo).value] =
            evidenceSourceVersion(row.content, row.updatedAt);
      }
    }
    if (questionIds.isNotEmpty) {
      final rows = await _db.selectGenerated(
        (db) =>
            db.evidenceQuestionsCurrent(jsonEncode(questionIds.toList())).get(),
      );
      for (final row in rows) {
        final content = questionText(row.stem, row.referenceSolution);
        versions[EvidenceId.question(row.id).value] = evidenceSourceVersion(
          content,
          row.updatedAt,
        );
      }
    }
    if (messageIds.isNotEmpty) {
      final rows = await _db.selectGenerated(
        (db) =>
            db.evidenceMessagesCurrent(jsonEncode(messageIds.toList())).get(),
      );
      for (final row in rows) {
        versions[EvidenceId.message(row.id).value] = evidenceSourceVersion(
          row.content,
          row.createdAt,
        );
      }
    }
    if (attemptIds.isNotEmpty) {
      final rows = await _db.selectGenerated(
        (db) =>
            db.evidenceAnswersCurrent(jsonEncode(attemptIds.toList())).get(),
      );
      for (final row in rows) {
        final content = answerText(row.answerText, row.approach, row.feedback);
        versions[EvidenceId.attempt(row.id).value] = evidenceSourceVersion(
          content,
          row.submittedAt,
        );
      }
    }
    return versions;
  }

  /// 重新读取一条来源的当前版本；来源已删除时返回空。
  ///
  /// 嵌入请求可能很慢，写回之前必须重新读一次，避免把等待模型期间被更正、
  /// 删除或撤销的内容写进索引。
  Future<SemanticSource?> semanticSource(SemanticLocator locator) async {
    switch (locator.kind) {
      case 'material_page':
        final materialId = locator.materialId;
        final pageNo = locator.pageNo;
        if (materialId == null || pageNo == null) return null;
        final row = await _db.selectGenerated(
          (db) => db
              .evidenceMaterialPageSource(materialId, pageNo)
              .getSingleOrNull(),
        );
        if (row == null) return null;
        return SemanticSource(
          locator: locator,
          content: row.content,
          sourceVersion: evidenceSourceVersion(row.content, row.updatedAt),
          updatedAt: optionalDateTime(row.updatedAt),
          semanticBlocks: semanticBlocksOfContent(row.content),
        );
      case 'question':
        final questionId = locator.questionId;
        if (questionId == null) return null;
        final row = await _db.selectGenerated(
          (db) => db.evidenceQuestionSourceById(questionId).getSingleOrNull(),
        );
        if (row == null) return null;
        final content = questionText(row.stem, row.referenceSolution);
        if (content.trim().isEmpty) return null;
        return SemanticSource(
          locator: locator,
          content: content,
          sourceVersion: evidenceSourceVersion(content, row.updatedAt),
          updatedAt: optionalDateTime(row.updatedAt),
        );
      case 'message':
        final messageId = locator.messageId;
        if (messageId == null) return null;
        final row = await _db.selectGenerated(
          (db) => db.evidenceMessageSource(messageId).getSingleOrNull(),
        );
        if (row == null) return null;
        return SemanticSource(
          locator: locator,
          content: row.content,
          sourceVersion: evidenceSourceVersion(row.content, row.createdAt),
          updatedAt: optionalDateTime(row.createdAt),
        );
      case 'answer':
        final attemptId = locator.attemptId;
        if (attemptId == null) return null;
        final row = await _db.selectGenerated(
          (db) => db.evidenceAnswerSource(attemptId).getSingleOrNull(),
        );
        if (row == null) return null;
        final content = answerText(row.answerText, row.approach, row.feedback);
        return SemanticSource(
          locator: locator,
          content: content,
          sourceVersion: evidenceSourceVersion(content, row.submittedAt),
          updatedAt: optionalDateTime(row.submittedAt),
        );
      default:
        return null;
    }
  }

  /// 按主键读取一条来源的当前版本；这一行已经不是来源时返回空。
  Future<SemanticSource?> semanticSourceOfRow(
    String table,
    String rowKey,
  ) async {
    switch (table) {
      case 'material_page':
        final row = await _db.selectGenerated(
          (db) => db.evidenceMaterialPageSourceById(rowKey).getSingleOrNull(),
        );
        if (row == null) return null;
        return SemanticSource(
          locator: SemanticLocator(
            kind: EvidenceKind.materialPage.value,
            sourceKey: EvidenceId.materialPage(
              row.materialId,
              row.pageNo,
            ).value,
            materialId: row.materialId,
            pageNo: row.pageNo,
          ),
          content: row.content,
          sourceVersion: evidenceSourceVersion(row.content, row.updatedAt),
          updatedAt: optionalDateTime(row.updatedAt),
          semanticBlocks: semanticBlocksOfContent(row.content),
        );
      case 'question':
        final row = await _db.selectGenerated(
          (db) => db.evidenceQuestionSourceById(rowKey).getSingleOrNull(),
        );
        if (row == null) return null;
        final content = questionText(row.stem, row.referenceSolution);
        if (content.trim().isEmpty) return null;
        return SemanticSource(
          locator: SemanticLocator(
            kind: EvidenceKind.question.value,
            sourceKey: EvidenceId.question(rowKey).value,
            questionId: rowKey,
            conversationId: conversationIdOfLink(row.originLink),
            materialId: row.materialId,
            pageNo: row.pageNo,
          ),
          content: content,
          sourceVersion: evidenceSourceVersion(content, row.updatedAt),
          updatedAt: optionalDateTime(row.updatedAt),
        );
      case 'message':
        final row = await _db.selectGenerated(
          (db) => db.evidenceMessageSourceById(rowKey).getSingleOrNull(),
        );
        if (row == null) return null;
        // 正文为空的消息不进入索引：没有可切片的正文，来源键也就没有意义。
        if (row.content.trim().isEmpty) return null;
        return SemanticSource(
          locator: SemanticLocator(
            kind: EvidenceKind.message.value,
            sourceKey: EvidenceId.message(rowKey).value,
            conversationId: row.conversationId,
            materialId: row.materialId,
            messageId: rowKey,
          ),
          content: row.content,
          sourceVersion: evidenceSourceVersion(row.content, row.createdAt),
          updatedAt: optionalDateTime(row.createdAt),
        );
      case 'attempt':
        final row = await _db.selectGenerated(
          (db) => db.evidenceAttemptSourceById(rowKey).getSingleOrNull(),
        );
        if (row == null) return null;
        final content = answerText(row.answerText, row.approach, row.feedback);
        if (content.trim().isEmpty) return null;
        return SemanticSource(
          locator: SemanticLocator(
            kind: EvidenceKind.answer.value,
            sourceKey: EvidenceId.attempt(rowKey).value,
            questionId: row.questionId,
            conversationId: conversationIdOfLink(row.originLink),
            materialId: row.materialId,
            attemptId: rowKey,
          ),
          content: content,
          sourceVersion: evidenceSourceVersion(content, row.submittedAt),
          updatedAt: optionalDateTime(row.submittedAt),
        );
      default:
        return null;
    }
  }

  /// 把提交回调里的表与行标识还原为索引来源定位，供增量刷新只处理变化来源。
  ///
  /// 读取当前行（包含软删除）的定位列，不读取正文；题目变化连同它的作答
  /// 一起返回，因为作答是否仍是来源依赖题目的删除状态。请求的行查不到、
  /// 或表不在来源集合里时 [unresolved] 为真，调用方应退回全量扫描。
  Future<({List<SemanticLocator> locators, bool unresolved})>
  semanticLocatorsForRows(Map<String, Set<String>> rows) async {
    final locators = <String, SemanticLocator>{};
    var unresolved = false;
    void add(SemanticLocator locator) {
      locators[locator.sourceKey] = locator;
    }

    void markMissing(Set<String> requested, Set<String> found) {
      if (requested.any((id) => !found.contains(id))) unresolved = true;
    }

    for (final entry in rows.entries) {
      final ids = entry.value;
      if (ids.isEmpty) continue;
      final requested = jsonEncode(ids.toList(growable: false));
      switch (entry.key) {
        case 'material_page':
          final found = await _db.rawQuery(
            'SELECT id, material_id, page_no FROM material_page '
            'WHERE id IN (SELECT value FROM json_each(?))',
            [requested],
          );
          final foundIds = <String>{};
          for (final row in found) {
            final id = row['id'] as String;
            foundIds.add(id);
            final materialId = row['material_id'] as String;
            final pageNo = row['page_no'] as int;
            add(
              SemanticLocator(
                kind: EvidenceKind.materialPage.value,
                sourceKey: EvidenceId.materialPage(materialId, pageNo).value,
                materialId: materialId,
                pageNo: pageNo,
              ),
            );
          }
          markMissing(ids, foundIds);
        case 'question':
          final found = await _db.rawQuery(
            'SELECT q.id, $_questionOriginSql AS origin_link, '
            '$_questionMaterialSql AS material_id, $_questionPageSql AS page_no '
            'FROM question q WHERE q.id IN (SELECT value FROM json_each(?))',
            [requested],
          );
          final foundIds = <String>{};
          for (final row in found) {
            final id = row['id'] as String;
            foundIds.add(id);
            add(
              SemanticLocator(
                kind: EvidenceKind.question.value,
                sourceKey: EvidenceId.question(id).value,
                questionId: id,
                conversationId: conversationIdOfLink(row['origin_link']),
                materialId: row['material_id'] as String?,
                pageNo: row['page_no'] as int?,
              ),
            );
          }
          markMissing(ids, foundIds);
          // 题目被删或恢复会改变其作答是否仍是索引来源，所以一并带上作答。
          final attempts = await _db.rawQuery(
            'SELECT a.id, a.question_id, $_questionOriginSql AS origin_link, '
            '$_questionMaterialSql AS material_id '
            'FROM attempt a JOIN question q ON q.id = a.question_id '
            'WHERE a.question_id IN (SELECT value FROM json_each(?))',
            [requested],
          );
          for (final row in attempts) {
            final attemptId = row['id'] as String;
            add(
              SemanticLocator(
                kind: EvidenceKind.answer.value,
                sourceKey: EvidenceId.attempt(attemptId).value,
                attemptId: attemptId,
                questionId: row['question_id'] as String,
                conversationId: conversationIdOfLink(row['origin_link']),
                materialId: row['material_id'] as String?,
              ),
            );
          }
        case 'message':
          final found = await _db.rawQuery(
            'SELECT m.id, m.conversation_id, '
            '$_conversationMaterialSql AS material_id '
            'FROM message m LEFT JOIN conversation c '
            'ON c.id = m.conversation_id '
            'WHERE m.id IN (SELECT value FROM json_each(?))',
            [requested],
          );
          final foundIds = <String>{};
          for (final row in found) {
            final id = row['id'] as String;
            foundIds.add(id);
            add(
              SemanticLocator(
                kind: EvidenceKind.message.value,
                sourceKey: EvidenceId.message(id).value,
                messageId: id,
                conversationId: row['conversation_id'] as String,
                materialId: row['material_id'] as String?,
              ),
            );
          }
          markMissing(ids, foundIds);
        case 'attempt':
          final found = await _db.rawQuery(
            'SELECT a.id, a.question_id, $_questionOriginSql AS origin_link, '
            '$_questionMaterialSql AS material_id '
            'FROM attempt a LEFT JOIN question q ON q.id = a.question_id '
            'WHERE a.id IN (SELECT value FROM json_each(?))',
            [requested],
          );
          final foundIds = <String>{};
          for (final row in found) {
            final attemptId = row['id'] as String;
            foundIds.add(attemptId);
            add(
              SemanticLocator(
                kind: EvidenceKind.answer.value,
                sourceKey: EvidenceId.attempt(attemptId).value,
                attemptId: attemptId,
                questionId: row['question_id'] as String,
                conversationId: conversationIdOfLink(row['origin_link']),
                materialId: row['material_id'] as String?,
              ),
            );
          }
          markMissing(ids, foundIds);
        case 'material':
          final found = await _db.rawQuery(
            'SELECT id FROM material '
            'WHERE id IN (SELECT value FROM json_each(?))',
            [requested],
          );
          markMissing(ids, {for (final row in found) row['id'] as String});
          final pages = await _db.rawQuery(
            'SELECT material_id, page_no FROM material_page '
            'WHERE material_id IN (SELECT value FROM json_each(?))',
            [requested],
          );
          for (final row in pages) {
            final materialId = row['material_id'] as String;
            final pageNo = row['page_no'] as int;
            add(
              SemanticLocator(
                kind: EvidenceKind.materialPage.value,
                sourceKey: EvidenceId.materialPage(materialId, pageNo).value,
                materialId: materialId,
                pageNo: pageNo,
              ),
            );
          }
        case 'conversation':
          final found = await _db.rawQuery(
            'SELECT id FROM conversation '
            'WHERE id IN (SELECT value FROM json_each(?))',
            [requested],
          );
          markMissing(ids, {for (final row in found) row['id'] as String});
          final messages = await _db.rawQuery(
            'SELECT m.id, m.conversation_id, '
            '$_conversationMaterialSql AS material_id '
            'FROM message m LEFT JOIN conversation c '
            'ON c.id = m.conversation_id '
            'WHERE m.conversation_id IN (SELECT value FROM json_each(?))',
            [requested],
          );
          for (final row in messages) {
            final id = row['id'] as String;
            add(
              SemanticLocator(
                kind: EvidenceKind.message.value,
                sourceKey: EvidenceId.message(id).value,
                messageId: id,
                conversationId: row['conversation_id'] as String,
                materialId: row['material_id'] as String?,
              ),
            );
          }
        default:
          unresolved = true;
      }
    }
    return (
      locators: locators.values.toList(growable: false),
      unresolved: unresolved,
    );
  }

  /// 从删除前的整行还原来源定位；字段缺失时返回空。
  SemanticLocator? semanticLocatorOfRemovedRow(
    String table,
    Map<String, Object?> row,
  ) {
    switch (table) {
      case 'material_page':
        final materialId = row['material_id'];
        final pageNo = row['page_no'];
        if (materialId is! String || materialId.isEmpty || pageNo is! int) {
          return null;
        }
        return SemanticLocator(
          kind: EvidenceKind.materialPage.value,
          sourceKey: EvidenceId.materialPage(materialId, pageNo).value,
          materialId: materialId,
          pageNo: pageNo,
        );
      case 'question':
        final id = row['id'];
        if (id is! String || id.isEmpty) return null;
        return SemanticLocator(
          kind: EvidenceKind.question.value,
          sourceKey: EvidenceId.question(id).value,
          questionId: id,
          conversationId:
              conversationIdOfLink(row['origin_link']) ??
              row['conversation_id'] as String?,
          materialId: row['material_id'] as String?,
          pageNo: row['page_no'] as int?,
        );
      case 'message':
        final id = row['id'];
        if (id is! String || id.isEmpty) return null;
        final content = row['content'];
        if (content is String && content.trim().isEmpty) return null;
        final conversationId = row['conversation_id'];
        return SemanticLocator(
          kind: EvidenceKind.message.value,
          sourceKey: EvidenceId.message(id).value,
          messageId: id,
          conversationId: conversationId is String ? conversationId : null,
        );
      case 'attempt':
        final id = row['id'];
        if (id is! String || id.isEmpty) return null;
        final questionId = row['question_id'];
        return SemanticLocator(
          kind: EvidenceKind.answer.value,
          sourceKey: EvidenceId.attempt(id).value,
          attemptId: id,
          questionId: questionId is String ? questionId : null,
        );
      default:
        return null;
    }
  }

  /// 这条命中是否仍在给定范围内；范围变化（改归属、换材料）之后不再使用。
  ///
  /// 判断与命中查询共用 [EvidenceScopeRule] 这一份规则：这里把表达式放进生成
  /// 查询的 `where`，四类命中查询把同一个表达式渲染成 SQL 片段。
  Future<bool> inScope(EvidenceHit hit, EvidenceScope scope) =>
      _db.selectGenerated((db) => hitInScope(db, hit, scope));

  Future<({List<EvidenceHit> hits, List<MaterialPageSortKey> keys})> _pages(
    String text,
    EvidenceScope scope, {
    required int limit,
    (String, int)? excludePage,
    SearchCursor? after,
  }) async {
    final before = <String>[];
    final beforeArgs = <Object>[];
    if (excludePage != null) {
      before.add('NOT (mp.material_id = ? AND mp.page_no = ?)');
      beforeArgs.addAll([excludePage.$1, excludePage.$2]);
    }
    final pageAfter = _materialPageAfter(after?.materialPage);
    if (pageAfter.sql.isNotEmpty) {
      before.add(pageAfter.sql);
      beforeArgs.addAll(pageAfter.values);
    }
    final pageMatch = literalMatchAny([
      'mp.content',
      "COALESCE(mp.label, '')",
    ], text);
    final titleMatch = literalMatchAny(['m.title'], text);
    final rows = await _db.selectGenerated((db) async {
      final materials = db.alias(db.materials, 'm');
      final pages = db.alias(db.materialPages, 'mp');
      final scopeSql = renderInSql(
        db,
        EvidenceScopeRule(db, scope).material(materials, pages),
      );
      final where = [
        ...before,
        if (scopeSql != null) '(${scopeSql.sql})',
        // 书名命中只落在这份材料的第一页，避免一本 120 页的书变成 120 条命中；
        // 正文或页标签命中的页仍各占一行。
        '(${pageMatch.sql} OR (${titleMatch.sql} AND mp.page_no = ('
            'SELECT MIN(mp2.page_no) FROM material_page mp2 '
            'WHERE mp2.material_id = mp.material_id AND mp2.deleted_at IS NULL)))',
      ];
      final args = [
        ...beforeArgs,
        if (scopeSql != null) ...scopeSql.values,
        ...pageMatch.values,
        ...titleMatch.values,
      ];
      return db
          .customSelect(
            'SELECT mp.material_id, mp.page_no, mp.label, mp.content, '
            'mp.updated_at, m.title AS material_title, m.source_file_name '
            'FROM material_page mp JOIN material m ON m.id = mp.material_id '
            'WHERE ${where.join(' AND ')} '
            'ORDER BY $_materialPageOrder '
            'LIMIT ?',
            variables: [
              for (final value in args) Variable(value),
              Variable<int>(limit),
            ],
          )
          .get();
    });
    final hits = <EvidenceHit>[];
    final keys = <MaterialPageSortKey>[];
    for (final row in rows) {
      final content = row.read<String>('content');
      final label = row.readNullable<String>('label');
      final pageNo = row.read<int>('page_no');
      final materialId = row.read<String>('material_id');
      final materialTitle = row.read<String>('material_title');
      final updatedAt = row.readNullable<String>('updated_at');
      final offset = _literalOffset(content, label, text);
      keys.add((materialId: materialId, pageNo: pageNo));
      hits.add(
        EvidenceHit(
          kind: EvidenceKind.materialPage,
          identity: EvidenceId.materialPage(materialId, pageNo).value,
          title: '《$materialTitle》${materialPosition(pageNo)}',
          snippet: searchSnippet(content, [text]),
          text: content,
          matchedText: _matchedText(content, text, offset),
          literal: true,
          score: literalMatchScore(offset: offset, textLength: content.length),
          location: EvidenceLocation(
            materialId: materialId,
            pageNo: pageNo,
            offset: offset,
          ),
          sourceVersion: evidenceSourceVersion(content, updatedAt),
          createdAt: optionalDateTime(updatedAt),
          materialTitle: materialTitle,
        ),
      );
    }
    return (hits: hits, keys: keys);
  }

  Future<({List<EvidenceHit> hits, List<String> keys})> _messages(
    String text,
    EvidenceScope scope, {
    required int limit,
    String? excludeConversationId,
    SearchCursor? after,
  }) async {
    final before = <String>[
      "m.role IN ('user', 'assistant')",
      "m.content != ''",
    ];
    final beforeArgs = <Object>[];
    if (excludeConversationId != null) {
      before.add('m.conversation_id != ?');
      beforeArgs.add(excludeConversationId);
    }
    final messageAfter = _idAfter('m.id', after?.messageId);
    if (messageAfter.sql.isNotEmpty) {
      before.add(messageAfter.sql);
      beforeArgs.addAll(messageAfter.values);
    }
    final match = literalMatchAny(['m.content'], text);
    final rows = await _db.selectGenerated((db) async {
      final conversations = db.alias(db.conversations, 'c');
      final messages = db.alias(db.messages, 'm');
      final scopeSql = renderInSql(
        db,
        EvidenceScopeRule(db, scope).message(conversations, messages),
      );
      final where = [
        ...before,
        if (scopeSql != null) '(${scopeSql.sql})',
        match.sql,
      ];
      final args = [
        ...beforeArgs,
        if (scopeSql != null) ...scopeSql.values,
        ...match.values,
      ];
      return db
          .customSelect(
            'SELECT m.id, m.conversation_id, m.content, m.created_at, c.title '
            'FROM message m JOIN conversation c ON c.id = m.conversation_id '
            'WHERE ${where.join(' AND ')} '
            'ORDER BY $_messageOrder LIMIT ?',
            variables: [
              for (final value in args) Variable(value),
              Variable<int>(limit),
            ],
          )
          .get();
    });
    final hits = <EvidenceHit>[];
    final keys = <String>[];
    for (final row in rows) {
      final content = row.read<String>('content');
      final messageId = row.read<String>('id');
      final conversationId = row.read<String>('conversation_id');
      final createdAt = row.readNullable<String>('created_at');
      final offset = _literalOffset(content, null, text);
      keys.add(messageId);
      hits.add(
        EvidenceHit(
          kind: EvidenceKind.message,
          identity: EvidenceId.message(messageId).value,
          title: row.readNullable<String>('title') ?? '一次讨论',
          snippet: searchSnippet(content, [text]),
          text: content,
          matchedText: _matchedText(content, text, offset),
          literal: true,
          score: literalMatchScore(offset: offset, textLength: content.length),
          location: EvidenceLocation(
            conversationId: conversationId,
            messageId: messageId,
            offset: offset,
          ),
          sourceVersion: evidenceSourceVersion(content, createdAt),
          createdAt: optionalDateTime(createdAt),
        ),
      );
    }
    return (hits: hits, keys: keys);
  }

  Future<({List<EvidenceHit> hits, List<String> keys})> _questions(
    String text,
    EvidenceScope scope, {
    required int limit,
    SearchCursor? after,
  }) async {
    final before = <String>["(q.stem != '' OR q.reference_solution != '')"];
    final beforeArgs = <Object>[];
    final questionAfter = _idAfter('q.id', after?.questionId);
    if (questionAfter.sql.isNotEmpty) {
      before.add(questionAfter.sql);
      beforeArgs.addAll(questionAfter.values);
    }
    final match = literalMatchAny(['q.stem', 'q.reference_solution'], text);
    final rows = await _db.selectGenerated((db) async {
      final questions = db.alias(db.questions, 'q');
      final helpThreadQuestionId = await helpThreadQuestionIdFor(db, scope);
      final scopeSql = renderInSql(
        db,
        EvidenceScopeRule(
          db,
          scope,
          helpThreadQuestionId: helpThreadQuestionId,
        ).question(questions),
      );
      final where = [
        ...before,
        if (scopeSql != null) '(${scopeSql.sql})',
        match.sql,
      ];
      final args = [
        ...beforeArgs,
        if (scopeSql != null) ...scopeSql.values,
        ...match.values,
      ];
      return db
          .customSelect(
            'SELECT q.id, $_questionOriginSql AS origin_link, '
            '$_questionMaterialSql AS material_id, $_questionPageSql AS page_no, '
            'q.stem, q.image_hashes_json, q.reference_solution, '
            'q.created_at, q.updated_at '
            'FROM question q '
            'WHERE ${where.join(' AND ')} '
            'ORDER BY $_questionOrder LIMIT ?',
            variables: [
              for (final value in args) Variable(value),
              Variable<int>(limit),
            ],
          )
          .get();
    });
    final hits = <EvidenceHit>[];
    final keys = <String>[];
    for (final row in rows) {
      final id = row.read<String>('id');
      final stem = row.read<String>('stem');
      final solution = row.read<String>('reference_solution');
      final content = questionText(stem, solution);
      final offset = _literalOffset(content, null, text);
      final imageHashesJson = row.read<String>('image_hashes_json');
      keys.add(id);
      hits.add(
        EvidenceHit(
          kind: EvidenceKind.question,
          identity: EvidenceId.question(id).value,
          title: _questionTitle(stem, imageHashesJson),
          snippet: searchSnippet(content, [text]),
          text: content,
          matchedText: _matchedText(content, text, offset),
          literal: true,
          score: literalMatchScore(
            offset: offset,
            textLength: content.length,
            kindPriority: 2,
          ),
          location: EvidenceLocation(
            questionId: id,
            conversationId: conversationIdOfLink(
              row.readNullable<String>('origin_link'),
            ),
            messageId: messageIdOfLink(row.readNullable<String>('origin_link')),
            materialId: row.readNullable<String>('material_id'),
            pageNo: row.readNullable<int>('page_no'),
            offset: offset,
          ),
          sourceVersion: evidenceSourceVersion(
            content,
            row.read<String>('updated_at'),
          ),
          createdAt: optionalDateTime(row.read<String>('created_at')),
        ),
      );
    }
    return (hits: hits, keys: keys);
  }

  Future<({List<EvidenceHit> hits, List<AnswerSortKey> keys})> _answers(
    String text,
    EvidenceScope scope, {
    required int limit,
    String? excludeConversationId,
    SearchCursor? after,
  }) async {
    final before = <String>['a.submitted_at IS NOT NULL'];
    final beforeArgs = <Object>[];
    if (excludeConversationId != null) {
      before.add(
        'NOT EXISTS (SELECT 1 FROM link l LEFT JOIN message msg ON '
        "l.target_table = 'message' AND msg.id = l.target_id "
        "WHERE l.source_table = 'question' AND l.source_id = q.id "
        "AND l.kind = 'origin' AND l.deleted_at IS NULL AND "
        "((l.target_table = 'conversation' AND l.target_id = ?) "
        'OR msg.conversation_id = ?))',
      );
      beforeArgs.addAll([excludeConversationId, excludeConversationId]);
    }
    final submittedAfter = _answerAfter(after?.answer);
    if (submittedAfter.sql.isNotEmpty) {
      before.add(submittedAfter.sql);
      beforeArgs.addAll(submittedAfter.values);
    }
    final match = literalMatchAny([
      'a.answer_text',
      'a.approach',
      'a.feedback',
    ], text);
    final rows = await _db.selectGenerated((db) async {
      final questions = db.alias(db.questions, 'q');
      final attempts = db.alias(db.attempts, 'a');
      final helpThreadQuestionId = await helpThreadQuestionIdFor(db, scope);
      final scopeSql = renderInSql(
        db,
        EvidenceScopeRule(
          db,
          scope,
          helpThreadQuestionId: helpThreadQuestionId,
        ).answer(questions, attempts),
      );
      final where = [
        ...before,
        if (scopeSql != null) '(${scopeSql.sql})',
        match.sql,
      ];
      final args = [
        ...beforeArgs,
        if (scopeSql != null) ...scopeSql.values,
        ...match.values,
      ];
      return db
          .customSelect(
            'SELECT a.id, a.question_id, a.answer_text, a.approach, '
            'a.feedback, a.submitted_at, $_questionOriginSql AS origin_link, '
            '$_questionMaterialSql AS material_id, $_questionPageSql AS page_no '
            'FROM attempt a JOIN question q ON q.id = a.question_id '
            'WHERE ${where.join(' AND ')} '
            'ORDER BY $_answerOrder LIMIT ?',
            variables: [
              for (final value in args) Variable(value),
              Variable<int>(limit),
            ],
          )
          .get();
    });
    final hits = <EvidenceHit>[];
    final keys = <AnswerSortKey>[];
    for (final row in rows) {
      final content = answerText(
        row.read<String>('answer_text'),
        row.read<String>('approach'),
        row.read<String>('feedback'),
      );
      final offset = _literalOffset(content, null, text);
      final attemptId = row.read<String>('id');
      final submittedAtText = row.read<String>('submitted_at');
      final submittedAt = requiredDateTime(submittedAtText);
      keys.add((submittedAt: submittedAt, attemptId: attemptId));
      hits.add(
        EvidenceHit(
          kind: EvidenceKind.answer,
          identity: EvidenceId.attempt(attemptId).value,
          title: _answerTitle(attemptId),
          snippet: searchSnippet(content, [text]),
          text: content,
          matchedText: _matchedText(content, text, offset),
          literal: true,
          score: literalMatchScore(
            offset: offset,
            textLength: content.length,
            kindPriority: 1,
          ),
          location: EvidenceLocation(
            questionId: row.read<String>('question_id'),
            conversationId: conversationIdOfLink(
              row.readNullable<String>('origin_link'),
            ),
            materialId: row.readNullable<String>('material_id'),
            pageNo: row.readNullable<int>('page_no'),
            attemptId: attemptId,
            offset: offset,
          ),
          sourceVersion: evidenceSourceVersion(content, submittedAtText),
          createdAt: submittedAt,
        ),
      );
    }
    return (hits: hits, keys: keys);
  }

  static String _answerTitle(String attemptId) => '一次已提交作答 · 第 $attemptId 条';

  static String _questionTitle(String stem, String imageHashesJson) {
    final trimmed = stem.trim();
    if (trimmed.isNotEmpty) return trimmed;
    return imageHashesJson.trim() != '[]' ? '图片题目' : '未命名题目';
  }

  static String _matchedText(String content, String text, int offset) {
    if (offset <= 0) return text;
    final start = (offset - 1).clamp(0, content.length);
    final end = (start + 40).clamp(0, content.length);
    return content.substring(start, end);
  }

  static int _literalOffset(String content, String? label, String text) {
    final lower = content.toLowerCase();
    final found = lower.indexOf(text.toLowerCase());
    if (found >= 0) return found + 1;
    final labelText = (label ?? '').toLowerCase();
    final labelFound = labelText.indexOf(text.toLowerCase());
    return labelFound >= 0 ? labelFound + 1 : 0;
  }
}

/// 材料页的排序键：`(material_id DESC, page_no ASC)`。
const String _materialPageOrder = 'mp.material_id DESC, mp.page_no';

/// 消息的排序键：主键倒序。
const String _messageOrder = 'm.id DESC';

/// 题目的排序键：记录主键倒序。
const String _questionOrder = 'q.id DESC';

/// 已提交作答的排序键：`(submitted_at DESC, id DESC)`。
const String _answerOrder = 'a.submitted_at DESC, a.id DESC';

/// 材料页的续读条件；游标为空时不加条件，表示这一类还没有读到过记录。
({String sql, List<Object> values}) _materialPageAfter(
  MaterialPageSortKey? after,
) => after == null
    ? (sql: '', values: const [])
    : (
        sql: '(mp.material_id < ? OR (mp.material_id = ? AND mp.page_no > ?))',
        values: <Object>[after.materialId, after.materialId, after.pageNo],
      );

/// 按主键倒序的续读条件；游标为空时不加条件。
({String sql, List<Object> values}) _idAfter(String column, String? after) =>
    after == null
    ? (sql: '', values: const [])
    : (sql: '$column < ?', values: <Object>[after]);

/// 已提交作答的续读条件：先比提交时间，同一时刻再比编号。
///
/// 提交时间在 SQL 里仍是 `YYYY-MM-DD HH:MM:SS` 文本，在这里从游标的
/// [DateTime] 转成同一种格式，比较只发生在这一个函数里。
({String sql, List<Object> values}) _answerAfter(AnswerSortKey? after) {
  if (after == null) return (sql: '', values: const []);
  final submittedAt = formatDateTime(after.submittedAt);
  return (
    sql: '(a.submitted_at < ? OR (a.submitted_at = ? AND a.id < ?))',
    values: <Object>[submittedAt, submittedAt, after.attemptId],
  );
}

/// 一批候选的当前行，按命中标识存放。
///
/// 四类来源各一条批量查询，行在这里只放不改；变成 [EvidenceHit] 与计算版本摘要
/// 发生在取用的时候，核对没有走到的候选因此不花摘要的时间。
class _CurrentRows {
  const _CurrentRows({
    this.pages = const {},
    this.messages = const {},
    this.questions = const {},
    this.answers = const {},
  });

  final Map<String, EvidenceMaterialPagesCurrentResult> pages;
  final Map<String, EvidenceMessagesCurrentResult> messages;
  final Map<String, EvidenceQuestionsCurrentResult> questions;
  final Map<String, EvidenceAnswersCurrentResult> answers;
}
