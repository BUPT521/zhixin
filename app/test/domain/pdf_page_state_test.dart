import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/rules/pdf_page_state.dart';

void main() {
  test('空串与仅空白字符判定为无文字', () {
    for (final input in ['', ' ', '\n\t\r  ']) {
      final result = assessPdfPageText(input);
      expect(result.state, PdfPageTextState.empty);
      expect(result.isEmpty, isTrue);
      expect(result.charCount, 0);
      expect(result.sparseReason, isNull);
    }
  });

  test('少量文字与阈值边界分开判定', () {
    final short = assessPdfPageText('图 1-2 函数示意图');
    expect(short.state, PdfPageTextState.sparse);
    expect(short.sparseReason, PdfSparseReason.shortText);
    expect(short.charCount, 9);

    final below = assessPdfPageText('字' * (kPdfSparseTextThreshold - 1));
    expect(below.state, PdfPageTextState.sparse);
    expect(below.sparseReason, PdfSparseReason.shortText);

    final exact = assessPdfPageText('字' * kPdfSparseTextThreshold);
    expect(exact.state, PdfPageTextState.normal);
    expect(exact.isNormal, isTrue);
    expect(exact.sparseReason, isNull);
  });

  test('乱码字符优先判定为异常字符', () {
    final replacement = assessPdfPageText('ab\uFFFDcd');
    expect(replacement.state, PdfPageTextState.sparse);
    expect(replacement.sparseReason, PdfSparseReason.garbled);

    final nul = assessPdfPageText('${'正' * 20}\x00');
    expect(nul.state, PdfPageTextState.sparse);
    expect(nul.sparseReason, PdfSparseReason.garbled);
  });

  test('未含 LaTeX 的公式密集页判定为公式较密，已含 LaTeX 时按正常文字处理', () {
    final rawMath = assessPdfPageText(
      '这一段是从课程讲义中直接提取出来的原始公式文本，包含多个未还原符号：∫ f(x) dx = ∑ a_n ≈ √x + ∏ b_k。',
    );
    expect(rawMath.state, PdfPageTextState.sparse);
    expect(rawMath.sparseReason, PdfSparseReason.formulaDense);

    final parsedLatex = assessPdfPageText(
      '精细解析后的导数说明正文足够长，并且包含多个等式：'
      r'$$f(x) = x^2 + 1$$、$$g(x) = 2x$$、$$h(x) = x^3$$、$$p(x) = 3x^2$$、$$q(x) = 6x$$。',
    );
    expect(parsedLatex.state, PdfPageTextState.normal);
    expect(parsedLatex.sparseReason, isNull);
  });

  test('只含 HTML 或 Markdown 图片语法的页面不计作正常文字', () {
    final ocrImageOnly = assessPdfPageText(
      '<div align="center"><img src="imgs/img_in_image_box_123_456.jpg" width="60%" /></div>',
    );
    expect(ocrImageOnly.state, PdfPageTextState.sparse);
    expect(ocrImageOnly.sparseReason, PdfSparseReason.shortText);
    expect(ocrImageOnly.charCount, 0);

    final mdImageOnly = assessPdfPageText(
      '![示意图](imgs/very_long_diagram_filename_example.png)',
    );
    expect(mdImageOnly.state, PdfPageTextState.sparse);
    expect(mdImageOnly.sparseReason, PdfSparseReason.shortText);
    expect(mdImageOnly.charCount, 0);
  });
}
