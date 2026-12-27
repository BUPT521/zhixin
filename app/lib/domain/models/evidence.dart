import '../rules/coded_enum.dart';
import '../rules/content_identity.dart';
import '../rules/embedding.dart';
import 'chat_message.dart';
import 'score.dart';

/// 检索命中的来源种类；界面分组、回答引用与范围核对都按它区分。
enum EvidenceKind implements CodedEnum {
  materialPage('material_page', '材料页'),
  question('question', '题目'),
  answer('answer', '已提交作答'),
  message('message', '讨论消息'),
  unknown('', '来源未知');

  const EvidenceKind(this.value, this.label);

  @override
  final String value;

  @override
  final String label;

  static EvidenceKind fromValue(String? value) =>
      codedValueOr(EvidenceKind.values, value, unknown: unknown);
}

/// 查找是谁发起的：用户主动查找可以选范围，回答前检索只能使用本次请求的范围。
enum EvidenceOrigin {
  user('user', '用户查找'),
  answer('answer', '回答前检索');

  const EvidenceOrigin(this.value, this.label);

  final String value;
  final String label;
}

/// 用户选择的查找范围。
enum EvidenceScopeKind {
  all('all', '本机全部记录'),
  goal('goal', '一个标签'),
  material('material', '一份材料');

  const EvidenceScopeKind(this.value, this.label);

  final String value;
  final String label;
}

/// 一次查找的适用范围与发起方。
///
/// 用户查找按明确选择的范围执行，默认覆盖本机全部记录；回答前检索由调用方
/// 传入当前标签、材料与讨论，只在对应范围内取候选，两条路径不共用默认范围。
class EvidenceScope {
  const EvidenceScope({
    required this.origin,
    required this.kind,
    this.goalId,
    this.questionId,
    this.materialId,
    this.pageNo,
    this.conversationId,
    this.broughtIdentities = const {},
    this.attachedMaterialIds = const {},
  });

  /// 用户在记录页主动查找：默认本机全部记录。
  const EvidenceScope.userAll()
    : origin = EvidenceOrigin.user,
      kind = EvidenceScopeKind.all,
      goalId = null,
      questionId = null,
      materialId = null,
      pageNo = null,
      conversationId = null,
      attachedMaterialIds = const {},
      broughtIdentities = const {};

  /// 用户主动查找时选定一个标签。
  const EvidenceScope.userGoal(String id)
    : origin = EvidenceOrigin.user,
      kind = EvidenceScopeKind.goal,
      goalId = id,
      questionId = null,
      materialId = null,
      pageNo = null,
      conversationId = null,
      attachedMaterialIds = const {},
      broughtIdentities = const {};

  /// 用户主动查找时选定一份材料。
  const EvidenceScope.userMaterial(String id)
    : origin = EvidenceOrigin.user,
      kind = EvidenceScopeKind.material,
      goalId = null,
      questionId = null,
      materialId = id,
      pageNo = null,
      conversationId = null,
      attachedMaterialIds = const {},
      broughtIdentities = const {};

  /// 回答前检索：按当前题目、材料与标签限制候选。
  ///
  /// [broughtIdentities] 是用户从查找结果里点“加入本次回答”带入的来源标识，
  /// 例如 `attempt/<主键>`、`message/<主键>`、`material_page/<页主键>`。它只对
  /// 这一次回答有效，由调用方逐轮传入，不写进讨论或记录。
  const EvidenceScope.answer({
    this.goalId,
    this.questionId,
    this.materialId,
    this.pageNo,
    this.conversationId,
    this.broughtIdentities = const {},
    this.attachedMaterialIds = const {},
  }) : origin = EvidenceOrigin.answer,
       kind = EvidenceScopeKind.all;

  final EvidenceOrigin origin;
  final EvidenceScopeKind kind;
  final String? goalId;
  final String? materialId;

  /// 题目页求助限定本题及其作答和求助线程，材料仍按原范围检索。
  final String? questionId;

  /// 当前材料页码；跨次综合沿“这份材料页”找作答时使用。
  final int? pageNo;

  /// 当前讨论；回答前检索用它排除本条记录本身的相关消息。
  final String? conversationId;

  /// 本轮由用户从查找结果带入的来源标识，例如 `attempt/<主键>`；没有带入时为空。
  /// 它只对这一次回答有效，由调用方逐轮传入，不写进讨论或记录。
  final Set<String> broughtIdentities;

  /// 仅本次在讨论输入区附入的整份文件。单独选中的材料页不能授予整份文件的范围。
  final Set<String> attachedMaterialIds;

  bool get isUserSearch => origin == EvidenceOrigin.user;
  bool get isAnswerContext => origin == EvidenceOrigin.answer;
  bool get limitsToAll => kind == EvidenceScopeKind.all && isUserSearch;

  /// 题目求助只追溯本题。无标签讨论只追溯当前记录，均保留显式带入的来源。
  bool get restrictsToCurrentRecord =>
      isAnswerContext && (questionId != null || goalId == null);

  /// 界面上的一句话说明，避免用户以为回答会自动使用全部记录。
  String get label {
    if (isAnswerContext) return '本次回答范围';
    return switch (kind) {
      EvidenceScopeKind.all => '本机全部记录',
      EvidenceScopeKind.goal => '标签：$goalId',
      EvidenceScopeKind.material => '材料：$materialId',
    };
  }
}

/// 命中在业务记录里的位置；界面据此打开原记录。
class EvidenceLocation {
  const EvidenceLocation({
    this.conversationId,
    this.questionId,
    this.messageId,
    this.materialId,
    this.pageNo,
    this.attemptId,
    this.offset,
  });

  final String? conversationId;
  final String? questionId;
  final String? messageId;
  final String? materialId;
  final int? pageNo;
  final String? attemptId;

  /// 字面命中的起始位置（从 1 开始），用于在原记录里标出这一处。
  final int? offset;
}

/// 一道题和历次作答中的原文位置。作答、思路来自用户，反馈来自搭子。
enum QuestionField {
  title('题名'),
  stem('题干'),
  referenceSolution('参考解法'),
  answer('你的作答'),
  approach('你的思路'),
  feedback('搭子反馈');

  const QuestionField(this.label);
  final String label;
}

/// 一条可核对的检索命中。
///
/// [identity] 是来源标识：同一个业务记录无论由哪条检索路径命中，都得到同一个
/// 标识，合并时据此去重。[sourceVersion] 是命中时的记录版本，语义索引写回与
/// 回答引用前重新读取当前记录，版本不一致就不使用这条命中。
class EvidenceHit {
  const EvidenceHit({
    required this.kind,
    required this.identity,
    required this.title,
    required this.snippet,
    required this.matchedText,
    required this.literal,
    required this.score,
    required this.location,
    this.semantic = false,
    this.sourceVersion,
    this.createdAt,
    this.conversationTitle,
    this.messageRole,
    this.sourceRef,
    this.materialTitle,
    this.text = '',
    this.semanticBlocks,
    this.questionFields = const {},
    this.snippetField,
  });

  final EvidenceKind kind;
  final String identity;
  final String title;
  final String snippet;

  /// 逐字命中的原文；字面命中时它与 [snippet] 中的可核对部分一致。
  final String matchedText;
  final bool literal;

  /// 这条命中来自语义检索；关键词与原文命中为假。同一来源同时被两路命中时
  /// 合并保留关键词那条，界面据此只给语义独有的记录加标签。
  final bool semantic;

  /// 相关度分数；四类来源已由 `domain/rules/score_weights.dart` 换算成同一把
  /// 尺子，跨来源比较只看它。
  final Score score;
  final EvidenceLocation location;
  final String? sourceVersion;
  final DateTime? createdAt;
  final String? conversationTitle;

  /// 消息原文的说话人。其他来源或没有证据时留空。
  final MessageRole? messageRole;

  /// 仅在本机查找只匹配到材料原文件名时保留，不作为正文或回答引用。
  final String? sourceRef;

  bool get fileNameOnly =>
      kind == EvidenceKind.materialPage && sourceRef != null;

  /// 文件名只作打开材料的入口，同页同版本的正文命中优先保留。
  bool hasTextForFile(EvidenceHit file) =>
      file.fileNameOnly &&
      !fileNameOnly &&
      !semantic &&
      identity == file.identity &&
      sourceVersion != null &&
      sourceVersion == file.sourceVersion &&
      location.materialId == file.location.materialId &&
      location.pageNo == file.location.pageNo;

  /// 材料页命中所属材料的标题；其他来源为空。标题与页码的展示形式由 [title]
  /// 负责，这里保留原始标题，补搜结果与引用来源不必再从展示文案反解。
  final String? materialTitle;

  /// 命中的当前原文；界面显示摘要，排序与核对使用完整文本。
  final String text;

  /// 材料页解析器保留的页内语义块；摘要定位与实际切片使用同一份边界。
  final List<SemanticBlock>? semanticBlocks;

  /// 题目与作答的各段原文。索引正文可以拼接，展示摘录时不能把反馈算作作答。
  final Map<QuestionField, String> questionFields;

  /// 用户明确选中的题目或作答摘录只属于这一栏，避免同一句话被另一栏认领。
  final QuestionField? snippetField;

  bool get opensDiscussion =>
      location.conversationId != null &&
      (kind == EvidenceKind.message || kind == EvidenceKind.question);
  bool get opensLearning => kind == EvidenceKind.answer;

  EvidenceHit copyWith({
    String? title,
    bool? literal,
    bool? semantic,
    Score? score,
    String? snippet,
    QuestionField? snippetField,
    String? sourceVersion,
    EvidenceLocation? location,
  }) {
    return EvidenceHit(
      kind: kind,
      identity: identity,
      title: title ?? this.title,
      snippet: snippet ?? this.snippet,
      matchedText: matchedText,
      literal: literal ?? this.literal,
      semantic: semantic ?? this.semantic,
      score: score ?? this.score,
      location: location ?? this.location,
      sourceVersion: sourceVersion ?? this.sourceVersion,
      createdAt: createdAt,
      conversationTitle: conversationTitle,
      messageRole: messageRole,
      sourceRef: sourceRef,
      materialTitle: materialTitle,
      text: text,
      semanticBlocks: semanticBlocks,
      questionFields: questionFields,
      snippetField: snippetField ?? this.snippetField,
    );
  }
}

/// 本轮真正提供给模型的材料原文；引用核验只认这些来源与版本。
class CitationSource {
  const CitationSource({
    required this.materialId,
    required this.pageNo,
    required this.content,
    this.materialTitle,
    this.sourceVersion,
  });

  final String materialId;
  final int pageNo;
  final String content;
  final String? materialTitle;
  final String? sourceVersion;

  (String, int) get pageKey => (materialId, pageNo);
}

/// 一次检索的耗时：嵌入、查索引与完整检索分开记录，失败时也能看到停在哪一段。
class EvidenceTimings {
  const EvidenceTimings({
    this.embedMs = 0,
    this.indexMs = 0,
    this.totalMs = 0,
    this.verifiedOut = 0,
    this.candidates = 0,
  });

  final int embedMs;
  final int indexMs;
  final int totalMs;

  /// 因版本、删除或范围变化被排除的候选条数。
  final int verifiedOut;
  final int candidates;
}

/// 一次检索的结果；[dropped] 记录因范围、版本或记录已删除而被排除的条数。
class EvidenceBundle {
  const EvidenceBundle({
    required this.query,
    required this.scope,
    this.hits = const [],
    this.dropped = 0,
    this.indexFailed = false,
    this.timings,
  });

  final String query;
  final EvidenceScope scope;
  final List<EvidenceHit> hits;
  final int dropped;

  /// 语义检索不可用或超时；调用方继续使用字面与关键词结果。
  final bool indexFailed;

  /// 语义检索的耗时；没有调用语义检索时为空。
  final EvidenceTimings? timings;

  bool get isEmpty => hits.isEmpty;

  /// 按来源标识合并：同一个业务记录只保留一条，字面命中优先。
  static EvidenceBundle merge(
    String query,
    EvidenceScope scope,
    Iterable<EvidenceHit> candidates, {
    int? limit,
    int dropped = 0,
    bool indexFailed = false,
    EvidenceTimings? timings,
  }) {
    final merged = <String, EvidenceHit>{};
    for (final hit in candidates) {
      final current = merged[hit.identity];
      if (current == null || _better(hit, current)) merged[hit.identity] = hit;
    }
    final sorted = merged.values.toList(growable: false)..sort(_compare);
    final chosen = limit == null || sorted.length <= limit
        ? sorted
        : sorted.sublist(0, limit);
    return EvidenceBundle(
      query: query,
      scope: scope,
      hits: chosen,
      dropped: dropped + (sorted.length - chosen.length),
      indexFailed: indexFailed,
      timings: timings,
    );
  }

  static bool _better(EvidenceHit candidate, EvidenceHit current) {
    if (current.fileNameOnly) return candidate.hasTextForFile(current);
    if (candidate.fileNameOnly) return !current.hasTextForFile(candidate);
    if (candidate.literal != current.literal) return candidate.literal;
    // 同一来源同时被关键词和语义命中时保留关键词那条：它的片段里有用户
    // 输入的词，可以直接核对，语义分数只用来排序。
    if (candidate.semantic != current.semantic) return !candidate.semantic;
    return candidate.score.compareTo(current.score) > 0;
  }

  static int _compare(EvidenceHit left, EvidenceHit right) {
    if (left.literal != right.literal) return left.literal ? -1 : 1;
    final byScore = right.score.compareTo(left.score);
    if (byScore != 0) return byScore;
    final leftTime = left.createdAt?.millisecondsSinceEpoch ?? 0;
    final rightTime = right.createdAt?.millisecondsSinceEpoch ?? 0;
    return rightTime.compareTo(leftTime);
  }
}

/// 记录版本：内容与更新时间一起参与，内容改写或更正之后版本随之改变。
String evidenceSourceVersion(String content, Object? updatedAt) =>
    contentHash('$content\n${updatedAt ?? ''}'.codeUnits);
