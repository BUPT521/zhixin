import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/cloud/release_verification.dart';
import 'package:zhixin/domain/models/server_models.dart';

/// 发布清单的哈希与签名核对：哈希表示、PEM 解析、单一 Ed25519 验签与可信密钥
/// 清单。1.0.0 起客户端不再校验 ML-DSA-65，清单与信任文件里的对应字段读到也
/// 忽略；服务端继续双签（ADR-0154 决定 6、复审 4.8）。
void main() {
  test('Go 生成的签名向量按 Ed25519 通过，ML-DSA 字段读到也忽略', () async {
    final fixture = jsonDecode(
      File('test/data/cloud/release_vector.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final entry = (fixture['releases'] as List).single as Map<String, dynamic>;
    final pem = fixture['ed'] as String;
    final release = ServerRelease.fromJson(entry);
    expect(
      await verifySignedRelease(release: release, publicKeyPem: pem),
      isTrue,
    );

    // 服务端仍然双签，清单里的 ML-DSA-65 字段被替换或清空都不影响客户端验签。
    final changedMlDsa = ServerRelease.fromJson({
      ...entry,
      'ml_dsa_signature': '不是签名',
    });
    expect(
      await verifySignedRelease(release: changedMlDsa, publicKeyPem: pem),
      isTrue,
    );
    final withoutMlDsa = ServerRelease.fromJson(
      {...entry}..remove('ml_dsa_signature'),
    );
    expect(
      await verifySignedRelease(release: withoutMlDsa, publicKeyPem: pem),
      isTrue,
    );

    // Ed25519 的签名对象是安装包哈希本身：改哈希或者没有公钥都不通过。
    final changedHash = ServerRelease.fromJson({...entry, 'sha256': 'f' * 64});
    expect(
      await verifySignedRelease(release: changedHash, publicKeyPem: pem),
      isFalse,
    );
    expect(
      await verifySignedRelease(release: release, publicKeyPem: ''),
      isFalse,
    );
  });

  test('SHA-256 是小写十六进制的 64 位字符串', () {
    final hash = releaseSha256Hex(utf8.encode('知新'));
    expect(hash, hasLength(64));
    expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(hash), isTrue);
    expect(isReleaseSha256Hex(hash), isTrue);
    expect(isReleaseSha256Hex(hash.toUpperCase()), isFalse);
    expect(isReleaseSha256Hex('${hash}0'), isFalse);
    expect(isReleaseSha256Hex(''), isFalse);
  });

  test('用配对私钥生成的签名可以通过，换一把公钥或改哈希都不通过', () async {
    final algorithm = Ed25519();
    final keyPair = await algorithm.newKeyPair();
    final publicKey = await keyPair.extractPublicKey();
    final pem = _publicKeyPem(publicKey.bytes);
    final hash = releaseSha256Hex(Uint8List.fromList([1, 2, 3, 4]));
    final signature = await algorithm.sign(utf8.encode(hash), keyPair: keyPair);
    final signatureBase64 = base64.encode(signature.bytes);

    expect(
      await verifyReleaseSignature(
        publicKeyPem: pem,
        sha256Hex: hash,
        signatureBase64: signatureBase64,
      ),
      isTrue,
    );

    final otherPair = await Ed25519().newKeyPair();
    final other = await otherPair.extractPublicKey();
    expect(
      await verifyReleaseSignature(
        publicKeyPem: _publicKeyPem(other.bytes),
        sha256Hex: hash,
        signatureBase64: signatureBase64,
      ),
      isFalse,
    );

    final changed = releaseSha256Hex(Uint8List.fromList([1, 2, 3, 5]));
    expect(
      await verifyReleaseSignature(
        publicKeyPem: pem,
        sha256Hex: changed,
        signatureBase64: signatureBase64,
      ),
      isFalse,
    );
  });

  test('公钥为空、格式不对或签名不是 64 字节时按验签失败处理', () async {
    final hash = releaseSha256Hex(utf8.encode('package'));
    final signature = base64.encode(List<int>.filled(64, 7));
    expect(
      await verifyReleaseSignature(
        publicKeyPem: '',
        sha256Hex: hash,
        signatureBase64: signature,
      ),
      isFalse,
    );
    expect(
      await verifyReleaseSignature(
        publicKeyPem:
            '-----BEGIN PUBLIC KEY-----\n不是 base64\n-----END PUBLIC KEY-----',
        sha256Hex: hash,
        signatureBase64: signature,
      ),
      isFalse,
    );
    expect(
      await verifyReleaseSignature(
        publicKeyPem: '',
        sha256Hex: 'abc',
        signatureBase64: signature,
      ),
      isFalse,
    );
    final keyPair = await Ed25519().newKeyPair();
    final publicKey = await keyPair.extractPublicKey();
    expect(
      await verifyReleaseSignature(
        publicKeyPem: _publicKeyPem(publicKey.bytes),
        sha256Hex: hash,
        signatureBase64: base64.encode(List<int>.filled(32, 7)),
      ),
      isFalse,
    );
  });

  group('可信密钥清单', () {
    late _TestSigningKey first;
    late _TestSigningKey second;

    setUpAll(() async {
      first = await _TestSigningKey.generate('release-2026-12');
      second = await _TestSigningKey.generate('release-2027-06');
    });

    test('未配置可信密钥清单时仍按单密钥验签', () async {
      final release = await _signedRelease(first, keyId: '');
      expect(
        await verifySignedRelease(release: release, publicKeyPem: first.pem),
        isTrue,
      );
      final tampered = ServerRelease.fromJson({
        ..._releaseJson(release),
        'sha256': 'f' * 64,
      });
      expect(
        await verifySignedRelease(release: tampered, publicKeyPem: first.pem),
        isFalse,
      );
    });

    test('key_id 指向第二把密钥时按编号选择密钥', () async {
      final release = await _signedRelease(second);
      final trust = _trustJson([_trustEntry(first), _trustEntry(second)]);
      expect(
        await verifySignedRelease(
          release: release,
          publicKeyPem: '',
          releaseTrustJson: trust,
        ),
        isTrue,
      );
      // 同一份签名换成第一把密钥的编号：编号选择生效，不会拿别的密钥通过。
      final wrongId = ServerRelease.fromJson({
        ..._releaseJson(release),
        'key_id': first.id,
      });
      expect(
        await verifySignedRelease(
          release: wrongId,
          publicKeyPem: '',
          releaseTrustJson: trust,
        ),
        isFalse,
      );
    });

    test('key_id 为空时跳过失效密钥并遍历其余有效密钥', () async {
      final now = DateTime.utc(2026, 12, 17);
      final release = await _signedRelease(second, keyId: '');
      final trust = _trustJson([
        _trustEntry(first, revokedAt: DateTime.utc(2020)),
        _trustEntry(second),
      ]);
      expect(
        await verifySignedRelease(
          release: release,
          publicKeyPem: '',
          releaseTrustJson: trust,
          now: now,
        ),
        isTrue,
      );
    });

    test('过期、未生效与已撤销的密钥都拒绝', () async {
      final now = DateTime.utc(2026, 12, 17);
      final release = await _signedRelease(first);

      Future<bool> check(Map<String, Object?> entry) => verifySignedRelease(
        release: release,
        publicKeyPem: '',
        releaseTrustJson: _trustJson([entry]),
        now: now,
      );

      // 失效时刻早于当前时刻：已过期。
      expect(
        await check(_trustEntry(first, notAfter: DateTime.utc(2026, 12, 16))),
        isFalse,
      );
      // 生效时刻晚于当前时刻：未生效。
      expect(
        await check(_trustEntry(first, notBefore: DateTime.utc(2026, 12, 18))),
        isFalse,
      );
      // 撤销时刻已到：已撤销。
      expect(
        await check(_trustEntry(first, revokedAt: DateTime.utc(2026, 12, 17))),
        isFalse,
      );
      // 撤销时刻还没到：仍然有效。
      expect(
        await check(_trustEntry(first, revokedAt: DateTime.utc(2027, 1, 1))),
        isTrue,
      );
    });

    test('未知 key_id 拒绝', () async {
      final release = await _signedRelease(first);
      final unknown = ServerRelease.fromJson({
        ..._releaseJson(release),
        'key_id': 'release-2099-01',
      });
      expect(
        await verifySignedRelease(
          release: unknown,
          publicKeyPem: '',
          releaseTrustJson: _trustJson([_trustEntry(first)]),
        ),
        isFalse,
      );
    });

    test('篡改安装包哈希时拒绝，清单其他字段不在 Ed25519 签名范围', () async {
      final release = await _signedRelease(first);
      final trust = _trustJson([_trustEntry(first)]);

      Future<bool> verify(ServerRelease entry) => verifySignedRelease(
        release: entry,
        publicKeyPem: '',
        releaseTrustJson: trust,
      );

      final changedHash = ServerRelease.fromJson({
        ..._releaseJson(release),
        'sha256': 'f' * 64,
      });
      expect(await verify(changedHash), isFalse, reason: '安装包哈希被改');

      // Ed25519 只签安装包哈希，说明、地址等字段由服务端仍保留的 ML-DSA-65
      // 双签覆盖；客户端 1.0.0 只验哈希，这是 ADR-0154 决定 6 接受的取舍。
      for (final change in <Map<String, Object?>>[
        {'notes': '改过的说明'},
        {'url': 'https://example.test/other.apk'},
        {'build': 7},
        {'min_version': '0.4.0'},
      ]) {
        final tampered = ServerRelease.fromJson({
          ..._releaseJson(release),
          ...change,
        });
        expect(
          await verify(tampered),
          isTrue,
          reason: '${change.keys.join(',')} 不在 Ed25519 签名范围',
        );
      }
    });

    test('ML-DSA 签名缺失或替换不影响 Ed25519 验签', () async {
      final release = await _signedRelease(first);
      final trust = _trustJson([_trustEntry(first)]);
      final replaced = ServerRelease.fromJson({
        ..._releaseJson(release),
        'ml_dsa_signature': '不是 ML-DSA 签名',
      });
      expect(
        await verifySignedRelease(
          release: replaced,
          publicKeyPem: '',
          releaseTrustJson: trust,
        ),
        isTrue,
      );
      final missing = ServerRelease.fromJson(
        {..._releaseJson(release)}..remove('ml_dsa_signature'),
      );
      expect(
        await verifySignedRelease(
          release: missing,
          publicKeyPem: '',
          releaseTrustJson: trust,
        ),
        isTrue,
      );
    });

    test('可信密钥清单格式不对时拒绝，不退回单密钥', () async {
      final release = await _signedRelease(first);
      Future<bool> verify(String trustJson) => verifySignedRelease(
        release: release,
        publicKeyPem: first.pem,
        releaseTrustJson: trustJson,
      );
      expect(await verify('{不是 JSON'), isFalse);
      expect(await verify('{"keys":[]}'), isFalse);
    });

    test('可信密钥清单按服务端格式解析，坏的条目与重复编号跳过', () {
      final keys = parseReleaseTrustKeys(
        _trustJson([
          _trustEntry(first),
          {..._trustEntry(second), 'ed25519_public_key': 'short'},
          {..._trustEntry(second), 'id': first.id},
          {..._trustEntry(second), 'not_after': '不是时间'},
        ]),
      );
      expect(keys, hasLength(1));
      expect(keys.single.id, first.id);
      expect(keys.single.ed25519PublicKey, hasLength(32));
      expect(keys.single.usableAt(DateTime.utc(2026, 12, 17)), isTrue);
    });

    test('信任文件里的 ML-DSA 公钥字段不解析也不影响解析', () {
      final keys = parseReleaseTrustKeys(
        _trustJson([
          {..._trustEntry(first), 'ml_dsa_public_key': '不是公钥'},
          {..._trustEntry(second), 'ml_dsa_public_key': ''},
        ]),
      );
      expect(keys.map((key) => key.id), [first.id, second.id]);
      for (final key in keys) {
        expect(key.ed25519PublicKey, hasLength(32));
      }
    });
  });
}

/// 按 Ed25519 的 SubjectPublicKeyInfo 结构拼一份 PEM，与发版流程产出的格式一致。
String _publicKeyPem(List<int> publicKeyBytes) {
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
  final body = base64.encode([...prefix, ...publicKeyBytes]);
  final lines = <String>[
    for (var start = 0; start < body.length; start += 64)
      body.substring(start, math.min(start + 64, body.length)),
  ];
  return '-----BEGIN PUBLIC KEY-----\n${lines.join('\n')}\n'
      '-----END PUBLIC KEY-----\n';
}

/// 清单里安装包哈希的测试值，所有签名用例共用。
final String _releaseHash = releaseSha256Hex(utf8.encode('zhixin apk bytes'));

/// 测试用发布签名密钥：只有一对 Ed25519 密钥，服务端仍双签但客户端不再使用
/// ML-DSA-65，测试里也不生成它。
class _TestSigningKey {
  _TestSigningKey({
    required this.id,
    required this.ed25519KeyPair,
    required this.ed25519PublicKeyBytes,
  }) : pem = _publicKeyPem(ed25519PublicKeyBytes);

  static Future<_TestSigningKey> generate(String id) async {
    final keyPair = await Ed25519().newKeyPair();
    final publicKey = await keyPair.extractPublicKey();
    return _TestSigningKey(
      id: id,
      ed25519KeyPair: keyPair,
      ed25519PublicKeyBytes: publicKey.bytes,
    );
  }

  final String id;
  final KeyPair ed25519KeyPair;
  final List<int> ed25519PublicKeyBytes;
  final String pem;
}

/// 构造一条由 [key] 签名的清单记录；[keyId] 缺省时写入密钥编号。
///
/// 清单里仍然写入服务端双签的 `ml_dsa_signature` 字段，客户端读到也忽略。
Future<ServerRelease> _signedRelease(
  _TestSigningKey key, {
  String? keyId,
  String notes = '说明',
}) async {
  final json = <String, Object?>{
    'platform': 'android',
    'version': '0.5.0',
    'build': 6,
    'published_at': '2026-12-17',
    'url': 'https://example.test/zhixin-0.5.0.apk',
    'sha256': _releaseHash,
    'signature': '',
    'ml_dsa_signature': '',
    'size': 123,
    'min_version': '0.5.0',
    'notes': notes,
    'key_id': keyId ?? key.id,
  };
  final draft = ServerRelease.fromJson(json);
  final signature = await Ed25519().sign(
    utf8.encode(draft.sha256),
    keyPair: key.ed25519KeyPair,
  );
  json['signature'] = base64.encode(signature.bytes);
  return ServerRelease.fromJson(json);
}

/// 把清单记录还原成 JSON，便于在签名之后篡改个别字段。
Map<String, Object?> _releaseJson(ServerRelease entry) => {
  'platform': entry.platform,
  'version': entry.version,
  'build': entry.build,
  'published_at': entry.publishedAt,
  'url': entry.url,
  'sha256': entry.sha256,
  'signature': entry.signature,
  'ml_dsa_signature': entry.mlDsaSignature,
  'size': entry.size,
  'min_version': entry.minVersion,
  'notes': entry.notes,
  'key_id': entry.keyId,
};

/// 按服务端信任文件的一条密钥格式拼出 JSON。
Map<String, Object?> _trustEntry(
  _TestSigningKey key, {
  DateTime? notBefore,
  DateTime? notAfter,
  DateTime? revokedAt,
}) {
  final entry = <String, Object?>{
    'id': key.id,
    'ed25519_public_key': base64.encode(key.ed25519PublicKeyBytes),
    'not_before': (notBefore ?? DateTime.utc(2020)).toIso8601String(),
    'not_after': (notAfter ?? DateTime.utc(2099)).toIso8601String(),
  };
  if (revokedAt != null) {
    entry['revoked_at'] = revokedAt.toUtc().toIso8601String();
  }
  return entry;
}

/// 拼出与服务端信任文件同格式的完整 JSON。
String _trustJson(List<Map<String, Object?>> keys) =>
    jsonEncode({'keys': keys});
