import 'chat_message.dart';
import 'conversation.dart';
import 'evidence.dart';
import 'score.dart';

/// 一条记录出现在查找结果里的原因；同一记录命中多路时按原样、关键词、语义的
/// 顺序取第一个，界面只区分有没有原样命中与是否只来自语义。
enum SearchReason { literal, keyword, semantic }

/// 一页里的一条记录：讨论、题目与作答按学习记录汇总，材料页按页各占一条。
///
/// [localRank] 是本地列表中的名次，[semanticRank] 是语义候选中的名次，两者都
/// 从 1 开始；缺少某一路时该路名次为空。融合分数按名次倒数相加，两路都命中
/// 的记录自然高于只被一路命中的记录。
class SearchEntry {
  const SearchEntry({
    required this.key,
    required this.hits,
    this.titleMatch,
    this.localRank,
    this.semanticRank,
  });

  /// `conversation/<主键>` 或 `material_page/<页主键>`；同一条学习记录只占一个键。
  final String key;
  final List<EvidenceHit> hits;

  /// 只命中讨论标题时没有可带入回答的消息，打开时从整条讨论开始。
  final ConversationRecord? titleMatch;
  final int? localRank;
  final int? semanticRank;

  bool get hasLiteral => titleMatch != null || hits.any((hit) => hit.literal);

  /// 两位说话人的摘录分别在首尾。中间可保留同一人再次逐字命中的位置供翻阅。
  EvidenceHit? get otherSpeaker {
    if (hits.length < 2 ||
        hits.any(
          (h) => h.kind != EvidenceKind.message || h.snippet.trim().isEmpty,
        )) {
      return null;
    }
    return differentSpeakers(hits.first, hits.last) ? hits.last : null;
  }

  static bool differentSpeakers(EvidenceHit first, EvidenceHit second) =>
      switch ((first.messageRole, second.messageRole)) {
        (MessageRole.user, MessageRole.assistant) ||
        (MessageRole.assistant, MessageRole.user) => true,
        _ => false,
      };

  SearchReason get reason {
    if (hasLiteral) return SearchReason.literal;
    if (hits.any((hit) => !hit.semantic)) return SearchReason.keyword;
    return SearchReason.semantic;
  }

  /// 只有语义一路找到这条记录；界面据此加“按意思”标签。
  bool get semanticOnly => reason == SearchReason.semantic;

  /// 融合分数：两路名次的倒数相加，仍是 0–1 的 [Score]，排序用
  /// [Score.compareTo] 比较。
  Score get fusionScore =>
      Score.clamp(_rrf(localRank).value + _rrf(semanticRank).value);

  SearchEntry withLocalRank(int rank) => SearchEntry(
    key: key,
    hits: hits,
    titleMatch: titleMatch,
    localRank: rank,
    semanticRank: semanticRank,
  );

  SearchEntry withSemanticRank(int rank) => SearchEntry(
    key: key,
    hits: hits,
    titleMatch: titleMatch,
    localRank: localRank,
    semanticRank: rank,
  );

  /// RRF 的平滑常数；名次越靠前分越高，两路都命中的记录自然高于只被一路
  /// 命中的记录。
  static const int _rrfSmoothing = 60;

  static Score _rrf(int? rank) =>
      rank == null ? Score.zero : Score.clamp(1 / (_rrfSmoothing + rank));
}
