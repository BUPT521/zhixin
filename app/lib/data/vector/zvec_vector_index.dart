import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../domain/rules/embedding.dart';
import 'memory_budget.dart';
import '../atomic_file.dart';
import 'vector_index.dart';
import 'vector_store.dart';
import 'zvec_bridge.dart';

/// zvec 语义索引：一个 collection 目录与一个状态文件。
///
/// 文本 collection 与向量 collection 各自打开一个实例：文本 collection 用固定
/// 的纯文本 spec、目录名 `text`，向量 collection 用当前嵌入来源的 spec、目录名
/// `vector`。磁盘布局仍是 `<rootPath>/<模型键短哈希>/` 与
/// `<rootPath>/<模型键短哈希>.json`，换模型只影响向量 collection 这一份。
/// 状态文件只在打开、清空与一次刷新结束时写入，先写临时文件再改名；
/// collection 的写入顺序与失败处理见 ADR-0022。
///
/// 与 zvec 打交道的部分是 `native/zvec_bridge` 的 C++ 桥接层，Dart 侧只经过
/// [ZvecBridge]。zvec 的引擎按进程只初始化一次，这里不调用 [ZvecBridge.shutdown]；
/// 同一个 collection 同一时刻只允许一个句柄，打开时遇到占用按退避重试，仍失败就
/// 报“索引正被占用”且不删除目录。索引结构损坏时改名重建，并交给 [onRebuild]
/// 记一条诊断。
class ZvecVectorIndex implements VectorIndex {
  ZvecVectorIndex._(
    this.rootPath,
    this.collectionPath,
    this.statePath,
    this._collection,
    this.spec,
    this._state,
  );

  static const String _embeddingField = 'embedding';
  static const String _contentField = 'content';
  static const String _hasVectorField = 'has_vector';

  /// 向量 collection 保存的片段文本哈希；用来在重建时跳过没有变化的片段。
  static const String _textHashField = 'text_hash';

  /// 状态文件与 collection 目录共用的短哈希长度。
  static const int _hashLength = 16;

  /// 同一 collection 被占用时的退避间隔；合计约 3.1 秒。
  static const List<int> _lockRetryDelaysMs = [100, 200, 400, 800, 1600];

  /// 一次写入的向量条数超过这个值时，刷新结束执行一次 `optimize` 合并段。
  static const int _optimizeThreshold = 200;

  /// 集合选项：打开内存映射；写入缓冲按集合角色给。
  ///
  /// 二十万条 1024 维的索引近 800 MB，映射读取让冷启动不必整体读进内存；
  /// 写入缓冲是上限而不是预分配，但给大了会抬高并发写入时的内存峰值。向量
  /// 集合按 256 MiB 给足窗口批量写入的规模，纯文本集合（正文与记忆索引）只
  /// 存文字，64 MiB 已经远大于一个窗口的正文量。两个值都只对打开或新建
  /// collection 生效，索引类型与内存上限的结论见 ADR-0022。
  static ZvecCollectionOptions _collectionOptionsFor(EmbeddingModelSpec spec) {
    final textOnly = _isTextOnly(spec);
    return ZvecCollectionOptions(
      enableMmap: true,
      maxBufferSize: (textOnly ? 64 : 256) * 1024 * 1024,
    );
  }

  /// 全文索引的词元过滤器：小写折叠与 ASCII 折叠。
  ///
  /// 中英混排与大小写混写的术语（`HTTP`、`Http`）按同一词元命中；分词参数交给
  /// 引擎默认的 jieba `search` 模式。
  static const String _ftsFilters = 'lowercase,ascii_folding';

  /// 来源键允许的字符；来源键会直接拼进过滤表达式。
  static final RegExp _safeKey = RegExp(r'^[A-Za-z0-9:_-]+$');

  /// 索引管理的 collection 目录名与隔离目录名；其他文件与目录一律不碰。
  static final RegExp _collectionDirName = RegExp(r'^[0-9a-f]{16}$');
  static final RegExp _quarantineDirName = RegExp(
    r'^[0-9a-f]{16}\.(?:trash|broken)-\d+$',
  );

  /// 一条过滤表达式里 `source_key in (...)` 最多放几个键。
  ///
  /// 记忆召回会把当前范围内全部有效记忆写进预过滤，长期使用后可能上百上千条；
  /// 引擎对关系表达式的长度有上限，超过就只能报错并让排序降级，所以按块拆开。
  static const int _filterKeysPerChunk = 128;

  final String rootPath;
  final String collectionPath;
  final String statePath;

  @override
  final EmbeddingModelSpec spec;

  ZvecCollection _collection;
  _IndexState _state;
  bool _closed = false;

  /// 上一次刷盘之后是否还有写入或删除没有落盘。
  ///
  /// 收尾时用它兜底：即使调用方报的写入条数为零，只要这个句柄真的改过索引就
  /// 刷一次盘；什么都没改过才省掉这次 flush。
  bool _pendingWrites = false;

  /// 打开索引；目录不存在时新建，打不开时按占用或损坏分别处理。
  ///
  /// [rootPath] 是 `filesDir/vector_index/` 这一层目录，不是 collection 本身。
  /// [logDirectory] 给出时把引擎警告写进这个目录，不传则沿用上一次的日志配置。
  /// [onRebuild] 只在索引结构损坏、改名重建之后调用一次。
  static ZvecVectorIndex open({
    required String rootPath,
    required EmbeddingModelSpec spec,
    String? logDirectory,
    void Function(String reason)? onRebuild,
  }) {
    _ensureEngine(logDirectory);
    try {
      Directory(rootPath).createSync(recursive: true);
    } on FileSystemException catch (error) {
      throw VectorStoreFailure('无法创建向量索引目录：${error.message}');
    }

    final shortHash = _shortHash(spec.indexKey);
    final collectionPath = p.join(rootPath, shortHash);
    final statePath = p.join(rootPath, '$shortHash.json');
    final stateFile = File(statePath);
    final collectionDir = Directory(collectionPath);

    var rebuiltReason = '';
    var state = _readState(stateFile, spec);
    if (collectionDir.existsSync() && state == null) {
      // 状态文件缺失或无法解析时无法确认模型与维度，按结构损坏处理。
      rebuiltReason = '状态文件缺失或无法解析';
      _quarantine(collectionPath, statePath);
    }
    ZvecCollection? collection;
    if (collectionDir.existsSync()) {
      try {
        collection = _openWithRetry(collectionPath, spec);
      } on VectorStoreFailure {
        rethrow;
      } on ZvecBridgeException catch (error) {
        if (error.isEnvironmentFailure) {
          // 内存不足、权限受限、引擎暂不可用之类不是索引内容的问题：目录保持
          // 原样，把失败交给调用方，下一次刷新或下一轮检索再试。
          throw VectorStoreFailure('索引暂时打不开：${error.message}');
        }
        rebuiltReason = '索引结构损坏：$error';
        _quarantine(collectionPath, statePath);
        state = null;
      } on Object catch (error) {
        rebuiltReason = '索引结构损坏：$error';
        _quarantine(collectionPath, statePath);
        state = null;
      }
    }
    if (collection == null) {
      if (stateFile.existsSync()) {
        try {
          stateFile.deleteSync();
        } on FileSystemException {
          // 删不掉时下面写状态会覆盖它。
        }
      }
      collection = _createCollection(collectionPath, spec);
      state = _IndexState.fresh(spec);
    }
    final index = ZvecVectorIndex._(
      rootPath,
      collectionPath,
      statePath,
      collection,
      spec,
      state!,
    );
    if (!stateFile.existsSync()) index._writeState();
    index._cleanupSiblings(shortHash);
    if (rebuiltReason.isNotEmpty) onRebuild?.call(rebuiltReason);
    return index;
  }

  /// 引擎按进程只初始化一次；多个 isolate 同时初始化时，原生侧用互斥锁把
  /// 加载、初始化与状态读取串起来，后到的调用直接返回成功。
  ///
  /// 日志目录只在第一次成功初始化时生效：文本、向量与记忆三个 collection 各自
  /// 在独立 isolate 中打开，谁先到谁决定日志写到哪里，后到的一方不会再改。
  static void _ensureEngine(String? logDirectory) {
    try {
      ZvecBridge.load();
    } on ZvecBridgeException catch (error) {
      throw VectorStoreFailure('向量引擎加载失败：${error.message}');
    }
    // 内存上限按设备物理内存的四分之一给，夹在 256 MiB 与 2 GiB 之间：两万条
    // 1024 维向量的本体约 78 MiB，二十万条光本体就要 781 MiB，上限给到 2 GB
    // 才能装下；但 Android 上 4–8 GB 的机型写死 2 GB 会留下太小余量，系统回收
    // 进程往往发生在总量接近时。读不到物理内存时沿用 2 GB。引擎文档要求上限
    // 大于 100 MB，这是上限而不是常驻占用，索引类型与上限的结论见 ADR-0022
    // 决定第 3 条。
    try {
      ZvecBridge.initialize(
        memoryLimitBytes: engineMemoryLimitBytes(),
        queryThreads: 1,
        optimizeThreads: 1,
        logDirectory: logDirectory,
      );
    } on ZvecBridgeException catch (error) {
      throw VectorStoreFailure('向量引擎初始化失败：${error.message}');
    }
  }

  /// 纯文本 collection：固定 schema，只建全文与标量字段，不存向量。
  static bool _isTextOnly(EmbeddingModelSpec spec) =>
      spec.id == textOnlyModelSpec.id;

  /// 单一文档混合 collection 的 schema：总是包含标量预过滤字段与 `content`
  /// 全文索引；配置嵌入模型时在同一 collection 中增加 `embedding`、`text_hash`
  /// 与 `has_vector` 字段（ADR-0124 决定第 1 条）。
  static List<ZvecFieldSpec> _fieldSpecs(EmbeddingModelSpec spec) {
    final textOnly = _isTextOnly(spec);
    return <ZvecFieldSpec>[
      if (!textOnly)
        ZvecFieldSpec(
          name: _embeddingField,
          type: ZvecBridgeFieldType.vector,
          dimension: spec.dim,
          indexKind: ZvecBridgeIndexKind.flat,
          metric: ZvecBridgeMetric.cosine,
          nullable: true,
        ),
      const ZvecFieldSpec(
        name: 'source_key',
        type: ZvecBridgeFieldType.string,
        indexKind: ZvecBridgeIndexKind.invert,
      ),
      const ZvecFieldSpec(
        name: 'kind',
        type: ZvecBridgeFieldType.string,
        indexKind: ZvecBridgeIndexKind.invert,
      ),
      const ZvecFieldSpec(
        name: 'material_id',
        type: ZvecBridgeFieldType.string,
        indexKind: ZvecBridgeIndexKind.invert,
        nullable: true,
      ),
      const ZvecFieldSpec(
        name: 'conversation_id',
        type: ZvecBridgeFieldType.string,
        indexKind: ZvecBridgeIndexKind.invert,
        nullable: true,
      ),
      const ZvecFieldSpec(
        name: _contentField,
        type: ZvecBridgeFieldType.string,
        indexKind: ZvecBridgeIndexKind.fts,
        tokenizer: 'jieba',
        ftsFilters: _ftsFilters,
      ),
      if (!textOnly) ...[
        const ZvecFieldSpec(
          name: _textHashField,
          type: ZvecBridgeFieldType.string,
          nullable: true,
        ),
        const ZvecFieldSpec(
          name: _hasVectorField,
          type: ZvecBridgeFieldType.int64,
          indexKind: ZvecBridgeIndexKind.invert,
        ),
      ],
      const ZvecFieldSpec(
        name: 'source_version',
        type: ZvecBridgeFieldType.string,
      ),
      const ZvecFieldSpec(
        name: 'locator_json',
        type: ZvecBridgeFieldType.string,
      ),
      const ZvecFieldSpec(name: 'created_at', type: ZvecBridgeFieldType.string),
      const ZvecFieldSpec(name: 'chunk', type: ZvecBridgeFieldType.int64),
      const ZvecFieldSpec(name: 'chunk_count', type: ZvecBridgeFieldType.int64),
    ];
  }

  static ZvecCollection _createCollection(
    String path,
    EmbeddingModelSpec spec,
  ) {
    try {
      return ZvecBridge.createCollection(
        path,
        fields: _fieldSpecs(spec),
        options: _collectionOptionsFor(spec),
      );
    } on ZvecBridgeException catch (error) {
      throw VectorStoreFailure('无法创建向量索引：${error.message}');
    }
  }

  /// 打开已有 collection，并把期望的 schema 交给原生侧核对；字段或维度对不上
  /// 时按结构损坏抛出，由 [open] 改名重建。
  ///
  /// “被占用”靠错误文本里是否含 `lock` 判断，这只是一种经验：某些平台与版本的
  /// 占用报错不含这个词，判错一侧的代价是一次全量重新嵌入。所以不是锁的错误也先
  /// 退避重试一次，仍失败才交给调用方按结构损坏处理。
  static ZvecCollection _openWithRetry(String path, EmbeddingModelSpec spec) {
    var retriedAfterOtherError = false;
    for (var attempt = 0; ; attempt++) {
      try {
        return ZvecBridge.openCollection(
          path,
          expectedFields: _fieldSpecs(spec),
          options: _collectionOptionsFor(spec),
        );
      } on ZvecBridgeException catch (error) {
        if (!error.isLocked) {
          if (retriedAfterOtherError) rethrow;
          retriedAfterOtherError = true;
          sleep(Duration(milliseconds: _lockRetryDelaysMs.first));
          continue;
        }
        if (attempt >= _lockRetryDelaysMs.length) {
          throw const VectorStoreFailure('索引正被占用');
        }
        sleep(Duration(milliseconds: _lockRetryDelaysMs[attempt]));
      }
    }
  }

  /// 把打不开的 collection 移到旁边，交给下一次打开清理。
  static void _quarantine(String collectionPath, String statePath) {
    final stamp = DateTime.now().millisecondsSinceEpoch;
    try {
      Directory(collectionPath).renameSync('$collectionPath.broken-$stamp');
    } on FileSystemException {
      try {
        Directory(collectionPath).deleteSync(recursive: true);
      } on FileSystemException {
        // 下次打开再删。
      }
    }
    try {
      File(statePath).deleteSync();
    } on FileSystemException {
      // 状态文件删不掉时，写新的状态会覆盖它。
    }
  }

  static String _shortHash(String value) =>
      sha256.convert(utf8.encode(value)).toString().substring(0, _hashLength);

  /// 删除其他模型键的 collection 目录与状态文件，以及上次留下的隔离目录。
  ///
  /// 只处理符合索引目录命名（16 位小写十六进制哈希）的目录、对应状态文件和
  /// 本类创建的 `*.trash-*`、`*.broken-*` 隔离目录，根目录下的其他内容不动。
  /// 另一个 isolate 还开着的 collection 不删除；无法确认是否空闲的打开错误
  /// 也保留目录，等下一次打开再确认，避免环境问题被当成旧索引清掉。
  void _cleanupSiblings(String shortHash) {
    final removed = <String>{};
    try {
      for (final entity in Directory(rootPath).listSync(followLinks: false)) {
        final name = p.basename(entity.path);
        if (name == shortHash || name == '$shortHash.json') continue;
        if (entity is! Directory) continue;
        final managed = _collectionDirName.hasMatch(name);
        final temporary = _quarantineDirName.hasMatch(name);
        if (!managed && !temporary) continue;
        if (managed) {
          final inUse = _collectionInUse(name);
          // 正在使用（true）或无法确认是否空闲（null）都保留。
          if (inUse != false) continue;
        }
        try {
          entity.deleteSync(recursive: true);
          if (managed) removed.add(name);
        } on FileSystemException {
          // 删不掉的留到下一次打开。
        }
      }
      // 状态文件只在对应 collection 已经不在了才删除。
      for (final entity in Directory(rootPath).listSync(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (!name.endsWith('.json')) continue;
        final hash = name.substring(0, name.length - '.json'.length);
        if (!_collectionDirName.hasMatch(hash) || hash == shortHash) continue;
        if (removed.contains(hash) ||
            !Directory(p.join(rootPath, hash)).existsSync()) {
          try {
            entity.deleteSync();
          } on FileSystemException {
            // 下一次打开再删。
          }
        }
      }
    } on FileSystemException {
      // 目录列不出来时不影响本次使用。
    }
  }

  /// 另一个句柄是否还开着这个 collection。
  ///
  /// 能打开说明没有（false），被占用说明有（true）；权限、资源不足或其他未知
  /// 错误无法判断，返回 null 让调用方保留目录。
  bool? _collectionInUse(String hash) {
    ZvecCollection? other;
    try {
      other = ZvecBridge.openCollection(p.join(rootPath, hash));
      return false;
    } on ZvecBridgeException catch (error) {
      return error.isLocked ? true : null;
    } on Object {
      return null;
    } finally {
      try {
        other?.close();
      } on Object {
        // 关闭探测句柄失败不影响本次清理判断，目录删不掉时会被保留。
      }
    }
  }

  static _IndexState? _readState(File file, EmbeddingModelSpec spec) {
    final text = AtomicFile(file.path).readTextSync();
    if (text == null) return null;
    final state = _IndexState.parse(text);
    if (state == null) return null;
    if (state.modelKey != spec.indexKey ||
        state.dim != spec.dim ||
        state.textVersion != spec.textVersion) {
      return null;
    }
    return state;
  }

  /// 状态文件与设置类小文件共用 [AtomicFile] 的同步原子写入：先写临时文件再
  /// 改名，写到一半失败时上一次的状态仍然可用。
  void _writeState() {
    try {
      AtomicFile(statePath).writeTextSync(jsonEncode(_state.toJson()));
    } on FileSystemException catch (error) {
      throw VectorStoreFailure('无法写入向量索引状态：${error.message}');
    }
  }

  void _ensureOpen() {
    if (_closed) throw const VectorStoreFailure('向量索引已经关闭');
  }

  @override
  int get entryCount {
    try {
      return _collection.docCount();
    } on ZvecBridgeException catch (error) {
      throw VectorStoreFailure('读取索引条数失败：${error.message}');
    }
  }

  @override
  int get sourceCount => int.tryParse(_state.sourceCount) ?? 0;

  @override
  Map<String, IndexedSource> indexedSources(List<String> keys) {
    _ensureOpen();
    const batchSize = 500;
    final result = <String, IndexedSource>{};
    final textOnly = _isTextOnly(spec);
    for (var start = 0; start < keys.length; start += batchSize) {
      final end = (start + batchSize).clamp(start, keys.length);
      final batch = [for (final key in keys.sublist(start, end)) '$key#0'];
      final List<ZvecBridgeHit> hits;
      try {
        hits = _collection.fetch(
          batch,
          outputFields: [
            'source_version',
            'chunk_count',
            if (!textOnly) _hasVectorField,
          ],
        );
      } on ZvecBridgeException catch (error) {
        throw VectorStoreFailure('读取索引来源失败：${error.message}');
      }
      for (final hit in hits) {
        final pk = hit.pk;
        if (pk == null || !pk.endsWith('#0')) {
          throw VectorStoreFailure('索引来源的主键形状不正确：${pk ?? '空'}');
        }
        final key = pk.substring(0, pk.length - 2);
        final version = hit.fields['source_version'];
        final chunks = hit.fields['chunk_count'];
        if (version is! String || chunks is! int) {
          throw VectorStoreFailure('索引来源字段缺失或类型不对：$pk');
        }
        final hasVector = !textOnly && hit.fields[_hasVectorField] == 1;
        result[key] = IndexedSource(
          sourceVersion: version,
          chunks: chunks,
          hasVector: hasVector,
        );
      }
    }
    return result;
  }

  @override
  String? meta(String key) {
    VectorIndex.validateMetaKey(key);
    return switch (key) {
      'epoch' => _state.epoch,
      'built_at' => _state.builtAt,
      'source_count' => _state.sourceCount,
      'share_signature' => _state.shareSignature,
      'source_stamps' =>
        _state.sourceStamps.isEmpty ? null : jsonEncode(_state.sourceStamps),
      _ => null,
    };
  }

  @override
  void setMeta(String key, String value) {
    VectorIndex.validateMetaKey(key);
    switch (key) {
      case 'epoch':
        _state.epoch = value;
      case 'built_at':
        _state.builtAt = value;
      case 'source_count':
        _state.sourceCount = value;
      case 'share_signature':
        _state.shareSignature = value;
      case 'source_stamps':
        _state.sourceStamps = _decodeSourceStamps(value);
    }
    _writeState();
  }

  /// 解出来源戳表：空串表示清空，其余按来源键到戳的 JSON 对象解析。
  ///
  /// 戳表只是刷新时的加速信息，解析不了的内容按清空处理，不让一份损坏的加速
  /// 表挡住索引使用；下一次刷新会重新读正文并把表写回来。
  static Map<String, String> _decodeSourceStamps(String raw) {
    if (raw.isEmpty) return <String, String>{};
    try {
      final value = jsonDecode(raw);
      if (value is! Map) return <String, String>{};
      return {
        for (final entry in value.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
      };
    } on FormatException {
      return <String, String>{};
    }
  }

  @override
  RefreshMaintenance finishRefresh({
    required String builtAt,
    required int sourceCount,
    required int writtenEntries,
    int removedEntries = 0,
  }) {
    _ensureOpen();
    // 写入与删除都是零时没有段被改动，通常只更新状态文件；但只要这个句柄自
    // 上一次刷盘之后真的写过或删过，就照常刷盘。判断依据是本实现自己记下的
    // 脏标记，不依赖调用方传进来的条数：以后新增不经这里统计的写入路径，也
    // 不会因为提前返回而漏掉落盘。
    final changed = writtenEntries + removedEntries;
    final flushNeeded = changed > 0 || _pendingWrites;
    // 小批量更新不每次都合并段，累计到阈值再整理；计数随状态文件保存，
    // 多次刷新与重开进程后仍能接着累计。
    final pendingChanges = _state.pendingChanges + changed;
    var flushMs = 0;
    var optimizeMs = 0;
    var optimized = false;
    if (flushNeeded || pendingChanges > _optimizeThreshold) {
      try {
        if (flushNeeded) {
          final flushStarted = Stopwatch()..start();
          _collection.flush();
          flushMs = flushStarted.elapsedMilliseconds;
          _pendingWrites = false;
        }
        if (pendingChanges > _optimizeThreshold) {
          final optimizeStarted = Stopwatch()..start();
          _collection.optimize();
          optimizeMs = optimizeStarted.elapsedMilliseconds;
          optimized = true;
        }
      } on ZvecBridgeException catch (error) {
        throw VectorStoreFailure('收尾整理向量索引失败：${error.message}');
      }
    }
    // 状态文件最后写：`built_at` 与 `source_count` 表示“这次刷新已经完成”，
    // 刷盘或合并段失败、进程在收尾途中退出时都不能提前留下这个标记，否则下次
    // 刷新会把一份没有落盘的旧内容当成最新状态，跳过本该重做的写入。
    _state
      ..builtAt = builtAt
      ..sourceCount = '$sourceCount'
      ..pendingChanges = optimized ? 0 : pendingChanges;
    _writeState();
    return RefreshMaintenance(
      flushMs: flushMs,
      optimizeMs: optimizeMs,
      optimized: optimized,
    );
  }

  @override
  void replaceSource({
    required SemanticLocator locator,
    required String sourceVersion,
    List<String> chunks = const [],
    List<String> hashes = const [],
    List<List<double>> vectors = const [],
    int? previousChunks,
    required String createdAt,
  }) {
    _ensureOpen();
    final textOnly = _isTextOnly(spec);
    final count = chunks.length;
    final hasVectors = !textOnly && vectors.isNotEmpty;
    if (hasVectors && (hashes.length != count || vectors.length != count)) {
      throw ArgumentError('片段数与向量数不一致');
    }
    final sourceKey = locator.sourceKey;
    _validateKey(sourceKey);
    final previous = previousChunks ?? _currentChunkCount(sourceKey);
    if (count == 0) {
      _deleteChunkKeys(sourceKey, 0, previous);
      return;
    }
    final tail = <ZvecDocument>[];
    for (var index = 1; index < count; index++) {
      tail.add(
        _makeDoc(
          locator: locator,
          sourceVersion: sourceVersion,
          chunk: index,
          chunkCount: count,
          content: chunks[index],
          textHash: hasVectors ? hashes[index] : null,
          createdAt: createdAt,
          vector: hasVectors ? normalizeVectorF32(vectors[index]) : null,
          withVectorSchema: !textOnly,
        ),
      );
    }
    _writeBatch(tail);
    _deleteChunkKeys(sourceKey, count, previous);
    _writeBatch([
      _makeDoc(
        locator: locator,
        sourceVersion: sourceVersion,
        chunk: 0,
        chunkCount: count,
        content: chunks[0],
        textHash: hasVectors ? hashes[0] : null,
        createdAt: createdAt,
        vector: hasVectors ? normalizeVectorF32(vectors[0]) : null,
        withVectorSchema: !textOnly,
      ),
    ]);
  }

  @override
  int writeSources(List<VectorSourceWrite> writes) {
    _ensureOpen();
    if (writes.isEmpty) return 0;
    final textOnly = _isTextOnly(spec);
    final tails = <ZvecDocument>[];
    final commits = <ZvecDocument>[];
    final deleteKeys = <String>[];
    final vectorsByWrite = <int, List<Float32List>>{};
    for (var w = 0; w < writes.length; w++) {
      final write = writes[w];
      if (textOnly || write.vectors.isEmpty) continue;
      if (write.hashes.length != write.chunks.length ||
          write.vectors.length != write.chunks.length) {
        throw ArgumentError('片段数与向量数不一致');
      }
      vectorsByWrite[w] = write.normalized
          ? write.vectors
          : [for (final vector in write.vectors) normalizeVectorF32(vector)];
    }
    for (var w = 0; w < writes.length; w++) {
      final write = writes[w];
      final locator = write.locator;
      final sourceKey = locator.sourceKey;
      _validateKey(sourceKey);
      final count = write.chunks.length;
      final vectors = vectorsByWrite[w];
      final hasVectors = vectors != null && count > 0;
      for (var index = 1; index < count; index++) {
        tails.add(
          _makeDoc(
            locator: locator,
            sourceVersion: write.sourceVersion,
            chunk: index,
            chunkCount: count,
            content: write.chunks[index],
            textHash: hasVectors ? write.hashes[index] : null,
            createdAt: write.createdAt,
            vector: hasVectors ? vectors[index] : null,
            withVectorSchema: !textOnly,
          ),
        );
      }
      if (write.previousChunks > count) {
        for (var index = count; index < write.previousChunks; index++) {
          deleteKeys.add('$sourceKey#$index');
        }
      }
      if (count > 0) {
        commits.add(
          _makeDoc(
            locator: locator,
            sourceVersion: write.sourceVersion,
            chunk: 0,
            chunkCount: count,
            content: write.chunks[0],
            textHash: hasVectors ? write.hashes[0] : null,
            createdAt: write.createdAt,
            vector: hasVectors ? vectors[0] : null,
            withVectorSchema: !textOnly,
          ),
        );
      }
    }
    _writeBatch(tails);
    final deleted = _deleteDocs(deleteKeys);
    _writeBatch(commits);
    return deleted;
  }

  ZvecDocument _makeDoc({
    required SemanticLocator locator,
    required String sourceVersion,
    required int chunk,
    required int chunkCount,
    required String content,
    required String? textHash,
    required String createdAt,
    required Float32List? vector,
    required bool withVectorSchema,
  }) {
    final fields = <ZvecFieldValue>[
      if (withVectorSchema) ...[
        if (vector != null)
          ZvecFieldValue.vector(_embeddingField, vector)
        else
          ZvecFieldValue.nullField(
            _embeddingField,
            type: ZvecBridgeFieldType.vector,
          ),
        if (textHash != null)
          ZvecFieldValue.string(_textHashField, textHash)
        else
          ZvecFieldValue.nullField(
            _textHashField,
            type: ZvecBridgeFieldType.string,
          ),
        ZvecFieldValue.int64(_hasVectorField, vector != null ? 1 : 0),
      ],
      ZvecFieldValue.string('source_key', locator.sourceKey),
      ZvecFieldValue.string('kind', locator.kind),
      if (locator.materialId == null)
        ZvecFieldValue.nullField(
          'material_id',
          type: ZvecBridgeFieldType.string,
        )
      else
        ZvecFieldValue.string('material_id', locator.materialId!),
      if (locator.conversationId == null)
        ZvecFieldValue.nullField(
          'conversation_id',
          type: ZvecBridgeFieldType.string,
        )
      else
        ZvecFieldValue.string('conversation_id', locator.conversationId!),
      ZvecFieldValue.string(_contentField, content),
      ZvecFieldValue.string('source_version', sourceVersion),
      // 命中读取已改由 source_key 还原定位；locator_json 是非空旧字段，保留
      // 写入让既有 collection 不必重建，等下一次 schema 变化再移除。
      ZvecFieldValue.string('locator_json', VectorIndex.jsonOf(locator)),
      ZvecFieldValue.string('created_at', createdAt),
      ZvecFieldValue.int64('chunk', chunk),
      ZvecFieldValue.int64('chunk_count', chunkCount),
    ];
    return ZvecDocument(pk: '${locator.sourceKey}#$chunk', fields: fields);
  }

  /// 当前索引里这个来源的片段数；没有 0 号片段时为零。
  ///
  /// 只在调用方没有给出旧片段数时使用，比固定发一次过滤删除便宜：过滤删除无论
  /// 有没有旧片段都要解析表达式并扫一遍索引。
  int _currentChunkCount(String sourceKey) {
    final List<ZvecBridgeHit> hits;
    try {
      hits = _collection.fetch(
        ['$sourceKey#0'],
        outputFields: const ['chunk_count'],
      );
    } on ZvecBridgeException catch (error) {
      throw VectorStoreFailure('读取来源片段数失败：${error.message}');
    }
    for (final hit in hits) {
      final chunks = hit.fields['chunk_count'];
      if (chunks is int) return chunks;
    }
    return 0;
  }

  /// 按明确主键删除这个来源的 [from, to) 号片段。
  int _deleteChunkKeys(String sourceKey, int from, int to) {
    if (to <= from) return 0;
    return _deleteDocs([
      for (var index = from; index < to; index++) '$sourceKey#$index',
    ]);
  }

  /// 按明确主键批量删除，返回删除条数；没有要删的不调用引擎。
  int _deleteDocs(List<String> keys) {
    if (keys.isEmpty) return 0;
    try {
      final deleted = _collection.deleteDocs(keys);
      if (deleted > 0) _pendingWrites = true;
      return deleted;
    } on ZvecBridgeException catch (error) {
      // 部分删除失败时抛出的异常带首条原因；已经删掉的部分同样算改动。
      _pendingWrites = true;
      throw VectorStoreFailure('按主键清理向量索引失败：${error.message}');
    }
  }

  void _writeBatch(List<ZvecDocument> docs) {
    if (docs.isEmpty) return;
    try {
      // 部分写入失败时桥接层抛出的异常已经带上首条失败原因，这里不再重复条数。
      _collection.upsert(docs);
      _pendingWrites = true;
    } on ZvecBridgeException catch (error) {
      // 整批失败时也可能已经有文档写进去，按有改动处理，收尾仍要刷盘。
      _pendingWrites = true;
      throw VectorStoreFailure('写入向量索引失败：${error.message}');
    }
  }

  @override
  int pruneSources(Set<String> keep) {
    _ensureOpen();
    if (keep.isEmpty) return _clear();
    for (final key in keep) {
      _validateKey(key);
    }
    final int deleted;
    try {
      deleted = _collection.pruneSources(keep, field: 'source_key');
      if (deleted > 0) _pendingWrites = true;
    } on ZvecBridgeException catch (error) {
      // 清理中途失败时也可能删掉了一部分，同样按有改动处理。
      _pendingWrites = true;
      throw VectorStoreFailure('按来源清理向量索引失败：${error.message}');
    }
    return deleted;
  }

  @override
  List<StoredVector> search(
    List<double> query, {
    int k = 20,
    VectorPrefilter? prefilter,
  }) {
    _ensureOpen();
    if (_isTextOnly(spec)) return const [];
    if (k <= 0 || query.isEmpty) return const [];
    final List<ZvecBridgeHit> hits;
    try {
      final baseFilter = _filterFor(prefilter);
      final vectorFilter = baseFilter == null
          ? '$_hasVectorField = 1'
          : '$_hasVectorField = 1 and ($baseFilter)';
      hits = _collection.searchVector(
        field: _embeddingField,
        vector: normalizeVectorF32(query),
        topk: k,
        filter: vectorFilter,
        outputFields: const ['source_key', 'chunk', 'source_version'],
      );
    } on ZvecBridgeException catch (error) {
      throw VectorStoreFailure('向量检索失败：${error.message}');
    }
    final result = <StoredVector>[];
    for (final hit in hits) {
      final sourceKey = hit.fields['source_key'];
      final chunk = hit.fields['chunk'];
      final sourceVersion = hit.fields['source_version'];
      if (sourceKey is! String || chunk is! int || sourceVersion is! String) {
        continue;
      }
      final locator = locatorForSourceKey(sourceKey);
      if (locator == null) continue;
      result.add(
        StoredVector(
          sourceKey: sourceKey,
          chunk: chunk,
          // 向量 collection 不存正文，摘要由应用层按当前记录重新计算。
          content: '',
          sourceVersion: sourceVersion,
          locator: locator,
          distance: hit.score,
        ),
      );
    }
    return result;
  }

  /// 关键词检索：单路全文查询，相关度由引擎的 BM25 给出。
  ///
  /// 查询只挂全文载荷、不设向量，一次倒排扫描就得到前 [k] 条；不再把同一条
  /// 子查询发两次做名次融合，名次与分数都直接用引擎的结果。
  /// [includeContent] 为 false 时不取回正文：生产路径随后会按当前记录重算摘要，
  /// 只有契约测试需要正文。
  @override
  List<StoredVector> searchText(
    String text, {
    int k = 20,
    VectorPrefilter? prefilter,
    bool includeContent = true,
  }) {
    _ensureOpen();
    if (k <= 0) return const [];
    final queryText = text.trim();
    if (queryText.isEmpty) return const [];
    final List<ZvecBridgeHit> hits;
    try {
      hits = _collection.searchText(
        field: _contentField,
        matchString: queryText,
        topk: k,
        filter: _filterFor(prefilter),
        outputFields: [
          'source_key',
          'chunk',
          if (includeContent) 'content',
          'source_version',
        ],
      );
    } on ZvecBridgeException catch (error) {
      throw VectorStoreFailure('关键词检索失败：${error.message}');
    }
    final result = <StoredVector>[];
    for (final hit in hits) {
      final sourceKey = hit.fields['source_key'];
      final chunk = hit.fields['chunk'];
      final content = hit.fields['content'];
      final sourceVersion = hit.fields['source_version'];
      if (sourceKey is! String ||
          chunk is! int ||
          (includeContent && content is! String) ||
          sourceVersion is! String) {
        continue;
      }
      result.add(
        StoredVector(
          sourceKey: sourceKey,
          chunk: chunk,
          content: includeContent ? content as String : '',
          sourceVersion: sourceVersion,
          // 文本 collection 也存记忆正文，记忆的来源键不是证据标识；认不出定位
          // 时保留这条命中，由用到定位的一路自己跳过，不能在这里丢掉。
          locator: locatorForSourceKey(sourceKey),
          distance: 0,
          score: hit.score,
        ),
      );
    }
    return result;
  }

  /// 混合检索：全文与向量两路走一次原生 MultiQuery，由引擎按 RRF 融合。
  ///
  /// 每路子查询取前 [k] 条候选，融合后同样截到 [k] 条，与原先两路分别取 k 条
  /// 再按 [vectorFusionRankConstant] 融合的窗口相同。文本 collection 没有
  /// 向量一路，只按全文融合；[text] 为空时只看向量一路，[query] 为空时只看
  /// 全文一路。混合检索不取正文，摘要由应用层按当前记录重算。
  @override
  List<StoredVector> searchHybrid(
    String text,
    List<double> query, {
    int k = 20,
    VectorPrefilter? prefilter,
  }) {
    _ensureOpen();
    if (k <= 0) return const [];
    final queryText = text.trim();
    final useVector = !_isTextOnly(spec) && query.isNotEmpty;
    if (queryText.isEmpty && !useVector) return const [];
    final Float32List vector = useVector
        ? normalizeVectorF32(query)
        : Float32List(0);
    final List<ZvecBridgeHit> hits;
    try {
      hits = _collection.searchHybrid(
        textField: _contentField,
        matchString: queryText,
        vectorField: _embeddingField,
        vector: vector,
        topk: k,
        rankConstant: vectorFusionRankConstant,
        filter: _filterFor(prefilter),
        outputFields: const ['source_key', 'chunk', 'source_version'],
      );
    } on ZvecBridgeException catch (error) {
      throw VectorStoreFailure('混合检索失败：${error.message}');
    }
    final result = <StoredVector>[];
    for (final hit in hits) {
      final sourceKey = hit.fields['source_key'];
      final chunk = hit.fields['chunk'];
      final sourceVersion = hit.fields['source_version'];
      if (sourceKey is! String || chunk is! int || sourceVersion is! String) {
        continue;
      }
      result.add(
        StoredVector(
          sourceKey: sourceKey,
          chunk: chunk,
          // 混合检索不带正文，摘要由应用层按当前记录重新计算。
          content: '',
          sourceVersion: sourceVersion,
          // 与 searchText 同口径：认不出来源的命中保留，用到定位的一路自己
          // 跳过；混合检索不能因为定位缺失丢掉全文一路的候选。
          locator: locatorForSourceKey(sourceKey),
          distance: 0,
          score: hit.score,
        ),
      );
    }
    return result;
  }

  /// 把值类型预过滤渲染成 zvec 的过滤表达式；只使用写入后不变的属性。
  String? _filterFor(VectorPrefilter? prefilter) {
    if (prefilter == null) return null;
    return switch (prefilter) {
      MaterialVectorPrefilter(:final materialId) =>
        "(kind = 'material_page' and material_id = '${_escape(materialId)}')"
            " or kind != 'material_page'",
      ConversationVectorPrefilter(:final conversationId, :final sourceKeys) =>
        _conversationFilter(conversationId, sourceKeys),
      SourceKeysVectorPrefilter(:final sourceKeys) => _sourceKeysFilter(
        sourceKeys,
      ),
    };
  }

  /// 只按来源键放行；空的键集合用不可能命中的等值表达式表示。
  String _sourceKeysFilter(Set<String> sourceKeys) {
    if (sourceKeys.isEmpty) return "source_key = ''";
    return _sourceKeysClause(sourceKeys);
  }

  /// 把来源键拼成一条或几条 `source_key in (...)`。
  ///
  /// 超过 [_filterKeysPerChunk] 个键时按块拆开、块之间用 `or` 连接，并套一层
  /// 括号，保证与 [VectorPrefilter] 其他条件组合时优先级不变。
  String _sourceKeysClause(Set<String> sourceKeys) {
    final clauses = <String>[];
    var values = <String>[];
    for (final key in sourceKeys) {
      values.add("'${_escape(key)}'");
      if (values.length >= _filterKeysPerChunk) {
        clauses.add('source_key in (${values.join(', ')})');
        values = <String>[];
      }
    }
    if (values.isNotEmpty) {
      clauses.add('source_key in (${values.join(', ')})');
    }
    return clauses.length == 1 ? clauses.first : '(${clauses.join(' or ')})';
  }

  String _conversationFilter(String? conversationId, Set<String> sourceKeys) {
    final clauses = <String>[];
    if (conversationId != null && conversationId.isNotEmpty) {
      clauses.add("conversation_id = '${_escape(conversationId)}'");
    }
    if (sourceKeys.isNotEmpty) {
      clauses.add(_sourceKeysClause(sourceKeys));
    }
    // 两个条件都为空时业务规则一条也不放行；用不可能命中的等值表达式表示。
    return clauses.isEmpty ? "source_key = ''" : clauses.join(' or ');
  }

  static String _escape(String value) {
    _validateKey(value);
    return value;
  }

  static void _validateKey(String value) {
    if (value.isEmpty || !_safeKey.hasMatch(value)) {
      throw ArgumentError.value(value, 'key', '来源键只能包含字母、数字、冒号、下划线与连字符');
    }
  }

  @override
  void clear() => _clear();

  int _clear() {
    _ensureOpen();
    final before = entryCount;
    _collection.close();
    final trash =
        '$collectionPath.trash-${DateTime.now().millisecondsSinceEpoch}';
    var renamed = false;
    try {
      Directory(collectionPath).renameSync(trash);
      renamed = true;
    } on FileSystemException {
      // 改名失败时退回直接删除；下次打开仍按损坏处理。
      try {
        Directory(collectionPath).deleteSync(recursive: true);
      } on FileSystemException {
        // 目录删不掉时创建会失败，由调用方按刷新失败处理。
      }
    }
    _collection = _createCollection(collectionPath, spec);
    _state = _IndexState(
      modelKey: _state.modelKey,
      dim: _state.dim,
      textVersion: _state.textVersion,
      epoch: _state.epoch,
      sourceCount: '0',
      shareSignature: _state.shareSignature,
    );
    _writeState();
    if (renamed) {
      try {
        Directory(trash).deleteSync(recursive: true);
      } on FileSystemException {
        // 下一次打开会再删。
      }
    }
    return before;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    try {
      _collection.flush();
    } on Object {
      // 关闭阶段不再因为刷盘失败抛错，句柄仍要释放。
    }
    _collection.close();
  }
}

/// 状态文件的内容：模型键、维度、文本处理版本、数据代次、刷新统计与可发送
/// 范围签名。
///
/// “已处理到的提交编号”不再写在这里：它挪进 `revision_cursor` 的非阻塞位置
/// （`IndexCursorNames.search`，方案 3.12）。同一版本内产生的旧状态文件仍然
/// 能读，多出来的 `commit_id` 键在解析时被忽略，下一次刷新按读取位置从 `HEAD`
/// 附近接着读；旧状态文件里没有新的键，也不会因此重建索引。
class _IndexState {
  _IndexState({
    required this.modelKey,
    required this.dim,
    required this.textVersion,
    required this.epoch,
    this.builtAt,
    required this.sourceCount,
    this.shareSignature,
    this.sourceStamps = const {},
    this.pendingChanges = 0,
  });

  factory _IndexState.fresh(EmbeddingModelSpec spec) => _IndexState(
    modelKey: spec.indexKey,
    dim: spec.dim,
    textVersion: spec.textVersion,
    epoch: '0',
    sourceCount: '0',
  );

  static _IndexState? parse(String raw) {
    try {
      final value = jsonDecode(raw);
      if (value is! Map) return null;
      final modelKey = value['model_key'];
      final dim = value['dim'];
      final textVersion = value['text_version'];
      if (modelKey is! String || dim is! int || textVersion is! String) {
        return null;
      }
      final builtAt = value['built_at'];
      final shareSignature = value['share_signature'];
      final rawPending = value['pending_changes'];
      final rawStamps = value['source_stamps'];
      final sourceStamps = <String, String>{};
      if (rawStamps is Map) {
        for (final entry in rawStamps.entries) {
          if (entry.key is String && entry.value is String) {
            sourceStamps[entry.key as String] = entry.value as String;
          }
        }
      }
      return _IndexState(
        modelKey: modelKey,
        dim: dim,
        textVersion: textVersion,
        epoch: '${value['epoch'] ?? '0'}',
        builtAt: builtAt is String ? builtAt : null,
        sourceCount: '${value['source_count'] ?? '0'}',
        shareSignature: shareSignature is String ? shareSignature : null,
        sourceStamps: sourceStamps,
        pendingChanges: rawPending is int && rawPending > 0 ? rawPending : 0,
      );
    } catch (_) {
      return null;
    }
  }

  final String modelKey;
  final int dim;
  final String textVersion;
  String epoch;
  String? builtAt;
  String sourceCount;

  /// 可发送范围签名：分享范围与选定的材料列表拼成，变化时向量集合整份重建。
  String? shareSignature;

  /// 来源的轻量版本戳表；只由索引刷新维护，辅助判断哪些来源不用再读正文。
  Map<String, String> sourceStamps;

  /// 距上一次合并段累计的写入与删除片段数；只由 [finishRefresh] 更新。
  int pendingChanges;

  Map<String, Object?> toJson() => {
    'model_key': modelKey,
    'dim': dim,
    'text_version': textVersion,
    'epoch': epoch,
    'built_at': builtAt,
    'source_count': sourceCount,
    'share_signature': shareSignature,
    if (sourceStamps.isNotEmpty) 'source_stamps': sourceStamps,
    if (pendingChanges > 0) 'pending_changes': pendingChanges,
  };
}
