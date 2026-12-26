import 'dart:convert';

import 'package:http/http.dart' as http;

import '../domain/models/model_usage.dart';
import '../domain/models/server_models.dart' show ServerProblem;
import '../domain/rules/embedding.dart';

/// 向量不可用：没有配置、请求超时、远端报错或维度不符都抛这个异常。
class EmbeddingUnavailable implements Exception {
  const EmbeddingUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 整个嵌入来源暂时用不了：没有登录、key 被拒（401、403）或者限流与额度用完
/// （429）。这时换一段文本重发也只会得到同样的结果，索引更新据此停下本次
/// 剩余的请求，不再逐条重试。
class EmbeddingSourceUnavailable extends EmbeddingUnavailable {
  const EmbeddingSourceUnavailable(
    super.message, {
    this.canPurchasePoints = false,
  });
  final bool canPurchasePoints;
}

/// 一次嵌入请求要用的接口地址与凭据；由账号服务在每次请求前给出。
typedef EmbeddingEndpoint = ({String endpoint, String apiKey});

/// 嵌入用途：查询向量与进入索引的材料、题目向量分开交给服务端。
///
/// 服务端把 `query` 与 `document` 作为原生模型的输入角色直接交给来源；用途只由
/// 请求体决定，服务端不保存向量（ADR-0133、ADR-0156 决定第 1 条）。
enum EmbeddingPurpose {
  query('query'),
  document('document');

  const EmbeddingPurpose(this.value);

  final String value;
}

/// 嵌入接口的完整地址：前缀加 `/embeddings`。
/// 前缀由账号服务的 `embeddingsEndpoint` 拼出，与对话地址
/// `<服务地址>/v1/llm/responses` 是两条路。
Uri endpointUri(EmbeddingEndpoint target, String path) =>
    Uri.parse('${target.endpoint}$path');

/// 生成一段文本向量的来源；测试用固定向量，设备端没有配置时用本地哈希。
abstract class EmbeddingClient {
  EmbeddingModelSpec get spec;

  /// 是否需要联网发送正文或查询向量；本地特征哈希返回 false。
  bool get usesNetwork => true;

  /// 生成一段文本的向量。
  ///
  /// [purpose] 是这段文本的用途：检索查询用 `query`，材料与题目进入索引用
  /// `document`；服务端据此选择原生模型的输入角色。
  Future<List<double>> embed(String text, {required EmbeddingPurpose purpose});

  /// 一次生成多段文本的向量；默认逐条调用 [embed]，远程来源覆盖为一次请求。
  Future<List<List<double>>> embedBatch(
    List<String> texts, {
    required EmbeddingPurpose purpose,
  }) async {
    final vectors = <List<double>>[];
    for (final text in texts) {
      vectors.add(await embed(text, purpose: purpose));
    }
    return vectors;
  }

  void dispose() {}
}

/// 本地兜底：按字与二元组做特征哈希，不联网，也不需要模型文件。
///
/// 它只能把用词接近的文本放到一起，不能替代中文嵌入模型；没有配置知新服务
/// 时用它保持索引可用，界面与文档都按这个限制说明效果。
class HashingEmbeddingClient extends EmbeddingClient {
  HashingEmbeddingClient({this.dim = 256, String id = 'local-hash-v1'})
    : spec = EmbeddingModelSpec(id: id, dim: dim, provider: 'local');

  @override
  final EmbeddingModelSpec spec;
  final int dim;

  @override
  bool get usesNetwork => false;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
  }) async {
    final vector = List<double>.filled(dim, 0);
    final normalized = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.isEmpty) return vector;
    final chars = normalized.runes.toList(growable: false);
    for (var index = 0; index < chars.length; index++) {
      final rune = chars[index];
      _addFeature(vector, String.fromCharCode(rune), 1);
      if (index + 1 < chars.length) {
        _addFeature(
          vector,
          '${String.fromCharCode(rune)}${String.fromCharCode(chars[index + 1])}',
          1.5,
        );
      }
    }
    return normalizeVector(vector);
  }

  @override
  void dispose() {}

  void _addFeature(List<double> vector, String feature, double weight) {
    var hash = 2166136261;
    for (final byte in utf8.encode(feature)) {
      hash ^= byte;
      hash = (hash * 16777619) & 0xFFFFFFFF;
    }
    final slot = hash % dim;
    final sign = (hash >> 8) & 1 == 1 ? 1.0 : -1.0;
    vector[slot] += sign * weight;
  }
}

/// 知新服务的嵌入：`/embeddings`，只有在用户明确配置并选定了可发送范围时才会
/// 被调用。
///
/// 地址与令牌由 [credentials] 在每次请求前给出，令牌轮换之后不需要重建客户端。
class RemoteEmbeddingClient extends EmbeddingClient {
  RemoteEmbeddingClient({
    required this.spec,
    required this.credentials,
    this.confirmSpend,
    this.lookupTask,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 8),
    this.batchTimeout = const Duration(seconds: 30),
  }) : _http = httpClient ?? http.Client();

  @override
  final EmbeddingModelSpec spec;

  /// 每次请求前取地址与凭据；取不到时（例如还没有登录）应抛
  /// [EmbeddingSourceUnavailable]。
  final Future<EmbeddingEndpoint> Function() credentials;
  final ConfirmSpend? confirmSpend;
  final LookupTask? lookupTask;
  final Duration timeout;

  /// 一次多段请求的等待上限；批量请求的计算时间比单条长。
  final Duration batchTimeout;
  final http.Client _http;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
  }) async {
    final vectors = await _embed([text], timeout, purpose);
    return vectors.first;
  }

  @override
  Future<List<List<double>>> embedBatch(
    List<String> texts, {
    required EmbeddingPurpose purpose,
  }) async {
    if (texts.isEmpty) return const [];
    return _embed(texts, batchTimeout, purpose);
  }

  Future<List<List<double>>> _embed(
    List<String> texts,
    Duration wait,
    EmbeddingPurpose purpose,
  ) async {
    final source = credentials;
    final target = await source();
    final uri = endpointUri(target, '/embeddings');
    final task = UsageTask(purpose.value);
    final step = task.nextStep();
    Future<http.Response> send() {
      final request = http.Request('POST', uri)
        ..headers.addAll(task.headers(step))
        ..followRedirects = false
        ..headers['Content-Type'] = 'application/json'
        // 向量按 JSON 数字读回；接口的默认编码格式是 Base64，这里显式要浮点数。
        ..body = jsonEncode({
          'model': spec.id,
          'input': texts,
          'purpose': purpose.value,
          'encoding_format': 'float',
        });
      if (target.apiKey.isNotEmpty) {
        request.headers['Authorization'] = 'Bearer ${target.apiKey}';
      }
      // 索引刷新与补算可以等，标成后台批次；检索查询是用户正在等的，按前台处理。
      // 服务端据此先压缩后台批次，前台请求不会被导入挤掉。
      request.headers['X-Zhixin-Workload'] =
          purpose == EmbeddingPurpose.document ? 'batch' : 'query';
      return _http.send(request).then(http.Response.fromStream).timeout(wait);
    }

    var response = await send();
    // 后台没有弹窗授权入口。用户发起的查询在本次同意后只重发一次。
    if (response.statusCode == 429 &&
        purpose == EmbeddingPurpose.query &&
        confirmSpend != null) {
      num? estimate;
      try {
        if (jsonDecode(utf8.decode(response.bodyBytes)) case {
          'code': 'quota_exceeded',
          'extra': {'reason': 'consent', 'estimated_points': final num n},
        }) {
          estimate = n;
        }
      } on FormatException {
        // 其余错误由 _failure 统一呈现。
      }
      if (await task.authorize(estimate, confirmSpend)) response = await send();
    }
    if (response.statusCode == 409) {
      try {
        await lookupTask?.call(task.id);
      } catch (_) {
        // 状态待核时保留全文结果，不再拆批重试。
      }
      throw const EmbeddingSourceUnavailable('请在账号页核对本次请求的积分明细');
    }
    if (response.statusCode != 200) {
      throw _failure(response);
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map) throw const EmbeddingUnavailable('嵌入服务返回的格式不对');
    final data = decoded['data'];
    if (data is! List || data.isEmpty) {
      throw const EmbeddingUnavailable('嵌入服务没有返回向量');
    }
    if (data.length != texts.length) {
      throw const EmbeddingUnavailable('嵌入服务返回的向量条数不对');
    }
    final vectors = List<List<double>?>.filled(texts.length, null);
    var next = 0;
    for (final item in data) {
      if (item is! Map) {
        throw const EmbeddingUnavailable('嵌入服务返回的格式不对');
      }
      final raw = item['embedding'];
      if (raw is! List) throw const EmbeddingUnavailable('嵌入服务没有返回向量');
      final vector = <double>[];
      for (final value in raw) {
        final number = value is num ? value.toDouble() : null;
        if (number == null) throw const EmbeddingUnavailable('向量里有非数字');
        vector.add(number);
      }
      if (vector.length != spec.dim) {
        throw EmbeddingUnavailable('向量维度为 ${vector.length}，配置的是 ${spec.dim}');
      }
      final index = item['index'];
      // 序号要么不写、按返回顺序落位，要么是范围内的整数：`1.5` 或越界的
      // 序号说明返回内容与请求对不上，不能截断成某个槽位悄悄放进去。
      final int? declared;
      if (index == null) {
        declared = null;
      } else if (index is int && index >= 0 && index < texts.length) {
        declared = index;
      } else {
        throw const EmbeddingUnavailable('嵌入服务返回的序号不是范围内的整数');
      }
      final slot = declared ?? next;
      next = slot + 1;
      if (vectors[slot] != null) {
        throw const EmbeddingUnavailable('嵌入服务返回了重复的序号');
      }
      vectors[slot] = normalizeVector(vector);
    }
    if (vectors.any((vector) => vector == null)) {
      throw const EmbeddingUnavailable('嵌入服务没有返回全部向量');
    }
    return [for (final vector in vectors) vector!];
  }

  /// 非 200 的响应：401、403、429 说明整个来源暂时用不了，其余只算这一次失败。
  ///
  /// 知新服务与提供方的错误体都按 problem+json 的 `code` 区分额度用完；错误体
  /// 里可能带着打码的 key，不放进异常信息。
  static EmbeddingUnavailable _failure(http.Response response) {
    final status = response.statusCode;
    String? code;
    var extra = const <String, Object?>{};
    try {
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      if (body is Map<String, dynamic>) {
        if (body['code'] case final String value) code = value;
        if (body['extra'] case final Map<String, dynamic> values) {
          extra = values;
        }
      }
    } catch (_) {
      // 错误体不是 JSON 时只按状态码判断。
    }
    if (code == 'quota_exceeded') {
      final problem = ServerProblem(
        code: 'quota_exceeded',
        status: status,
        extra: extra,
      );
      return EmbeddingSourceUnavailable(
        problem.userMessage,
        canPurchasePoints: problem.canPurchasePoints,
      );
    }
    if (code == 'contact_unverified') {
      return const EmbeddingSourceUnavailable('邮箱尚未验证，暂时不能使用托管嵌入，请联系服务管理员');
    }
    return switch (status) {
      401 || 403 => EmbeddingSourceUnavailable('嵌入服务拒绝了凭据（$status）'),
      429 => const EmbeddingSourceUnavailable('嵌入服务限流（429），请稍后再试'),
      _ => EmbeddingUnavailable('嵌入服务返回 $status'),
    };
  }

  @override
  void dispose() => _http.close();
}
