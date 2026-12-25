/// PDF 页面提取文字的状态判定：区分无文字、文字较少/存疑与正常文字三种状态。
library;

/// 判定为“文字较少”的去空白字符数阈值（不含空白符的码点数）。
const int kPdfSparseTextThreshold = 40;

/// PDF 页面提取文字的三类状态。
enum PdfPageTextState {
  /// 完全没有提取到文字（空串或仅空白字符）。
  empty,

  /// 有文字，但数量较少、含异常字符或公式符号密集，可能识别不完整。
  sparse,

  /// 有正常数量的文字，且未检测到异常字符或密集未还原公式。
  normal,
}

/// [PdfPageTextState.sparse] 的具体原因。
enum PdfSparseReason {
  /// 有效文字数量低于 [kPdfSparseTextThreshold]。
  shortText,

  /// 检测到替换字符或空字符等异常字符。
  garbled,

  /// 公式符号密集且尚未以 LaTeX 表达，轻量提取可能丢失结构。
  formulaDense,
}

/// 单页 PDF 提取文字的判定结果。
class PdfPageTextAssessment {
  const PdfPageTextAssessment({
    required this.state,
    required this.charCount,
    this.sparseReason,
  });

  final PdfPageTextState state;

  /// 去除空白后的字符数（按 Unicode 码点计）。
  final int charCount;

  /// 仅在 [state] 为 [PdfPageTextState.sparse] 时非空。
  final PdfSparseReason? sparseReason;

  bool get isEmpty => state == PdfPageTextState.empty;
  bool get isSparse => state == PdfPageTextState.sparse;
  bool get isNormal => state == PdfPageTextState.normal;
}

final RegExp _whitespace = RegExp(r'\s+');
final RegExp _htmlTag = RegExp(r'<[^>]*>');
final RegExp _markdownImage = RegExp(r'!\[[^\]]*\]\([^)]*\)');
final RegExp _markdownLink = RegExp(r'\[([^\]]*)\]\([^)]*\)');
final RegExp _brokenChar = RegExp(r'[\uFFFD\x00]');
final RegExp _mathSymbol = RegExp(r'[∫∑∏√≈≠≤≥∞∂∇±×÷=]');
final RegExp _latexMarkup = RegExp(
  r'\$\$|\\\[|\\\(|\$(?=[^$\s])[^$\n]+(?<=[^$\s])\$|'
  r'\\(?:frac|int|sum|prod|sqrt|left|right|begin|lim|partial|nabla|infty)\b',
);

/// 根据一页已保存的文本判定其属于无文字、文字较少/存疑还是正常文字。
///
/// 先判空，再判乱码、文字过少与公式密集。统计字数时排除 HTML 标签、Markdown
/// 图片语法和链接地址，避免仅有 `<img>` 标签的 OCR 页被误判为正常文字。已经含
/// LaTeX 标记的页面说明经历过公式排版还原，不再因为多个等号被误报为“公式较密”。
PdfPageTextAssessment assessPdfPageText(String content) {
  final trimmed = content.trim();
  if (trimmed.isEmpty) {
    return const PdfPageTextAssessment(
      state: PdfPageTextState.empty,
      charCount: 0,
    );
  }
  final readable = trimmed
      .replaceAll(_markdownImage, '')
      .replaceAllMapped(_markdownLink, (match) => match.group(1) ?? '')
      .replaceAll(_htmlTag, '');
  final charCount = readable.replaceAll(_whitespace, '').runes.length;
  final broken = _brokenChar.allMatches(trimmed).length;
  if (broken > 0 && broken * 50 >= trimmed.length) {
    return PdfPageTextAssessment(
      state: PdfPageTextState.sparse,
      charCount: charCount,
      sparseReason: PdfSparseReason.garbled,
    );
  }
  if (charCount < kPdfSparseTextThreshold) {
    return PdfPageTextAssessment(
      state: PdfPageTextState.sparse,
      charCount: charCount,
      sparseReason: PdfSparseReason.shortText,
    );
  }
  if (!_latexMarkup.hasMatch(trimmed) &&
      _mathSymbol.allMatches(trimmed).take(5).length >= 5) {
    return PdfPageTextAssessment(
      state: PdfPageTextState.sparse,
      charCount: charCount,
      sparseReason: PdfSparseReason.formulaDense,
    );
  }
  return PdfPageTextAssessment(
    state: PdfPageTextState.normal,
    charCount: charCount,
  );
}
