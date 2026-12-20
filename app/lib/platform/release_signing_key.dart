/// 发布清单的 Ed25519 公钥（PEM，SubjectPublicKeyInfo 格式）。
///
/// 官方构建使用 [defaultReleasePublicKeyPem]，构建时可通过
/// `--dart-define=RELEASE_PUBLIC_KEY_PEM="-----BEGIN PUBLIC KEY-----…"` 覆盖。
/// 清单里的 `signature` 由配对的私钥生成，见 app/README.md 的“发布清单签名”。
///
/// 私钥由发版人保管，CI 从仓库 Secret 读取。
const String defaultReleasePublicKeyPem = '''
-----BEGIN PUBLIC KEY-----
MCowBQYDK2VwAyEAS63pfXe08lhGy8oA2I9MI9zWvzDTZnd1G0IRo5OWuWI=
-----END PUBLIC KEY-----
''';

/// 实际使用的公钥：构建参数优先，没有时用内置常量。
const String releasePublicKeyPem = String.fromEnvironment(
  'RELEASE_PUBLIC_KEY_PEM',
  defaultValue: defaultReleasePublicKeyPem,
);

/// 发布清单的可信密钥清单（JSON，与服务端 `ZHIXIN_RELEASE_TRUST_FILE` 同格式）。
///
/// 构建时可通过 `--dart-define=RELEASE_TRUST_JSON=…` 注入，内容是一个 JSON
/// 对象，字段 `keys` 为密钥数组。默认为空，这时按 [releasePublicKeyPem] 使用
/// 单把 Ed25519 密钥；1.0.0 起客户端不再读取 `RELEASE_MLDSA_PUBLIC_KEY`，
/// 服务端信任文件里的 `ml_dsa_public_key` 同样忽略（ADR-0154 决定 6）。
const String releaseTrustJson = String.fromEnvironment('RELEASE_TRUST_JSON');
