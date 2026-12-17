import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/update_check_service.dart';
import 'package:zhixin/data/cloud/release_verification.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/platform/release_signing_key.dart' as release_keys;

/// 更新检查的拒绝与接受：版本、https、哈希格式与签名四步，任一不通过都不提示。
///
/// 检查阶段不下载安装包，安装包由系统浏览器在用户确认后下载，所以这些用例都
/// 不涉及对安装包地址的请求。
void main() {
  final hash = releaseSha256Hex(utf8.encode('zhixin apk bytes'));

  ServerRelease release({
    String version = '0.2.0',
    int build = 3,
    String url = 'https://example.test/zhixin.apk',
    String? sha256,
    String signature = 'c2lnbmF0dXJl',
    String minVersion = '0.1.0',
    String platform = 'android',
    String keyId = '',
  }) => ServerRelease(
    platform: platform,
    version: version,
    build: build,
    url: url,
    sha256: sha256 ?? hash,
    signature: signature,
    minVersion: minVersion,
    notes: '登录、云端备份与同步',
    keyId: keyId,
  );

  UpdateCheckService service({
    List<ServerRelease> Function()? releases,
    bool failFetch = false,
    bool signatureValid = true,
    bool useRealSignatureCheck = false,
    String publicKeyPem = '内置公钥',
    String trustJson = '',
    List<String>? diagnostics,
    String appVersion = '0.1.1-dev+2',
    bool Function()? networkAllowed,
    void Function()? onFetch,
    void Function(String trustJson)? onVerify,
  }) => UpdateCheckService(
    serverBaseUrl: () async => 'http://server.test',
    appVersion: appVersion,
    publicKeyPem: publicKeyPem,
    releaseTrustJson: trustJson,
    fetchReleases: (_) async {
      onFetch?.call();
      if (failFetch) throw const ServerProblem.offline('测试断网');
      return releases?.call() ?? <ServerRelease>[];
    },
    verifySignature: useRealSignatureCheck
        ? verifySignedRelease
        : ({
            required publicKeyPem,
            required releaseTrustJson,
            required release,
          }) async {
            onVerify?.call(releaseTrustJson);
            return signatureValid;
          },
    recordFailure: (error, stack, {required kind}) => diagnostics?.add(kind),
    networkAllowed: networkAllowed,
  );

  test('清单为空时不提示更新，并标明没有发布清单', () async {
    final result = await service().check();
    expect(result.status, UpdateCheckStatus.upToDate);
    expect(result.hasUpdate, isFalse);
    expect(result.noRelease, isTrue);
  });

  test('清单里没有 android 项时不提示更新，并标明没有发布清单', () async {
    final result = await service(releases: () => [release(platform: 'ios')])
        .check();
    expect(result.status, UpdateCheckStatus.upToDate);
    expect(result.noRelease, isTrue);
  });

  test('构建号更高时提示可选更新，并带上版本名与更新说明', () async {
    final result = await service(
      releases: () => [release(version: '0.1.1', build: 3)],
    ).check();
    expect(result.status, UpdateCheckStatus.updateAvailable);
    expect(result.belowMinimum, isFalse);
    expect(result.release?.version, '0.1.1');
    expect(result.release?.build, 3);
    expect(result.release?.notes, '登录、云端备份与同步');
  });

  test('构建号更低或相同时不提示更新', () async {
    final lower = await service(
      releases: () => [release(version: '0.1.1', build: 1)],
    ).check();
    expect(lower.status, UpdateCheckStatus.upToDate);

    final same = await service(
      releases: () => [release(version: '0.1.1', build: 2)],
    ).check();
    expect(same.status, UpdateCheckStatus.upToDate);
  });

  test('版本低于 min_version 时标记为低于建议的最低版本', () async {
    final result = await service(
      releases: () => [
        release(version: '0.2.0', build: 1, minVersion: '0.2.0'),
      ],
    ).check();
    expect(result.status, UpdateCheckStatus.updateAvailable);
    expect(result.belowMinimum, isTrue);
  });

  test('检查阶段不下载安装包：安装包地址不可解析也仍提示更新', () async {
    // 清单地址是不可解析的域名；检查只读清单并验签，不对安装包地址发请求，
    // 所以这里仍然拿到 updateAvailable。
    final result = await service(
      releases: () => [release(url: 'https://example.invalid/zhixin.apk')],
    ).check();
    expect(result.status, UpdateCheckStatus.updateAvailable);
    expect(result.release?.url, 'https://example.invalid/zhixin.apk');
  });

  test('下载地址不是 https 时不提示', () async {
    final result = await service(
      releases: () => [release(url: 'http://example.test/zhixin.apk')],
    ).check();
    expect(result.status, UpdateCheckStatus.failed);
    expect(result.failure, UpdateFailure.insecureUrl);
  });

  test('清单签名不通过时不提示', () async {
    final result = await service(
      releases: () => [release()],
      signatureValid: false,
    ).check();
    expect(result.status, UpdateCheckStatus.failed);
    expect(result.failure, UpdateFailure.signatureMismatch);
  });

  test('公钥为空而清单带签名时按验签失败处理，不提示', () async {
    final result = await service(
      releases: () => [release()],
      publicKeyPem: '',
      useRealSignatureCheck: true,
    ).check();
    expect(result.status, UpdateCheckStatus.failed);
    expect(result.failure, UpdateFailure.signatureMismatch);
  });

  test('清单没有签名时拒绝更新', () async {
    final result = await service(
      releases: () => [release(signature: '')],
      signatureValid: false,
    ).check();
    expect(result.status, UpdateCheckStatus.failed);
    expect(result.failure, UpdateFailure.signatureMismatch);
  });

  test('读取发布清单失败时返回失败并写一条诊断', () async {
    final diagnostics = <String>[];
    final result = await service(
      failFetch: true,
      diagnostics: diagnostics,
    ).check();
    expect(result.status, UpdateCheckStatus.failed);
    expect(result.failure, UpdateFailure.network);
    expect(diagnostics, contains('update_check'));
  });

  test('清单版本名无法解析时不提示', () async {
    final result = await service(releases: () => [release(version: 'latest')])
        .check();
    expect(result.status, UpdateCheckStatus.failed);
    expect(result.failure, UpdateFailure.invalidReleaseVersion);
  });

  test('清单缺少合法的 sha256 时不提示', () async {
    final result = await service(
      releases: () => [release(sha256: 'not-a-hash')],
    ).check();
    expect(result.status, UpdateCheckStatus.failed);
    expect(result.failure, UpdateFailure.missingHash);
  });

  test('版本名更高而构建号更低时仍然提示更新', () async {
    final result = await service(
      releases: () => [release(version: '0.2.0', build: 0)],
    ).check();
    expect(result.status, UpdateCheckStatus.updateAvailable);
  });

  test('当前版本串解析不了时失败，并留一条诊断', () async {
    final diagnostics = <String>[];
    final result = await service(
      appVersion: '0.4.0+unknown',
      diagnostics: diagnostics,
    ).check();
    expect(result.status, UpdateCheckStatus.failed);
    expect(result.failure, UpdateFailure.invalidAppVersion);
    expect(diagnostics, contains('update_check'));
  });

  test('最低版本号写错时仍然提示更新，并留一条诊断', () async {
    final diagnostics = <String>[];
    final result = await service(
      releases: () => [release(version: '0.4.0', build: 2, minVersion: '0.4')],
      diagnostics: diagnostics,
    ).check();
    expect(result.status, UpdateCheckStatus.updateAvailable);
    expect(result.belowMinimum, isFalse);
    expect(diagnostics, contains('update_check'));
  });

  test('最低版本高于清单里这一版时按没有下限处理', () async {
    final diagnostics = <String>[];
    final result = await service(
      releases: () => [
        release(version: '0.2.0', build: 1, minVersion: '0.3.0'),
      ],
      diagnostics: diagnostics,
    ).check();
    expect(result.status, UpdateCheckStatus.updateAvailable);
    expect(result.belowMinimum, isFalse);
    expect(diagnostics, contains('update_check'));
  });

  test('同一平台有多条时取版本最高的一条', () async {
    final result = await service(
      releases: () => [
        release(version: '0.2.0', build: 1),
        release(version: '0.3.0', build: 1),
      ],
    ).check();
    expect(result.status, UpdateCheckStatus.updateAvailable);
    expect(result.release?.version, '0.3.0');
  });

  test('未同意用户须知时返回 consentRequired，不读清单也不写诊断', () async {
    var fetches = 0;
    final diagnostics = <String>[];
    final result = await service(
      releases: () => [release()],
      diagnostics: diagnostics,
      networkAllowed: () => false,
      onFetch: () => fetches++,
    ).check();
    expect(result.status, UpdateCheckStatus.failed);
    expect(result.failure, UpdateFailure.consentRequired);
    expect(result.hasUpdate, isFalse);
    expect(result.failureMessage, contains('用户须知'));
    expect(fetches, 0);
    expect(diagnostics, isEmpty);
  });

  test('同意用户须知之后恢复检查', () async {
    var allowed = false;
    var fetches = 0;
    final updates = service(
      releases: () => [release()],
      networkAllowed: () => allowed,
      onFetch: () => fetches++,
    );
    expect((await updates.check()).failure, UpdateFailure.consentRequired);
    expect(fetches, 0);

    allowed = true;
    final result = await updates.check();
    expect(result.status, UpdateCheckStatus.updateAvailable);
    expect(result.release?.version, '0.2.0');
    expect(fetches, 1);
  });

  test('检查时把可信密钥 JSON 交给验签函数', () async {
    String? seen;
    final result = await service(
      releases: () => [release()],
      trustJson: '{"keys":[]}',
      onVerify: (value) => seen = value,
    ).check();
    expect(result.status, UpdateCheckStatus.updateAvailable);
    expect(seen, '{"keys":[]}');
  });

  test('没有配置可信密钥清单时验签函数拿到平台默认值', () async {
    String? seen;
    await service(
      releases: () => [release()],
      onVerify: (value) => seen = value,
    ).check();
    expect(seen, release_keys.releaseTrustJson);
  });

  test('可信密钥清单通过时验签通过，内置公钥为空也提示更新', () async {
    final fixture = jsonDecode(
      File('test/data/cloud/mldsa_vector.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final entry = (fixture['releases'] as List).single as Map<String, dynamic>;
    final signed = ServerRelease.fromJson({...entry, 'key_id': 'release-test'});
    final result = await service(
      releases: () => [signed],
      publicKeyPem: '',
      trustJson: _trustJsonFromFixture(fixture),
      useRealSignatureCheck: true,
      appVersion: '0.1.0+1',
    ).check();
    expect(result.status, UpdateCheckStatus.updateAvailable);
    expect(result.release?.keyId, 'release-test');
  });

  test('清单的 key_id 不在可信密钥清单里时按签名不通过处理', () async {
    final fixture = jsonDecode(
      File('test/data/cloud/mldsa_vector.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final entry = (fixture['releases'] as List).single as Map<String, dynamic>;
    final signed = ServerRelease.fromJson({
      ...entry,
      'key_id': 'release-other',
    });
    final result = await service(
      releases: () => [signed],
      publicKeyPem: '',
      trustJson: _trustJsonFromFixture(fixture),
      useRealSignatureCheck: true,
      appVersion: '0.1.0+1',
    ).check();
    expect(result.status, UpdateCheckStatus.failed);
    expect(result.failure, UpdateFailure.signatureMismatch);
  });
}

/// 用 Go 生成的测试向量拼一份可信密钥清单，格式与服务端信任文件一致。
String _trustJsonFromFixture(Map<String, dynamic> fixture) {
  final pem = fixture['ed'] as String;
  final body = pem
      .replaceAll('-----BEGIN PUBLIC KEY-----', '')
      .replaceAll('-----END PUBLIC KEY-----', '')
      .replaceAll(RegExp(r'\s'), '');
  final der = base64.decode(body);
  // SPKI 前缀 12 字节之后是 32 字节 raw Ed25519 公钥。
  final ed25519 = base64.encode(der.sublist(der.length - 32));
  return jsonEncode({
    'keys': [
      {
        'id': 'release-test',
        'ed25519_public_key': ed25519,
        'ml_dsa_public_key': fixture['public'],
        'not_before': '2020-01-01T00:00:00Z',
        'not_after': '2099-01-01T00:00:00Z',
      },
    ],
  });
}
