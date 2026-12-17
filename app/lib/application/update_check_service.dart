/// 应用内更新检查：读公开发布清单，按平台取一项，比较版本，核对 https 与
/// SHA-256 格式，再用可信密钥清单（未配置时退回内置单密钥）核对清单签名。
///
/// 检查阶段不下载安装包：安装包哈希与整条清单记录分别验签，两项都通过才可
/// 判定有更新；安装包由系统浏览器在用户确认后下载一次，系统安装器在覆盖安装前
/// 核对安装包签名。网络读取与验签都拆成可注入的函数，单元测试不需要真的联网；
/// 生产路径只用 [ServerClient] 读清单。检查本身不提示、不改界面：调用方按
/// [UpdateCheckResult] 决定是否弹窗，失败时把原因交给本机诊断记录（`kind` 为
/// `update_check`），不打扰用户。
library;

import '../data/cloud/release_verification.dart';
import '../data/cloud/server_client.dart';
import '../domain/models/server_models.dart';
import '../domain/rules/release_version.dart';

/// 一次检查的结论；界面只在 [UpdateCheckStatus.updateAvailable] 时提示。
enum UpdateCheckStatus { upToDate, updateAvailable, failed }

/// 检查没有通过或没有拿到更新时的原因，用于诊断与手动检查的说明。
enum UpdateFailure {
  network,

  /// 还没有同意当前版本的《用户须知》与《隐私政策》，这一项不联网也不写诊断。
  consentRequired,
  invalidAppVersion,
  invalidReleaseVersion,
  invalidMinimumVersion,
  insecureUrl,
  missingHash,
  signatureMismatch,
  unexpected,
}

/// 一次检查的结果：不提示时 [release] 为空，有更新时带上清单项与是否低于建议的最低版本。
class UpdateCheckResult {
  /// 清单里没有这个平台的条目，或者服务端还没有配置发布清单。手动检查据此说明
  /// “服务端还没有发布清单”，不再写成“已经是最新版本”。
  const UpdateCheckResult.upToDate({this.noRelease = false})
    : status = UpdateCheckStatus.upToDate,
      release = null,
      belowMinimum = false,
      failure = null;

  /// 清单里有比当前版本更新的安装包。检查阶段不下载安装包；用户确认后由系统
  /// 浏览器打开清单地址下载一次，系统安装器核对安装包签名后覆盖安装。
  const UpdateCheckResult.updateAvailable(
    ServerRelease this.release, {
    required this.belowMinimum,
  }) : status = UpdateCheckStatus.updateAvailable,
       failure = null,
       noRelease = false;

  const UpdateCheckResult.failed(UpdateFailure this.failure)
    : status = UpdateCheckStatus.failed,
      release = null,
      belowMinimum = false,
      noRelease = false;

  final UpdateCheckStatus status;
  final ServerRelease? release;

  /// 当前版本低于清单里的 `min_version`。只决定提示用哪种措辞，不阻断使用：
  /// 应用仍然提供“以后再说”，本机记录与离线功能照常可用，见 02 第 3.16 节。
  final bool belowMinimum;

  /// 清单里找不到这个平台的条目。启动检查照旧静默，手动检查用来说明原因。
  final bool noRelease;
  final UpdateFailure? failure;

  bool get hasUpdate =>
      status == UpdateCheckStatus.updateAvailable && release != null;

  /// 失败时给手动检查用的一句说明；启动检查不显示它，只写本机诊断。
  String get failureMessage => switch (failure) {
    UpdateFailure.network => '无法连接服务端，检查更新失败',
    UpdateFailure.consentRequired => '同意《用户须知》与《隐私政策》之后才能检查更新',
    UpdateFailure.invalidAppVersion => '当前版本号无法解析，检查更新失败',
    UpdateFailure.invalidReleaseVersion => '发布清单里的版本号无法解析',
    UpdateFailure.invalidMinimumVersion => '发布清单里的最低版本号无法解析',
    UpdateFailure.insecureUrl => '下载地址不是 https，不提示更新',
    UpdateFailure.missingHash => '发布清单缺少合法的 sha256',
    UpdateFailure.signatureMismatch => '发布清单签名没有通过，不提示更新',
    UpdateFailure.unexpected => '检查更新时出现异常，可以稍后再试',
    null => '',
  };
}

/// 读发布清单：参数是服务地址，返回该实例给出的清单项。
typedef ReleaseFetcher = Future<List<ServerRelease>> Function(String baseUrl);

/// 用可信密钥清单或内置公钥核对清单签名；失败返回 false。
typedef ReleaseSignatureChecker = Future<bool> Function({
  required String publicKeyPem,
  required String releaseTrustJson,
  required ServerRelease release,
});

/// 应用内更新检查；一个实例可以重复使用，本次启动只检查一次由调用方控制。
class UpdateCheckService {
  UpdateCheckService({
    required this.serverBaseUrl,
    required this.appVersion,
    required this.publicKeyPem,
    this.releaseTrustJson = const String.fromEnvironment('RELEASE_TRUST_JSON'),
    this.platform = 'android',
    ReleaseFetcher? fetchReleases,
    ReleaseSignatureChecker? verifySignature,
    this.recordFailure,
    this.timeout = const Duration(seconds: 30),
    bool Function()? networkAllowed,
  }) : _fetchReleases =
           fetchReleases ?? ((baseUrl) => _fetchReleasesFrom(baseUrl, timeout)),
       _verifySignature = verifySignature ?? verifySignedRelease,
       _allowNetwork = networkAllowed;

  /// 当前知新服务地址；设备未保存实例地址时使用编译时默认值。
  final Future<String> Function() serverBaseUrl;

  /// 当前应用的版本串 `0.1.1-dev+2`；由调用方从 `platform/app_info.dart` 传入。
  final String appVersion;

  /// 用于验证发布清单的 Ed25519 公钥 PEM。
  final String publicKeyPem;

  /// 可信密钥清单（JSON），默认取构建参数 `RELEASE_TRUST_JSON`，与
  /// `platform/release_signing_key.dart` 的 `releaseTrustJson` 是同一个编译期
  /// 常量；应用层不能依赖平台层（`architecture_test` 的依赖方向），装配根
  /// 仍显式传入平台常量。非空时按清单里的密钥验签，为空时退回 [publicKeyPem]。
  final String releaseTrustJson;

  /// 清单里按这个平台取一项；安装包只发布 android。
  final String platform;

  /// 失败时写一条本机诊断；启动检查不向界面抛错。
  final void Function(Object error, StackTrace stack, {required String kind})?
  recordFailure;

  final Duration timeout;

  final bool Function()? _allowNetwork;

  final ReleaseFetcher _fetchReleases;
  final ReleaseSignatureChecker _verifySignature;

  /// 当前是否允许联网；测试与组合根通过它接上同意状态。
  bool get networkAllowed => _allowNetwork?.call() ?? true;

  /// 走完版本、https、哈希格式与签名四步；任何一步不通过都返回不提示。
  ///
  /// 检查阶段只读发布清单，不对安装包地址发起请求；安装包由系统浏览器在用户
  /// 确认后下载一次，应用内不安装。
  ///
  /// 未同意当前版本的用户须知时直接返回 [UpdateFailure.consentRequired]，
  /// 不发请求也不写本机诊断：启动检查据此静默跳过，手动检查据此说明原因。
  Future<UpdateCheckResult> check() async {
    if (!networkAllowed) {
      return const UpdateCheckResult.failed(UpdateFailure.consentRequired);
    }
    try {
      return await _check();
    } catch (error, stack) {
      _record(error, stack);
      return const UpdateCheckResult.failed(UpdateFailure.unexpected);
    }
  }

  Future<UpdateCheckResult> _check() async {
    final current = ReleaseVersion.parseAppVersion(appVersion);
    if (current == null) {
      // 构建元数据缺失时更新检查会一直失败，这里和其他失败一样留一条本机诊断，
      // 发版后用日志能看出是版本串的问题（类注释承诺失败一律写诊断）。
      _recordReason(UpdateFailure.invalidAppVersion);
      return const UpdateCheckResult.failed(UpdateFailure.invalidAppVersion);
    }
    final List<ServerRelease> releases;
    try {
      final baseUrl = await serverBaseUrl();
      // 等地址的间隙里可能撤销了同意，发请求之前再核对一次。
      if (!networkAllowed) {
        return const UpdateCheckResult.failed(UpdateFailure.consentRequired);
      }
      releases = await _fetchReleases(baseUrl);
    } catch (error, stack) {
      _record(error, stack);
      return const UpdateCheckResult.failed(UpdateFailure.network);
    }
    // 同一平台出现多条时取版本最高的一条：服务端启动时会拒绝重复平台，这里只
    // 对别的实现返回的清单做防御，避免取到较旧的一条而把真正的更新判成已是最新。
    ReleaseVersion? best;
    ServerRelease? release;
    var sawInvalid = false;
    for (final item in releases) {
      if (item.platform != platform) continue;
      final parsed = ReleaseVersion.tryParse(item.version, item.build);
      if (parsed == null) {
        sawInvalid = true;
        continue;
      }
      if (best == null || parsed.compareTo(best) > 0) {
        best = parsed;
        release = item;
      }
    }
    if (release == null) {
      if (sawInvalid) {
        _recordReason(UpdateFailure.invalidReleaseVersion);
        return const UpdateCheckResult.failed(
          UpdateFailure.invalidReleaseVersion,
        );
      }
      // 清单为空或没有这个平台，说明还没有对外发布安装包（ADR-0025）。
      return const UpdateCheckResult.upToDate(noRelease: true);
    }
    final remote = best!;
    if (!remote.isNewerThan(current)) return const UpdateCheckResult.upToDate();

    final uri = Uri.tryParse(release.url.trim());
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      _recordReason(UpdateFailure.insecureUrl);
      return const UpdateCheckResult.failed(UpdateFailure.insecureUrl);
    }
    final expected = release.sha256.trim().toLowerCase();
    if (!isReleaseSha256Hex(expected)) {
      _recordReason(UpdateFailure.missingHash);
      return const UpdateCheckResult.failed(UpdateFailure.missingHash);
    }

    final signature = release.signature.trim();
    var valid = false;
    try {
      if (signature.isNotEmpty &&
          (publicKeyPem.trim().isNotEmpty ||
              releaseTrustJson.trim().isNotEmpty)) {
        valid = await _verifySignature(
          publicKeyPem: publicKeyPem,
          releaseTrustJson: releaseTrustJson,
          release: release,
        );
      }
    } catch (error, stack) {
      _record(error, stack);
    }
    if (!valid) {
      _recordReason(UpdateFailure.signatureMismatch);
      return const UpdateCheckResult.failed(UpdateFailure.signatureMismatch);
    }

    var minimum = release.minVersion.trim().isEmpty
        ? null
        : ReleaseVersion.tryParse(release.minVersion, 0);
    if (release.minVersion.trim().isNotEmpty && minimum == null) {
      // 最低版本号写错时仍然提示更新，只记录原因：安装包本身已经通过哈希与
      // 签名核对，没有理由因为一句建议的最低版本把它藏起来。
      _recordReason(UpdateFailure.invalidMinimumVersion);
    }
    if (minimum != null && minimum.compareTo(remote) > 0) {
      // 最低版本比清单里这一版还新：用户更新到这一版也达不到下限，按没有下限
      // 处理，避免“建议尽快更新”指向一个更新了也不满足的版本。
      _recordReason(UpdateFailure.invalidMinimumVersion);
      minimum = null;
    }
    final belowMinimum = minimum != null && current.compareTo(minimum) < 0;
    return UpdateCheckResult.updateAvailable(
      release,
      belowMinimum: belowMinimum,
    );
  }

  void _record(Object error, StackTrace stack) {
    recordFailure?.call(error, stack, kind: 'update_check');
  }

  /// 校验不通过不是异常，也要在本机诊断里留一条原因，便于发版时排查。
  void _recordReason(UpdateFailure failure) {
    _record(StateError(_reasonText(failure)), StackTrace.current);
  }

  static String _reasonText(UpdateFailure failure) => switch (failure) {
    UpdateFailure.insecureUrl => '发布清单的下载地址不是 https',
    UpdateFailure.missingHash => '发布清单缺少合法的 sha256',
    UpdateFailure.signatureMismatch => '发布清单签名没有通过',
    UpdateFailure.invalidAppVersion => '当前应用的版本号无法解析',
    UpdateFailure.invalidReleaseVersion => '发布清单里的版本号无法解析',
    UpdateFailure.invalidMinimumVersion => '发布清单里的最低版本号无法解析或高于这一版',
    _ => '更新检查没有通过',
  };
}

/// 生产路径的清单读取：一次请求就关掉客户端，检查之后不保留连接。
Future<List<ServerRelease>> _fetchReleasesFrom(
  String baseUrl,
  Duration timeout,
) async {
  final client = ServerClient(baseUrl: baseUrl, timeout: timeout);
  try {
    return await client.releases();
  } finally {
    client.dispose();
  }
}
