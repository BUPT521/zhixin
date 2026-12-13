import 'dart:io';

/// 引擎内存上限：按设备物理内存的四分之一，夹在 256 MiB 与 2 GiB 之间。
///
/// 引擎文档要求上限大于 100 MB，这是上限而不是常驻占用；但写死 2 GiB 时，
/// Android 上 4 GB 的机型只剩一半余量，系统回收进程往往就发生在总量接近时。
/// 读不到物理内存（桌面、受限的 /proc）时沿用 [defaultEngineMemoryLimitBytes]，
/// 与改动之前一致。
const int engineMemoryLimitFloorBytes = 256 * 1024 * 1024;
const int defaultEngineMemoryLimitBytes = 2 * 1024 * 1024 * 1024;

/// 计算引擎内存上限；[totalMemoryBytes] 与 [memInfo] 只给测试注入用。
int engineMemoryLimitBytes({int? totalMemoryBytes, File? memInfo}) {
  final total = totalMemoryBytes ?? _totalMemoryBytes(memInfo);
  if (total == null || total <= 0) return defaultEngineMemoryLimitBytes;
  return (total ~/ 4).clamp(
    engineMemoryLimitFloorBytes,
    defaultEngineMemoryLimitBytes,
  );
}

/// 读 `/proc/meminfo` 的 `MemTotal`；读不到或格式不认识时返回空。
int? _totalMemoryBytes(File? memInfo) {
  // 只有 Linux 与 Android 有 /proc；别的平台不必尝试读一个不存在的文件。
  if (memInfo == null && !Platform.isAndroid && !Platform.isLinux) return null;
  final file = memInfo ?? File('/proc/meminfo');
  try {
    for (final line in file.readAsLinesSync()) {
      if (!line.startsWith('MemTotal:')) continue;
      final match = RegExp(r'MemTotal:\s+(\d+)\s*kB').firstMatch(line);
      final kilobytes = match == null ? null : int.tryParse(match.group(1)!);
      return kilobytes == null ? null : kilobytes * 1024;
    }
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
  return null;
}
