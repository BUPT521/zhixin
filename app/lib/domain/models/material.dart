/// 材料、页码与引用（01 `material`、`material_page`）。
library;

import '../rules/coded_enum.dart';
import '../rules/embedding.dart';
import '../rules/search_terms.dart';
import '../rules/text.dart';
import 'json_extras.dart';
import 'study.dart' show Tag, orderedTags;

typedef MaterialPageDraft = ({
  int pageNo,
  String content,
  String? label,
  String? imageHash,
  List<SemanticBlock>? semanticBlocks,
});

/// 材料来源类型（01 `material.source_kind`）。
enum MaterialSourceKind implements CodedEnum {
  pdf('pdf', 'PDF 文档'),
  docx('docx', 'Word 文档'),
  pptx('pptx', 'PPT 演示文稿'),
  markdown('markdown', 'Markdown'),
  text('text', '纯文本'),
  image('image', '图片'),
  manual('note', '笔记'),
  unknown('', '种类未知');

  const MaterialSourceKind(this.value, this.label);

  @override
  final String value;

  @override
  final String label;

  /// 读取来源类型；42 写下的 `manual` 按 `note` 处理（清单 B17）。
  ///
  /// 写端只用 [value]（`note`），枚举名与取值都保持不变；旧值只在读取端兜底，
  /// 升级时由 42→43 投影一并改写。
  static MaterialSourceKind fromValue(String? value) {
    if (value == 'manual') return manual;
    return codedValueOr(MaterialSourceKind.values, value, unknown: unknown);
  }
}

/// 材料解析状态（01 `material.parse_status`）。
enum MaterialParseStatus implements CodedEnum {
  pending('pending', '解析中'),
  ready('ready', '已就绪'),
  failed('failed', '解析失败'),
  unknown('', '状态未知');

  const MaterialParseStatus(this.value, this.label);

  @override
  final String value;

  @override
  final String label;

  static MaterialParseStatus fromValue(String? value) =>
      codedValueOr(MaterialParseStatus.values, value, unknown: unknown);
}

/// 统一位置展示名称：全部按“第 N 页 / 第 M–N 页”表达（ADR-0121 决定第 4 条）。
String materialPosition(int? from, {int? to}) {
  final first = from ?? to;
  if (first == null) return '';
  final position = to == null || to == first ? '$first' : '$first–$to';
  return '第 $position 页';
}

/// 一份按页或按节组织的学习材料（01 `material`）。
class Material {
  const Material({
    required this.id,
    this.goalId,
    required this.title,
    this.tags = const [],
    this.sourceKind = MaterialSourceKind.text,
    this.sourceFileName,
    this.sourceFileHash,
    this.lastReadPage = 1,
    this.totalPages = 0,
    this.outlineJson,
    this.parseStatus = MaterialParseStatus.ready,
    this.pageCount = 0,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
  });

  final String id;

  /// 材料的常用标签主键；标签列表见 [tags]。
  final String? goalId;
  final String title;

  /// 材料上的全部标签（01 `link.kind = tag`，清单 B5）。
  final List<Tag> tags;
  final MaterialSourceKind sourceKind;
  final String? sourceFileName;
  final String? sourceFileHash;
  final int lastReadPage;
  final int totalPages;
  final String? outlineJson;
  final MaterialParseStatus parseStatus;
  final int pageCount;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  bool get deleted => deletedAt != null;
  String get kindLabel => sourceKind.label;
  String get label => title;
  int get effectiveTotalPages => totalPages > 0 ? totalPages : pageCount;

  /// 全部标签的显示名，按关联建立时间从新到旧。
  List<String> get tagNames => [for (final tag in orderedTags(tags)) tag.title];

  String position(int? from, {int? to}) => materialPosition(from, to: to);

  Material copyWith({List<Tag>? tags, String? goalId}) => Material(
    id: id,
    goalId: goalId ?? this.goalId,
    title: title,
    tags: tags ?? this.tags,
    sourceKind: sourceKind,
    sourceFileName: sourceFileName,
    sourceFileHash: sourceFileHash,
    lastReadPage: lastReadPage,
    totalPages: totalPages,
    outlineJson: outlineJson,
    parseStatus: parseStatus,
    pageCount: pageCount,
    createdAt: createdAt,
    updatedAt: updatedAt,
    deletedAt: deletedAt,
  );
}

/// 添加一页时页码已被占用；已有原文不覆盖，改动走更正入口。
class PageNumberTaken implements Exception {
  const PageNumberTaken(this.pageNo);

  final int pageNo;

  @override
  String toString() => '第 $pageNo 页已有原文';
}

/// 材料的一页；页码从 1 开始，作为引用位置（01 `material_page`）。
class MaterialPage {
  const MaterialPage({
    required this.id,
    required this.materialId,
    required this.pageNo,
    required this.content,
    this.label = '',
    this.imageHash,
    this.imageHashes = const [],
    this.semanticBlocks,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
  });

  final String id;
  final String materialId;
  final int pageNo;
  final String label;
  final String content;
  final String? imageHash;
  final List<String> imageHashes;

  /// 解析器保留的页内语义块；普通文本、手工更正与精细解析的页为空。
  final List<SemanticBlock>? semanticBlocks;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  (String, int) get pageKey => (materialId, pageNo);

  String get preview {
    final text = content.replaceAll(RegExp(r'\s+'), ' ').trim();
    return truncateCodePoints(text, 60);
  }
}

/// 检索到的一页材料，带材料标题，供回答引用与补齐内容。
class MaterialHit {
  const MaterialHit({
    required this.materialId,
    required this.materialTitle,
    required this.pageNo,
    required this.content,
    this.label = '',
    this.snippetText,
  });

  final String materialId;
  final String materialTitle;
  final int pageNo;
  final String label;
  final String content;
  final String? snippetText;

  String get position => materialPosition(pageNo);

  (String, int) get pageKey => (materialId, pageNo);

  String get snippet =>
      snippetText ?? searchSnippet(content, const <String>[], limit: 80);
}

/// 一条引用；`verified` 表示 [quote] 能在对应页正文里逐字核对通过。
class Citation {
  const Citation({
    this.extras = const {},
    required this.materialId,
    required this.pageNo,
    required this.quote,
    required this.verified,
    this.materialTitle,
  });

  final Map<String, Object?> extras;
  factory Citation.fromJson(
    Object? value, {
    Map<String, String> materialTitles = const {},
  }) {
    if (value is! Map) {
      return const Citation(
        materialId: '',
        pageNo: 0,
        quote: '',
        verified: false,
      );
    }
    final materialId = value['material_id'];
    final pageNo = value['page_no'];
    final quote = value['quote'];
    return Citation(
      extras: jsonExtras(value, const {
        'material_id',
        'page_no',
        'quote',
        'verified',
        'material_title',
      }),
      materialId: materialId is String ? materialId : '',
      pageNo: pageNo is int ? pageNo : 0,
      quote: quote is String ? quote.trim() : '',
      verified: value['verified'] == true,
      materialTitle:
          (value['material_title'] as String?) ??
          (materialId is String ? materialTitles[materialId] : null),
    );
  }

  final String materialId;
  final int pageNo;
  final String quote;
  final bool verified;
  final String? materialTitle;

  Map<String, Object?> toJson() => {
    ...extras,
    'material_id': materialId,
    'page_no': pageNo,
    'quote': quote,
    'verified': verified,
    if (materialTitle != null) 'material_title': materialTitle,
  };

  String get place {
    final title = materialTitle == null ? '材料' : '《${materialTitle!}》';
    return '$title ${materialPosition(pageNo)}';
  }
}
