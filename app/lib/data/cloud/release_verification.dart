/// 发布清单的哈希与签名核对：纯函数，便于单元测试覆盖各类不通过的情况。
///
/// 签名对象是安装包 SHA-256 的小写十六进制字符串本身（64 个 ASCII 字节），
/// 不是安装包内容；清单里的 `signature` 是 64 字节 Ed25519 签名的 base64。
/// 公钥来自构建参数里的可信密钥清单，见 `platform/release_signing_key.dart`；
/// 没有配置清单时退回单把 Ed25519 公钥（PEM）与 ML-DSA-65 公钥。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:purepq/purepq.dart' show MlDsa;

import '../../domain/models/server_models.dart';

/// Ed25519 公钥的原始字节长度；服务端信任文件里存的是裸公钥 base64。
const int _ed25519PublicKeyLength = 32;

/// ML-DSA-65 公钥的字节长度（FIPS 204 参数集 ML-DSA-65）。
const int _mlDsa65PublicKeyLength = 1952;

/// ML-DSA-65 签名 base64 的字符长度：3309 字节编码后固定 4412 个字符。
const int _mlDsa65SignatureBase64Length = 4412;

/// 安装包字节的 SHA-256 小写十六进制，与清单里的 `sha256` 使用同一表示。
String releaseSha256Hex(List<int> bytes) =>
    crypto.sha256.convert(bytes).toString();

/// 清单里的 `sha256` 是否是 64 位小写十六进制。
bool isReleaseSha256Hex(String value) =>
    RegExp(r'^[0-9a-f]{64}$').hasMatch(value.trim());

/// 服务端信任文件里的一把发布密钥：Ed25519 与 ML-DSA-65 公钥，以及生效与撤销时间。
///
/// 字段与服务端 `ZHIXIN_RELEASE_TRUST_FILE` 的 `keys` 数组一致。客户端只做验签，
/// 不持有私钥；整份清单由构建参数 `RELEASE_TRUST_JSON` 随包下发。
class ReleaseTrustKey {
  const ReleaseTrustKey({
    required this.id,
    required this.ed25519PublicKey,
    required this.mlDsaPublicKey,
    required this.notBefore,
    required this.notAfter,
    this.revokedAt,
  });

  /// 解析一条密钥记录；字段缺失、长度不对或时间无法解析时返回 null，由调用方
  /// 跳过这一条。`revoked_at` 非空但无法解析时同样返回 null，避免因为读错时间
  /// 把已撤销的密钥当成有效密钥。
  static ReleaseTrustKey? fromJson(Map<String, Object?> json) {
    final id = json['id'];
    if (id is! String || id.trim().isEmpty) return null;
    final ed25519 = _base64Bytes(json['ed25519_public_key']);
    if (ed25519 == null || ed25519.length != _ed25519PublicKeyLength) {
      return null;
    }
    final mlDsa = _base64Bytes(json['ml_dsa_public_key']);
    if (mlDsa == null || mlDsa.length != _mlDsa65PublicKeyLength) return null;
    final notBefore = _parseTrustTime(json['not_before']);
    final notAfter = _parseTrustTime(json['not_after']);
    if (notBefore == null || notAfter == null) return null;
    if (!notBefore.isBefore(notAfter)) return null;
    final revokedRaw = json['revoked_at'];
    DateTime? revokedAt;
    if (revokedRaw != null &&
        !(revokedRaw is String && revokedRaw.trim().isEmpty)) {
      revokedAt = _parseTrustTime(revokedRaw);
      if (revokedAt == null) return null;
    }
    return ReleaseTrustKey(
      id: id.trim(),
      ed25519PublicKey: ed25519,
      mlDsaPublicKey: mlDsa,
      notBefore: notBefore,
      notAfter: notAfter,
      revokedAt: revokedAt,
    );
  }

  final String id;

  /// 32 字节 raw Ed25519 公钥。
  final Uint8List ed25519PublicKey;

  /// ML-DSA-65 公钥原始字节。
  final Uint8List mlDsaPublicKey;

  /// 生效时刻（UTC），当前时刻早于它时这把密钥不可用。
  final DateTime notBefore;

  /// 失效时刻（UTC），当前时刻到达它时这把密钥不可用。
  final DateTime notAfter;

  /// 撤销时刻（UTC）；非空且当前时刻到达它时这把密钥不可用。
  final DateTime? revokedAt;

  /// [instant] 时刻这把密钥是否可用：已生效、未失效且未撤销。
  bool usableAt(DateTime instant) {
    final now = instant.toUtc();
    if (now.isBefore(notBefore) || !now.isBefore(notAfter)) return false;
    final revoked = revokedAt;
    return revoked == null || now.isBefore(revoked);
  }
}

/// 解析可信密钥清单；为空、不是 JSON 或结构不对时返回空列表。
///
/// 调用方在配置了清单却解析不出任何密钥时直接拒绝验签，不退回单密钥，避免配置
/// 写错时悄悄接受旧密钥。重复的密钥编号只保留第一条。
List<ReleaseTrustKey> parseReleaseTrustKeys(String json) {
  final text = json.trim();
  if (text.isEmpty) return const [];
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (_) {
    return const [];
  }
  if (decoded is! Map) return const [];
  final rawKeys = decoded['keys'];
  if (rawKeys is! List) return const [];
  final keys = <ReleaseTrustKey>[];
  final ids = <String>{};
  for (final raw in rawKeys) {
    if (raw is! Map) continue;
    final key = ReleaseTrustKey.fromJson(
      raw.map((key, value) => MapEntry(key.toString(), value)),
    );
    if (key == null || !ids.add(key.id)) continue;
    keys.add(key);
  }
  return keys;
}

/// 用内置公钥核对清单签名；公钥为空、格式不对或签名不匹配时都返回 false。
///
/// [sha256Hex] 是清单里的哈希，[signatureBase64] 是清单里的签名。验签失败一律
/// 按不提示更新处理，调用方不区分具体原因。
Future<bool> verifyReleaseSignature({
  required String publicKeyPem,
  required String sha256Hex,
  required String signatureBase64,
}) async {
  final publicKeyBytes = _ed25519PublicKeyBytes(publicKeyPem);
  if (publicKeyBytes == null) return false;
  return _verifyEd25519Signature(
    publicKeyBytes: publicKeyBytes,
    sha256Hex: sha256Hex,
    signatureBase64: signatureBase64,
  );
}

/// 用原始 32 字节 Ed25519 公钥核对清单签名。
Future<bool> _verifyEd25519Signature({
  required List<int> publicKeyBytes,
  required String sha256Hex,
  required String signatureBase64,
}) async {
  if (publicKeyBytes.length != _ed25519PublicKeyLength) return false;
  final hash = sha256Hex.trim().toLowerCase();
  if (!isReleaseSha256Hex(hash)) return false;
  final signatureBytes = _base64Bytes(signatureBase64);
  if (signatureBytes == null || signatureBytes.length != 64) return false;
  try {
    return await Ed25519().verify(
      // 签名对象是哈希字符串本身，不加换行、不做二次哈希。
      utf8.encode(hash),
      signature: Signature(
        signatureBytes,
        publicKey: SimplePublicKey(publicKeyBytes, type: KeyPairType.ed25519),
      ),
    );
  } catch (_) {
    // 畸形公钥或签名在底层实现里可能抛出：按验签失败处理，不向界面抛错。
    return false;
  }
}

/// 从 PEM 里取出 32 字节 Ed25519 公钥；只接受 SPKI 结构或裸 32 字节 base64。
///
/// Ed25519 的 SubjectPublicKeyInfo 前缀固定，长度 44 字节；PEM 的换行与首尾
/// 标签在这里去掉，交给 base64 解码。
List<int>? _ed25519PublicKeyBytes(String pem) {
  final body = pem
      .replaceAll('-----BEGIN PUBLIC KEY-----', '')
      .replaceAll('-----END PUBLIC KEY-----', '')
      .replaceAll(RegExp(r'\s'), '');
  if (body.isEmpty) return null;
  final der = _base64Bytes(body);
  if (der == null) return null;
  if (der.length == _ed25519PublicKeyLength) return der;
  const prefix = <int>[
    0x30,
    0x2a,
    0x30,
    0x05,
    0x06,
    0x03,
    0x2b,
    0x65,
    0x70,
    0x03,
    0x21,
    0x00,
  ];
  if (der.length != 44) return null;
  for (var i = 0; i < prefix.length; i++) {
    if (der[i] != prefix[i]) return null;
  }
  return der.sublist(prefix.length);
}

Uint8List? _base64Bytes(Object? value) {
  if (value is! String) return null;
  try {
    return base64.decode(value.trim());
  } catch (_) {
    return null;
  }
}

DateTime? _parseTrustTime(Object? value) {
  if (value is! String || value.trim().isEmpty) return null;
  return DateTime.tryParse(value.trim())?.toUtc();
}

/// 与 server/cmd/signrelease 保持一致。每项单独编码，避免字段分隔符歧义。
String _manifestPayload(ServerRelease entry) {
  final fields = [
    entry.platform,
    entry.version,
    entry.build.toString(),
    entry.publishedAt,
    entry.url,
    entry.sha256,
    entry.signature,
    entry.size.toString(),
    entry.minVersion,
    entry.notes,
  ];
  return fields.map((value) => base64.encode(utf8.encode(value))).join('.');
}

/// 用 ML-DSA-65 公钥核对整条清单记录的签名。
bool _verifyMlDsaSignature(ServerRelease entry, List<int> publicKeyBytes) {
  if (publicKeyBytes.length != _mlDsa65PublicKeyLength) return false;
  if (entry.mlDsaSignature.length != _mlDsa65SignatureBase64Length) {
    return false;
  }
  final signatureBytes = _base64Bytes(entry.mlDsaSignature);
  if (signatureBytes == null) return false;
  try {
    return MlDsa.mlDsa65.verify(
      Uint8List.fromList(publicKeyBytes),
      Uint8List.fromList(
        utf8.encode('zhixin.release.v2.${_manifestPayload(entry)}'),
      ),
      signatureBytes,
    );
  } catch (_) {
    return false;
  }
}

/// 用 base64 的 ML-DSA-65 公钥核对清单记录的签名。
bool verifyManifestSignature(ServerRelease entry, String publicKey) {
  final keyBytes = _base64Bytes(publicKey);
  if (keyBytes == null) return false;
  return _verifyMlDsaSignature(entry, keyBytes);
}

/// 核对一条发布记录：Ed25519 与 ML-DSA-65 都通过才返回 true。
///
/// [releaseTrustJson] 非空时只使用清单里的密钥：按 [ServerRelease.keyId] 选择
/// 一把，为空时按顺序尝试全部在有效期内的密钥；找不到或密钥已过期、未生效、
/// 已撤销时一律返回 false，不退回单密钥。清单为空时退回 [publicKeyPem] 与
/// [mlDsaPublicKey] 的单密钥实现，旧构建与现有调用不受影响。
///
/// [now] 只供测试注入固定时刻，生产路径使用当前时间。
Future<bool> verifySignedRelease({
  required String publicKeyPem,
  required ServerRelease release,
  String mlDsaPublicKey = const String.fromEnvironment(
    'RELEASE_MLDSA_PUBLIC_KEY',
  ),
  String releaseTrustJson = '',
  DateTime? now,
}) async {
  if (releaseTrustJson.trim().isNotEmpty) {
    final keys = parseReleaseTrustKeys(releaseTrustJson);
    if (keys.isEmpty) return false;
    final instant = (now ?? DateTime.now()).toUtc();
    final keyId = release.keyId.trim();
    if (keyId.isNotEmpty) {
      for (final key in keys) {
        if (key.id != keyId) continue;
        if (!key.usableAt(instant)) return false;
        return _verifyWithTrustKey(release, key);
      }
      return false;
    }
    for (final key in keys) {
      if (!key.usableAt(instant)) continue;
      if (await _verifyWithTrustKey(release, key)) return true;
    }
    return false;
  }
  if (!await verifyReleaseSignature(
    publicKeyPem: publicKeyPem,
    sha256Hex: release.sha256,
    signatureBase64: release.signature,
  )) {
    return false;
  }
  return verifyManifestSignature(release, mlDsaPublicKey);
}

/// 用一把可信密钥核对记录：两项签名都通过才算通过。
Future<bool> _verifyWithTrustKey(
  ServerRelease release,
  ReleaseTrustKey key,
) async {
  if (!await _verifyEd25519Signature(
    publicKeyBytes: key.ed25519PublicKey,
    sha256Hex: release.sha256,
    signatureBase64: release.signature,
  )) {
    return false;
  }
  return _verifyMlDsaSignature(release, key.mlDsaPublicKey);
}
