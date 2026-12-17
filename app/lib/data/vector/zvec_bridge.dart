import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

/// zvec 0.9.0 的 C ABI 绑定；桥接层的 C++ 源码在 `native/zvec_bridge/`。
///
/// 这一层只负责三件事：把 Dart 值装进 C 结构体、调用桥接层、把返回的 JSON 与
/// 错误码翻译成 Dart 类型。索引目录、状态文件、重试与降级都在
/// `zvec_vector_index.dart` 里，与 C++ 侧的实现细节无关。
///
/// 原生库由构建钩子 `hook/build.dart` 编译成代码资产，`@Native` 的 assetId
/// 必须与那个钩子里的 assetName 一致；zvec 自己的动态库在运行时按路径加载，
/// 见 [resolveLibraryPath]。
const String _assetId = 'package:zhixin/data/vector/zvec_bridge.dart';

/// 桥接层与 Dart 绑定共用的 ABI 版本；两边不一致时直接失败。
///
/// 2 对应 `zb_collection_prune_sources` 增加错误消息出参：清空索引时部分主键
/// 删不掉，原生侧要能把原因交回 Dart，而不是只让返回条数偏小。
/// 3 对应新增 `zb_collection_search_hybrid`：全文与向量两路走一次原生
/// MultiQuery，由引擎按 RRF 融合，预算、过滤与输出字段共用同一套语义。
const int zvecBridgeAbiVersion = 3;

// ---------------------------------------------------------------------------
// C ABI
// ---------------------------------------------------------------------------

/// 字段值类型，与 `zvec_bridge.h` 的 `zb_field_type` 一致。
class ZvecBridgeFieldType {
  const ZvecBridgeFieldType._();

  static const int string = 0;
  static const int int64 = 1;
  static const int double = 2;
  static const int vector = 3;
}

/// 字段索引类型，与 `zvec_bridge.h` 的 `zb_index_kind` 一致。
class ZvecBridgeIndexKind {
  const ZvecBridgeIndexKind._();

  static const int none = 0;
  static const int invert = 1;
  static const int fts = 2;
  static const int flat = 3;
}

/// 向量距离，与 `zvec_bridge.h` 的 `zb_metric` 一致。
class ZvecBridgeMetric {
  const ZvecBridgeMetric._();

  static const int l2 = 0;
  static const int innerProduct = 1;
  static const int cosine = 2;
}

/// 桥接层返回的状态码，与 `zvec_bridge.h` 的 `zb_status` 一致。
class ZvecBridgeStatus {
  const ZvecBridgeStatus._();

  static const int ok = 0;
  static const int error = 1;
  static const int locked = 2;
  static const int invalidArgument = 3;
  static const int notAvailable = 4;
  static const int incompatible = 5;
  static const int resourceExhausted = 6;
  static const int permissionDenied = 7;
  static const int unavailable = 8;
  static const int notSupported = 9;
}

final class ZbFieldSpec extends Struct {
  external Pointer<Utf8> name;
  @Int32()
  external int type;
  @Int32()
  external int dimension;
  @Int32()
  external int indexKind;
  @Int32()
  external int metric;
  external Pointer<Utf8> tokenizer;
  @Int32()
  external int nullable;
  external Pointer<Utf8> ftsFilters;
  external Pointer<Utf8> ftsParams;
}

/// 集合级选项；与 `zb_collection_options` 对应，字段为负值时表示不设置。
final class ZbCollectionOptions extends Struct {
  @Int32()
  external int enableMmap;
  @Int64()
  external int maxBufferSize;
}

final class ZbSchema extends Struct {
  external Pointer<Utf8> collectionName;
  external Pointer<ZbFieldSpec> fields;
  @Size()
  external int fieldCount;
}

final class ZbField extends Struct {
  external Pointer<Utf8> name;
  @Int32()
  external int type;
  @Int32()
  external int isNull;
  external Pointer<Utf8> str;
  @Size()
  external int strLen;
  @Int64()
  external int i64;
  @Double()
  external double f64;
}

final class ZbDoc extends Struct {
  external Pointer<Utf8> pk;
  external Pointer<ZbField> fields;
  @Size()
  external int fieldCount;
}

@Native<Int32 Function()>(symbol: 'zb_abi_version', assetId: _assetId)
external int _zbAbiVersion();

@Native<Int32 Function(Pointer<Utf8>)>(symbol: 'zb_load', assetId: _assetId)
external int _zbLoad(Pointer<Utf8> libraryPath);

@Native<Pointer<Utf8> Function()>(symbol: 'zb_zvec_version', assetId: _assetId)
external Pointer<Utf8> _zbZvecVersion();

@Native<Int32 Function(Int64, Uint32, Uint32, Pointer<Utf8>, Int32, Int32)>(
  symbol: 'zb_initialize',
  assetId: _assetId,
)
external int _zbInitialize(
  int memoryLimitBytes,
  int queryThreads,
  int optimizeThreads,
  Pointer<Utf8> logDirectory,
  int logFileMb,
  int overdueDays,
);

@Native<Int32 Function()>(symbol: 'zb_is_initialized', assetId: _assetId)
external int _zbIsInitialized();

@Native<Int32 Function()>(symbol: 'zb_shutdown', assetId: _assetId)
external int _zbShutdown();

@Native<Pointer<Utf8> Function()>(symbol: 'zb_last_error', assetId: _assetId)
external Pointer<Utf8> _zbLastError();

@Native<
  Int32 Function(
    Pointer<Utf8>,
    Pointer<ZbSchema>,
    Pointer<ZbCollectionOptions>,
    Pointer<Pointer<NativeType>>,
  )
>(symbol: 'zb_collection_create', assetId: _assetId)
external int _zbCollectionCreate(
  Pointer<Utf8> path,
  Pointer<ZbSchema> schema,
  Pointer<ZbCollectionOptions> options,
  Pointer<Pointer<NativeType>> outIndex,
);

@Native<
  Int32 Function(
    Pointer<Utf8>,
    Pointer<ZbSchema>,
    Pointer<ZbCollectionOptions>,
    Pointer<Pointer<NativeType>>,
  )
>(symbol: 'zb_collection_open', assetId: _assetId)
external int _zbCollectionOpen(
  Pointer<Utf8> path,
  Pointer<ZbSchema> expected,
  Pointer<ZbCollectionOptions> options,
  Pointer<Pointer<NativeType>> outIndex,
);

@Native<Int32 Function(Pointer<NativeType>)>(
  symbol: 'zb_collection_close',
  assetId: _assetId,
)
external int _zbCollectionClose(Pointer<NativeType> index);

@Native<Int32 Function(Pointer<NativeType>)>(
  symbol: 'zb_collection_flush',
  assetId: _assetId,
)
external int _zbCollectionFlush(Pointer<NativeType> index);

@Native<Int32 Function(Pointer<NativeType>)>(
  symbol: 'zb_collection_optimize',
  assetId: _assetId,
)
external int _zbCollectionOptimize(Pointer<NativeType> index);

@Native<Int32 Function(Pointer<NativeType>, Pointer<Uint64>)>(
  symbol: 'zb_collection_doc_count',
  assetId: _assetId,
)
external int _zbCollectionDocCount(
  Pointer<NativeType> index,
  Pointer<Uint64> outCount,
);

@Native<
  Int32 Function(
    Pointer<NativeType>,
    Pointer<ZbDoc>,
    Size,
    Pointer<Uint64>,
    Pointer<Pointer<Utf8>>,
  )
>(symbol: 'zb_collection_upsert', assetId: _assetId)
external int _zbCollectionUpsert(
  Pointer<NativeType> index,
  Pointer<ZbDoc> docs,
  int docCount,
  Pointer<Uint64> outErrorCount,
  Pointer<Pointer<Utf8>> outErrorMessages,
);

@Native<Int32 Function(Pointer<NativeType>, Pointer<Utf8>)>(
  symbol: 'zb_collection_delete_by_filter',
  assetId: _assetId,
)
external int _zbCollectionDeleteByFilter(
  Pointer<NativeType> index,
  Pointer<Utf8> filter,
);

@Native<
  Int32 Function(
    Pointer<NativeType>,
    Pointer<Pointer<Utf8>>,
    Size,
    Pointer<Uint64>,
    Pointer<Pointer<Utf8>>,
  )
>(symbol: 'zb_collection_delete_docs', assetId: _assetId)
external int _zbCollectionDeleteDocs(
  Pointer<NativeType> index,
  Pointer<Pointer<Utf8>> keys,
  int keyCount,
  Pointer<Uint64> outDeleted,
  Pointer<Pointer<Utf8>> outErrorMessages,
);

@Native<
  Int32 Function(
    Pointer<NativeType>,
    Pointer<Utf8>,
    Pointer<Float>,
    Size,
    Int32,
    Pointer<Utf8>,
    Pointer<Pointer<Utf8>>,
    Size,
    Pointer<Pointer<Utf8>>,
  )
>(symbol: 'zb_collection_search_vector', assetId: _assetId)
external int _zbCollectionSearchVector(
  Pointer<NativeType> index,
  Pointer<Utf8> field,
  Pointer<Float> vector,
  int dimension,
  int topk,
  Pointer<Utf8> filter,
  Pointer<Pointer<Utf8>> outputFields,
  int outputFieldCount,
  Pointer<Pointer<Utf8>> outJson,
);

@Native<
  Int32 Function(
    Pointer<NativeType>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Int32,
    Pointer<Utf8>,
    Pointer<Pointer<Utf8>>,
    Size,
    Pointer<Pointer<Utf8>>,
  )
>(symbol: 'zb_collection_search_text', assetId: _assetId)
external int _zbCollectionSearchText(
  Pointer<NativeType> index,
  Pointer<Utf8> field,
  Pointer<Utf8> matchString,
  int topk,
  Pointer<Utf8> filter,
  Pointer<Pointer<Utf8>> outputFields,
  int outputFieldCount,
  Pointer<Pointer<Utf8>> outJson,
);

@Native<
  Int32 Function(
    Pointer<NativeType>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Float>,
    Size,
    Int32,
    Int32,
    Pointer<Utf8>,
    Pointer<Pointer<Utf8>>,
    Size,
    Pointer<Pointer<Utf8>>,
  )
>(symbol: 'zb_collection_search_hybrid', assetId: _assetId)
external int _zbCollectionSearchHybrid(
  Pointer<NativeType> index,
  Pointer<Utf8> textField,
  Pointer<Utf8> matchString,
  Pointer<Utf8> vectorField,
  Pointer<Float> vector,
  int dimension,
  int topk,
  int rankConstant,
  Pointer<Utf8> filter,
  Pointer<Pointer<Utf8>> outputFields,
  int outputFieldCount,
  Pointer<Pointer<Utf8>> outJson,
);

@Native<
  Int32 Function(
    Pointer<NativeType>,
    Pointer<Pointer<Utf8>>,
    Size,
    Pointer<Pointer<Utf8>>,
    Size,
    Pointer<Pointer<Utf8>>,
  )
>(symbol: 'zb_collection_fetch', assetId: _assetId)
external int _zbCollectionFetch(
  Pointer<NativeType> index,
  Pointer<Pointer<Utf8>> keys,
  int keyCount,
  Pointer<Pointer<Utf8>> outputFields,
  int outputFieldCount,
  Pointer<Pointer<Utf8>> outJson,
);

@Native<Void Function(Pointer<Utf8>)>(
  symbol: 'zb_string_free',
  assetId: _assetId,
)
external void _zbStringFree(Pointer<Utf8> value);

@Native<
  Int32 Function(
    Pointer<NativeType>,
    Pointer<Utf8>,
    Pointer<Pointer<Utf8>>,
    Size,
    Pointer<Uint64>,
    Pointer<Pointer<Utf8>>,
  )
>(symbol: 'zb_collection_prune_sources', assetId: _assetId)
external int _zbCollectionPruneSources(
  Pointer<NativeType> index,
  Pointer<Utf8> sourceField,
  Pointer<Pointer<Utf8>> keepKeys,
  int keepCount,
  Pointer<Uint64> outDeleted,
  Pointer<Pointer<Utf8>> outErrorMessages,
);

// ---------------------------------------------------------------------------
// Dart 侧封装
// ---------------------------------------------------------------------------

/// 桥接层调用失败：状态码之外还带上下文与 zvec 自己的错误文本。
class ZvecBridgeException implements Exception {
  ZvecBridgeException(this.status, this.message);

  final int status;
  final String message;

  /// collection 被另一个句柄占用时，调用方按退避重试。
  bool get isLocked => status == ZvecBridgeStatus.locked;

  /// 失败来自运行环境而不是索引内容：内存不足、权限受限、引擎暂不可用或这次
  /// 操作不受支持。调用方据此保留磁盘上的索引、把失败当可重试处理；把它当成
  /// 结构损坏会把一份好索引删掉重建，代价是整库重新嵌入。
  bool get isEnvironmentFailure =>
      status == ZvecBridgeStatus.resourceExhausted ||
      status == ZvecBridgeStatus.permissionDenied ||
      status == ZvecBridgeStatus.unavailable ||
      status == ZvecBridgeStatus.notSupported ||
      status == ZvecBridgeStatus.notAvailable;

  @override
  String toString() => 'ZvecBridgeException($status): $message';
}

/// 一条命中：主键、分数与按需取回的字段。
class ZvecBridgeHit {
  const ZvecBridgeHit({
    required this.pk,
    required this.score,
    required this.fields,
  });

  final String? pk;
  final double score;
  final Map<String, Object?> fields;
}

/// 桥接层的进程级入口。
///
/// zvec 的引擎按进程初始化一次，因此加载与初始化都做成幂等；多个 isolate 同时
/// 调用时由原生侧的互斥锁串行化。
class ZvecBridge {
  ZvecBridge._();

  static bool _loaded = false;
  static bool _initialized = false;

  /// 桥接层动态库是否可用；`@Native` 找不到资产时会抛错，这里兜住。
  static bool get isAvailable {
    try {
      return _zbAbiVersion() == zvecBridgeAbiVersion;
    } on Object {
      return false;
    }
  }

  /// 加载 zvec 原生库；可重复调用。
  static void load({String? libraryPath}) {
    if (_loaded) return;
    final int abiVersion;
    try {
      abiVersion = _zbAbiVersion();
    } on Object catch (error) {
      // 构建钩子没跑（例如直接跑 dart 脚本）时，@Native 找不到代码资产会抛错。
      throw ZvecBridgeException(
        ZvecBridgeStatus.notAvailable,
        '原生桥接层没有加载：$error；先执行 flutter pub get 与一次 flutter test',
      );
    }
    if (abiVersion != zvecBridgeAbiVersion) {
      throw ZvecBridgeException(
        ZvecBridgeStatus.incompatible,
        '原生桥接层的 ABI 版本（$abiVersion）与 Dart 绑定（$zvecBridgeAbiVersion）不一致',
      );
    }
    final path = resolveLibraryPath(override: libraryPath);
    final nativePath = path == null ? nullptr : path.toNativeUtf8();
    final int status;
    try {
      status = _zbLoad(nativePath);
    } finally {
      if (path != null) malloc.free(nativePath);
    }
    if (status != ZvecBridgeStatus.ok) throw _failure('加载 zvec 原生库');
    _loaded = true;
  }

  /// 初始化引擎：内存上限、查询与优化线程数、可选的日志目录。
  static void initialize({
    int memoryLimitBytes = 2 * 1024 * 1024 * 1024,
    int queryThreads = 1,
    int optimizeThreads = 1,
    String? logDirectory,
  }) {
    load();
    if (_initialized) return;
    final logPath = logDirectory == null || logDirectory.isEmpty
        ? nullptr
        : logDirectory.toNativeUtf8();
    final int status;
    try {
      status = _zbInitialize(
        memoryLimitBytes,
        queryThreads,
        optimizeThreads,
        logPath,
        -1,
        -1,
      );
    } finally {
      // 传入空指针时 free 是空操作，不需要再判空。
      malloc.free(logPath);
    }
    if (status != ZvecBridgeStatus.ok) throw _failure('初始化 zvec 引擎');
    _initialized = true;
  }

  static bool get isInitialized => _initialized || _zbIsInitialized() != 0;

  /// 原生库报告的版本串。
  static String get version => _zbZvecVersion().toDartString();

  /// 桥接层与 Dart 绑定共用的 ABI 版本；`flutter analyze` 与冒烟用例用它核对。
  static int get abiVersion => _zbAbiVersion();

  /// zvec 原生库的路径：环境变量优先，否则按平台约定；返回 null 表示交给系统查找。
  ///
  /// 桌面平台上 C 库放在可执行文件旁边或它的 `lib` 子目录（`fetch_zvec.dart`
  /// 解压出来的布局）；macOS 的 `.app` 包里还可能是 `Contents/Frameworks`。iOS
  /// 走 XCFramework 静态链接，不按路径打开，这一层在 Xcode 工程里接。
  static String? resolveLibraryPath({String? override}) {
    final configured = override ?? Platform.environment['ZVEC_LIBRARY_PATH'];
    if (configured != null && configured.isNotEmpty) return configured;
    if (Platform.isAndroid) return 'libzvec_c_api.so';
    if (Platform.isIOS) return null;
    final executableDirectory = File(Platform.resolvedExecutable).parent.path;
    if (Platform.isWindows) {
      final candidate = p.join(executableDirectory, 'zvec_c_api.dll');
      return File(candidate).existsSync() ? candidate : null;
    }
    if (Platform.isMacOS) {
      for (final candidate in [
        p.join(executableDirectory, 'libzvec_c_api.dylib'),
        p.join(executableDirectory, '..', 'Frameworks', 'libzvec_c_api.dylib'),
        p.join(executableDirectory, 'lib', 'libzvec_c_api.dylib'),
      ]) {
        if (File(candidate).existsSync()) return candidate;
      }
      return null;
    }
    if (Platform.isLinux) {
      final candidate = p.join(executableDirectory, 'lib', 'libzvec_c_api.so');
      return File(candidate).existsSync() ? candidate : null;
    }
    return null;
  }

  static void shutdown() {
    if (!_loaded) return;
    final status = _zbShutdown();
    if (status != ZvecBridgeStatus.ok) throw _failure('关闭 zvec 引擎');
    _initialized = false;
  }

  static ZvecBridgeException _failure(
    String context, [
    int status = ZvecBridgeStatus.error,
  ]) {
    final detail = _zbLastError().toDartString();
    return ZvecBridgeException(
      status,
      detail.isEmpty ? context : '$context：$detail',
    );
  }

  static Never _throw(int status, String context) {
    final detail = _zbLastError().toDartString();
    final message = detail.isEmpty ? context : '$context：$detail';
    throw ZvecBridgeException(status, message);
  }

  /// 打开或新建一个 collection；目录不存在时创建。
  static ZvecCollection createCollection(
    String path, {
    required List<ZvecFieldSpec> fields,
    String collectionName = 'zhixin_vector_index',
    ZvecCollectionOptions? options,
  }) {
    load();
    return using((Arena arena) {
      final schema = _fillSchema(arena, fields, collectionName);
      final outIndex = arena<Pointer<NativeType>>();
      final status = _zbCollectionCreate(
        path.toNativeUtf8(allocator: arena),
        schema,
        _fillOptions(arena, options),
        outIndex,
      );
      if (status != ZvecBridgeStatus.ok) _throw(status, '创建向量索引');
      return ZvecCollection._(outIndex.value);
    });
  }

  /// 打开已有 collection；被占用时抛出的异常带 [ZvecBridgeException.isLocked]。
  ///
  /// [expectedFields] 不为空时由原生侧核对已有 collection 的实际字段与向量维度；
  /// 对不上时按结构损坏抛异常，由调用方改名重建，避免错误延迟到写入或检索。
  static ZvecCollection openCollection(
    String path, {
    List<ZvecFieldSpec>? expectedFields,
    String collectionName = 'zhixin_vector_index',
    ZvecCollectionOptions? options,
  }) {
    load();
    return using((Arena arena) {
      final schema = expectedFields == null
          ? nullptr
          : _fillSchema(arena, expectedFields, collectionName);
      final outIndex = arena<Pointer<NativeType>>();
      final status = _zbCollectionOpen(
        path.toNativeUtf8(allocator: arena),
        schema,
        _fillOptions(arena, options),
        outIndex,
      );
      if (status != ZvecBridgeStatus.ok) _throw(status, '打开向量索引');
      return ZvecCollection._(outIndex.value);
    });
  }

  /// 把集合选项装进 `zb_collection_options`；没有给选项时传空指针用引擎默认值。
  static Pointer<ZbCollectionOptions> _fillOptions(
    Arena arena,
    ZvecCollectionOptions? options,
  ) {
    if (options == null) return nullptr;
    final native = arena<ZbCollectionOptions>();
    native.ref
      ..enableMmap = options.enableMmap == null
          ? -1
          : (options.enableMmap! ? 1 : 0)
      ..maxBufferSize = options.maxBufferSize ?? 0;
    return native;
  }

  /// 把字段定义装进 `zb_schema`；创建与打开校验共用同一份装填逻辑。
  static Pointer<ZbSchema> _fillSchema(
    Arena arena,
    List<ZvecFieldSpec> fields,
    String collectionName,
  ) {
    final schema = arena<ZbSchema>();
    final specs = arena<ZbFieldSpec>(fields.length);
    for (var i = 0; i < fields.length; i++) {
      final field = fields[i];
      final native = specs + i;
      native.ref
        ..name = field.name.toNativeUtf8(allocator: arena)
        ..type = field.type
        ..dimension = field.dimension
        ..indexKind = field.indexKind
        ..metric = field.metric
        ..tokenizer = field.tokenizer == null
            ? nullptr
            : field.tokenizer!.toNativeUtf8(allocator: arena)
        ..nullable = field.nullable ? 1 : 0
        ..ftsFilters = field.ftsFilters == null
            ? nullptr
            : field.ftsFilters!.toNativeUtf8(allocator: arena)
        ..ftsParams = field.ftsParams == null
            ? nullptr
            : field.ftsParams!.toNativeUtf8(allocator: arena);
    }
    schema.ref
      ..collectionName = collectionName.toNativeUtf8(allocator: arena)
      ..fields = specs
      ..fieldCount = fields.length;
    return schema;
  }
}

/// 一个字段的定义；与 `zvec_bridge.h` 的 `zb_field_spec` 对应。
class ZvecFieldSpec {
  const ZvecFieldSpec({
    required this.name,
    required this.type,
    this.dimension = 0,
    this.indexKind = ZvecBridgeIndexKind.none,
    this.metric = ZvecBridgeMetric.cosine,
    this.tokenizer,
    this.nullable = false,
    this.ftsFilters,
    this.ftsParams,
  });

  final String name;
  final int type;
  final int dimension;
  final int indexKind;
  final int metric;
  final String? tokenizer;
  final bool nullable;

  /// FTS 词元过滤器，逗号分隔，例如 `lowercase,ascii_folding`；为空时用引擎默认
  /// 管道。只对 FTS 字段生效。
  final String? ftsFilters;

  /// FTS 分词参数，JSON 对象串，例如 `{"cut_mode":"search"}`；为空时用引擎默认。
  /// 只对 FTS 字段生效。
  final String? ftsParams;
}

/// 集合级选项；与 `zvec_bridge.h` 的 `zb_collection_options` 对应。
///
/// 为空表示不设置，沿用引擎默认值：[enableMmap] 打开内存映射，大索引不必整体读进
/// 内存；[maxBufferSize] 是写入缓冲上限的字节数，低内存机型可以调小。
class ZvecCollectionOptions {
  const ZvecCollectionOptions({this.enableMmap, this.maxBufferSize});

  final bool? enableMmap;
  final int? maxBufferSize;
}

/// 一个字段值；写入时按类型取其中一个成员。
class ZvecFieldValue {
  const ZvecFieldValue._({
    required this.name,
    required this.type,
    this.string,
    this.integer,
    this.number,
    this.vector,
    this.isNull = false,
  });

  factory ZvecFieldValue.string(String name, String value) => ZvecFieldValue._(
    name: name,
    type: ZvecBridgeFieldType.string,
    string: value,
  );

  factory ZvecFieldValue.int64(String name, int value) => ZvecFieldValue._(
    name: name,
    type: ZvecBridgeFieldType.int64,
    integer: value,
  );

  factory ZvecFieldValue.double(String name, double value) => ZvecFieldValue._(
    name: name,
    type: ZvecBridgeFieldType.double,
    number: value,
  );

  factory ZvecFieldValue.vector(String name, Float32List value) =>
      ZvecFieldValue._(
        name: name,
        type: ZvecBridgeFieldType.vector,
        vector: value,
      );

  factory ZvecFieldValue.nullField(String name, {required int type}) =>
      ZvecFieldValue._(name: name, type: type, isNull: true);

  final String name;
  final int type;
  final String? string;
  final int? integer;
  final double? number;
  final Float32List? vector;
  final bool isNull;
}

/// 一条待写入的文档：主键加一组字段。
class ZvecDocument {
  ZvecDocument({required this.pk, required this.fields});

  final String pk;
  final List<ZvecFieldValue> fields;
}

/// 一个打开的 collection；关闭之后句柄失效。
class ZvecCollection {
  ZvecCollection._(this._handle);

  final Pointer<NativeType> _handle;
  bool _closed = false;

  void _ensureOpen() {
    if (_closed) throw StateError('collection 已经关闭');
  }

  int docCount() {
    _ensureOpen();
    return using((Arena arena) {
      final out = arena<Uint64>();
      final status = _zbCollectionDocCount(_handle, out);
      if (status != ZvecBridgeStatus.ok) {
        ZvecBridge._throw(status, '读取索引条数');
      }
      return out.value;
    });
  }

  void flush() {
    _ensureOpen();
    final status = _zbCollectionFlush(_handle);
    if (status != ZvecBridgeStatus.ok) ZvecBridge._throw(status, '刷盘');
  }

  void optimize() {
    _ensureOpen();
    final status = _zbCollectionOptimize(_handle);
    if (status != ZvecBridgeStatus.ok) ZvecBridge._throw(status, '整理索引');
  }

  /// 批量写入；返回失败条数，失败时抛异常。
  int upsert(List<ZvecDocument> documents) {
    _ensureOpen();
    if (documents.isEmpty) return 0;
    return using((Arena arena) {
      // 字段名在一条文档里重复出现、在一批文档里更是反复出现：同一次调用里每个
      // 名字只编码一次，原生指针放进当次 Arena 一起释放。
      final fieldNames = <String, Pointer<Utf8>>{};
      Pointer<Utf8> nameOf(String name) =>
          fieldNames[name] ??= name.toNativeUtf8(allocator: arena);
      final docs = arena<ZbDoc>(documents.length);
      for (var i = 0; i < documents.length; i++) {
        final document = documents[i];
        final native = docs + i;
        final fields = arena<ZbField>(document.fields.length);
        for (var f = 0; f < document.fields.length; f++) {
          final field = document.fields[f];
          final target = fields + f;
          target.ref
            ..name = nameOf(field.name)
            ..type = field.type
            ..isNull = field.isNull ? 1 : 0
            ..i64 = field.integer ?? 0
            ..f64 = field.number ?? 0;
          final bytes = field.vector;
          if (bytes != null) {
            // 整块拷贝：逐元素写原生指针在 1024 维向量上一条就是上千次写。
            final pointer = arena<Float>(bytes.length);
            pointer.asTypedList(bytes.length).setAll(0, bytes);
            target.ref
              ..str = pointer.cast<Utf8>()
              ..strLen = bytes.length * sizeOf<Float>();
          } else if (field.string != null) {
            // 一次编码出 UTF-8 字节，末尾补 NUL 交给引擎按 C 字符串读，长度按
            // 不含 NUL 的字节数写：`Utf8Pointer.length` 会再扫描一遍字符串，
            // 而且空串上减一会得到 -1。末尾的 0 显式写入，不依赖 Arena 默认
            // 清零：换分配器之后这里仍然是合法的 C 字符串。
            final bytes = utf8.encode(field.string!);
            final pointer = arena<Uint8>(bytes.length + 1);
            final typed = pointer.asTypedList(bytes.length + 1);
            typed.setAll(0, bytes);
            typed[bytes.length] = 0;
            target.ref
              ..str = pointer.cast<Utf8>()
              ..strLen = bytes.length;
          } else {
            target.ref
              ..str = nullptr
              ..strLen = 0;
          }
        }
        native.ref
          ..pk = document.pk.toNativeUtf8(allocator: arena)
          ..fields = fields
          ..fieldCount = document.fields.length;
      }
      final errorCount = arena<Uint64>();
      final errorMessages = arena<Pointer<Utf8>>();
      final status = _zbCollectionUpsert(
        _handle,
        docs,
        documents.length,
        errorCount,
        errorMessages,
      );
      final messages = errorMessages.value;
      String? detail;
      if (messages != nullptr) {
        detail = messages.toDartString();
        _zbStringFree(messages);
      }
      if (status != ZvecBridgeStatus.ok) {
        ZvecBridge._throw(status, '写入向量索引');
      }
      final failed = errorCount.value;
      if (failed > 0) {
        // 部分文档没写进去时异常带上失败条数与引擎给出的首条原因，便于区分
        // 维度不一致、磁盘满或编码异常。
        throw ZvecBridgeException(
          ZvecBridgeStatus.error,
          '写入向量索引：$failed 条未写入${detail == null || detail.isEmpty ? '' : '；$detail'}',
        );
      }
      return failed;
    });
  }

  void deleteByFilter(String filter) {
    _ensureOpen();
    using((Arena arena) {
      final status = _zbCollectionDeleteByFilter(
        _handle,
        filter.toNativeUtf8(allocator: arena),
      );
      if (status != ZvecBridgeStatus.ok) {
        ZvecBridge._throw(status, '按来源删除索引条目');
      }
    });
  }

  /// 按主键批量删除，返回实际删除条数；桥接层按批切分，调用方不必自己分组。
  ///
  /// 删除缩减来源多出来的片段时用它：主键是明确的，不必拼过滤表达式，也不经过
  /// 表达式解析；不存在的主键不计入删除条数。部分主键删不掉时抛异常并带上首条
  /// 失败的原因，不再只把失败条数吞掉。
  int deleteDocs(List<String> keys) {
    _ensureOpen();
    if (keys.isEmpty) return 0;
    return using((Arena arena) {
      final nativeKeys = arena<Pointer<Utf8>>(keys.length);
      for (var i = 0; i < keys.length; i++) {
        (nativeKeys + i).value = keys[i].toNativeUtf8(allocator: arena);
      }
      final outDeleted = arena<Uint64>();
      final outMessages = arena<Pointer<Utf8>>();
      final status = _zbCollectionDeleteDocs(
        _handle,
        nativeKeys,
        keys.length,
        outDeleted,
        outMessages,
      );
      String? detail;
      final messages = outMessages.value;
      if (messages != nullptr) {
        detail = messages.toDartString();
        _zbStringFree(messages);
      }
      if (status != ZvecBridgeStatus.ok) {
        ZvecBridge._throw(status, '按主键删除索引条目');
      }
      if (detail != null && detail.isNotEmpty) {
        throw ZvecBridgeException(ZvecBridgeStatus.error, '按主键删除索引条目：$detail');
      }
      return outDeleted.value;
    });
  }

  /// 向量检索。
  List<ZvecBridgeHit> searchVector({
    required String field,
    required Float32List vector,
    required int topk,
    String? filter,
    List<String> outputFields = const [],
  }) {
    _ensureOpen();
    return using((Arena arena) {
      final vectorPointer = arena<Float>(vector.length);
      // 整块拷贝，避免按元素写原生指针。
      vectorPointer.asTypedList(vector.length).setAll(0, vector);
      final fields = _allocateStringPointer(
        arena,
        outputFields,
        emptyWhenBlank: true,
      );
      final outJson = arena<Pointer<Utf8>>();
      final status = _zbCollectionSearchVector(
        _handle,
        field.toNativeUtf8(allocator: arena),
        vectorPointer,
        vector.length,
        topk,
        _nullableString(arena, filter),
        fields,
        outputFields.length,
        outJson,
      );
      if (status != ZvecBridgeStatus.ok) {
        ZvecBridge._throw(status, '向量检索');
      }
      return _decodeHits(outJson.value);
    });
  }

  /// 全文检索；只有纯文本 collection 支持。
  ///
  /// 查询只挂全文载荷、不设向量，引擎按 BM25 直接给出前 [topk] 条，分数是引擎
  /// 的相关度。[includeContent] 为 false 时不取回正文，生产路径不需要它，省下
  /// 大字段的序列化与跨线程拷贝。
  List<ZvecBridgeHit> searchText({
    required String field,
    required String matchString,
    required int topk,
    String? filter,
    List<String> outputFields = const [],
  }) {
    _ensureOpen();
    return using((Arena arena) {
      final fields = _allocateStringPointer(
        arena,
        outputFields,
        emptyWhenBlank: true,
      );
      final outJson = arena<Pointer<Utf8>>();
      final status = _zbCollectionSearchText(
        _handle,
        field.toNativeUtf8(allocator: arena),
        matchString.toNativeUtf8(allocator: arena),
        topk,
        _nullableString(arena, filter),
        fields,
        outputFields.length,
        outJson,
      );
      if (status != ZvecBridgeStatus.ok) {
        ZvecBridge._throw(status, '关键词检索');
      }
      return _decodeHits(outJson.value);
    });
  }

  /// 混合检索：全文与向量两路候选交给引擎的原生 MultiQuery，按 RRF 融合。
  ///
  /// [matchString] 为空时只看向量一路，[vector] 为空时只看全文一路，两路都
  /// 为空时返回空列表。`topk` 同时是每一路子查询的候选数与融合后返回的条数，
  /// [rankConstant] 是 RRF 平滑常数（应用层传 `vectorFusionRankConstant`）。
  /// 每条命中的 `score` 是引擎给出的融合分；字段仍按 [outputFields] 取回。
  List<ZvecBridgeHit> searchHybrid({
    required String textField,
    required String matchString,
    required String vectorField,
    required Float32List vector,
    required int topk,
    required int rankConstant,
    String? filter,
    List<String> outputFields = const [],
  }) {
    _ensureOpen();
    return using((Arena arena) {
      // 空向量传空指针与 dimension = 0，原生侧把它当作“向量一路缺席”；
      // 非空时整块拷贝，避免按元素写原生指针。
      final vectorPointer = vector.isEmpty
          ? nullptr
          : arena<Float>(vector.length);
      if (vectorPointer != nullptr) {
        vectorPointer.asTypedList(vector.length).setAll(0, vector);
      }
      final fields = _allocateStringPointer(
        arena,
        outputFields,
        emptyWhenBlank: true,
      );
      final outJson = arena<Pointer<Utf8>>();
      final status = _zbCollectionSearchHybrid(
        _handle,
        textField.toNativeUtf8(allocator: arena),
        matchString.toNativeUtf8(allocator: arena),
        vectorField.toNativeUtf8(allocator: arena),
        vectorPointer,
        vector.length,
        topk,
        rankConstant,
        _nullableString(arena, filter),
        fields,
        outputFields.length,
        outJson,
      );
      if (status != ZvecBridgeStatus.ok) {
        ZvecBridge._throw(status, '混合检索');
      }
      return _decodeHits(outJson.value);
    });
  }

  /// 按主键取文档；不存在的主键不出现在结果里。
  List<ZvecBridgeHit> fetch(
    List<String> keys, {
    List<String> outputFields = const [],
  }) {
    _ensureOpen();
    if (keys.isEmpty) return const [];
    return using((Arena arena) {
      final nativeKeys = arena<Pointer<Utf8>>(keys.length);
      for (var i = 0; i < keys.length; i++) {
        (nativeKeys + i).value = keys[i].toNativeUtf8(allocator: arena);
      }
      final fields = _allocateStringPointer(
        arena,
        outputFields,
        emptyWhenBlank: true,
      );
      final outJson = arena<Pointer<Utf8>>();
      final status = _zbCollectionFetch(
        _handle,
        nativeKeys,
        keys.length,
        fields,
        outputFields.length,
        outJson,
      );
      if (status != ZvecBridgeStatus.ok) {
        ZvecBridge._throw(status, '读取索引条目');
      }
      return _decodeHits(outJson.value);
    });
  }

  void close() {
    if (_closed) return;
    _closed = true;
    final status = _zbCollectionClose(_handle);
    if (status != ZvecBridgeStatus.ok) ZvecBridge._throw(status, '关闭向量索引');
  }

  /// 删除 [field] 的值不在 [keep] 里的全部文档，返回实际删除条数。
  ///
  /// 桥接层用引擎的文档迭代器遍历一个快照、按主键分批删除，不把来源键拼成
  /// `not in` 表达式，因此清理开销只与索引条数有关，与来源数无关。部分主键删
  /// 不掉时与 [deleteDocs] 同口径：抛异常并带上失败条数与首条原因，不再只让
  /// 返回条数偏小。
  int pruneSources(Set<String> keep, {required String field}) {
    _ensureOpen();
    return using((Arena arena) {
      final keys = keep.isEmpty ? nullptr : arena<Pointer<Utf8>>(keep.length);
      var index = 0;
      for (final key in keep) {
        (keys + index).value = key.toNativeUtf8(allocator: arena);
        index++;
      }
      final outDeleted = arena<Uint64>();
      // 原生侧只在确有删除失败时才写这条错误文本，全部成功时保持这里置入的
      // 空指针不变，所以进入调用前必须先置空，不能依赖 arena 的初值。
      final outMessages = arena<Pointer<Utf8>>();
      outMessages.value = nullptr;
      final status = _zbCollectionPruneSources(
        _handle,
        field.toNativeUtf8(allocator: arena),
        keys,
        keep.length,
        outDeleted,
        outMessages,
      );
      String? detail;
      final messages = outMessages.value;
      if (messages != nullptr) {
        detail = messages.toDartString();
        _zbStringFree(messages);
      }
      if (status != ZvecBridgeStatus.ok) {
        ZvecBridge._throw(status, '清理索引里过期的来源');
      }
      if (detail != null && detail.isNotEmpty) {
        throw ZvecBridgeException(ZvecBridgeStatus.error, '清理索引里过期的来源：$detail');
      }
      return outDeleted.value;
    });
  }

  static List<ZvecBridgeHit> _decodeHits(Pointer<Utf8> json) {
    if (json == nullptr) return const [];
    try {
      final decoded = jsonDecode(json.toDartString());
      if (decoded is! List) return const [];
      return [
        for (final row in decoded)
          if (row is Map<String, Object?>)
            ZvecBridgeHit(
              pk: row['pk'] as String?,
              score: (row['score'] as num?)?.toDouble() ?? 0,
              fields: switch (row['fields']) {
                final Map<String, Object?> fields => fields,
                _ => const <String, Object?>{},
              },
            ),
      ];
    } finally {
      _zbStringFree(json);
    }
  }

  static Pointer<Pointer<Utf8>> _allocateStringPointer(
    Arena arena,
    List<String> values, {
    required bool emptyWhenBlank,
  }) {
    if (values.isEmpty) {
      return emptyWhenBlank ? nullptr : arena<Pointer<Utf8>>(0);
    }
    final pointer = arena<Pointer<Utf8>>(values.length);
    for (var i = 0; i < values.length; i++) {
      (pointer + i).value = values[i].toNativeUtf8(allocator: arena);
    }
    return pointer;
  }

  static Pointer<Utf8> _nullableString(Arena arena, String? value) {
    if (value == null || value.isEmpty) return nullptr;
    return value.toNativeUtf8(allocator: arena);
  }
}
