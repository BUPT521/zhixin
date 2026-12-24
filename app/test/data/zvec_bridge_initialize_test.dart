import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/vector/zvec_bridge.dart';

/// 原生引擎首次初始化后会保留进程状态，低内存上限必须在独立测试进程里验证。
void main() {
  final path = Platform.environment['ZVEC_LIBRARY_PATH'];
  final reason = path == null || path.isEmpty || !File(path).existsSync()
      ? '未配置可用的 ZVEC_LIBRARY_PATH，跳过原生引擎初始化用例'
      : null;
  test('内存上限低于引擎要求时初始化失败，按正常上限仍能初始化', () {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    ZvecBridge.load();
    expect(
      () => ZvecBridge.initialize(memoryLimitBytes: 1),
      throwsA(
        isA<ZvecBridgeException>()
            .having((error) => error.status, 'status', ZvecBridgeStatus.error)
            .having(
              (error) => error.message,
              'message',
              contains('初始化 zvec 引擎'),
            ),
      ),
    );
    expect(ZvecBridge.isInitialized, isFalse);

    ZvecBridge.initialize(memoryLimitBytes: 256 * 1024 * 1024);
    expect(ZvecBridge.isInitialized, isTrue);
  });
}
