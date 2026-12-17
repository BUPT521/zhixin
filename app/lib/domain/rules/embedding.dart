import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../models/evidence_id.dart';

/// 文本处理版本：切块方式、规范化方式或索引字段改变时递增，旧索引据此失效。
const String semanticTextVersion = 'zhixin-text-v2';

/// 一次嵌入使用的模型；模型标识、维度与文本处理版本共同决定索引是否可复用。
class EmbeddingModelSpec {
  const EmbeddingModelSpec({
    required this.id,
    required this.dim,
    this.textVersion = semanticTextVersion,
    this.provider = 'server',
  });

  final String id;
  final int dim;
  final String textVersion;
  final String provider;

  /// 索引复用的依据。知新服务的模型名由后台决定，已保存的索引按这个带前缀的
  /// 写法区分来源。
  String get indexKey => provider == 'server'
      ? 'server:$id|$dim|$textVersion'
      : '$id|$dim|$textVersion';

  Map<String, Object?> toJson() => {
    'id': id,
    'dim': dim,
    'text_version': textVersion,
    'provider': provider,
  };

  static EmbeddingModelSpec? fromJson(Object? value) {
    if (value is! Map) return null;
    final id = value['id'];
    final dim = value['dim'];
    if (id is! String || dim is! int || dim <= 0) return null;
    return EmbeddingModelSpec(
      id: id,
      dim: dim,
      textVersion: (value['text_version'] as String?) ?? semanticTextVersion,
      provider: (value['provider'] as String?) ?? 'server',
    );
  }
}

/// 没有配置嵌入模型时使用的索引标识：只建全文索引，不写向量。
///
/// 维度固定为 1 只为了让索引目录、状态文件与配置了模型的索引共用同一套打开
/// 流程；这个 spec 从不参与嵌入调用。
const EmbeddingModelSpec textOnlyModelSpec = EmbeddingModelSpec(
  id: 'text-only',
  dim: 1,
  provider: 'local',
);

/// 允许写入向量的来源类型：只有材料页、题干与参考解法。
///
/// 讨论消息与已提交作答仍会写入同一个混合 collection 并参与全文检索，但不生成
/// 向量；这样普通讨论不会持续消耗远程嵌入额度，历史遗留的多余向量由刷新去掉。
const Set<String> semanticVectorSourceKinds = {'material_page', 'question'};

/// 这条来源是否允许写入向量。
bool isSemanticVectorSource(SemanticLocator locator) =>
    semanticVectorSourceKinds.contains(locator.kind);

/// 切块参数：一块最多 [semanticChunkMaxChars] 个字符，相邻两块重叠
/// [semanticChunkOverlap] 个字符。
const int semanticChunkMaxChars = 320;
const int semanticChunkOverlap = 40;

/// 切块优先切在这些字符之后：段落、换行、句号、分号、感叹号与问号。
const String _chunkBoundaryChars = '\n。；！？;!?';

/// 第 [chunk] 块在原文里的起始位置；块号超出范围时返回 0。
///
/// 切块会按段落与句号找切点，块起点不再是一个固定步长，所以这里按同一套规则
/// 把原文重切一遍再取。摘要只在没有字面命中时才需要这个位置，几 KB 正文重切
/// 一次的代价可以忽略；按固定步长估出来的位置在边界切块之后会越漂越远。
int semanticChunkStartOf(String text, int chunk) {
  if (chunk <= 0) return 0;
  final chunks = semanticChunks(text);
  if (chunk >= chunks.length) return 0;
  return chunks[chunk].start;
}

/// 把一段原文切成带重叠的块；短文本只有一块。
///
/// 切点优先落在段落、换行、句号、分号与问号之后：整句话被切断时，嵌入看到的是
/// 半句，命中之后摘要也只能给出半句。切点只在块的后半段找，块长因此不会明显
/// 小于 [maxChars]；找不到边界时退回按 [maxChars] 硬切，块不会无限变长。
///
/// 跨块重叠避免一句话正好落在边界时两边都取不到；块序号、块起点与原文一起构成
/// 向量条目的位置，合并时按来源标识去重。换切块方式不需要抬升文本处理版本：
/// 已经写进索引的旧块仍然可检索，块数变了的来源在下一次刷新时按新规则重写，
/// 块数没变的沿用旧块，两种边界可以共存。
List<({int index, int start, String text})> semanticChunks(
  String text, {
  int maxChars = semanticChunkMaxChars,
  int overlap = semanticChunkOverlap,
}) {
  final normalized = text.replaceAll('\r\n', '\n').trim();
  if (normalized.isEmpty) return const [];
  if (normalized.length <= maxChars) {
    return [(index: 0, start: 0, text: normalized)];
  }
  final chunks = <({int index, int start, String text})>[];
  var start = 0;
  while (start < normalized.length) {
    var end = math.min(start + maxChars, normalized.length);
    if (end < normalized.length) {
      // 只在后半段找切点：切得太早会让这一块明显短于 maxChars，碎片变多。
      final floor = start + (maxChars ~/ 2);
      for (var at = end; at > floor; at--) {
        if (_chunkBoundaryChars.contains(normalized[at - 1])) {
          end = at;
          break;
        }
      }
    }
    chunks.add((
      index: chunks.length,
      start: start,
      text: normalized.substring(start, end),
    ));
    if (end >= normalized.length) break;
    start = math.max(start + 1, end - overlap);
  }
  return chunks;
}

/// 单位化向量，避免检索结果受长度影响。
List<double> normalizeVector(List<double> values) {
  var sum = 0.0;
  for (final value in values) {
    sum += value * value;
  }
  if (sum == 0) return List<double>.filled(values.length, 0);
  final scale = 1 / math.sqrt(sum);
  return [for (final value in values) value * scale];
}

/// 单位化向量并一次写成 [Float32List]。
///
/// 与 [normalizeVector] 的结果相同，但直接从入参算到目标类型的缓冲区，不再先
/// 造一份 64 位的 `List<double>` 再逐元素转换；向量写入与查询都走这里。
Float32List normalizeVectorF32(List<double> values) {
  var sum = 0.0;
  for (final value in values) {
    sum += value * value;
  }
  final result = Float32List(values.length);
  if (sum == 0) return result;
  final scale = 1 / math.sqrt(sum);
  for (var index = 0; index < values.length; index++) {
    result[index] = values[index] * scale;
  }
  return result;
}

/// 余弦距离越小越相似，取值 0 到 2；zvec 的 Flat 余弦距离与此口径相同。
double cosineDistance(List<double> left, List<double> right) {
  final length = math.min(left.length, right.length);
  var dot = 0.0;
  var leftNorm = 0.0;
  var rightNorm = 0.0;
  for (var index = 0; index < length; index++) {
    dot += left[index] * right[index];
    leftNorm += left[index] * left[index];
    rightNorm += right[index] * right[index];
  }
  if (leftNorm == 0 || rightNorm == 0) return 1;
  return 1 - dot / math.sqrt(leftNorm * rightNorm);
}

/// 由来源键还原检索命中的定位。
///
/// 标识自带种类、主记录编号与页码，材料与讨论编号在核对命中时按当前业务记录
/// 重新填，所以索引不必再为每条片段存一份定位 JSON：读取时少一次解串，写入时
/// 也少一份体积。记忆索引与检索索引共用文本 collection 的读取路径，它的来源键
/// 不是证据标识，单独按前缀还原；认不出的标识返回空，用到定位的一路自己跳过。
SemanticLocator? locatorForSourceKey(String sourceKey) {
  if (sourceKey.startsWith('memory:')) {
    return SemanticLocator(kind: 'memory', sourceKey: sourceKey);
  }
  final id = EvidenceId.tryParse(sourceKey);
  if (id == null) return null;
  final primary = id.primaryId;
  if (primary == null) return null;
  return switch (id.kind) {
    'material_page' => SemanticLocator(
      kind: 'material_page',
      sourceKey: sourceKey,
      materialId: primary,
      pageNo: id.pageNo,
    ),
    'message' => SemanticLocator(
      kind: 'message',
      sourceKey: sourceKey,
      messageId: primary,
    ),
    'attempt' => SemanticLocator(
      kind: 'answer',
      sourceKey: sourceKey,
      attemptId: primary,
    ),
    'question' => SemanticLocator(
      kind: 'question',
      sourceKey: sourceKey,
      questionId: primary,
    ),
    _ => null,
  };
}

/// 向量条目的定位信息；来源标识、所属记录与片段位置都保存在这里。
class SemanticLocator {
  const SemanticLocator({
    required this.kind,
    required this.sourceKey,
    this.conversationId,
    this.questionId,
    this.messageId,
    this.materialId,
    this.pageNo,
    this.attemptId,
  });

  final String kind;
  final String sourceKey;
  final String? conversationId;
  final String? questionId;
  final String? messageId;
  final String? materialId;
  final int? pageNo;
  final String? attemptId;

  Map<String, Object?> toJson() => {
    'kind': kind,
    'source_key': sourceKey,
    'conversation_id': conversationId,
    'question_id': questionId,
    'message_id': messageId,
    'material_id': materialId,
    'page_no': pageNo,
    'attempt_id': attemptId,
  };

  static SemanticLocator? fromJson(String raw) {
    try {
      final value = jsonDecode(raw);
      if (value is! Map) return null;
      final kind = value['kind'];
      final sourceKey = value['source_key'];
      if (kind is! String || sourceKey is! String) return null;
      return SemanticLocator(
        kind: kind,
        sourceKey: sourceKey,
        conversationId: value['conversation_id'] as String?,
        questionId: value['question_id'] as String?,
        messageId: value['message_id'] as String?,
        materialId: value['material_id'] as String?,
        pageNo: value['page_no'] as int?,
        attemptId: value['attempt_id'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}
