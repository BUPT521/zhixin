import 'dart:math' as math;

/// 单步输出的最高上限，实际请求还受模型上下文配置约束。这个数字与服务端
/// `llmproxy` 的 `maxOutputTokens` 相同，一端改动要同时改另一端，否则服务端
/// 会按 `max_output_tokens` 超出范围回 400（ADR-0055）。
const int buddyMaxOutputTokens = 32768;

/// 单步输出的最低下限，与服务端 `minOutputTokens` 相同。Context windows
/// 配得很小时，按四分之一算出的输出上限会落到 16 以下，服务端按这个下界回
/// 400，所以请求前先抬到 16；两个数字不一致时，客户端发出的请求必然被拒。
const int buddyMinOutputTokens = 16;

/// 模型配置：只记用户可选的模型名、上下文上限与图片开关。
///
/// 客户端只用“知新服务”：接口地址在运行时由账号服务按 `<服务地址>` 拼出，对话
/// 走 `/v1/llm/responses`，嵌入走 `/v1/llm/embeddings`（ADR-0052）；访问令牌代替
/// key 临时填进请求，两者都不写进本机配置。令牌过期、退出登录或没有登录时不发
/// 模型请求，回答按调用失败说明并给出登录与重试入口（ADR-0008、ADR-0009）。
class LlmConfig {
  const LlmConfig({
    this.model = defaultModel,
    this.allowImages = true,
    this.contextWindowTokens = defaultContextWindowTokens,
    this.apiKey = '',
    this.endpoint = '',
    this.identityEpoch,
  });

  /// 默认模型名与服务端管理后台的对外模型名一致；后台改名时两边一起改。
  static const String defaultModel = 'zhixin-chat';
  static const int defaultContextWindowTokens = 65536;

  /// 上下文上限可以填的最大值，与默认值一致：模型的上下文窗口是 64K，填得
  /// 更大只会让请求超出模型与服务端的实际能力。小于 1 的值按 1 处理。
  static const int maxContextWindowTokens = defaultContextWindowTokens;

  /// 把上下文上限夹在允许的区间里，避免发出超出模型窗口能力的请求。
  static int clampContextWindow(int tokens) =>
      math.min(math.max(tokens, 1), maxContextWindowTokens);

  /// 模型名；留空即视为没有配置。
  final String model;

  /// 是否允许把原题图片发给模型；关闭后只能手填或纯文字讲题。
  final bool allowImages;
  final int contextWindowTokens;

  /// 请求用的访问令牌与完整接口地址，只由账户服务在发请求前补上，随配置
  /// 保存的那一份始终为空。
  final String apiKey;
  final String endpoint;

  /// 仅在本机用于核对当前登录身份，正常刷新访问令牌不会改变它。
  /// 未标明身份的配置不能根据地址相同就推断新令牌仍属于本次请求。
  final int? identityEpoch;

  bool sameAuthorizationAs(LlmConfig other) =>
      endpoint == other.endpoint &&
      identityEpoch == other.identityEpoch &&
      (identityEpoch != null || apiKey == other.apiKey);

  /// 单步输出上限：上下文上限的四分之一，夹在服务端接受的 16 到 32768 之间。
  /// 上下文上限配得很小时取 16，而不是按四分之一算出个位数被服务端拒绝。
  int get outputTokenLimit => math.min(
    buddyMaxOutputTokens,
    math.max(buddyMinOutputTokens, contextWindowTokens ~/ 4),
  );

  /// 填了模型名才算配置好；能不能真正发出请求还要看当前账号是否登录。
  bool get isConfigured => model.trim().isNotEmpty;

  LlmConfig copyWith({
    String? model,
    bool? allowImages,
    int? contextWindowTokens,
    String? apiKey,
    String? endpoint,
    int? identityEpoch,
  }) {
    return LlmConfig(
      model: model ?? this.model,
      allowImages: allowImages ?? this.allowImages,
      contextWindowTokens: clampContextWindow(
        contextWindowTokens ?? this.contextWindowTokens,
      ),
      apiKey: apiKey ?? this.apiKey,
      endpoint: endpoint ?? this.endpoint,
      identityEpoch: identityEpoch ?? this.identityEpoch,
    );
  }

  /// 只保存用户可选的几项；令牌与地址随请求走，不进 Keystore。
  Map<String, String> toJson() => {
    'model': model,
    'allow_images': allowImages ? '1' : '0',
    'context_window_tokens': contextWindowTokens.toString(),
  };

  factory LlmConfig.fromJson(Map<String, Object?> json) {
    final model = json['model'];
    final images = json['allow_images'];
    final tokens = json['context_window_tokens'];
    final window = tokens is String ? int.tryParse(tokens) : null;
    if (json.length != 3 ||
        model is! String ||
        (images != '0' && images != '1') ||
        window == null ||
        window < 1) {
      throw const FormatException('模型配置格式不正确');
    }
    return LlmConfig(
      model: model,
      allowImages: images == '1',
      contextWindowTokens: clampContextWindow(window),
    );
  }
}

/// 本次操作已读取的配置，允许明确区分“已读取但未配置”和“尚未读取”。
class LlmConfigSnapshot {
  const LlmConfigSnapshot(this.value);

  final LlmConfig? value;
}

/// key 的落点；测试里换成内存实现，不碰平台通道。
abstract interface class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// 读 Keystore 本身失败（不是没配置）。上层可以沿用上一次读到的配置，
/// 不要把一次读取失败当成“没有配置”。
class LlmConfigReadFailure implements Exception {
  const LlmConfigReadFailure(this.cause);

  final Object cause;

  @override
  String toString() => '读取模型配置失败：$cause';
}
