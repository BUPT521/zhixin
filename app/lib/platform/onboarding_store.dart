import 'dart:convert';

import 'package:path/path.dart' as p;

import '../data/atomic_file.dart';

/// 当前用户须知与隐私政策的版本。
///
/// 正文改动（采集范围、第三方清单、权利与期限这类实质内容）之后加一；启动时
/// 存下的版本比它旧，就在首页上弹一次同意对话框，同意之后再恢复联网功能。
const int kTermsVersion = 10;

/// 首次启动引导停在哪一步：登录、选择外观。
///
/// 用户须知的同意不是一步，点登录、注册或找回密码时用对话框询问。
enum OnboardingStage { login, appearance }

/// 设备级的引导状态：是否走完引导、回答过哪一版用户须知、是否同意、停在哪一步。
///
/// 四项都为空时是全新的安装；文件读不出来或内容损坏时按同样的默认值处理，
/// 用户重新遇到同意对话框，不会因为坏文件被当成已经同意过。
class OnboardingRecord {
  const OnboardingRecord({
    this.completed = false,
    this.termsVersion = 0,
    this.agreed = false,
    this.stage = OnboardingStage.login,
  });

  /// 已经走完引导；之后的启动直接进入首页。
  final bool completed;

  /// 用户同意过的用户须知版本；没同意过为 0。
  final int termsVersion;

  /// 是否同意用户须知与隐私政策；假表示只在本机使用。
  final bool agreed;

  /// 当前停在哪一步；进入下一步之前先写盘，重建或重开之后从这里继续。
  final OnboardingStage stage;

  /// 同意过的是不是当前版本。版本升级之后为假，需要重新同意。
  bool get consentCurrent => agreed && termsVersion >= kTermsVersion;

  OnboardingRecord copyWith({
    bool? completed,
    int? termsVersion,
    bool? agreed,
    OnboardingStage? stage,
  }) => OnboardingRecord(
    completed: completed ?? this.completed,
    termsVersion: termsVersion ?? this.termsVersion,
    agreed: agreed ?? this.agreed,
    stage: stage ?? this.stage,
  );

  @override
  String toString() =>
      'OnboardingRecord(completed: $completed, termsVersion: $termsVersion, '
      'agreed: $agreed, stage: ${stage.name})';
}

/// 引导状态存在设备级位置：应用私有目录根下的小文件，不放进账号空间。
///
/// 按 ADR-0056，退出登录会新建一个空的未登录空间，换账号又换一个空间；引导
/// 状态若按空间保存，退出登录之后会重复出现。写入照 `TelemetryStore` 的做法
/// 先写临时文件再改名，读失败按未完成处理。
class OnboardingStore {
  const OnboardingStore(this.filesDir);

  final String filesDir;

  String get path => p.join(filesDir, 'onboarding');

  AtomicJsonFile get _file => AtomicJsonFile(path);

  /// 只有完整的引导记录才能恢复步骤和联网授权。
  Future<OnboardingRecord> read() async {
    final data = await _file.read();
    if (data
        case {
          'completed': final bool completed,
          'termsVersion': final int version,
          'agreed': final bool agreed,
          'stage': final String stage,
        }
        when data.length == 4 && version >= 0) {
      for (final value in OnboardingStage.values) {
        if (value.name == stage) {
          return OnboardingRecord(
            completed: completed,
            termsVersion: version,
            agreed: agreed,
            stage: value,
          );
        }
      }
    }
    return const OnboardingRecord();
  }

  /// 四项一起写回，同一路径的写入由 [AtomicFile] 排队。
  Future<void> write(OnboardingRecord record) => _file.writeText(
    jsonEncode({
      'completed': record.completed,
      'termsVersion': record.termsVersion,
      'agreed': record.agreed,
      'stage': record.stage.name,
    }),
  );
}
