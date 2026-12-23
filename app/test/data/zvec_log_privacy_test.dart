import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/vector/vector_store_isolate.dart';
import 'package:zhixin/domain/rules/embedding.dart';

/// 引擎日志只在进程首次初始化时配置，因此本项单独放在一个测试文件中。
void main() {
  final library = Platform.environment['ZVEC_LIBRARY_PATH'];
  test(
    '混合索引先写正文时，缺少向量的警告不会将正文写进引擎日志',
    () async {
      final root = Directory.systemTemp.createTempSync('zhixin-log-test-');
      addTearDown(() {
        try {
          root.deleteSync(recursive: true);
        } on FileSystemException {
          // Windows 上引擎可能持有日志句柄直到进程退出。
        }
      });
      final logs = Directory('${root.path}/logs')..createSync();
      final store = await IsolateVectorStore.open(
        path: '${root.path}/index',
        spec: const EmbeddingModelSpec(
          id: 'log-test',
          dim: 4,
          provider: 'test',
        ),
        logDirectory: logs.path,
      );
      const marker = 'LearningTextMustStayOutOfLogs';
      const time = '2026-12-24 01:35:00';
      try {
        await store.replaceSource(
          locator: const SemanticLocator(
            kind: 'message',
            sourceKey: 'message/msg-1',
            conversationId: 'conv-1',
            messageId: 'msg-1',
          ),
          sourceVersion: 'v1',
          chunks: const [marker],
          createdAt: time,
        );
        await store.finishRefresh(
          builtAt: time,
          sourceCount: 1,
          writtenEntries: 1,
        );
        expect(await store.entryCount(), 1);
      } finally {
        await store.close();
      }
      for (final file in logs.listSync().whereType<File>()) {
        expect(latin1.decode(file.readAsBytesSync()), isNot(contains(marker)));
      }
    },
    skip: library == null || !File(library).existsSync()
        ? '缺少本机 zvec 动态库'
        : null,
  );
}
