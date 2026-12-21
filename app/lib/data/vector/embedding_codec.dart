import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 片段文本的哈希：UTF-8 字节的 SHA-256，小写十六进制。
///
/// 索引里以它归并同一次刷新中的相同片段，也随向量一起写进集合。切片时的规范化
/// 只在客户端做一次，哈希按切片之后的正文计算，不再额外处理（ADR-0030 决定
/// 第 2 条）。
String embeddingTextHash(String text) =>
    sha256.convert(utf8.encode(text)).toString();
