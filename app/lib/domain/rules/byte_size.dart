/// 字节数的统一写法：界面上的容量说明、数据包预算与服务端的拒绝说明共用这一份。
///
/// 不足 1 KiB 写 B，1 KiB 起写整数 KB，1 MiB 起写一位小数的 MB，1 GiB 起写一位
/// 小数的 GB；每一档都四舍五入，所以 1025 B 在任何页面、任何提示里都写成 `1 KB`。
/// 界面经 `ui/format.dart` 转出这里，不再另写一份取整方式。
library;

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(1)} GB';
}
