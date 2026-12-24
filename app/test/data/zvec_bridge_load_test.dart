import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/vector/zvec_bridge.dart';

/// 原生库加载成功后进程不会卸载，错误路径必须在独立测试进程里验证。
void main() {
  final path = Platform.environment['ZVEC_LIBRARY_PATH'];
  final reason = path == null || path.isEmpty || !File(path).existsSync()
      ? '未配置可用的 ZVEC_LIBRARY_PATH，跳过原生库加载用例'
      : null;
  test('原生库路径不对时加载失败并带上引擎说明，换正确路径仍能加载', () {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    final root = Directory.systemTemp.createTempSync('zhixin-bridge-load-');
    addTearDown(() => root.deleteSync());
    final missing = p.join(root.path, 'missing', 'zvec_c_api.dll');

    expect(
      () => ZvecBridge.load(libraryPath: missing),
      throwsA(
        isA<ZvecBridgeException>()
            .having((error) => error.status, 'status', ZvecBridgeStatus.error)
            .having(
              (error) => error.message,
              'message',
              contains('加载 zvec 原生库'),
            ),
      ),
    );
    // 失败的加载不能把进程状态留在“已加载”上，随后用正确路径还能成功。
    ZvecBridge.load();
    expect(ZvecBridge.isAvailable, isTrue);
    expect(ZvecBridge.abiVersion, zvecBridgeAbiVersion);
  });
}
