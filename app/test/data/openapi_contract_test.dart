// 本测试只校验客户端 `ServerClient` 使用的路径键在服务端 OpenAPI 契约中存在，
// 不校验请求体、查询参数、状态码或响应字段；字段级校验不在这里引入 OpenAPI
// 生成器，契约一致性由服务端 `oapi-codegen` 与契约用例共同约束，若要引入客户端
// 代码生成器需另开 ADR（见 `docs/archive/2026/分层整改清单与提示词.md` 批次 E）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 规整路径模板：去掉查询参数，并把所有参数占位符统一成 `{}`，只比较段数与位置。
String _normalizePath(String path) {
  final withoutQuery = path.split('?').first;
  return withoutQuery
      .replaceAllMapped(RegExp(r'\$\{[^}]+\}'), (_) => '{}')
      .replaceAllMapped(RegExp(r'\$[A-Za-z_][A-Za-z0-9_]*'), (_) => '{}')
      .replaceAllMapped(RegExp(r'\{[^}]*\}'), (_) => '{}');
}

/// 从 `openapi.yaml` 取出 `paths:` 下两个空格缩进的路径键。
Set<String> _readOpenApiPaths(File spec) {
  final lines = spec.readAsLinesSync();
  final paths = <String>{};
  final pattern = RegExp(r'^  (/[^:\s]+):\s*$');
  for (final line in lines) {
    final match = pattern.firstMatch(line);
    if (match != null) {
      paths.add(_normalizePath(match.group(1)!));
    }
  }
  return paths;
}

/// 从 `server_client.dart` 提取 `/v1/...` 与 `/readyz` 字符串字面量及其行号。
List<({int line, String raw, String normalized})> _readClientPaths(
  File client,
) {
  final lines = client.readAsLinesSync();
  final constPaths = <String, String>{};
  final constPattern = RegExp(
    r"static const (_[A-Za-z0-9_]+)\s*=\s*'(/v1/[^']+|/readyz)'",
  );
  for (final line in lines) {
    final match = constPattern.firstMatch(line);
    if (match != null) {
      constPaths[match.group(1)!] = match.group(2)!;
    }
  }

  final found = <({int line, String raw, String normalized})>[];
  final literalPattern = RegExp(r"'([^']+)'");
  for (var i = 0; i < lines.length; i++) {
    final lineText = lines[i];
    for (final match in literalPattern.allMatches(lineText)) {
      var literal = match.group(1)!;
      if (literal.startsWith(r'$')) {
        for (final entry in constPaths.entries) {
          if (literal == '\$${entry.key}' ||
              literal.startsWith('\$${entry.key}/')) {
            literal = literal.replaceFirst('\$${entry.key}', entry.value);
            break;
          }
        }
      }
      if (!literal.startsWith('/v1/') && literal != '/readyz') continue;
      found.add((
        line: i + 1,
        raw: literal,
        normalized: _normalizePath(literal),
      ));
    }
  }
  return found;
}

void main() {
  test('ServerClient 用到的所有路径都在 openapi.yaml 中定义', () {
    final spec = File('../server/api/openapi.yaml');
    expect(
      spec.existsSync(),
      isTrue,
      reason: '找不到 ../server/api/openapi.yaml，CI 需要检出整个仓库',
    );
    final client = File('lib/data/cloud/server_client.dart');
    expect(client.existsSync(), isTrue, reason: '找不到 ServerClient 源文件');

    final specPaths = _readOpenApiPaths(spec);
    expect(specPaths, isNotEmpty, reason: '未能从 openapi.yaml 解析出任何路径');

    final clientPaths = _readClientPaths(client);
    expect(clientPaths, isNotEmpty, reason: '未能从 server_client.dart 提取到任何接口路径');

    for (final item in clientPaths) {
      expect(
        specPaths.contains(item.normalized),
        isTrue,
        reason:
            'server_client.dart 第 ${item.line} 行的路径 ${item.raw} '
            '（规整为 ${item.normalized}）在 server/api/openapi.yaml 中不存在',
      );
    }
  });
}
