import 'dart:typed_data';

import '../../domain/rules/embedding.dart';
import 'vector_index.dart';

/// 界面线程与后台索引线程之间的协议：一条语句一个请求类，一项结果一个响应类。
///
/// 以前请求是 `{'id': id, 'op': op, 'args': args}`，后台按 `args[0]`、`args[1]`
/// 取值：参数顺序只能靠两边记住，形状不对的回包在界面侧被直接丢弃，对应的
/// 等待方永远不返回。现在参数都有名字，编解码只有这一个文件，认不出的回包由
/// 界面侧按失败处理。
sealed class VectorRequest {
  const VectorRequest(this.id);

  /// 请求编号：界面侧按它把回包交回对应的等待方。
  final int id;

  /// 线上格式：编号、操作名与具名字段。
  Map<String, Object?> encode();

  /// 从线上格式解出请求；形状不对或操作名不认识时抛 [FormatException]。
  ///
  /// 后台线程捕获这个异常并按同一个编号回一条失败，等待方因此不会永久挂起。
  static VectorRequest decode(Object? message) {
    if (message is! Map) throw const FormatException('请求不是键值表');
    final id = message['id'];
    if (id is! int) throw const FormatException('请求缺少编号');
    return switch (message['op']) {
      'entryCount' => EntryCountRequest(id),
      'sourceCount' => SourceCountRequest(id),
      'indexedSources' => IndexedSourcesRequest(id, _strings(message['keys'])),
      'meta' => MetaRequest(id, _string(message['key'])),
      'setMeta' => SetMetaRequest(
        id,
        _string(message['key']),
        _string(message['value']),
      ),
      'finishRefresh' => FinishRefreshRequest(
        id,
        _string(message['builtAt']),
        _int(message['sourceCount']),
        _int(message['writtenEntries']),
        removedEntries: message['removedEntries'] == null
            ? 0
            : _int(message['removedEntries']),
      ),
      'replaceSource' => ReplaceSourceRequest(
        id,
        _string(message['locatorJson']),
        _string(message['sourceVersion']),
        _strings(message['chunks']),
        _strings(message['hashes']),
        _vectors(message['vectors']),
        _string(message['createdAt']),
        previousChunks: message['previousChunks'] == null
            ? null
            : _int(message['previousChunks']),
      ),
      'writeSources' => WriteSourcesRequest(id, _writes(message['writes'])),
      'pruneSources' => PruneSourcesRequest(id, _strings(message['keep'])),
      'search' => SearchRequest(
        id,
        _f32Vector(message['query']),
        _int(message['k']),
        decodePrefilter(message['prefilter']),
      ),
      'searchText' => SearchTextRequest(
        id,
        _string(message['text']),
        _int(message['k']),
        decodePrefilter(message['prefilter']),
        includeContent: message['includeContent'] != false,
      ),
      'searchHybrid' => SearchHybridRequest(
        id,
        _string(message['text']),
        _f32Vector(message['query']),
        _int(message['k']),
        decodePrefilter(message['prefilter']),
      ),
      'clear' => ClearRequest(id),
      'close' => CloseRequest(id),
      final Object? op => throw FormatException('未知的向量索引操作：$op'),
    };
  }
}

final class EntryCountRequest extends VectorRequest {
  const EntryCountRequest(super.id);

  @override
  Map<String, Object?> encode() => {'id': id, 'op': 'entryCount'};
}

final class SourceCountRequest extends VectorRequest {
  const SourceCountRequest(super.id);

  @override
  Map<String, Object?> encode() => {'id': id, 'op': 'sourceCount'};
}

final class IndexedSourcesRequest extends VectorRequest {
  const IndexedSourcesRequest(super.id, this.keys);

  final List<String> keys;

  @override
  Map<String, Object?> encode() => {
    'id': id,
    'op': 'indexedSources',
    'keys': keys,
  };
}

final class MetaRequest extends VectorRequest {
  const MetaRequest(super.id, this.key);

  final String key;

  @override
  Map<String, Object?> encode() => {'id': id, 'op': 'meta', 'key': key};
}

final class SetMetaRequest extends VectorRequest {
  const SetMetaRequest(super.id, this.key, this.value);

  final String key;
  final String value;

  @override
  Map<String, Object?> encode() => {
    'id': id,
    'op': 'setMeta',
    'key': key,
    'value': value,
  };
}

final class FinishRefreshRequest extends VectorRequest {
  const FinishRefreshRequest(
    super.id,
    this.builtAt,
    this.sourceCount,
    this.writtenEntries, {
    this.removedEntries = 0,
  });

  final String builtAt;
  final int sourceCount;
  final int writtenEntries;

  /// 这一次刷新删除的片段条数；与 [writtenEntries] 一起决定要不要合并段。
  final int removedEntries;

  @override
  Map<String, Object?> encode() => {
    'id': id,
    'op': 'finishRefresh',
    'builtAt': builtAt,
    'sourceCount': sourceCount,
    'writtenEntries': writtenEntries,
    'removedEntries': removedEntries,
  };
}

final class ReplaceSourceRequest extends VectorRequest {
  const ReplaceSourceRequest(
    super.id,
    this.locatorJson,
    this.sourceVersion,
    this.chunks,
    this.hashes,
    this.vectors,
    this.createdAt, {
    this.previousChunks,
  });

  /// 来源定位的线上写法：背景线程按它写 `source_key`、`kind` 与 `material_id`
  /// 三个标量字段，不把这份 JSON 存进 collection。
  final String locatorJson;
  final String sourceVersion;
  final List<String> chunks;
  final List<String> hashes;
  final List<List<double>> vectors;
  final String createdAt;

  /// 写入之前索引里这个来源的片段数；为空时由后台线程自行读取。
  final int? previousChunks;

  @override
  Map<String, Object?> encode() => {
    'id': id,
    'op': 'replaceSource',
    'locatorJson': locatorJson,
    'sourceVersion': sourceVersion,
    'chunks': chunks,
    'hashes': hashes,
    'vectors': vectors,
    'previousChunks': previousChunks,
    'createdAt': createdAt,
  };
}

/// 窗口批量写入；线上格式与 [ReplaceSourceRequest] 的单个来源相同，只是排成
/// 一个列表，向量已经单位化并改用 [Float32List]，跨线程的字节数减半。
final class WriteSourcesRequest extends VectorRequest {
  const WriteSourcesRequest(super.id, this.writes);

  final List<VectorSourceWrite> writes;

  @override
  Map<String, Object?> encode() => {
    'id': id,
    'op': 'writeSources',
    'writes': [
      for (final write in writes)
        {
          'locatorJson': VectorIndex.jsonOf(write.locator),
          'sourceVersion': write.sourceVersion,
          'chunks': write.chunks,
          'hashes': write.hashes,
          'vectors': write.vectors,
          'previousChunks': write.previousChunks,
          'createdAt': write.createdAt,
          'normalized': write.normalized,
        },
    ],
  };
}

final class PruneSourcesRequest extends VectorRequest {
  const PruneSourcesRequest(super.id, this.keep);

  final List<String> keep;

  @override
  Map<String, Object?> encode() => {
    'id': id,
    'op': 'pruneSources',
    'keep': keep,
  };
}

final class SearchRequest extends VectorRequest {
  SearchRequest(super.id, this.query, this.k, this.prefilter);

  /// 查询向量；跨线程按 [Float32List] 传，字节数是 `List<double>` 的一半。
  final Float32List query;
  final int k;
  final VectorPrefilter? prefilter;

  @override
  Map<String, Object?> encode() => {
    'id': id,
    'op': 'search',
    'query': query,
    'k': k,
    'prefilter': encodePrefilter(prefilter),
  };
}

final class SearchTextRequest extends VectorRequest {
  const SearchTextRequest(
    super.id,
    this.text,
    this.k,
    this.prefilter, {
    this.includeContent = true,
  });

  final String text;
  final int k;
  final VectorPrefilter? prefilter;

  /// 是否取回正文；生产检索传 false，只有契约测试需要正文。
  final bool includeContent;

  @override
  Map<String, Object?> encode() => {
    'id': id,
    'op': 'searchText',
    'text': text,
    'k': k,
    'prefilter': encodePrefilter(prefilter),
    'includeContent': includeContent,
  };
}

/// 混合检索：全文与向量两路候选由后台线程交给引擎按 RRF 融合。
///
/// 查询向量跨线程按 [Float32List] 传；空列表表示没有向量一路，[text] 为空
/// 表示没有全文一路，两路都空时后台直接返回空列表。
final class SearchHybridRequest extends VectorRequest {
  SearchHybridRequest(super.id, this.text, this.query, this.k, this.prefilter);

  final String text;
  final Float32List query;

  /// 每一路子查询取的候选数，也是融合后返回的条数。
  final int k;
  final VectorPrefilter? prefilter;

  @override
  Map<String, Object?> encode() => {
    'id': id,
    'op': 'searchHybrid',
    'text': text,
    'query': query,
    'k': k,
    'prefilter': encodePrefilter(prefilter),
  };
}

final class ClearRequest extends VectorRequest {
  const ClearRequest(super.id);

  @override
  Map<String, Object?> encode() => {'id': id, 'op': 'clear'};
}

final class CloseRequest extends VectorRequest {
  const CloseRequest(super.id);

  @override
  Map<String, Object?> encode() => {'id': id, 'op': 'close'};
}

/// 后台线程的回包：成功带结果，失败带说明与调用栈。
sealed class VectorResponse {
  const VectorResponse(this.id);

  final int id;

  Map<String, Object?> encode();

  /// 从线上格式解出回包；认不出的形状返回空，由界面侧按失败处理。
  static VectorResponse? decode(Object? message) {
    if (message is! Map) return null;
    final id = message['id'];
    if (id is! int) return null;
    if (message['ok'] == true) {
      return VectorSuccess(id, message['value']);
    }
    final error = message['error'];
    if (error == null) return null;
    return VectorFailure(id, '$error', '${message['stack'] ?? ''}');
  }
}

final class VectorSuccess extends VectorResponse {
  const VectorSuccess(super.id, this.value);

  final Object? value;

  @override
  Map<String, Object?> encode() => {'id': id, 'ok': true, 'value': value};
}

final class VectorFailure extends VectorResponse {
  const VectorFailure(super.id, this.message, this.stack);

  final String message;
  final String stack;

  @override
  Map<String, Object?> encode() => {
    'id': id,
    'ok': false,
    'error': message,
    'stack': stack,
  };
}

/// 预过滤条件的线上格式；检索请求里带着它，编解码与请求放在同一个文件。
Map<String, Object?>? encodePrefilter(VectorPrefilter? prefilter) =>
    switch (prefilter) {
      null => null,
      MaterialVectorPrefilter(:final materialId) => {
        'kind': 'material',
        'materialId': materialId,
      },
      ConversationVectorPrefilter(:final conversationId, :final sourceKeys) => {
        'kind': 'conversation',
        'conversationId': conversationId,
        'sourceKeys': sourceKeys.toList(growable: false),
      },
      SourceKeysVectorPrefilter(:final sourceKeys) => {
        'kind': 'sourceKeys',
        'sourceKeys': sourceKeys.toList(growable: false),
      },
    };

/// 解出预过滤条件；空值表示不限范围，类型不认识时抛 [FormatException]。
VectorPrefilter? decodePrefilter(Object? value) {
  if (value == null) return null;
  if (value is! Map) throw const FormatException('预过滤条件不是键值表');
  return switch (value['kind']) {
    'material' => MaterialVectorPrefilter(_string(value['materialId'])),
    'conversation' => ConversationVectorPrefilter(
      conversationId: value['conversationId'] as String?,
      sourceKeys: _strings(value['sourceKeys']).toSet(),
    ),
    'sourceKeys' => SourceKeysVectorPrefilter(_strings(value['sourceKeys'])),
    final Object? kind => throw FormatException('未知的向量索引预过滤类型：$kind'),
  };
}

String _string(Object? value) {
  if (value is String) return value;
  throw FormatException('应为字符串，实际是 $value');
}

int _int(Object? value) {
  if (value is int) return value;
  throw FormatException('应为整数，实际是 $value');
}

List<String> _strings(Object? value) {
  if (value is List) return value.cast<String>();
  throw FormatException('应为字符串列表，实际是 $value');
}

List<double> _doubles(Object? value) {
  if (value is List) return value.cast<double>();
  throw FormatException('应为数值列表，实际是 $value');
}

List<List<double>> _vectors(Object? value) {
  if (value is! List) throw FormatException('应为向量列表，实际是 $value');
  return [for (final vector in value) _doubles(vector)];
}

/// 解出窗口批量写入的来源列表；向量按 [Float32List] 收下，已经是这个类型的
/// 直接复用缓冲，形状不对时按格式错误拒绝。
List<VectorSourceWrite> _writes(Object? value) {
  if (value is! List) throw FormatException('应为来源写入列表，实际是 $value');
  return [
    for (final row in value)
      if (row is Map)
        VectorSourceWrite(
          locator: _locator(_string(row['locatorJson'])),
          sourceVersion: _string(row['sourceVersion']),
          previousChunks: _int(row['previousChunks']),
          createdAt: _string(row['createdAt']),
          chunks: _strings(row['chunks']),
          hashes: _strings(row['hashes']),
          vectors: _f32Vectors(row['vectors']),
          normalized: row['normalized'] == true,
        )
      else
        throw FormatException('应为来源写入对象，实际是 $row'),
  ];
}

List<Float32List> _f32Vectors(Object? value) {
  if (value is! List) throw FormatException('应为向量列表，实际是 $value');
  return [
    for (final vector in value)
      if (vector is Float32List)
        vector
      else
        Float32List.fromList(_doubles(vector)),
  ];
}

/// 解出一个 [Float32List]；已经是这个类型时直接复用缓冲，不复制。
///
/// 逐元素检查类型：`List.cast<double>()` 是惰性的，错误会推迟到构造
/// `Float32List` 时以 `_TypeError` 抛出来，调用方按格式错误处理的约定就断了。
Float32List _f32Vector(Object? value) {
  if (value is Float32List) return value;
  if (value is! List) throw FormatException('应为向量，实际是 $value');
  final result = Float32List(value.length);
  for (var index = 0; index < value.length; index++) {
    final item = value[index];
    if (item is! num) throw FormatException('向量元素不是数字：$item');
    result[index] = item.toDouble();
  }
  return result;
}

SemanticLocator _locator(String raw) {
  final locator = SemanticLocator.fromJson(raw);
  if (locator == null) throw const FormatException('来源定位信息无法解析');
  return locator;
}
