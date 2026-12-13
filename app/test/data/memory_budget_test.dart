import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/vector/memory_budget.dart';

/// 引擎内存上限的取值规则。
///
/// 上限按物理内存的四分之一给；Android 上 4 GB 机型因此是 1 GiB，8 GB 及以上
/// 到 2 GiB 封顶。数值本身只是按经验取的余量，用例固定的是三条边界：地板、
/// 天花板与读不到物理内存时的退路。
void main() {
  File memInfoWith(String content) {
    final file = File(
      '${Directory.systemTemp.createTempSync('zhixin-mem-').path}/meminfo',
    );
    file.writeAsStringSync(content);
    addTearDown(() {
      try {
        file.parent.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录删不掉不影响结论。
      }
    });
    return file;
  }

  test('按物理内存四分之一取值', () {
    expect(
      engineMemoryLimitBytes(totalMemoryBytes: 4 * 1024 * 1024 * 1024),
      1024 * 1024 * 1024,
    );
    expect(
      engineMemoryLimitBytes(totalMemoryBytes: 8 * 1024 * 1024 * 1024),
      2 * 1024 * 1024 * 1024,
    );
  });

  test('夹在地板与天花板之间', () {
    // 2 GB 机型的四分之一是 512 MB，高于 256 MB 的地板。
    expect(
      engineMemoryLimitBytes(totalMemoryBytes: 2 * 1024 * 1024 * 1024),
      512 * 1024 * 1024,
    );
    // 极小内存（例如 512 MB）按地板给，不能低于引擎要求的 100 MB。
    expect(
      engineMemoryLimitBytes(totalMemoryBytes: 512 * 1024 * 1024),
      engineMemoryLimitFloorBytes,
    );
    // 32 GB 桌面按天花板封顶。
    expect(
      engineMemoryLimitBytes(totalMemoryBytes: 32 * 1024 * 1024 * 1024),
      defaultEngineMemoryLimitBytes,
    );
  });

  test('从 /proc/meminfo 读 MemTotal', () {
    // 8388608 kB 正好是 8 GiB，四分之一等于天花板。
    final file = memInfoWith(
      'MemTotal:        8388608 kB\n'
      'MemFree:         2000000 kB\n',
    );
    expect(engineMemoryLimitBytes(memInfo: file), 2 * 1024 * 1024 * 1024);

    // 4194304 kB 是 4 GiB，四分之一等于 1 GiB。
    final small = memInfoWith('MemTotal: 4194304 kB\n');
    expect(engineMemoryLimitBytes(memInfo: small), 1024 * 1024 * 1024);
  });

  test('读不到或格式不认识时退回默认值', () {
    expect(
      engineMemoryLimitBytes(memInfo: File('/不存在/meminfo')),
      defaultEngineMemoryLimitBytes,
    );
    expect(
      engineMemoryLimitBytes(memInfo: memInfoWith('MemFree: 1 kB\n')),
      defaultEngineMemoryLimitBytes,
    );
    expect(
      engineMemoryLimitBytes(memInfo: memInfoWith('MemTotal: 很多 kB\n')),
      defaultEngineMemoryLimitBytes,
    );
  });
}
