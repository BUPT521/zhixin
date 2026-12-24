import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import '../db/root_zone.dart';
import '../../domain/rules/embedding.dart';
import 'vector_index.dart';
import 'vector_protocol.dart';
import 'vector_store.dart';
import 'zvec_vector_index.dart';

/// 后台 isolate 里的索引句柄。
///
/// zvec 的句柄与原生内存只存在于后台线程，界面线程发送写入与查询请求、等待
/// 结果，因此打开索引、建表与检索都不会占用界面帧。所有请求按发送顺序执行，
/// 同一时刻只有一个线程碰这份索引。文本 collection 与向量 collection 各用
/// 一个句柄，各自一个后台线程与一个目录。
///
/// 跨线程的请求与回包格式见 [VectorRequest] 与 [VectorResponse]：一条语句一个
/// 类，参数有名字，编解码只在那一个文件里；认不出的回包按失败交回等待方。
class IsolateVectorStore implements VectorStore {
  IsolateVectorStore._(this.spec, this._path);

  final String _path;
  static final _draining = <IsolateVectorStore>{};
  static final _opening = <String, Future<void>>{};
  bool _timedOut = false;

  // 同一路径的另一位调用方可能已经开始关闭。正常关闭时共享退出通知，
  // 只有超时且仍未退出的线程才会阻止再次打开或替换目录。
  static Future<void> waitForRelease(String path) async {
    while (_opening.containsKey(path)) {
      await _opening[path];
    }
    final pending = _draining.where((store) => store._path == path).toList();
    for (final store in pending) {
      if (store._timedOut) {
        throw TimeoutException('后台索引仍在关闭，请稍后重试');
      }
      await runWithRealAsync(
        () => store._exited.future.timeout(store._closeTimeout),
      );
    }
  }

  /// 测试用，在真实端口上模拟无法返回的操作，返回恢复线程的回调。
  void Function() pauseWorkerForTest(Duration timeout) {
    _closeTimeout = timeout;
    final capability = _isolate.pause();
    return () => _isolate.resume(capability);
  }

  Duration _closeTimeout = const Duration(seconds: 5);

  @override
  final EmbeddingModelSpec spec;

  /// 后台线程已经退出时句柄不再可用；服务侧据此丢弃句柄重开索引。
  @override
  bool get closed => _closed;

  late final SendPort _commands;
  late final Isolate _isolate;
  final Map<int, Completer<Object?>> _pending = {};
  int _nextId = 1;
  bool _closed = false;
  Future<void>? _closing;
  final Completer<void> _exited = Completer<void>();

  /// 打开索引；引擎初始化、打开 collection 与建表都在后台线程完成。
  ///
  /// [path] 是这一份 collection 的根目录：文本 collection 用
  /// `filesDir/vector_index/text`，向量 collection 用
  /// `filesDir/vector_index/vector`。[logDirectory] 给出时把 zvec 的错误日志写进
  /// 缓存目录。索引结构损坏被重建时，[onRebuild] 在界面线程收到一次说明，用于
  /// 写本机诊断记录。
  static Future<IsolateVectorStore> open({
    required String path,
    required EmbeddingModelSpec spec,
    String? logDirectory,
    void Function(String reason)? onRebuild,
  }) => runWithRealAsync(() async {
    while (_opening.containsKey(path) ||
        _draining.any((store) => store._path == path)) {
      await waitForRelease(path);
    }
    final openGate = Completer<void>();
    _opening[path] = openGate.future;
    final responses = ReceivePort();
    final control = ReceivePort();
    final store = IsolateVectorStore._(spec, path);
    final ready = Completer<void>();
    String? rebuiltReason;
    SendPort? exitListener;

    final responsesSubscription = responses.listen((message) {
      if (!ready.isCompleted) {
        if (message is Map && message['ready'] == true) {
          final commands = message['commands'];
          if (commands is SendPort) {
            store._commands = commands;
            // Android 重建任务时，旧引擎可能来不及执行 dispose。界面退出后
            // 仍让后台线程按队列关库，否则同进程的新引擎一直拿不到索引锁。
            Isolate.current.addOnExitListener(
              commands,
              response: const CloseRequest(0).encode(),
            );
            exitListener = commands;
            rebuiltReason = message['rebuilt'] as String?;
            ready.complete();
            return;
          }
        }
        ready.completeError(
          VectorStoreFailure(_describeSpawnMessage(message, '没有返回就绪消息')),
        );
        return;
      }
      store._onResponse(message);
    });

    final controlSubscription = control.listen((message) {
      if (!ready.isCompleted) {
        ready.completeError(
          VectorStoreFailure(_describeSpawnMessage(message, '打开之前退出')),
        );
        return;
      }
      store._failPending(const VectorStoreFailure('后台索引线程已经退出'));
      store._closed = true;
      if (message != null) return;
      final listener = exitListener;
      if (listener != null) Isolate.current.removeOnExitListener(listener);
      _draining.remove(store);
      if (!store._exited.isCompleted) store._exited.complete();
      control.close();
      responses.close();
    });

    Isolate? isolate;
    try {
      isolate = await Isolate.spawn<_SpawnRequest>(
        _vectorStoreMain,
        _SpawnRequest(
          responses: responses.sendPort,
          path: path,
          spec: spec.toJson(),
          logDirectory: logDirectory,
        ),
        onError: control.sendPort,
        onExit: control.sendPort,
        debugName: 'zhixin-vector-index',
      );
      store._isolate = isolate;
      await ready.future;
      final rebuilt = rebuiltReason;
      if (rebuilt != null && rebuilt.isNotEmpty) onRebuild?.call(rebuilt);
      return store;
    } catch (_) {
      final listener = exitListener;
      if (listener != null) Isolate.current.removeOnExitListener(listener);
      await responsesSubscription.cancel();
      await controlSubscription.cancel();
      control.close();
      responses.close();
      isolate?.kill(priority: Isolate.beforeNextEvent);
      rethrow;
    } finally {
      if (identical(_opening[path], openGate.future)) _opening.remove(path);
      if (!openGate.isCompleted) openGate.complete();
    }
  });

  @override
  Future<int> entryCount() async => await _send(EntryCountRequest.new) as int;

  @override
  Future<int> sourceCount() async => await _send(SourceCountRequest.new) as int;

  @override
  Future<Map<String, IndexedSource>> indexedSources(List<String> keys) async {
    final value = await _send((id) => IndexedSourcesRequest(id, keys)) as Map;
    return {
      for (final entry in value.entries)
        entry.key as String: IndexedSource(
          sourceVersion: (entry.value as Map)['sourceVersion'] as String,
          chunks: (entry.value as Map)['chunks'] as int,
          hasVector: (entry.value as Map)['hasVector'] == true,
        ),
    };
  }

  @override
  Future<String?> meta(String key) async {
    VectorIndex.validateMetaKey(key);
    return await _send((id) => MetaRequest(id, key)) as String?;
  }

  @override
  Future<void> setMeta(String key, String value) async {
    VectorIndex.validateMetaKey(key);
    await _send((id) => SetMetaRequest(id, key, value));
  }

  @override
  Future<RefreshMaintenance> finishRefresh({
    required String builtAt,
    required int sourceCount,
    required int writtenEntries,
    int removedEntries = 0,
  }) async {
    final value = await _send(
      (id) => FinishRefreshRequest(
        id,
        builtAt,
        sourceCount,
        writtenEntries,
        removedEntries: removedEntries,
      ),
    );
    if (value is! Map) return RefreshMaintenance.none;
    return RefreshMaintenance(
      flushMs: value['flushMs'] as int? ?? 0,
      optimizeMs: value['optimizeMs'] as int? ?? 0,
      optimized: value['optimized'] == true,
    );
  }

  @override
  Future<int> writeSources(List<VectorSourceWrite> writes) async =>
      await _send((id) => WriteSourcesRequest(id, writes)) as int;

  @override
  Future<void> replaceSource({
    required SemanticLocator locator,
    required String sourceVersion,
    List<String> chunks = const [],
    List<String> hashes = const [],
    List<List<double>> vectors = const [],
    int? previousChunks,
    required String createdAt,
  }) async {
    await _send(
      (id) => ReplaceSourceRequest(
        id,
        VectorIndex.jsonOf(locator),
        sourceVersion,
        chunks,
        hashes,
        vectors,
        createdAt,
        previousChunks: previousChunks,
      ),
    );
  }

  @override
  Future<int> pruneSources(Set<String> keep) async =>
      await _send((id) => PruneSourcesRequest(id, keep.toList(growable: false)))
          as int;

  @override
  Future<List<StoredVector>> search(
    List<double> query, {
    int k = 20,
    VectorPrefilter? prefilter,
  }) async {
    final value = await _send(
      (id) => SearchRequest(id, Float32List.fromList(query), k, prefilter),
    ) as List;
    return [
      for (final row in value.cast<Map>())
        StoredVector(
          sourceKey: row['sourceKey'] as String,
          chunk: row['chunk'] as int,
          content: row['content'] as String,
          sourceVersion: row['sourceVersion'] as String,
          // 定位由来源键还原，回包里不再带一份 JSON：几百条命中每条少一次
          // 解串与一段字符串拷贝。
          locator: locatorForSourceKey(row['sourceKey'] as String),
          distance: (row['distance'] as num).toDouble(),
        ),
    ];
  }

  @override
  Future<TextSearchResult> searchText(
    String text, {
    int k = 20,
    VectorPrefilter? prefilter,
    bool includeContent = true,
  }) async {
    final value = await _send(
      (id) => SearchTextRequest(
        id,
        text,
        k,
        prefilter,
        includeContent: includeContent,
      ),
    ) as Map;
    return TextSearchResult(
      entries: value['entries'] as int,
      hits: [
        for (final row in (value['hits'] as List).cast<Map>())
          StoredVector(
            sourceKey: row['sourceKey'] as String,
            chunk: row['chunk'] as int,
            content: row['content'] as String,
            sourceVersion: row['sourceVersion'] as String,
            locator: locatorForSourceKey(row['sourceKey'] as String),
            distance: 0,
            score: (row['score'] as num).toDouble(),
          ),
      ],
    );
  }

  @override
  Future<List<StoredVector>> searchHybrid(
    String text,
    List<double> query, {
    int k = 20,
    VectorPrefilter? prefilter,
  }) async {
    final value = await _send(
      (id) => SearchHybridRequest(
        id,
        text,
        Float32List.fromList(query),
        k,
        prefilter,
      ),
    ) as List;
    return [
      for (final row in value.cast<Map>())
        StoredVector(
          sourceKey: row['sourceKey'] as String,
          chunk: row['chunk'] as int,
          // 混合检索不带正文，摘要由应用层按当前记录重算。
          content: '',
          sourceVersion: row['sourceVersion'] as String,
          locator: locatorForSourceKey(row['sourceKey'] as String),
          distance: 0,
          score: (row['score'] as num).toDouble(),
        ),
    ];
  }

  @override
  Future<void> clear() async {
    await _send(ClearRequest.new);
  }

  @override
  Future<void> close() => _closing ??= runWithRealAsync(_close);

  Future<void> _close() async {
    if (_exited.isCompleted) return;
    _closed = true;
    _draining.add(this);
    // 关闭回执与退出通知可能乱序，只以退出通知为准。原生调用不可抢占，
    // 超时后保留关闭命令和退出监听，等查询返回后由原线程释放原生句柄。
    try {
      _commands.send(CloseRequest(_nextId++).encode());
    } catch (_) {
      // 命令端口已不可用时不再提前抛出，仍等待退出通知完成释放。
      _failPending(const VectorStoreClosedException());
    }
    try {
      await _exited.future.timeout(_closeTimeout);
    } on TimeoutException {
      _timedOut = true;
      _failPending(const VectorStoreClosedException());
      rethrow;
    }
  }

  /// 发一条请求并等它对应的回包；请求编号在这里分配。
  Future<Object?> _send(VectorRequest Function(int id) build) {
    if (_closed) return Future.error(const VectorStoreClosedException());
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    try {
      _commands.send(build(id).encode());
    } catch (error) {
      // 命令端口已经不可用：不抛出去留在 `_pending` 里，等待方会一直挂着。
      _pending.remove(id);
      _closed = true;
      completer.completeError(VectorStoreFailure('后台索引线程不可用：$error'));
      _failPending(const VectorStoreClosedException());
    }
    return completer.future;
  }

  /// 回包按编号交回等待方；认不出的回包让所有等待中的请求失败。
  ///
  /// 认不出的形状说明后台线程复述的协议与这里不一致，它不会再来第二次；这时
  /// 若继续等下去，等待方会永久挂起，因此直接按失败处理。
  void _onResponse(Object? message) {
    final response = VectorResponse.decode(message);
    if (response == null) {
      _failPending(const VectorStoreFailure('后台索引线程返回了无法识别的结果'));
      return;
    }
    final completer = _pending.remove(response.id);
    if (completer == null || completer.isCompleted) return;
    switch (response) {
      case VectorSuccess(:final value):
        completer.complete(value);
      case VectorFailure(:final message, :final stack):
        completer.completeError(
          VectorStoreFailure(message),
          StackTrace.fromString(stack),
        );
    }
  }

  void _failPending(Object error) {
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error);
    }
    _pending.clear();
  }
}

/// 发给后台线程的启动参数；只含可跨 isolate 传递的值。
class _SpawnRequest {
  const _SpawnRequest({
    required this.responses,
    required this.path,
    required this.spec,
    required this.logDirectory,
  });

  final SendPort responses;
  final String path;
  final Map<String, Object?> spec;
  final String? logDirectory;
}

/// 后台线程入口：打开索引，然后按顺序执行界面发来的请求。
void _vectorStoreMain(_SpawnRequest request) {
  final commands = ReceivePort();
  VectorIndex index;
  String? rebuiltReason;
  try {
    final spec = EmbeddingModelSpec.fromJson(request.spec);
    if (spec == null) throw const FormatException('嵌入模型信息不完整');
    index = ZvecVectorIndex.open(
      rootPath: request.path,
      spec: spec,
      logDirectory: request.logDirectory,
      onRebuild: (reason) => rebuiltReason = reason,
    );
  } catch (error, stack) {
    request.responses.send({
      'ready': false,
      'error': '$error',
      'stack': '$stack',
    });
    commands.close();
    return;
  }
  request.responses.send({
    'ready': true,
    'commands': commands.sendPort,
    'rebuilt': rebuiltReason,
  });

  commands.listen((message) {
    if (message is! Map) return;
    final id = message['id'];
    if (id is! int) return;
    final VectorRequest decoded;
    try {
      decoded = VectorRequest.decode(message);
    } catch (error, stack) {
      // 解不出的请求按同一个编号回一条失败：等待方拿到的是错误，不是永久挂起。
      request.responses.send(VectorFailure(id, '$error', '$stack').encode());
      return;
    }
    if (decoded is CloseRequest) {
      // 先关库再回执：界面收到结果后会结束后台线程，顺序反过来会留下未关闭的
      // 数据库句柄，测试里紧接着删除临时目录就会失败。
      //
      // 冷库失败也要走完回执与关闭命令通道：把异常抛在这里会让等待方一直挂在
      // `_close` 上，句柄已经不能再用，回一条成功、让调用方继续收尾更稳妥。
      try {
        index.close();
      } catch (_) {
        // 关闭阶段的失败不再上报：句柄已经释放或本来就不可用。
      }
      request.responses.send(VectorSuccess(id, null).encode());
      commands.close();
      return;
    }
    try {
      final value = _runOperation(index, decoded);
      request.responses.send(VectorSuccess(id, value).encode());
    } catch (error, stack) {
      request.responses.send(VectorFailure(id, '$error', '$stack').encode());
    }
  });
}

Object? _runOperation(VectorIndex index, VectorRequest request) =>
    switch (request) {
      EntryCountRequest() => index.entryCount,
      SourceCountRequest() => index.sourceCount,
      IndexedSourcesRequest(:final keys) => {
        for (final entry in index.indexedSources(keys).entries)
          entry.key: {
            'sourceVersion': entry.value.sourceVersion,
            'chunks': entry.value.chunks,
            'hasVector': entry.value.hasVector,
          },
      },
      MetaRequest(:final key) => index.meta(key),
      SetMetaRequest(:final key, :final value) => () {
        index.setMeta(key, value);
        return null;
      }(),
      FinishRefreshRequest(
        :final builtAt,
        :final sourceCount,
        :final writtenEntries,
        :final removedEntries,
      ) =>
        () {
          final maintenance = index.finishRefresh(
            builtAt: builtAt,
            sourceCount: sourceCount,
            writtenEntries: writtenEntries,
            removedEntries: removedEntries,
          );
          return {
            'flushMs': maintenance.flushMs,
            'optimizeMs': maintenance.optimizeMs,
            'optimized': maintenance.optimized,
          };
        }(),
      ReplaceSourceRequest(
        :final locatorJson,
        :final sourceVersion,
        :final chunks,
        :final hashes,
        :final vectors,
        :final previousChunks,
        :final createdAt,
      ) =>
        () {
          final locator = SemanticLocator.fromJson(locatorJson);
          if (locator == null) {
            throw const FormatException('来源定位信息无法解析');
          }
          index.replaceSource(
            locator: locator,
            sourceVersion: sourceVersion,
            chunks: chunks,
            hashes: hashes,
            vectors: vectors,
            previousChunks: previousChunks,
            createdAt: createdAt,
          );
          return null;
        }(),
      WriteSourcesRequest(:final writes) => index.writeSources(writes),
      PruneSourcesRequest(:final keep) => index.pruneSources(keep.toSet()),
      SearchRequest(:final query, :final k, :final prefilter) => [
        for (final row in index.search(query, k: k, prefilter: prefilter))
          {
            'sourceKey': row.sourceKey,
            'chunk': row.chunk,
            'content': row.content,
            'sourceVersion': row.sourceVersion,
            'distance': row.distance,
          },
      ],
      SearchTextRequest(
        :final text,
        :final k,
        :final prefilter,
        :final includeContent,
      ) =>
        {
          // 条数与候选在同一条回包里交给界面线程：检索关键路径上少一次往返，
          // 条数读的也是这次查询之前的规模，含义与单独的 entryCount 相同。
          'entries': index.entryCount,
          'hits': [
            for (final row in index.searchText(
              text,
              k: k,
              prefilter: prefilter,
              includeContent: includeContent,
            ))
              {
                'sourceKey': row.sourceKey,
                'chunk': row.chunk,
                'content': row.content,
                'sourceVersion': row.sourceVersion,
                'score': row.score,
              },
          ],
        },
      SearchHybridRequest(
        :final text,
        :final query,
        :final k,
        :final prefilter,
      ) =>
        [
          for (final row in index.searchHybrid(
            text,
            query,
            k: k,
            prefilter: prefilter,
          ))
            {
              'sourceKey': row.sourceKey,
              'chunk': row.chunk,
              'sourceVersion': row.sourceVersion,
              'score': row.score,
            },
        ],
      ClearRequest() => () {
        index.clear();
        return null;
      }(),
      // 关闭在监听里单独处理：先关库再回执，回执之后线程退出。
      CloseRequest() => null,
    };

String _describeSpawnMessage(Object? message, String fallback) {
  if (message is Map && message['error'] != null) {
    final text = '${message['error']}';
    const prefix = '向量索引操作失败：';
    return text.startsWith(prefix) ? text.substring(prefix.length) : text;
  }
  if (message is List && message.isNotEmpty) return '${message.first}';
  return fallback;
}
