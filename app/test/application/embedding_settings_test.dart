import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/application/embedding_client.dart';
import 'package:zhixin/application/embedding_settings.dart';
import 'package:zhixin/application/search_index_service.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/vector/embedding_config_store.dart';
import 'package:zhixin/domain/models/embedding_config.dart';

import '../support/memory_vector_index.dart';
import '../support/direct_vector_store.dart';

import 'package:zhixin/domain/rules/embedding.dart';

import '../support/test_db.dart';

/// 语义索引配置的入口：保存一次同时写入存储并换掉嵌入来源，页面不再分别调用
/// 数据层与 `AppScopeState`。
void main() {
  test('配置缺项、包含额外字段或来源无效时不启用嵌入', () {
    final saved = const EmbeddingConfig(
      enabled: true,
      provider: 'server',
      model: 'zhixin-embedding',
      shareScope: EmbeddingShareScope.all,
    ).toJson();
    for (final invalid in [
      for (final key in saved.keys) {...saved}..remove(key),
      {...saved, 'provider': 'remote'},
      {...saved, 'share_scope': 'unknown'},
      {...saved, 'dim': 0},
      {
        ...saved,
        'material_ids': ['a', 1],
      },
      {...saved, 'text_version': 'unknown'},
    ]) {
      final config = EmbeddingConfig.fromJson(invalid);
      expect(config, isNull);
      expect(embeddingRuntime(config).client, isNull);
    }
  });

  test('保存配置时写入存储并应用，停用后索引按未配置处理', () async {
    final db = await openTestDb();
    final spec = EmbeddingModelSpec(
      id: 'local-hash-v1',
      dim: 4,
      provider: 'local',
    );
    final index = SearchIndexService(
      repository: EvidenceRepository(db),
      indexPath: '',
      storeOpener: (_) async => DirectVectorStore(MemoryVectorIndex(spec)),
    );
    final service = EmbeddingSettingsService(
      store: EmbeddingConfigStore(_MemorySecrets()),
      index: index,
    );

    await service.save(
      const EmbeddingConfig(enabled: true, provider: 'local', dim: 4),
    );
    expect(service.current?.dim, 4);
    expect(service.configured, isTrue);
    expect((await service.read())?.provider, 'local');

    await service.save(
      const EmbeddingConfig(enabled: false, provider: 'local'),
    );
    expect(service.configured, isFalse);
    expect((await service.read())?.enabled, isFalse);

    await index.close();
    await db.close();
  });

  test('知新服务作为嵌入来源：只要模型名，地址与令牌运行时取，索引键单独区分', () async {
    const config = EmbeddingConfig(
      enabled: true,
      provider: 'server',
      model: 'zhixin-embedding',
      dim: 4,
      shareScope: EmbeddingShareScope.all,
    );
    expect(config.usesServer, isTrue);
    expect(config.sendsText, isTrue);
    expect(config.usable, isTrue);
    expect(config.spec.indexKey, startsWith('server:zhixin-embedding|4|'));
    // 模型名缺省时维度与来源照旧可读，但这一来源不可用。
    expect(
      const EmbeddingConfig(enabled: true, provider: 'server').usable,
      isFalse,
    );

    final restored = EmbeddingConfig.fromJson(config.toJson())!;
    expect(restored.provider, 'server');
    expect(restored.model, 'zhixin-embedding');
    expect(restored.shareScope, EmbeddingShareScope.all);
    // 测试装配没有给账号服务时，知新服务按不可用处理，不会退回别的地址。
    expect(embeddingRuntime(config).client, isNull);

    var asked = 0;
    final runtime = embeddingRuntime(
      config,
      serverEndpoint: () async {
        asked++;
        return (endpoint: 'http://server.test/v1/llm', apiKey: 'token');
      },
    );
    expect(runtime.client, isA<RemoteEmbeddingClient>());
    expect(runtime.client!.spec.provider, 'server');
    expect(asked, 0, reason: '构造时不取令牌，请求时才取');
    runtime.client!.dispose();
  });

  test('知新服务发送范围先按来源类型筛选，再叠加用户选定的材料', () async {
    SemanticSource source(
      String kind, {
      String id = 'one',
      String? materialId,
    }) => SemanticSource(
      locator: SemanticLocator(
        kind: kind,
        sourceKey: '$kind/$id',
        materialId: materialId,
      ),
      content: '',
      sourceVersion: '',
    );

    final all = embeddingRuntime(
      const EmbeddingConfig(
        enabled: true,
        provider: 'server',
        model: 'zhixin-embedding',
        dim: 4,
        shareScope: EmbeddingShareScope.all,
      ),
      serverEndpoint: () async =>
          (endpoint: 'http://server.test/v1/llm', apiKey: 'token'),
    );
    addTearDown(all.client!.dispose);
    final canSendAll = all.canSend!;
    expect(canSendAll(source('material_page', materialId: 'm1')), isTrue);
    expect(canSendAll(source('question', materialId: 'm1')), isTrue);
    expect(
      canSendAll(source('message', materialId: 'm1')),
      isFalse,
      reason: '讨论消息即使属于允许发送的材料，也不参与远程嵌入',
    );
    expect(
      canSendAll(source('answer', materialId: 'm1')),
      isFalse,
      reason: '已提交作答只保留在本机全文索引里',
    );

    final selected = embeddingRuntime(
      const EmbeddingConfig(
        enabled: true,
        provider: 'server',
        model: 'zhixin-embedding',
        dim: 4,
        shareScope: EmbeddingShareScope.selectedMaterials,
        materialIds: ['m1'],
      ),
      serverEndpoint: () async =>
          (endpoint: 'http://server.test/v1/llm', apiKey: 'token'),
    );
    addTearDown(selected.client!.dispose);
    final canSendSelected = selected.canSend!;
    expect(canSendSelected(source('material_page', materialId: 'm1')), isTrue);
    expect(canSendSelected(source('question', materialId: 'm1')), isTrue);
    expect(
      canSendSelected(source('material_page', id: 'two', materialId: 'm2')),
      isFalse,
    );
    expect(
      canSendSelected(source('question', id: 'two', materialId: 'm2')),
      isFalse,
    );
    expect(
      canSendSelected(source('question', id: 'unassigned')),
      isFalse,
      reason: '没有材料归属的来源不能借“仅选定材料”的范围发送',
    );

    final off = embeddingRuntime(
      const EmbeddingConfig(
        enabled: true,
        provider: 'server',
        model: 'zhixin-embedding',
        dim: 4,
        shareScope: EmbeddingShareScope.off,
      ),
      serverEndpoint: () async =>
          (endpoint: 'http://server.test/v1/llm', apiKey: 'token'),
    );
    addTearDown(off.client!.dispose);
    expect(off.canSend!(source('material_page', materialId: 'm1')), isFalse);
    expect(off.canSend!(source('question', materialId: 'm1')), isFalse);
  });
}

class _MemorySecrets implements SecretStore {
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}
