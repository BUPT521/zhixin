import '../rules/uuid_v5.dart';

/// 证据来源标识的唯一写法：同一业务记录在任何检索路径上得到同一个字符串。
///
/// 关键词、语义与跨次检索都按这个标识合并；散在各处的拼接集中到这里，格式改动
/// 只需要改一处。写法与 01 §1“对象引用”一致：`<表名>/<id>`，表名与
/// `link.target_table` 相同；材料页用页主键（由材料编号与页码推出的 UUIDv5，
/// 见 [materialPageId]），其余记录用业务表主键（UUIDv7 文本，ADR-0018），因此
/// 标识形如 `attempt/<uuid>`、`material_page/<uuid>`。
///
/// 升级前的坐标写法 `material_page:<材料 id>:<页码>` 不再解析：本机库在 schema
/// 43 投影时已按材料编号与页码重算页主键并改写消息 JSON 里的引用，语义索引随
/// 文本处理版本升代整份重建，没有需要继续读旧串的发布路径。
class EvidenceId {
  const EvidenceId(this.value);

  /// 材料页：页主键由材料编号与页码推出，调用方不必自己拼。
  factory EvidenceId.materialPage(String materialId, int pageNo) =>
      EvidenceId.page(materialPageId(materialId, pageNo));

  /// 已经拿到页主键时直接构造，不再重算 UUIDv5。
  factory EvidenceId.page(String pageId) => EvidenceId('material_page/$pageId');

  factory EvidenceId.message(String messageId) =>
      EvidenceId('message/$messageId');

  factory EvidenceId.attempt(String attemptId) =>
      EvidenceId('attempt/$attemptId');

  factory EvidenceId.question(String questionId) =>
      EvidenceId('question/$questionId');

  factory EvidenceId.conversation(String conversationId) =>
      EvidenceId('conversation/$conversationId');

  /// 解析标识；格式不是 `<表名>/<id>`、表名不认识或编号为空时返回空。
  static EvidenceId? tryParse(String value) {
    final text = value.trim();
    final slash = text.indexOf('/');
    if (slash <= 0 || slash != text.lastIndexOf('/')) return null;
    if (slash == text.length - 1) return null;
    if (!kinds.contains(text.substring(0, slash))) return null;
    return EvidenceId(text);
  }

  /// 证据标识允许的表名；记忆的来源键 `memory:<id>` 不走这里。
  static const Set<String> kinds = {
    'material_page',
    'message',
    'question',
    'attempt',
    'conversation',
  };

  /// 类型前缀：material_page、message、attempt、question 或 conversation。
  String get kind => value.substring(0, value.indexOf('/'));

  /// 斜杠后的编号：材料页是页主键，其余是记录主键。
  String? get primaryId {
    final slash = value.indexOf('/');
    if (slash < 0 || slash == value.length - 1) return null;
    return value.substring(slash + 1);
  }

  /// 材料页的页主键；其他类型为空。
  String? get pageId => kind == 'material_page' ? primaryId : null;

  final String value;

  @override
  bool operator ==(Object other) => other is EvidenceId && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => value;
}
