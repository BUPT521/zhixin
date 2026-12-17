// 知新 · zvec 桥接层：把 zvec 0.9.0 的 C API 收成一组窄接口，交给 Dart FFI。
//
// 这一层用 C++ 实现，对外只暴露 C ABI：Dart 侧不需要知道 zvec 的句柄、结构体
// 与所有权规则，也不需要跟着 zvec 的小版本改动重写绑定。zvec 的原生库在运行时
// 由 [zb_load] 按路径加载，因此编译桥接层不需要拿到 SDK，换 SDK 只换路径。
//
// 约定：
// - 所有函数返回 int32_t，0 表示成功，非 0 见 zb_status；失败时错误文本由
//   zb_last_error 给出，内容是当前线程最近一次失败，下一次调用时被覆盖。
// - 输出参数只在成功时写入；JSON 结果由 zb_string_free 释放。
// - 不抛异常：C++ 异常在桥接层内部捕获并转成错误码。
#ifndef ZVEC_BRIDGE_H_
#define ZVEC_BRIDGE_H_

#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32)
#define ZB_EXPORT __declspec(dllexport)
#define ZB_CALL __cdecl
#else
#define ZB_EXPORT __attribute__((visibility("default")))
#define ZB_CALL
#endif

#ifdef __cplusplus
extern "C" {
#endif

// 桥接层与 Dart 绑定的版本号；两边不一致时宁可失败，也不按旧布局读内存。
// 2：zb_collection_prune_sources 多一个错误消息出参，旧的 Dart 绑定调用它时
// 参数个数不对，靠版本号在启动时挡住，而不是等到清理索引时写穿内存。
// 3：新增 zb_collection_search_hybrid（全文 + 向量两路 MultiQuery、原生 RRF）。
// 入口符号是新增的，旧绑定不会调用它；升级版本号是为了让两边对“当前这套
// 混合查询语义”有同一个版本可核对，行为不符时在启动时直接失败。
#define ZB_ABI_VERSION 3

typedef enum zb_status {
  ZB_OK = 0,
  // 一般错误，原因见 zb_last_error。
  ZB_ERROR = 1,
  // collection 被另一个句柄占用；调用方按退避重试。
  ZB_LOCKED = 2,
  // 参数不合法，重试也不会成功。
  ZB_INVALID_ARGUMENT = 3,
  // 原生库没有加载或引擎没有初始化。
  ZB_NOT_AVAILABLE = 4,
  // 与 zvec 的版本不兼容（主版本或次版本低于要求）。
  ZB_INCOMPATIBLE = 5,
  // 资源不足（内存、文件句柄）：可以等资源恢复后重试，索引内容本身没有问题。
  ZB_RESOURCE_EXHAUSTED = 6,
  // 权限不足：环境问题，不是索引内容损坏。
  ZB_PERMISSION_DENIED = 7,
  // 引擎暂时不可用：可以重试，索引内容本身没有问题。
  ZB_UNAVAILABLE = 8,
  // 引擎不支持这次操作：版本或配置不匹配，重试不会成功，也不是内容损坏。
  ZB_NOT_SUPPORTED = 9,
} zb_status;

// 字段值类型，与 zvec 的标量类型一一对应；JSON 输出按这里的类型编码。
typedef enum zb_field_type {
  ZB_FIELD_STRING = 0,
  ZB_FIELD_INT64 = 1,
  ZB_FIELD_DOUBLE = 2,
  // 只用于写入：字段值是 dimension 个 float32，按字节放在 str 里。
  ZB_FIELD_VECTOR = 3,
} zb_field_type;

// 字段索引，对应 zvec 的索引参数；ZB_INDEX_NONE 表示不建索引。
typedef enum zb_index_kind {
  ZB_INDEX_NONE = 0,
  ZB_INDEX_INVERT = 1,
  ZB_INDEX_FTS = 2,
  ZB_INDEX_FLAT = 3,
} zb_index_kind;

// 向量距离，与 zvec 的 metric 一致。
typedef enum zb_metric {
  ZB_METRIC_L2 = 0,
  ZB_METRIC_INNER_PRODUCT = 1,
  ZB_METRIC_COSINE = 2,
} zb_metric;

typedef struct zb_index zb_index;

// 集合级选项；字段为负值时表示不设置、沿用引擎默认值。
//
// enable_mmap 打开内存映射，大索引不必整体读进内存；max_buffer_size 是写入
// 缓冲的上限，低内存机型可以调小。两项都只对之后打开或新建的 collection 生效。
typedef struct zb_collection_options {
  int32_t enable_mmap;      // 1 打开、0 关闭、负数沿用默认
  int64_t max_buffer_size;  // 字节数，<= 0 时沿用默认
} zb_collection_options;

// 字段定义；只有向量字段读 dimension 与 metric，只有 FTS 字段读 tokenizer。
typedef struct zb_field_spec {
  const char* name;
  int32_t type;         // zb_field_type
  int32_t dimension;    // 向量维度，其余字段为 0
  int32_t index_kind;   // zb_index_kind
  int32_t metric;       // zb_metric，仅向量字段
  const char* tokenizer;  // FTS 分词器名，例如 "jieba"；NULL 表示引擎默认
  int32_t nullable;     // 非 0 表示允许空值
  // FTS 词元过滤器，逗号分隔，例如 "lowercase,ascii_folding"；NULL 表示引擎
  // 默认。只有 FTS 字段读它。
  const char* fts_filters;
  // FTS 分词参数，JSON 对象串，例如 {"cut_mode":"search"}；NULL 表示引擎默认。
  const char* fts_params;
} zb_field_spec;

typedef struct zb_schema {
  const char* collection_name;
  const zb_field_spec* fields;
  size_t field_count;
} zb_schema;

// 一条字段值；str 是 UTF-8 字符串或 float32 字节，i64/f64 用于数值。
typedef struct zb_field {
  const char* name;
  int32_t type;      // zb_field_type
  int32_t is_null;   // 非 0 时忽略其余值，写空值
  const char* str;   // 字符串值，或向量字节（str_len = dimension * 4）
  // 字符串按不含结尾 NUL 的 UTF-8 字节数写入，缓冲区末尾仍要留一个 NUL；
  // 空串写 0。向量按字节数写入，不含结尾 NUL。
  size_t str_len;
  int64_t i64;
  double f64;
} zb_field;

typedef struct zb_doc {
  const char* pk;
  const zb_field* fields;
  size_t field_count;
} zb_doc;

// ---------------------------------------------------------------------------
// 原生库与引擎
// ---------------------------------------------------------------------------

// 返回 ZB_ABI_VERSION；Dart 启动时核对一次。
ZB_EXPORT int32_t ZB_CALL zb_abi_version(void);

// 加载 zvec 的原生库并解析 C API 符号。可重复调用，路径由调用方决定；
// 路径为空时按库名交给系统查找（Android 与已加入 PATH 的桌面环境）。
ZB_EXPORT int32_t ZB_CALL zb_load(const char* library_path);

// 原生库是否已经加载。
ZB_EXPORT int32_t ZB_CALL zb_is_loaded(void);

// 原生库报告的版本串；未加载时返回空串。
ZB_EXPORT const char* ZB_CALL zb_zvec_version(void);

// 初始化引擎：内存上限、查询与优化线程数、可选的日志文件。
// log_directory 为空时不写文件日志；log_file_mb 小于 0 表示用引擎默认值。
// 引擎按进程只初始化一次：多个 isolate 同时进入时由原生侧的互斥锁串行化，只有
// 第一次成功初始化时传进来的 log_directory 生效，后到的调用直接返回成功。
ZB_EXPORT int32_t ZB_CALL zb_initialize(int64_t memory_limit_bytes,
                                        uint32_t query_threads,
                                        uint32_t optimize_threads,
                                        const char* log_directory,
                                        int32_t log_file_mb,
                                        int32_t overdue_days);

ZB_EXPORT int32_t ZB_CALL zb_is_initialized(void);

// 释放引擎。知新不调用它：引擎按进程初始化一次，多个 isolate 共用。
ZB_EXPORT int32_t ZB_CALL zb_shutdown(void);

// 当前线程最近一次失败的原因；成功之后为空串。
ZB_EXPORT const char* ZB_CALL zb_last_error(void);

// ---------------------------------------------------------------------------
// collection 生命周期
// ---------------------------------------------------------------------------

// 在 path 新建 collection 并打开；目录已存在时按打开处理。
// options 可为 NULL，表示沿用引擎默认的集合选项；选项创建或设置失败时返回非 0
// 状态，不会退回默认值继续建表，避免调用方以为内存映射与写入缓冲已经生效。
ZB_EXPORT int32_t ZB_CALL zb_collection_create(const char* path,
                                               const zb_schema* schema,
                                               const zb_collection_options* options,
                                               zb_index** out_index);

// 打开已经存在的 collection。
//
// expected 不为 NULL 时核对实际 schema：expected 里的字段必须都在、标量类型、
// 向量维度、要求建索引的字段的索引类型以及 FLAT 向量索引的度量都必须相同，
// 不一致返回 ZB_ERROR 并让调用方按结构损坏重建。expected 为 NULL 时只打开，
// 用于探测占用之类的场景。options 可为 NULL；选项创建或设置失败时返回非 0
// 状态，不会退回默认值继续打开。
ZB_EXPORT int32_t ZB_CALL zb_collection_open(const char* path,
                                             const zb_schema* expected,
                                             const zb_collection_options* options,
                                             zb_index** out_index);

// 释放句柄；写下的数据由 zvec 负责落盘，这里不额外 flush。
ZB_EXPORT int32_t ZB_CALL zb_collection_close(zb_index* index);

// 刷盘，并把已写入的段合并一次。
ZB_EXPORT int32_t ZB_CALL zb_collection_flush(zb_index* index);
ZB_EXPORT int32_t ZB_CALL zb_collection_optimize(zb_index* index);

// 当前文档条数。
ZB_EXPORT int32_t ZB_CALL zb_collection_doc_count(zb_index* index,
                                                  uint64_t* out_count);

// ---------------------------------------------------------------------------
// 写入
// ---------------------------------------------------------------------------

// 批量写入；单条文档失败不中断整批，失败条数与首条错误写进输出参数。
// error_messages 由调用方用 zb_string_free 释放，没有失败时写 NULL。
ZB_EXPORT int32_t ZB_CALL zb_collection_upsert(zb_index* index,
                                               const zb_doc* docs,
                                               size_t doc_count,
                                               uint64_t* out_error_count,
                                               char** error_messages);

// 按过滤表达式删除；表达式语法与 zvec 一致（source_key = '...' 之类）。
ZB_EXPORT int32_t ZB_CALL zb_collection_delete_by_filter(zb_index* index,
                                                         const char* filter);

// 按主键批量删除，返回实际删除条数；不存在的主键不计入。内部按批切分，
// 调用方不必自己分组。删除缩减来源多出来的片段时用它：主键是明确的，
// 不必拼过滤表达式。部分失败时 error_messages 带失败条数与首条错误文本，
// 由调用方用 zb_string_free 释放；全部成功时写 NULL。
ZB_EXPORT int32_t ZB_CALL zb_collection_delete_docs(zb_index* index,
                                                    const char* const* keys,
                                                    size_t key_count,
                                                    uint64_t* out_deleted,
                                                    char** error_messages);

// ---------------------------------------------------------------------------
// 查询
// ---------------------------------------------------------------------------

// 向量检索；filter 可为 NULL。结果是 JSON 数组，一条命中一个对象：
// {"pk": "...", "score": 0.12, "fields": {"source_key": "..."}}。
ZB_EXPORT int32_t ZB_CALL zb_collection_search_vector(
    zb_index* index,
    const char* field,
    const float* vector,
    size_t dimension,
    int32_t topk,
    const char* filter,
    const char* const* output_fields,
    size_t output_field_count,
    char** out_json);

// 全文检索；只用于纯文本 collection。结果是 JSON 数组，一条命中一个对象：
// {"pk": "...", "score": 0.12, "fields": {"source_key": "..."}}，score 是引擎
// 给出的相关度。查询只挂 FTS 载荷、不设向量，直接返回前 topk 条。
ZB_EXPORT int32_t ZB_CALL zb_collection_search_text(
    zb_index* index,
    const char* field,
    const char* match_string,
    int32_t topk,
    const char* filter,
    const char* const* output_fields,
    size_t output_field_count,
    char** out_json);

// 混合检索：一次 MultiQuery 同时发起全文子查询与向量子查询，由引擎按 RRF
// 融合两路候选后返回前 topk 条。结果是 JSON 数组，一条命中一个对象：
// {"pk": "...", "score": 0.03, "fields": {"source_key": "..."}}，score 是
// 融合分，口径与 RrfParams 一致：每一路按 0 起算的名次贡献
// 1 / (rank_constant + rank + 1)，同一主键在多路出现时相加。
//
// 两路子查询各取前 topk 条候选（num_candidates = topk），融合后再截到 topk；
// 这与调用方原先分别取 k 条全文与向量候选、在应用层按同一公式融合的窗口
// 相同，两套实现因此可以逐条对照。全文子查询沿用 OR 的默认词元组合。
//
// 两路都可以缺席：match_string 为 NULL 或空串时全文一路不贡献候选，vector 为
// NULL 或 dimension 为 0 时向量一路不贡献候选；此时结果与另一路单独排序后的
// 前 topk 条同名次，分数仍是同一 RRF 口径。两路都缺席时返回空数组。vector 与
// dimension 必须同时为空或同时给出，只给其中一个按参数不合法拒绝。
//
// text_field 与 vector_field 都要给出：zvec 0.9.0 的 MultiQuery 至少要有两路
// 子查询，某一路没有载荷时原生侧补一条空白 match_string 的全文子查询占位
// （分词后零词元，引擎按零命中处理）；因此向量一路缺席时 text_field 仍必须
// 指向带 FTS 索引的字段。vector_field 只在向量一路启用时交给引擎校验。
// rank_constant 必须非负，负数按参数不合法拒绝；include_vector 固定为 false，
// 向量数据不会写进 JSON。output_fields 为空时按引擎默认返回全部标量字段。
ZB_EXPORT int32_t ZB_CALL zb_collection_search_hybrid(
    zb_index* index,
    const char* text_field,
    const char* match_string,
    const char* vector_field,
    const float* vector,
    size_t dimension,
    int32_t topk,
    int32_t rank_constant,
    const char* filter,
    const char* const* output_fields,
    size_t output_field_count,
    char** out_json);

// 按主键取出文档；结果是 JSON 数组，字段同上。取不到的主键不报错、不出现在结果里。
ZB_EXPORT int32_t ZB_CALL zb_collection_fetch(zb_index* index,
                                              const char* const* keys,
                                              size_t key_count,
                                              const char* const* output_fields,
                                              size_t output_field_count,
                                              char** out_json);

// 删除 source_field 的值不在 keep_keys 里的全部文档，返回实际删除条数。
//
// 用引擎的文档迭代器遍历一个快照、按主键分批删除，不把来源键拼成过滤表达式：
// 表达式有列表长度上限，来源数一大就要分块拼接；遍历只看那一列，条数与来源数
// 无关。字段缺失或为空的文档不删，交给调用方按业务规则处理。
//
// 返回值语义与 zb_collection_delete_docs 一致：返回 0 表示清理流程走完，
// out_deleted 是确实删掉的条数；部分主键删除失败时仍返回 0，失败条数与首条原因
// 由 out_error_messages 带出，全部成功时保持调用方置入的 NULL 不变。迭代或整批
// 删除本身失败时返回非 0 状态，原因用 zb_last_error 取。out_error_messages 由
// 调用方用 zb_string_free 释放，调用前要先把它置 NULL。
ZB_EXPORT int32_t ZB_CALL zb_collection_prune_sources(
    zb_index* index,
    const char* source_field,
    const char* const* keep_keys,
    size_t keep_count,
    uint64_t* out_deleted,
    char** out_error_messages);

// 释放桥接层分配的字符串。
ZB_EXPORT void ZB_CALL zb_string_free(char* value);

#ifdef __cplusplus
}  // extern "C"
#endif

#endif  // ZVEC_BRIDGE_H_
