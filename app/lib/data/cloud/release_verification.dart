/// 发布清单的哈希与签名核对：纯函数，便于单元测试覆盖各类不通过的情况。
///
/// 签名对象是安装包 SHA-256 的小写十六进制字符串本身（64 个 ASCII 字节），
/// 不是安装包内容；清单里的 `signature` 是 64 字节 Ed25519 签名的 base64。
/// 只使用构建时配置的可信密钥清单中的 Ed25519 公钥。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

import '../../domain/models/server_models.dart';

/// Ed25519 公钥的原始字节长度；服务端信任文件里存的是裸公钥 base64。
const int _ed25519PublicKeyLength = 32;

/// 安装包字节的 SHA-256 小写十六进制，与清单里的 `sha256` 使用同一表示。
String releaseSha256Hex(List<int> bytes) =>
    crypto.sha256.convert(bytes).toString();

/// 清单里的 `sha256` 是否是 64 位小写十六进制。
bool isReleaseSha256Hex(String value) =>
    RegExp(r'^[0-9a-f]{64}$').hasMatch(value.trim());

/// 服务端信任文件里的一把发布密钥：Ed25519 公钥与生效、失效与撤销时间。
///
/// 字段与服务端 `ZHIXIN_RELEASE_TRUST_FILE` 的 `keys` 数组一致。客户端只做验签，
/// 不持有私钥；整份清单由构建参数 `RELEASE_TRUST_JSON` 随包下发。服务端信任
/// 文件里的 `ml_dsa_public_key` 读到也不使用。
class ReleaseTrustKey {
  const ReleaseTrustKey({
    required this.id,
    required this.ed25519PublicKey,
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
      notBefore: notBefore,
      notAfter: notAfter,
      revokedAt: revokedAt,
    );
  }

  final String id;

  /// 32 字节 raw Ed25519 公钥。
  final Uint8List ed25519PublicKey;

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

/// 核对一条发布记录：Ed25519 通过才返回 true。
///
/// 只使用清单中编号匹配且在有效期内的密钥。
///
/// 清单里的 `ml_dsa_signature` 不再参与验签；服务端仍双签，读到该字段直接忽略。
///
/// [now] 只供测试注入固定时刻，生产路径使用当前时间。
Future<bool> verifySignedRelease({
  required ServerRelease release,
  required String releaseTrustJson,
  DateTime? now,
}) async {
  final keys = parseReleaseTrustKeys(releaseTrustJson);
  if (keys.isEmpty) return false;
  final instant = (now ?? DateTime.now()).toUtc();
  final keyId = release.keyId.trim();
  if (keyId.isEmpty) return false;
  for (final key in keys) {
    if (key.id != keyId) continue;
    if (!key.usableAt(instant)) return false;
    return _verifyWithTrustKey(release, key);
  }
  return false;
}

/// 用一把可信密钥核对记录：Ed25519 签名通过才算通过。
Future<bool> _verifyWithTrustKey(ServerRelease release, ReleaseTrustKey key) =>
    _verifyEd25519Signature(
      publicKeyBytes: key.ed25519PublicKey,
      sha256Hex: release.sha256,
      signatureBase64: release.signature,
    );
