import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 应用级标识；版本与构建号取自 Flutter 构建元数据，pubspec.yaml 是默认来源。
const String appName = '知新';

/// 本机构建写入的提交编号与工作区状态，没有传时为空串与 false。
///
/// 取值来自 `tool/build_debug.ps1` 与 `android/app/build.gradle.kts` 传下的
/// `--dart-define=ZHIXIN_COMMIT=...`：编号是 HEAD 的前 7 位，工作区有未提交改动时
/// 另传 `ZHIXIN_COMMIT_DIRTY=true`。
const String _buildCommit = String.fromEnvironment('ZHIXIN_COMMIT');
const bool _buildCommitDirty = bool.fromEnvironment('ZHIXIN_COMMIT_DIRTY');

/// 构建时的仓库提交编号，前 7 位；没有写入时为空串。
final String buildCommit = _normalizeCommit(_buildCommit);

/// 这份安装包的源码里是否混有提交之外的改动；没有编号时不起作用。
final bool buildCommitDirty = buildCommit.isNotEmpty && _buildCommitDirty;

/// 开发包在版本名后加 -dev，与正式包区分；关于页、设置页与缺陷记录都看这一串。
final String appVersion =
    '${appBuildName ?? 'unknown'}${kDebugMode ? '-dev' : ''}+'
    '${appBuildNumber ?? 'unknown'}';

/// 遥测上报使用的平台枚举（ADR-0138），与 Flutter 默认目标平台逐一对应。
String telemetryPlatformName() {
  if (kIsWeb) return 'web';
  return switch (defaultTargetPlatform) {
    TargetPlatform.android => 'android',
    TargetPlatform.iOS => 'ios',
    TargetPlatform.fuchsia => 'fuchsia',
    TargetPlatform.linux => 'linux',
    TargetPlatform.macOS => 'macos',
    TargetPlatform.windows => 'windows',
  };
}

/// 界面上显示的版本串：开发包带提交编号，例如 `0.5.0-dev+6·a1b2c3d`；工作区有
/// 未提交改动时再加 `-dirty`，与 `git describe` 的写法一致。
///
/// 更新检查比较的是 [appVersion]，不含提交编号，所以这里可以出现 `-`；提交编号
/// 用中点接上去，只是为了不与版本串自身的 `+` 和 `-dev` 混在一起。
final String appVersionLabel = formatVersionLabel(
  appVersion,
  buildCommit,
  buildCommitDirty,
);

/// 拼接界面上的版本串；抽出来是为了不依赖编译期定义就能测试。
String formatVersionLabel(String version, String commit, bool dirty) {
  if (commit.isEmpty) return version;
  return '$version·$commit${dirty ? '-dirty' : ''}';
}

/// 只接受 7–40 位十六进制；别的值当作没有写入，不塞进版本串。
String _normalizeCommit(String value) {
  final input = value.trim().toLowerCase();
  if (!RegExp(r'^[0-9a-f]{7,40}$').hasMatch(input)) return '';
  return input.substring(0, 7);
}
