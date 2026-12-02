import 'package:path/path.dart' as p;

import '../data/atomic_file.dart';

/// 外观与主题色偏好保存在应用私有目录的小文件里。
///
/// 不放进数据库，因为主题要在第一帧就生效，而数据库是异步打开的；外观也只
/// 属于这台手机，不随数据包导出或恢复。深浅色与主题色各自保存在独立文件
/// 里，切换互不覆盖；文件缺失或读不出来时由调用方退回默认值，读写都走
/// [AtomicFile]。
class ThemePreferenceStore {
  const ThemePreferenceStore(this.filesDir, this.fileName);

  const ThemePreferenceStore.mode(String filesDir)
    : this(filesDir, 'theme_mode');

  const ThemePreferenceStore.accent(String filesDir)
    : this(filesDir, 'theme_accent');

  final String filesDir;
  final String fileName;

  String get path => p.join(filesDir, fileName);

  AtomicFile get _file => AtomicFile(path);

  Future<String?> read() async {
    final value = (await _file.readText())?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  Future<void> write(String value) => _file.writeText(value);
}
