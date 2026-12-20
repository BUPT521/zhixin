import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/vector/embedding_codec.dart';

/// 片段文本的哈希：索引按它归并同一次刷新里的相同片段。
void main() {
  group('文本哈希', () {
    test('按 UTF-8 字节计算 SHA-256，输出小写十六进制', () {
      expect(
        embeddingTextHash(''),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        embeddingTextHash('abc'),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      // 中文按 UTF-8 编码，字节数多于字符数；同一次刷新里的相同片段靠它归并。
      expect(
        embeddingTextHash('熵是系统混乱程度的度量。'),
        'a4f893c8878e125c7e5399fbb7cc9518ba09dabb71942718556f121737546e8c',
      );
      expect(
        embeddingTextHash('矩阵 A 的第 b 列记作 a_b。'),
        '3ffc1b8553f049577b0f7127e4115e3412edef66a0257e7f74b995dbd1110a96',
      );
    });

    test('保留空白与原样字节，不做规范化', () {
      expect(
        embeddingTextHash('熵是系统混乱程度的度量。 '),
        isNot(embeddingTextHash('熵是系统混乱程度的度量。')),
      );
    });
  });
}
