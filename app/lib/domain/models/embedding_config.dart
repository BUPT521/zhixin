import '../../domain/rules/embedding.dart';

/// 向知新服务发送原文的范围；默认关闭，由用户明确选择。
enum EmbeddingShareScope {
  off('off', '不发送原文'),
  all('all', '本机全部记录'),
  selectedMaterials('materials', '仅选定的材料');

  const EmbeddingShareScope(this.value, this.label);

  final String value;
  final String label;
}

/// 嵌入来源：登录后走知新服务，或者本机哈希。
enum EmbeddingProvider {
  server('server'),
  local('local');

  const EmbeddingProvider(this.value);

  final String value;

  static EmbeddingProvider fromValue(String value) => values.byName(value);
}

/// 语义索引的配置。
///
/// 没有配置或关闭时语义检索不可用，原文与关键词检索照常工作。业务库与向量库
/// 都保存在本机。
///
/// 选择知新服务时只保存服务端的模型名、维度与可发送范围；地址与凭据不存进
/// 配置，每次请求前由账号服务给出服务地址与当前访问令牌，原文经服务端转给
/// 后台配置的提供方。
class EmbeddingConfig {
  const EmbeddingConfig({
    required this.enabled,
    required this.provider,
    this.model = '',
    this.dim = 1024,
    this.shareScope = EmbeddingShareScope.off,
    this.materialIds = const [],
  });

  final bool enabled;

  /// `server`（知新服务）或 `local`（本机哈希，不联网），取值见
  /// [EmbeddingProvider]。
  final String provider;
  final String model;
  final int dim;
  final EmbeddingShareScope shareScope;
  final List<String> materialIds;

  EmbeddingProvider get source => EmbeddingProvider.fromValue(provider);

  /// 知新服务：地址与令牌运行时由账号服务给出。
  bool get usesServer => source == EmbeddingProvider.server;

  /// 会把原文发出本机；可发送范围只对知新服务生效。
  bool get sendsText => usesServer;

  bool get usable =>
      enabled &&
      switch (source) {
        EmbeddingProvider.local => true,
        EmbeddingProvider.server => model.trim().isNotEmpty,
      };

  EmbeddingModelSpec get spec => EmbeddingModelSpec(
    id: provider == 'local' ? 'local-hash-v1' : model.trim(),
    dim: dim,
    provider: provider,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'provider': provider,
    'model': model,
    'dim': dim,
    'share_scope': shareScope.value,
    'material_ids': materialIds,
  };

  static EmbeddingConfig? fromJson(Object? value) {
    if (value
        case {
          'enabled': final bool enabled,
          'provider': final String provider,
          'model': final String model,
          'dim': final int dim,
          'share_scope': final String scope,
          'material_ids': final List ids,
        }
        when value.length == 6 && dim > 0) {
      final shareScope = EmbeddingShareScope.values
          .where((item) => item.value == scope)
          .firstOrNull;
      if (shareScope == null ||
          !EmbeddingProvider.values.any((item) => item.value == provider) ||
          ids.any((id) => id is! String || id.isEmpty)) {
        return null;
      }
      return EmbeddingConfig(
        enabled: enabled,
        provider: provider,
        model: model,
        dim: dim,
        shareScope: shareScope,
        materialIds: ids.cast<String>(),
      );
    }
    return null;
  }
}
