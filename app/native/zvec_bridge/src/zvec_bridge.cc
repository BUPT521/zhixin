// 知新 · zvec 桥接层实现。
//
// 这一层只做三件事：按路径加载 zvec 的原生库并解析 C API 符号、把 Dart 传来的
// 值类型翻译成 zvec 的结构体、把查询结果整理成 JSON。业务规则、状态文件与重试
// 策略都留在 Dart 侧，桥接层不持有任何知新的状态。
//
// 注释用中文，错误文本与日志用英文：前者由 Dart 侧翻译成给用户看的中文，后者
// 直接进本机诊断记录。源文件按 UTF-8 保存，构建钩子按平台给编译器加
// `/utf-8` 或 `-finput-charset=UTF-8`，否则 MSVC 在中文 Windows 上按本地代码页
// 读源文件，中文注释里的字节可能被读成续行符，把下一行拼进注释。
#include "zvec_bridge.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <map>
#include <mutex>
#include <string>
#include <string_view>
#include <unordered_set>
#include <vector>

#include "c_api.h"

#if defined(_WIN32)
#include <windows.h>
#else
#include <dlfcn.h>
#endif

// collection 的句柄封装：zvec 的 collection 指针加上字段类型表。
// 字段类型在打开时读一次，查询结果的 JSON 靠它决定用哪个取值函数。
struct zb_index {
  zvec_collection_t* collection = nullptr;
  std::map<std::string, zvec_data_type_t> field_types;
};

namespace {

// zvec C API 的函数指针表；zb_load 一次性填满，之后只读，不需要加锁。
struct Api {
  decltype(&zvec_get_version) get_version = nullptr;
  decltype(&zvec_check_version) check_version = nullptr;
  decltype(&zvec_get_last_error) get_last_error = nullptr;
  decltype(&zvec_clear_error) clear_error = nullptr;
  decltype(&zvec_free) free = nullptr;
  decltype(&zvec_malloc) malloc = nullptr;
  decltype(&zvec_is_initialized) is_initialized = nullptr;
  decltype(&zvec_initialize) initialize = nullptr;
  decltype(&zvec_shutdown) shutdown = nullptr;
  decltype(&zvec_config_data_create) config_data_create = nullptr;
  decltype(&zvec_config_data_destroy) config_data_destroy = nullptr;
  decltype(&zvec_config_data_set_memory_limit) config_set_memory_limit =
      nullptr;
  decltype(&zvec_config_data_set_query_thread_count) config_set_query_threads =
      nullptr;
  decltype(&zvec_config_data_set_optimize_thread_count)
  config_set_optimize_threads = nullptr;
  decltype(&zvec_config_data_set_log_config) config_set_log_config = nullptr;
  decltype(&zvec_config_log_create_console) log_create_console = nullptr;
  decltype(&zvec_config_log_create_file) log_create_file = nullptr;

  decltype(&zvec_index_params_create) index_params_create = nullptr;
  decltype(&zvec_index_params_destroy) index_params_destroy = nullptr;
  decltype(&zvec_index_params_set_metric_type) index_params_set_metric = nullptr;
  decltype(&zvec_index_params_get_metric_type) index_params_get_metric = nullptr;
  decltype(&zvec_index_params_set_fts_params) index_params_set_fts = nullptr;
  decltype(&zvec_string_array_create) string_array_create = nullptr;
  decltype(&zvec_string_array_add) string_array_add = nullptr;
  decltype(&zvec_string_array_destroy) string_array_destroy = nullptr;
  decltype(&zvec_collection_options_create) collection_options_create = nullptr;
  decltype(&zvec_collection_options_destroy) collection_options_destroy =
      nullptr;
  decltype(&zvec_collection_options_set_enable_mmap) options_set_mmap = nullptr;
  decltype(&zvec_collection_options_set_max_buffer_size) options_set_buffer =
      nullptr;
  decltype(&zvec_field_schema_create) field_schema_create = nullptr;
  decltype(&zvec_field_schema_destroy) field_schema_destroy = nullptr;
  decltype(&zvec_field_schema_set_index_params) field_schema_set_index_params =
      nullptr;
  decltype(&zvec_field_schema_get_data_type) field_schema_get_data_type =
      nullptr;
  decltype(&zvec_field_schema_get_dimension) field_schema_get_dimension =
      nullptr;
  decltype(&zvec_field_schema_get_index_type) field_schema_get_index_type =
      nullptr;
  decltype(&zvec_field_schema_get_index_params) field_schema_get_index_params =
      nullptr;
  decltype(&zvec_field_schema_is_nullable) field_schema_is_nullable = nullptr;
  decltype(&zvec_index_params_get_fts_params) index_params_get_fts = nullptr;
  decltype(&zvec_collection_schema_create) collection_schema_create = nullptr;
  decltype(&zvec_collection_schema_destroy) collection_schema_destroy = nullptr;
  decltype(&zvec_collection_schema_add_field) collection_schema_add_field =
      nullptr;
  decltype(&zvec_collection_schema_validate) collection_schema_validate =
      nullptr;
  decltype(&zvec_collection_schema_get_all_field_names)
  collection_schema_field_names = nullptr;
  decltype(&zvec_collection_schema_get_field) collection_schema_get_field =
      nullptr;
  decltype(&zvec_free_string) free_string = nullptr;
  decltype(&zvec_string_c_str) string_c_str = nullptr;

  decltype(&zvec_collection_create_and_open) collection_create_and_open =
      nullptr;
  decltype(&zvec_collection_open) collection_open = nullptr;
  decltype(&zvec_collection_close) collection_close = nullptr;
  decltype(&zvec_collection_flush) collection_flush = nullptr;
  decltype(&zvec_collection_optimize) collection_optimize = nullptr;
  decltype(&zvec_collection_get_stats) collection_get_stats = nullptr;
  decltype(&zvec_collection_stats_destroy) collection_stats_destroy = nullptr;
  decltype(&zvec_collection_stats_get_doc_count) collection_stats_doc_count =
      nullptr;
  decltype(&zvec_collection_delete_by_filter) collection_delete_by_filter =
      nullptr;
  decltype(&zvec_collection_get_schema) collection_get_schema = nullptr;

  decltype(&zvec_doc_create) doc_create = nullptr;
  decltype(&zvec_doc_destroy) doc_destroy = nullptr;
  decltype(&zvec_doc_set_pk) doc_set_pk = nullptr;
  decltype(&zvec_doc_add_field_by_value) doc_add_field = nullptr;
  decltype(&zvec_doc_set_field_null) doc_set_field_null = nullptr;
  decltype(&zvec_doc_get_pk_pointer) doc_get_pk = nullptr;
  decltype(&zvec_doc_get_score) doc_get_score = nullptr;
  decltype(&zvec_doc_get_field_value_basic) doc_get_field_basic = nullptr;
  decltype(&zvec_doc_get_field_value_pointer) doc_get_field_pointer = nullptr;
  decltype(&zvec_doc_is_field_null) doc_is_field_null = nullptr;
  decltype(&zvec_doc_has_field) doc_has_field = nullptr;
  decltype(&zvec_docs_free) docs_free = nullptr;

  decltype(&zvec_collection_upsert) collection_upsert = nullptr;
  decltype(&zvec_collection_upsert_with_results) collection_upsert_with_results =
      nullptr;
  decltype(&zvec_write_results_free) write_results_free = nullptr;

  decltype(&zvec_vector_query_create) vector_query_create = nullptr;
  decltype(&zvec_vector_query_destroy) vector_query_destroy = nullptr;
  decltype(&zvec_vector_query_set_field_name) vector_query_set_field = nullptr;
  decltype(&zvec_vector_query_set_query_vector) vector_query_set_vector =
      nullptr;
  decltype(&zvec_vector_query_set_topk) vector_query_set_topk = nullptr;
  decltype(&zvec_vector_query_set_filter) vector_query_set_filter = nullptr;
  decltype(&zvec_vector_query_set_output_fields) vector_query_set_output_fields =
      nullptr;
  decltype(&zvec_vector_query_set_include_vector)
  vector_query_set_include_vector = nullptr;
  decltype(&zvec_vector_query_set_fts) vector_query_set_fts = nullptr;
  decltype(&zvec_vector_query_set_fts_params) vector_query_set_fts_params =
      nullptr;
  decltype(&zvec_collection_query) collection_query = nullptr;

  decltype(&zvec_fts_create) fts_create = nullptr;
  decltype(&zvec_fts_destroy) fts_destroy = nullptr;
  decltype(&zvec_fts_set_match_string) fts_set_match_string = nullptr;
  decltype(&zvec_query_params_fts_create) fts_params_create = nullptr;
  decltype(&zvec_query_params_fts_destroy) fts_params_destroy = nullptr;

  // 混合查询：MultiQuery 的两个子查询类型与 RRF 重排。
  decltype(&zvec_sub_query_create) sub_query_create = nullptr;
  decltype(&zvec_sub_query_destroy) sub_query_destroy = nullptr;
  decltype(&zvec_sub_query_set_field_name) sub_query_set_field = nullptr;
  decltype(&zvec_sub_query_set_query_vector) sub_query_set_vector = nullptr;
  decltype(&zvec_sub_query_set_num_candidates) sub_query_set_candidates =
      nullptr;
  decltype(&zvec_sub_query_set_fts_params) sub_query_set_fts_params = nullptr;
  decltype(&zvec_sub_query_set_fts) sub_query_set_fts = nullptr;
  decltype(&zvec_multi_query_create) multi_query_create = nullptr;
  decltype(&zvec_multi_query_destroy) multi_query_destroy = nullptr;
  decltype(&zvec_multi_query_add_sub_query) multi_query_add_sub_query = nullptr;
  decltype(&zvec_multi_query_set_topk) multi_query_set_topk = nullptr;
  decltype(&zvec_multi_query_set_filter) multi_query_set_filter = nullptr;
  decltype(&zvec_multi_query_set_output_fields)
  multi_query_set_output_fields = nullptr;
  decltype(&zvec_multi_query_set_include_vector)
  multi_query_set_include_vector = nullptr;
  decltype(&zvec_multi_query_set_rerank_rrf) multi_query_set_rerank_rrf =
      nullptr;
  decltype(&zvec_collection_multi_query) collection_multi_query = nullptr;

  decltype(&zvec_collection_fetch) collection_fetch = nullptr;

  decltype(&zvec_iterator_options_create) iterator_options_create = nullptr;
  decltype(&zvec_iterator_options_destroy) iterator_options_destroy = nullptr;
  decltype(&zvec_iterator_options_set_output_fields)
  iterator_options_set_output_fields = nullptr;
  decltype(&zvec_iterator_options_set_include_vector)
  iterator_options_set_include_vector = nullptr;
  decltype(&zvec_collection_create_iterator) collection_create_iterator =
      nullptr;
  decltype(&zvec_doc_iterator_next) doc_iterator_next = nullptr;
  decltype(&zvec_doc_iterator_close) doc_iterator_close = nullptr;
  decltype(&zvec_collection_delete) collection_delete = nullptr;
  decltype(&zvec_collection_delete_with_results) collection_delete_with_results =
      nullptr;
};

Api g_api;
void* g_library = nullptr;
// 加载库、初始化引擎、读取状态与关闭共用同一把锁：文本、向量与记忆三个
// collection 各在独立的 isolate 中打开，首次启动时会同时进入 zb_initialize。
std::mutex g_state_mutex;
thread_local std::string g_last_error;

void set_error(const std::string& message) { g_last_error = message; }

int32_t fail(int32_t status, const std::string& message) {
  set_error(message);
  return status;
}

std::string lower_ascii(std::string value) {
  std::transform(value.begin(), value.end(), value.begin(), [](unsigned char c) {
    return static_cast<char>(c >= 'A' && c <= 'Z' ? c - 'A' + 'a' : c);
  });
  return value;
}

// 取 zvec 最后一次错误的文本；取完清掉，避免下一次失败读到旧的。
std::string take_zvec_error() {
  if (g_api.get_last_error == nullptr) return std::string();
  char* message = nullptr;
  if (g_api.get_last_error(&message) != ZVEC_OK || message == nullptr) {
    return std::string();
  }
  std::string text(message);
  if (g_api.free != nullptr) g_api.free(message);
  if (g_api.clear_error != nullptr) g_api.clear_error();
  return text;
}

// 句柄必须带着还开着的 collection：关闭之后的句柄保持为 NULL，此时再用它读
// 写只会空指针解引用。空 collection 与“没有句柄”一样按参数不合法报出。
bool collection_ready(const zb_index* index) {
  return index != nullptr && index->collection != nullptr;
}

// 把 zvec 的错误码与错误文本转成桥接层的状态码，并写进线程本地的错误文本。
//
// 打开 collection 失败时，调用方要区分“目录或 schema 坏了”与“这次环境不行”：
// 前者改名重建，后者必须保留原索引。后者包括内存耗尽、落盘无权限、引擎暂时
// 不可用与操作不受支持，都单独成码；其余错误码与 schema 校验失败仍按 ZB_ERROR
// 表示内容不对。
int32_t fail_from_zvec(const std::string& context, zvec_error_code_t code) {
  const std::string detail = take_zvec_error();
  const bool locked = lower_ascii(detail).find("lock") != std::string::npos;
  int32_t status = ZB_ERROR;
  if (locked) {
    status = ZB_LOCKED;
  } else {
    switch (code) {
      case ZVEC_ERROR_INVALID_ARGUMENT:
        status = ZB_INVALID_ARGUMENT;
        break;
      case ZVEC_ERROR_RESOURCE_EXHAUSTED:
        status = ZB_RESOURCE_EXHAUSTED;
        break;
      case ZVEC_ERROR_PERMISSION_DENIED:
        status = ZB_PERMISSION_DENIED;
        break;
      case ZVEC_ERROR_UNAVAILABLE:
        status = ZB_UNAVAILABLE;
        break;
      case ZVEC_ERROR_NOT_SUPPORTED:
        status = ZB_NOT_SUPPORTED;
        break;
      default:
        status = ZB_ERROR;
        break;
    }
  }
  std::string message = context;
  if (!detail.empty()) message.append(": ").append(detail);
  return fail(status, message);
}

// JSON 结果用 zvec 的分配器分配，Dart 侧统一用 zb_string_free 释放。
char* copy_to_native(const std::string& value) {
  if (g_api.malloc == nullptr) return nullptr;
  char* buffer = static_cast<char*>(g_api.malloc(value.size() + 1));
  if (buffer == nullptr) return nullptr;
  std::memcpy(buffer, value.c_str(), value.size() + 1);
  return buffer;
}

void* lookup_symbol(void* library, const char* name) {
#if defined(_WIN32)
  return reinterpret_cast<void*>(
      GetProcAddress(static_cast<HMODULE>(library), name));
#else
  return dlsym(library, name);
#endif
}

void* open_library(const char* path, std::string* error) {
#if defined(_WIN32)
  const char* name =
      (path != nullptr && path[0] != '\0') ? path : "zvec_c_api.dll";
  // 桌面路径可能含中文：LoadLibraryA 按 ANSI 代码页解释路径，Dart 传来的 UTF-8
  // 字节会被读成乱码，即使库文件存在也会加载失败，所以先把路径转成 UTF-16 再交给
  // LoadLibraryW。转换失败与加载失败都要带出 GetLastError 的数值，便于对照
  // Windows 的错误码表定位问题。
  const int wide_length =
      MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, name, -1, nullptr, 0);
  if (wide_length <= 0) {
    *error = "cannot convert zvec C API library path to UTF-16 (windows error " +
             std::to_string(GetLastError()) + "): " + name;
    return nullptr;
  }
  std::wstring wide_path(static_cast<size_t>(wide_length), L'\0');
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, name, -1,
                          wide_path.data(), wide_length) <= 0) {
    *error = "cannot convert zvec C API library path to UTF-16 (windows error " +
             std::to_string(GetLastError()) + "): " + name;
    return nullptr;
  }
  HMODULE handle = LoadLibraryW(wide_path.c_str());
  if (handle == nullptr) {
    *error = "cannot load zvec C API library (windows error " +
             std::to_string(GetLastError()) + "): " + name;
    return nullptr;
  }
  return handle;
#else
#if defined(__APPLE__)
  const char* name =
      (path != nullptr && path[0] != '\0') ? path : "libzvec_c_api.dylib";
#else
  const char* name =
      (path != nullptr && path[0] != '\0') ? path : "libzvec_c_api.so";
#endif
  void* handle = dlopen(name, RTLD_NOW | RTLD_LOCAL);
  if (handle == nullptr) {
    const char* detail = dlerror();
    *error = std::string("cannot load zvec C API library: ") +
             (detail != nullptr ? detail : name);
    return nullptr;
  }
  return handle;
#endif
}

void close_library(void* library) {
#if defined(_WIN32)
  FreeLibrary(static_cast<HMODULE>(library));
#else
  dlclose(library);
#endif
}

// 解析全部符号；漏掉任何一个就把库关掉，避免半可用的状态。
bool load_api(void* library, std::string* missing) {
#define ZB_RESOLVE(field, symbol)                        \
  do {                                                   \
    g_api.field = reinterpret_cast<decltype(g_api.field)>( \
        lookup_symbol(library, symbol));                 \
    if (g_api.field == nullptr) {                        \
      if (!missing->empty()) missing->append(", ");      \
      missing->append(symbol);                           \
    }                                                    \
  } while (0)

  ZB_RESOLVE(get_version, "zvec_get_version");
  ZB_RESOLVE(check_version, "zvec_check_version");
  ZB_RESOLVE(get_last_error, "zvec_get_last_error");
  ZB_RESOLVE(clear_error, "zvec_clear_error");
  ZB_RESOLVE(free, "zvec_free");
  ZB_RESOLVE(malloc, "zvec_malloc");
  ZB_RESOLVE(is_initialized, "zvec_is_initialized");
  ZB_RESOLVE(initialize, "zvec_initialize");
  ZB_RESOLVE(shutdown, "zvec_shutdown");
  ZB_RESOLVE(config_data_create, "zvec_config_data_create");
  ZB_RESOLVE(config_data_destroy, "zvec_config_data_destroy");
  ZB_RESOLVE(config_set_memory_limit, "zvec_config_data_set_memory_limit");
  ZB_RESOLVE(config_set_query_threads,
             "zvec_config_data_set_query_thread_count");
  ZB_RESOLVE(config_set_optimize_threads,
             "zvec_config_data_set_optimize_thread_count");
  ZB_RESOLVE(config_set_log_config, "zvec_config_data_set_log_config");
  ZB_RESOLVE(log_create_console, "zvec_config_log_create_console");
  ZB_RESOLVE(log_create_file, "zvec_config_log_create_file");

  ZB_RESOLVE(index_params_create, "zvec_index_params_create");
  ZB_RESOLVE(index_params_destroy, "zvec_index_params_destroy");
  ZB_RESOLVE(index_params_set_metric, "zvec_index_params_set_metric_type");
  ZB_RESOLVE(index_params_set_fts, "zvec_index_params_set_fts_params");
  ZB_RESOLVE(string_array_create, "zvec_string_array_create");
  ZB_RESOLVE(string_array_add, "zvec_string_array_add");
  ZB_RESOLVE(string_array_destroy, "zvec_string_array_destroy");
  ZB_RESOLVE(collection_options_create, "zvec_collection_options_create");
  ZB_RESOLVE(collection_options_destroy, "zvec_collection_options_destroy");
  ZB_RESOLVE(options_set_mmap, "zvec_collection_options_set_enable_mmap");
  ZB_RESOLVE(options_set_buffer,
             "zvec_collection_options_set_max_buffer_size");
  ZB_RESOLVE(field_schema_create, "zvec_field_schema_create");
  ZB_RESOLVE(field_schema_destroy, "zvec_field_schema_destroy");
  ZB_RESOLVE(field_schema_set_index_params,
             "zvec_field_schema_set_index_params");
  ZB_RESOLVE(field_schema_get_data_type, "zvec_field_schema_get_data_type");
  ZB_RESOLVE(field_schema_get_dimension, "zvec_field_schema_get_dimension");
  ZB_RESOLVE(field_schema_get_index_type,
             "zvec_field_schema_get_index_type");
  ZB_RESOLVE(field_schema_get_index_params,
             "zvec_field_schema_get_index_params");
  ZB_RESOLVE(field_schema_is_nullable, "zvec_field_schema_is_nullable");
  ZB_RESOLVE(index_params_get_fts, "zvec_index_params_get_fts_params");
  ZB_RESOLVE(index_params_get_metric, "zvec_index_params_get_metric_type");
  ZB_RESOLVE(collection_schema_create, "zvec_collection_schema_create");
  ZB_RESOLVE(collection_schema_destroy, "zvec_collection_schema_destroy");
  ZB_RESOLVE(collection_schema_add_field, "zvec_collection_schema_add_field");
  ZB_RESOLVE(collection_schema_validate, "zvec_collection_schema_validate");
  ZB_RESOLVE(collection_schema_field_names,
             "zvec_collection_schema_get_all_field_names");
  ZB_RESOLVE(collection_schema_get_field, "zvec_collection_schema_get_field");
  ZB_RESOLVE(free_string, "zvec_free_string");
  ZB_RESOLVE(string_c_str, "zvec_string_c_str");

  ZB_RESOLVE(collection_create_and_open, "zvec_collection_create_and_open");
  ZB_RESOLVE(collection_open, "zvec_collection_open");
  ZB_RESOLVE(collection_close, "zvec_collection_close");
  ZB_RESOLVE(collection_flush, "zvec_collection_flush");
  ZB_RESOLVE(collection_optimize, "zvec_collection_optimize");
  ZB_RESOLVE(collection_get_stats, "zvec_collection_get_stats");
  ZB_RESOLVE(collection_stats_destroy, "zvec_collection_stats_destroy");
  ZB_RESOLVE(collection_stats_doc_count, "zvec_collection_stats_get_doc_count");
  ZB_RESOLVE(collection_delete_by_filter, "zvec_collection_delete_by_filter");
  ZB_RESOLVE(collection_get_schema, "zvec_collection_get_schema");

  ZB_RESOLVE(doc_create, "zvec_doc_create");
  ZB_RESOLVE(doc_destroy, "zvec_doc_destroy");
  ZB_RESOLVE(doc_set_pk, "zvec_doc_set_pk");
  ZB_RESOLVE(doc_add_field, "zvec_doc_add_field_by_value");
  ZB_RESOLVE(doc_set_field_null, "zvec_doc_set_field_null");
  ZB_RESOLVE(doc_get_pk, "zvec_doc_get_pk_pointer");
  ZB_RESOLVE(doc_get_score, "zvec_doc_get_score");
  ZB_RESOLVE(doc_get_field_basic, "zvec_doc_get_field_value_basic");
  ZB_RESOLVE(doc_get_field_pointer, "zvec_doc_get_field_value_pointer");
  ZB_RESOLVE(doc_is_field_null, "zvec_doc_is_field_null");
  ZB_RESOLVE(doc_has_field, "zvec_doc_has_field");
  ZB_RESOLVE(docs_free, "zvec_docs_free");
  ZB_RESOLVE(collection_upsert, "zvec_collection_upsert");
  ZB_RESOLVE(collection_upsert_with_results,
             "zvec_collection_upsert_with_results");
  ZB_RESOLVE(write_results_free, "zvec_write_results_free");

  ZB_RESOLVE(vector_query_create, "zvec_vector_query_create");
  ZB_RESOLVE(vector_query_destroy, "zvec_vector_query_destroy");
  ZB_RESOLVE(vector_query_set_field, "zvec_vector_query_set_field_name");
  ZB_RESOLVE(vector_query_set_vector, "zvec_vector_query_set_query_vector");
  ZB_RESOLVE(vector_query_set_topk, "zvec_vector_query_set_topk");
  ZB_RESOLVE(vector_query_set_filter, "zvec_vector_query_set_filter");
  ZB_RESOLVE(vector_query_set_output_fields,
             "zvec_vector_query_set_output_fields");
  ZB_RESOLVE(vector_query_set_include_vector,
             "zvec_vector_query_set_include_vector");
  ZB_RESOLVE(vector_query_set_fts, "zvec_vector_query_set_fts");
  ZB_RESOLVE(vector_query_set_fts_params, "zvec_vector_query_set_fts_params");
  ZB_RESOLVE(collection_query, "zvec_collection_query");

  ZB_RESOLVE(fts_create, "zvec_fts_create");
  ZB_RESOLVE(fts_destroy, "zvec_fts_destroy");
  ZB_RESOLVE(fts_set_match_string, "zvec_fts_set_match_string");
  ZB_RESOLVE(fts_params_create, "zvec_query_params_fts_create");
  ZB_RESOLVE(fts_params_destroy, "zvec_query_params_fts_destroy");

  ZB_RESOLVE(sub_query_create, "zvec_sub_query_create");
  ZB_RESOLVE(sub_query_destroy, "zvec_sub_query_destroy");
  ZB_RESOLVE(sub_query_set_field, "zvec_sub_query_set_field_name");
  ZB_RESOLVE(sub_query_set_vector, "zvec_sub_query_set_query_vector");
  ZB_RESOLVE(sub_query_set_candidates, "zvec_sub_query_set_num_candidates");
  ZB_RESOLVE(sub_query_set_fts_params, "zvec_sub_query_set_fts_params");
  ZB_RESOLVE(sub_query_set_fts, "zvec_sub_query_set_fts");
  ZB_RESOLVE(multi_query_create, "zvec_multi_query_create");
  ZB_RESOLVE(multi_query_destroy, "zvec_multi_query_destroy");
  ZB_RESOLVE(multi_query_add_sub_query, "zvec_multi_query_add_sub_query");
  ZB_RESOLVE(multi_query_set_topk, "zvec_multi_query_set_topk");
  ZB_RESOLVE(multi_query_set_filter, "zvec_multi_query_set_filter");
  ZB_RESOLVE(multi_query_set_output_fields,
             "zvec_multi_query_set_output_fields");
  ZB_RESOLVE(multi_query_set_include_vector,
             "zvec_multi_query_set_include_vector");
  ZB_RESOLVE(multi_query_set_rerank_rrf, "zvec_multi_query_set_rerank_rrf");
  ZB_RESOLVE(collection_multi_query, "zvec_collection_multi_query");

  ZB_RESOLVE(collection_fetch, "zvec_collection_fetch");

  ZB_RESOLVE(iterator_options_create, "zvec_iterator_options_create");
  ZB_RESOLVE(iterator_options_destroy, "zvec_iterator_options_destroy");
  ZB_RESOLVE(iterator_options_set_output_fields,
             "zvec_iterator_options_set_output_fields");
  ZB_RESOLVE(iterator_options_set_include_vector,
             "zvec_iterator_options_set_include_vector");
  ZB_RESOLVE(collection_create_iterator, "zvec_collection_create_iterator");
  ZB_RESOLVE(doc_iterator_next, "zvec_doc_iterator_next");
  ZB_RESOLVE(doc_iterator_close, "zvec_doc_iterator_close");
  ZB_RESOLVE(collection_delete, "zvec_collection_delete");
  ZB_RESOLVE(collection_delete_with_results,
             "zvec_collection_delete_with_results");

#undef ZB_RESOLVE
  return missing->empty();
}

int32_t require_loaded() {
  if (g_library == nullptr) {
    return fail(ZB_NOT_AVAILABLE, "zvec library is not loaded");
  }
  return ZB_OK;
}

zvec_data_type_t to_zvec_type(int32_t type) {
  switch (type) {
    case ZB_FIELD_STRING:
      return ZVEC_DATA_TYPE_STRING;
    case ZB_FIELD_INT64:
      return ZVEC_DATA_TYPE_INT64;
    case ZB_FIELD_DOUBLE:
      return ZVEC_DATA_TYPE_DOUBLE;
    case ZB_FIELD_VECTOR:
      return ZVEC_DATA_TYPE_VECTOR_FP32;
    default:
      return ZVEC_DATA_TYPE_UNDEFINED;
  }
}

zvec_metric_type_t to_zvec_metric(int32_t metric) {
  switch (metric) {
    case ZB_METRIC_L2:
      return ZVEC_METRIC_TYPE_L2;
    case ZB_METRIC_INNER_PRODUCT:
      return ZVEC_METRIC_TYPE_IP;
    default:
      return ZVEC_METRIC_TYPE_COSINE;
  }
}

// 桥接层的索引种类与引擎的索引类型一一对应；没有索引时返回 UNDEFINED，
// 打开已有 collection 时据此判断调用方是否要求建了某种索引。
zvec_index_type_t to_zvec_index_type(int32_t kind) {
  switch (kind) {
    case ZB_INDEX_INVERT:
      return ZVEC_INDEX_TYPE_INVERT;
    case ZB_INDEX_FTS:
      return ZVEC_INDEX_TYPE_FTS;
    case ZB_INDEX_FLAT:
      return ZVEC_INDEX_TYPE_FLAT;
    default:
      return ZVEC_INDEX_TYPE_UNDEFINED;
  }
}

// 把逗号分隔的过滤器名拆开；构造索引参数与核对已有索引共用这一种拆法。
std::vector<std::string> split_filter_names(const char* filters) {
  std::vector<std::string> names;
  if (filters == nullptr) return names;
  std::string current;
  for (const char* p = filters; *p != '\0'; ++p) {
    if (*p == ',') {
      if (!current.empty()) names.push_back(current);
      current.clear();
      continue;
    }
    if (*p == ' ') continue;
    current.push_back(*p);
  }
  if (!current.empty()) names.push_back(current);
  return names;
}

// 把逗号分隔的过滤器名装成引擎要的字符串数组；空串或 NULL 返回 NULL。
zvec_string_array_t* make_filters(const char* filters) {
  const std::vector<std::string> names = split_filter_names(filters);
  if (names.empty()) return nullptr;
  zvec_string_array_t* array = g_api.string_array_create(names.size());
  if (array == nullptr) return nullptr;
  for (size_t i = 0; i < names.size(); ++i) {
    g_api.string_array_add(array, i, names[i].c_str());
  }
  return array;
}

// 把桥接层的字段定义翻译成 zvec 的 field schema，并挂上对应的索引参数。
int32_t make_field_schema(const zb_field_spec& spec,
                          zvec_field_schema_t** out_field) {
  const zvec_data_type_t data_type = to_zvec_type(spec.type);
  if (data_type == ZVEC_DATA_TYPE_UNDEFINED) {
    return fail(ZB_INVALID_ARGUMENT, "unknown field type");
  }
  const uint32_t dimension =
      spec.type == ZB_FIELD_VECTOR ? static_cast<uint32_t>(spec.dimension) : 0;
  zvec_field_schema_t* field = g_api.field_schema_create(
      spec.name, data_type, spec.nullable != 0, dimension);
  if (field == nullptr) {
    return fail_from_zvec("cannot create field schema", ZVEC_ERROR_UNKNOWN);
  }

  zvec_index_params_t* params = nullptr;
  zvec_error_code_t code = ZVEC_OK;
  switch (spec.index_kind) {
    case ZB_INDEX_FTS: {
      params = g_api.index_params_create(ZVEC_INDEX_TYPE_FTS);
      if (params != nullptr) {
        // 词元过滤器与分词参数显式透传；调用方不传时仍交给引擎默认管道。
        zvec_string_array_t* filters = make_filters(spec.fts_filters);
        code = g_api.index_params_set_fts(
            params, spec.tokenizer != nullptr ? spec.tokenizer : "jieba",
            filters, spec.fts_params);
        if (filters != nullptr) g_api.string_array_destroy(filters);
      }
      break;
    }
    case ZB_INDEX_INVERT:
      params = g_api.index_params_create(ZVEC_INDEX_TYPE_INVERT);
      break;
    case ZB_INDEX_FLAT:
      params = g_api.index_params_create(ZVEC_INDEX_TYPE_FLAT);
      if (params != nullptr) {
        code = g_api.index_params_set_metric(params,
                                             to_zvec_metric(spec.metric));
      }
      break;
    default:
      break;
  }

  if (spec.index_kind != ZB_INDEX_NONE) {
    if (params == nullptr) {
      g_api.field_schema_destroy(field);
      return fail_from_zvec("cannot create index params", ZVEC_ERROR_UNKNOWN);
    }
    if (code != ZVEC_OK) {
      g_api.index_params_destroy(params);
      g_api.field_schema_destroy(field);
      return fail_from_zvec("cannot configure index params", code);
    }
    code = g_api.field_schema_set_index_params(field, params);
    g_api.index_params_destroy(params);
    if (code != ZVEC_OK) {
      g_api.field_schema_destroy(field);
      return fail_from_zvec("cannot set index params", code);
    }
  }
  *out_field = field;
  return ZB_OK;
}

// 按调用方给的选项构造集合选项。没有选项要设时把 *out 留成 NULL 并返回成功，
// 交给引擎默认值；创建或设置失败时返回非零状态并留下错误文本，调用方据此返回
// 失败，不能把“设置没生效”当成“沿用默认值”继续打开 collection。
int32_t make_collection_options(const zb_collection_options* options,
                                zvec_collection_options_t** out) {
  *out = nullptr;
  if (options == nullptr) return ZB_OK;
  if (options->enable_mmap < 0 && options->max_buffer_size <= 0) return ZB_OK;
  zvec_collection_options_t* created = g_api.collection_options_create();
  if (created == nullptr) {
    return fail_from_zvec("cannot create collection options",
                          ZVEC_ERROR_UNKNOWN);
  }
  if (options->enable_mmap >= 0) {
    const zvec_error_code_t code =
        g_api.options_set_mmap(created, options->enable_mmap != 0);
    if (code != ZVEC_OK) {
      g_api.collection_options_destroy(created);
      return fail_from_zvec("cannot set collection mmap option", code);
    }
  }
  if (options->max_buffer_size > 0) {
    const zvec_error_code_t code = g_api.options_set_buffer(
        created, static_cast<size_t>(options->max_buffer_size));
    if (code != ZVEC_OK) {
      g_api.collection_options_destroy(created);
      return fail_from_zvec("cannot set collection buffer option", code);
    }
  }
  *out = created;
  return ZB_OK;
}

// 用字段类型表把 schema 读回内存；打开已有 collection 时用它决定取值函数。
//
// schema 由调用方读取并负责销毁：打开 collection 时 schema 校验与类型表要用
// 同一份，读两次既多一次引擎调用，也可能读到两次调用之间被改动的结构。
bool read_field_types(zvec_collection_schema_t* schema,
                      std::map<std::string, zvec_data_type_t>* out) {
  if (schema == nullptr) return false;
  const char** names = nullptr;
  size_t count = 0;
  bool ok = false;
  if (g_api.collection_schema_field_names(schema, &names, &count) == ZVEC_OK) {
    for (size_t i = 0; i < count; ++i) {
      const char* name = names != nullptr ? names[i] : nullptr;
      if (name == nullptr) continue;
      zvec_field_schema_t* field =
          g_api.collection_schema_get_field(schema, name);
      if (field == nullptr) continue;
      (*out)[name] = g_api.field_schema_get_data_type(field);
    }
    ok = true;
    if (names != nullptr && g_api.free != nullptr) {
      g_api.free(const_cast<void*>(reinterpret_cast<const void*>(names)));
    }
  }
  return ok;
}

// 核对 FTS 字段的分词管道：调用方指定了分词器、词元过滤器或分词参数时，实际
// 配置必须一致。分词管道决定索引里的词元，换过管道之后旧索引与新的查询对不上，
// 打开时按结构不符重建，比继续用一份对不上的词元表省事。
bool fts_params_match(const zvec_field_schema_t* field,
                      const zb_field_spec& spec, std::string* error) {
  const zvec_index_params_t* params = g_api.field_schema_get_index_params(field);
  if (params == nullptr) {
    *error = std::string("field index params are missing: ") + spec.name;
    return false;
  }
  const char* tokenizer = nullptr;
  zvec_string_array_t* filters = nullptr;
  const char* extra = nullptr;
  const zvec_error_code_t code =
      g_api.index_params_get_fts(params, &tokenizer, &filters, &extra);
  if (code != ZVEC_OK) {
    if (filters != nullptr) g_api.string_array_destroy(filters);
    *error = std::string("cannot read fts params: ") + spec.name;
    return false;
  }
  bool ok = true;
  if (spec.tokenizer != nullptr &&
      (tokenizer == nullptr ||
       lower_ascii(spec.tokenizer) != lower_ascii(tokenizer))) {
    *error = std::string("field tokenizer does not match: ") + spec.name;
    ok = false;
  }
  // 过滤器顺序不影响词元，按集合比较；引擎可能按自己的顺序返回。
  if (ok && spec.fts_filters != nullptr) {
    std::vector<std::string> wanted = split_filter_names(spec.fts_filters);
    std::vector<std::string> actual;
    if (filters != nullptr) {
      for (size_t i = 0; i < filters->count; ++i) {
        const zvec_string_t& item = filters->strings[i];
        if (item.data != nullptr && item.length > 0) {
          actual.emplace_back(item.data, item.length);
        }
      }
    }
    std::sort(wanted.begin(), wanted.end());
    std::sort(actual.begin(), actual.end());
    if (wanted != actual) {
      *error = std::string("field fts filters do not match: ") + spec.name;
      ok = false;
    }
  }
  // 分词参数是 JSON 对象串，两边都由本项目生成，按原文比较。
  if (ok && spec.fts_params != nullptr) {
    const std::string actual = extra != nullptr ? std::string(extra)
                                                : std::string();
    if (std::string(spec.fts_params) != actual) {
      *error = std::string("field fts params do not match: ") + spec.name;
      ok = false;
    }
  }
  if (filters != nullptr) g_api.string_array_destroy(filters);
  return ok;
}

// 核对已有 collection 的实际 schema：expected 里的字段必须都在、标量类型、
// 可空性与向量维度必须相同、要求建索引的字段其索引类型必须相同，FLAT 向量索引
// 的度量与 FTS 字段的分词管道也必须相同。多出来的字段不影响使用，不在这里
// 报错；状态文件只记模型键与维度，结构是否对得上还得由引擎回答，不能只信同名
// JSON。索引类型、度量与分词管道在这里一起核对，是因为缺 FTS 索引、换了度量或
// 换了分词器时打开不会报错，要到检索才暴露。
//
// schema 由调用方读取并销毁；这里不取得也不释放它。
bool matches_expected_schema(zvec_collection_schema_t* schema,
                             const zb_schema* expected, std::string* error) {
  if (expected == nullptr || expected->fields == nullptr ||
      expected->field_count == 0) {
    return true;
  }
  if (schema == nullptr) {
    *error = "cannot read collection schema";
    return false;
  }
  bool ok = true;
  for (size_t i = 0; i < expected->field_count && ok; ++i) {
    const zb_field_spec& spec = expected->fields[i];
    if (spec.name == nullptr) continue;
    zvec_field_schema_t* field =
        g_api.collection_schema_get_field(schema, spec.name);
    if (field == nullptr) {
      *error = std::string("field is missing: ") + spec.name;
      ok = false;
      break;
    }
    const zvec_data_type_t wanted = to_zvec_type(spec.type);
    if (wanted == ZVEC_DATA_TYPE_UNDEFINED) {
      *error = std::string("unknown field type: ") + spec.name;
      ok = false;
      break;
    }
    if (g_api.field_schema_get_data_type(field) != wanted) {
      *error = std::string("field type does not match: ") + spec.name;
      ok = false;
      break;
    }
    // 可空性影响写入与读取的口径：调用方按非空写入而实际可空，读回时字段可能
    // 缺失；反过来则写入空值会失败。两边不一致按结构不符处理。
    if (g_api.field_schema_is_nullable(field) != (spec.nullable != 0)) {
      *error = std::string("field nullability does not match: ") + spec.name;
      ok = false;
      break;
    }
    if (wanted == ZVEC_DATA_TYPE_VECTOR_FP32 && spec.dimension > 0 &&
        g_api.field_schema_get_dimension(field) !=
            static_cast<uint32_t>(spec.dimension)) {
      *error = std::string("vector dimension does not match: ") + spec.name;
      ok = false;
      break;
    }
    // 调用方要求建索引时必须核对索引类型：集合少了 FTS 索引或换了别的索引，
    // 打开阶段就该失败，不能等到检索时才暴露。
    const zvec_index_type_t wanted_index =
        to_zvec_index_type(spec.index_kind);
    if (wanted_index != ZVEC_INDEX_TYPE_UNDEFINED) {
      const zvec_index_type_t actual_index =
          g_api.field_schema_get_index_type(field);
      if (actual_index != wanted_index) {
        *error = std::string("field index type does not match: ") + spec.name;
        ok = false;
        break;
      }
      // FLAT 向量索引的距离度量存在索引参数里，必须与调用方的 spec.metric
      // 相同；get_index_params 返回的指针归 field schema 所有，注释明确要求
      // 不要销毁，这里只读取，不释放。
      if (wanted == ZVEC_DATA_TYPE_VECTOR_FP32 &&
          actual_index == ZVEC_INDEX_TYPE_FLAT) {
        const zvec_index_params_t* params =
            g_api.field_schema_get_index_params(field);
        if (params == nullptr) {
          *error =
              std::string("field index params are missing: ") + spec.name;
          ok = false;
          break;
        }
        if (g_api.index_params_get_metric(params) !=
            to_zvec_metric(spec.metric)) {
          *error = std::string("vector metric does not match: ") + spec.name;
          ok = false;
          break;
        }
      }
      if (actual_index == ZVEC_INDEX_TYPE_FTS &&
          !fts_params_match(field, spec, error)) {
        ok = false;
        break;
      }
    }
  }
  return ok;
}

// 把 [value] 的前 [size] 个字节写成 JSON 字符串。
//
// 引擎返回的 size 可能含结尾 NUL、也可能不含，这里统一削掉结尾的 0；字符串
// 中间的 0 按 `\u0000` 转义，读回来与写入时一致，不会被当成结尾。用给定长度
// 而不是扫描到 `\0`，几百条命中、每条十来列时省掉的 strlen 是这段热路径里唯一
// 可以省掉的一次逐字节扫描。
void append_json_string_n(std::string* out, const char* value, size_t size) {
  size_t length = value == nullptr ? 0 : size;
  while (length > 0 && value[length - 1] == '\0') --length;
  out->push_back('"');
  for (size_t index = 0; index < length; ++index) {
    const unsigned char byte = static_cast<unsigned char>(value[index]);
    switch (byte) {
      case '"':
        out->append("\\\"");
        break;
      case '\\':
        out->append("\\\\");
        break;
      case '\b':
        out->append("\\b");
        break;
      case '\f':
        out->append("\\f");
        break;
      case '\n':
        out->append("\\n");
        break;
      case '\r':
        out->append("\\r");
        break;
      case '\t':
        out->append("\\t");
        break;
      default:
        if (byte < 0x20) {
          char buffer[8];
          std::snprintf(buffer, sizeof(buffer), "\\u%04x", byte);
          out->append(buffer);
        } else {
          out->push_back(static_cast<char>(byte));
        }
        break;
    }
  }
  out->push_back('"');
}

void append_json_string(std::string* out, const char* value) {
  append_json_string_n(out, value, value == nullptr ? 0 : std::strlen(value));
}

// 浮点数写进 JSON。JSON 没有 NaN 与 Inf：引擎给出非有限值时写成 0，再由应用层
// 按分数处理；原样写出会让 Dart 侧整份 jsonDecode 失败，一条坏分连累整批命中。
std::string format_double(double value) {
  if (!std::isfinite(value)) return "0";
  char buffer[32];
  std::snprintf(buffer, sizeof(buffer), "%.9g", value);
  return std::string(buffer);
}

// 把一条文档的字段写进 JSON 对象；类型按打开时读到的字段类型表决定。
//
// 每条命中进到这里时字段已经预查成类型数组，内层循环不再为每个字段构造临时
// std::string 去查 map：一次查询几百条命中、每条十来列时，这部分是热路径。
struct FieldSpec {
  const char* name = nullptr;
  zvec_data_type_t type = ZVEC_DATA_TYPE_UNDEFINED;
};

std::vector<FieldSpec> resolve_field_specs(
    const std::vector<const char*>& output_fields,
    const std::map<std::string, zvec_data_type_t>& types) {
  std::vector<FieldSpec> specs;
  specs.reserve(output_fields.size());
  for (const char* name : output_fields) {
    if (name == nullptr) continue;
    const auto type_it = types.find(name);
    if (type_it == types.end()) continue;
    specs.push_back(FieldSpec{name, type_it->second});
  }
  return specs;
}

void append_fields_json(std::string* out, const zvec_doc_t* doc,
                        const std::vector<FieldSpec>& specs) {
  out->push_back('{');
  bool first = true;
  for (const FieldSpec& spec : specs) {
    const char* name = spec.name;
    const zvec_data_type_t type = spec.type;
    if (!g_api.doc_has_field(doc, name)) continue;
    if (!first) out->push_back(',');
    first = false;
    append_json_string(out, name);
    out->push_back(':');
    if (g_api.doc_is_field_null(doc, name)) {
      out->append("null");
      continue;
    }
    switch (type) {
      case ZVEC_DATA_TYPE_STRING: {
        const void* value = nullptr;
        size_t size = 0;
        if (g_api.doc_get_field_pointer(doc, name, type, &value, &size) ==
                ZVEC_OK &&
            value != nullptr) {
          append_json_string_n(out, static_cast<const char*>(value), size);
        } else {
          out->append("null");
        }
        break;
      }
      case ZVEC_DATA_TYPE_BOOL: {
        bool value = false;
        if (g_api.doc_get_field_basic(doc, name, type, &value, sizeof(value)) ==
            ZVEC_OK) {
          out->append(value ? "true" : "false");
        } else {
          out->append("null");
        }
        break;
      }
      case ZVEC_DATA_TYPE_INT32: {
        int32_t value = 0;
        if (g_api.doc_get_field_basic(doc, name, type, &value, sizeof(value)) ==
            ZVEC_OK) {
          out->append(std::to_string(value));
        } else {
          out->append("null");
        }
        break;
      }
      case ZVEC_DATA_TYPE_UINT32: {
        uint32_t value = 0;
        if (g_api.doc_get_field_basic(doc, name, type, &value, sizeof(value)) ==
            ZVEC_OK) {
          out->append(std::to_string(value));
        } else {
          out->append("null");
        }
        break;
      }
      case ZVEC_DATA_TYPE_INT64: {
        int64_t value = 0;
        if (g_api.doc_get_field_basic(doc, name, type, &value, sizeof(value)) ==
            ZVEC_OK) {
          out->append(std::to_string(value));
        } else {
          out->append("null");
        }
        break;
      }
      case ZVEC_DATA_TYPE_UINT64: {
        uint64_t value = 0;
        if (g_api.doc_get_field_basic(doc, name, type, &value, sizeof(value)) ==
            ZVEC_OK) {
          out->append(std::to_string(value));
        } else {
          out->append("null");
        }
        break;
      }
      case ZVEC_DATA_TYPE_FLOAT: {
        float value = 0;
        if (g_api.doc_get_field_basic(doc, name, type, &value, sizeof(value)) ==
            ZVEC_OK) {
          out->append(format_double(value));
        } else {
          out->append("null");
        }
        break;
      }
      case ZVEC_DATA_TYPE_DOUBLE: {
        double value = 0;
        if (g_api.doc_get_field_basic(doc, name, type, &value, sizeof(value)) ==
            ZVEC_OK) {
          out->append(format_double(value));
        } else {
          out->append("null");
        }
        break;
      }
      default:
        out->append("null");
        break;
    }
  }
  out->push_back('}');
}

std::string docs_to_json(zvec_doc_t** docs, size_t count,
                         const std::vector<const char*>& output_fields,
                         const std::map<std::string, zvec_data_type_t>& types) {
  std::string out;
  out.reserve(count * 256 + 2);
  const std::vector<FieldSpec> specs =
      resolve_field_specs(output_fields, types);
  out.push_back('[');
  for (size_t i = 0; i < count; ++i) {
    if (i > 0) out.push_back(',');
    const zvec_doc_t* doc = docs[i];
    out.append("{\"pk\":");
    const char* pk = g_api.doc_get_pk(doc);
    if (pk != nullptr) {
      append_json_string(&out, pk);
    } else {
      out.append("null");
    }
    out.append(",\"score\":");
    out.append(format_double(g_api.doc_get_score(doc)));
    out.append(",\"fields\":");
    append_fields_json(&out, doc, specs);
    out.push_back('}');
  }
  out.push_back(']');
  return out;
}

void collect_output_fields(const char* const* fields, size_t count,
                           std::vector<const char*>* out) {
  out->clear();
  for (size_t i = 0; i < count; ++i) {
    if (fields[i] != nullptr) out->push_back(fields[i]);
  }
}

int32_t finish_json(const std::string& json, char** out_json) {
  if (out_json == nullptr) return ZB_OK;
  char* copy = copy_to_native(json);
  if (copy == nullptr) {
    return fail(ZB_ERROR, "cannot allocate result buffer");
  }
  *out_json = copy;
  return ZB_OK;
}

// 按主键分批删除，并统计逐条结果。成功条数、失败条数与首条失败原因交给调用方；
// 整批调用本身失败时直接返回 zvec 错误码，已经删掉的批次不回滚，所以调用方看到
// 的条数只包含确实成功的部分。delete_docs 与 prune_sources 共用这一份逻辑，
// 两处的失败口径才不会各自演化。
int32_t delete_keys_in_batches(zvec_collection_t* collection,
                               const std::vector<const char*>& keys,
                               const char* context, uint64_t* out_deleted,
                               uint64_t* out_failed,
                               std::string* first_failure) {
  constexpr size_t kDeleteBatchSize = 1000;
  for (size_t start = 0; start < keys.size(); start += kDeleteBatchSize) {
    size_t end = start + kDeleteBatchSize;
    if (end > keys.size()) end = keys.size();
    const std::vector<const char*> batch(keys.begin() + start,
                                         keys.begin() + end);
    size_t success_count = 0;
    size_t error_count = 0;
    zvec_write_result_t* results = nullptr;
    size_t result_count = 0;
    zvec_error_code_t code = ZVEC_ERROR_UNKNOWN;
    const bool detailed = g_api.collection_delete_with_results != nullptr &&
                          g_api.write_results_free != nullptr;
    if (detailed) {
      code = g_api.collection_delete_with_results(
          collection, batch.data(), batch.size(), &results, &result_count);
    } else {
      code = g_api.collection_delete(collection, batch.data(), batch.size(),
                                     &success_count, &error_count);
    }
    if (code != ZVEC_OK) {
      if (detailed && results != nullptr) {
        g_api.write_results_free(results, result_count);
      }
      return fail_from_zvec(context, code);
    }
    if (detailed) {
      // 结果按输入顺序一一对应：失败的主键与错误文本一起带出去，不再只剩一个
      // “少删了几条”的条数。
      for (size_t i = 0; i < result_count; ++i) {
        if (results[i].code == ZVEC_OK) {
          ++success_count;
          continue;
        }
        ++error_count;
        if (first_failure->empty()) {
          const size_t index = start + i;
          first_failure->append(index < keys.size() ? keys[index]
                                                    : "<unknown>");
          first_failure->append(": ");
          first_failure->append(results[i].message != nullptr
                                    ? results[i].message
                                    : "unspecified");
        }
      }
      if (results != nullptr) g_api.write_results_free(results, result_count);
    }
    *out_deleted += success_count;
    *out_failed += error_count;
  }
  return ZB_OK;
}

}  // namespace

extern "C" {

int32_t ZB_CALL zb_abi_version(void) { return ZB_ABI_VERSION; }

int32_t ZB_CALL zb_load(const char* library_path) {
  std::lock_guard<std::mutex> lock(g_state_mutex);
  if (g_library != nullptr) return ZB_OK;

  std::string error;
  void* library = open_library(library_path, &error);
  if (library == nullptr) return fail(ZB_ERROR, error);

  std::string missing;
  if (!load_api(library, &missing)) {
    close_library(library);
    // 解析失败时把函数指针表清空：留着指向已卸载动态库的地址，下一次调用会崩。
    g_api = Api();
    return fail(ZB_INCOMPATIBLE, "zvec C API is missing symbols: " + missing);
  }
  if (!g_api.check_version(0, 9, 0)) {
    const std::string version =
        g_api.get_version != nullptr ? g_api.get_version() : std::string();
    close_library(library);
    g_api = Api();
    return fail(ZB_INCOMPATIBLE,
                "zvec 0.9.0 or newer is required, loaded: " + version);
  }
  g_library = library;
  return ZB_OK;
}

int32_t ZB_CALL zb_is_loaded(void) {
  std::lock_guard<std::mutex> lock(g_state_mutex);
  return g_library != nullptr ? 1 : 0;
}

const char* ZB_CALL zb_zvec_version(void) {
  std::lock_guard<std::mutex> lock(g_state_mutex);
  if (g_api.get_version == nullptr) return "";
  const char* version = g_api.get_version();
  return version != nullptr ? version : "";
}

int32_t ZB_CALL zb_initialize(int64_t memory_limit_bytes,
                              uint32_t query_threads,
                              uint32_t optimize_threads,
                              const char* log_directory, int32_t log_file_mb,
                              int32_t overdue_days) {
  std::lock_guard<std::mutex> lock(g_state_mutex);
  if (g_library == nullptr) {
    return fail(ZB_NOT_AVAILABLE, "zvec library is not loaded");
  }
  if (g_api.is_initialized()) return ZB_OK;

  zvec_config_data_t* config = g_api.config_data_create();
  if (config == nullptr) {
    return fail_from_zvec("cannot create config", ZVEC_ERROR_UNKNOWN);
  }

  int32_t status = ZB_OK;
  do {
    if (memory_limit_bytes > 0) {
      const zvec_error_code_t code = g_api.config_set_memory_limit(
          config, static_cast<uint64_t>(memory_limit_bytes));
      if (code != ZVEC_OK) {
        status = fail_from_zvec("cannot set memory limit", code);
        break;
      }
    }
    if (query_threads > 0) {
      const zvec_error_code_t code =
          g_api.config_set_query_threads(config, query_threads);
      if (code != ZVEC_OK) {
        status = fail_from_zvec("cannot set query threads", code);
        break;
      }
    }
    if (optimize_threads > 0) {
      const zvec_error_code_t code =
          g_api.config_set_optimize_threads(config, optimize_threads);
      if (code != ZVEC_OK) {
        status = fail_from_zvec("cannot set optimize threads", code);
        break;
      }
    }
    // 先写正文、后补向量时，zvec 0.9 的缺向量警告包含整条学习记录。
    // 文件和控制台都只记录错误，不能回退到默认的警告级别。
    zvec_log_config_t* log_config;
    if (log_directory != nullptr && log_directory[0] != '\0') {
      log_config = g_api.log_create_file(
          ZVEC_LOG_LEVEL_ERROR, log_directory, "zvec",
          static_cast<uint32_t>(log_file_mb > 0 ? log_file_mb : 129),
          static_cast<uint32_t>(overdue_days > 0 ? overdue_days : 7));
    } else {
      log_config = g_api.log_create_console(ZVEC_LOG_LEVEL_ERROR);
    }
    if (log_config == nullptr) {
      status = fail_from_zvec("cannot create log config", ZVEC_ERROR_UNKNOWN);
      break;
    }
    // c_api.h 规定调用后由 config 接管日志配置，初始化失败也不能另行释放。
    const zvec_error_code_t log_code =
        g_api.config_set_log_config(config, log_config);
    if (log_code != ZVEC_OK) {
      status = fail_from_zvec("cannot set log config", log_code);
      break;
    }
    const zvec_error_code_t code = g_api.initialize(config);
    if (code != ZVEC_OK && !g_api.is_initialized()) {
      status = fail_from_zvec("cannot initialize zvec engine", code);
    }
  } while (false);

  g_api.config_data_destroy(config);
  return status;
}

int32_t ZB_CALL zb_is_initialized(void) {
  std::lock_guard<std::mutex> lock(g_state_mutex);
  if (g_api.is_initialized == nullptr) return 0;
  return g_api.is_initialized() ? 1 : 0;
}

int32_t ZB_CALL zb_shutdown(void) {
  std::lock_guard<std::mutex> lock(g_state_mutex);
  if (g_library == nullptr) return ZB_OK;
  const zvec_error_code_t code = g_api.shutdown();
  if (code != ZVEC_OK) return fail_from_zvec("cannot shutdown zvec", code);
  return ZB_OK;
}

const char* ZB_CALL zb_last_error(void) { return g_last_error.c_str(); }

void ZB_CALL zb_string_free(char* value) {
  if (value != nullptr && g_api.free != nullptr) g_api.free(value);
}

int32_t ZB_CALL zb_collection_create(const char* path, const zb_schema* schema,
                                     const zb_collection_options* options,
                                     zb_index** out_index) {
  if (out_index == nullptr) {
    return fail(ZB_INVALID_ARGUMENT, "index out is null");
  }
  *out_index = nullptr;
  if (g_library == nullptr) {
    return fail(ZB_NOT_AVAILABLE, "zvec library is not loaded");
  }
  if (path == nullptr || schema == nullptr) {
    return fail(ZB_INVALID_ARGUMENT, "path or schema is null");
  }

  zvec_collection_schema_t* collection_schema = g_api.collection_schema_create(
      schema->collection_name != nullptr ? schema->collection_name
                                         : "zhixin_vector_index");
  if (collection_schema == nullptr) {
    return fail_from_zvec("cannot create collection schema",
                          ZVEC_ERROR_UNKNOWN);
  }

  zvec_collection_options_t* collection_options = nullptr;
  int32_t status = make_collection_options(options, &collection_options);
  do {
    // 选项构造失败时不能带着引擎默认值继续建表：内存映射与写入缓冲没生效，
    // 调用方却会以为设置成功。
    if (status != ZB_OK) break;
    for (size_t i = 0; i < schema->field_count; ++i) {
      const zb_field_spec& spec = schema->fields[i];
      if (spec.name == nullptr) continue;
      zvec_field_schema_t* field = nullptr;
      status = make_field_schema(spec, &field);
      if (status != ZB_OK) break;
      const zvec_error_code_t code =
          g_api.collection_schema_add_field(collection_schema, field);
      g_api.field_schema_destroy(field);
      if (code != ZVEC_OK) {
        status = fail_from_zvec("cannot add field schema", code);
        break;
      }
    }
    if (status != ZB_OK) break;

    zvec_string_t* error_message = nullptr;
    const zvec_error_code_t code =
        g_api.collection_schema_validate(collection_schema, &error_message);
    if (code != ZVEC_OK) {
      std::string detail;
      if (error_message != nullptr) {
        const char* text = g_api.string_c_str(error_message);
        if (text != nullptr) detail = text;
        g_api.free_string(error_message);
      }
      std::string message = "collection schema is invalid";
      if (!detail.empty()) message.append(": ").append(detail);
      status = fail(ZB_INVALID_ARGUMENT, message);
      break;
    }

    zvec_collection_t* collection = nullptr;
    const zvec_error_code_t open_code = g_api.collection_create_and_open(
        path, collection_schema, collection_options, &collection);
    if (open_code != ZVEC_OK || collection == nullptr) {
      status = fail_from_zvec("cannot create collection", open_code);
      break;
    }

    zb_index* index = new zb_index();
    index->collection = collection;
    zvec_collection_schema_t* created_schema = nullptr;
    bool types_ok = false;
    if (g_api.collection_get_schema(collection, &created_schema) == ZVEC_OK) {
      types_ok = read_field_types(created_schema, &index->field_types);
      g_api.collection_schema_destroy(created_schema);
    }
    if (!types_ok) {
      g_api.collection_close(collection);
      delete index;
      status = fail(ZB_ERROR, "cannot read collection field types");
      break;
    }
    *out_index = index;
  } while (false);

  if (collection_options != nullptr) {
    g_api.collection_options_destroy(collection_options);
  }
  g_api.collection_schema_destroy(collection_schema);
  return status;
}

int32_t ZB_CALL zb_collection_open(const char* path, const zb_schema* expected,
                                   const zb_collection_options* options,
                                   zb_index** out_index) {
  if (out_index == nullptr) {
    return fail(ZB_INVALID_ARGUMENT, "index out is null");
  }
  *out_index = nullptr;
  if (g_library == nullptr) {
    return fail(ZB_NOT_AVAILABLE, "zvec library is not loaded");
  }
  if (path == nullptr) return fail(ZB_INVALID_ARGUMENT, "path is null");

  zvec_collection_options_t* collection_options = nullptr;
  const int32_t options_status =
      make_collection_options(options, &collection_options);
  if (options_status != ZB_OK) return options_status;
  zvec_collection_t* collection = nullptr;
  const zvec_error_code_t code =
      g_api.collection_open(path, collection_options, &collection);
  if (collection_options != nullptr) {
    g_api.collection_options_destroy(collection_options);
  }
  if (code != ZVEC_OK || collection == nullptr) {
    return fail_from_zvec("cannot open collection", code);
  }

  // schema 只读一次：校验与字段类型表用同一份，两次读取之间结构不会变。
  zvec_collection_schema_t* schema = nullptr;
  if (g_api.collection_get_schema(collection, &schema) != ZVEC_OK ||
      schema == nullptr) {
    g_api.collection_close(collection);
    return fail(ZB_ERROR, "cannot read collection schema");
  }
  std::string schema_error;
  if (!matches_expected_schema(schema, expected, &schema_error)) {
    g_api.collection_schema_destroy(schema);
    g_api.collection_close(collection);
    return fail(ZB_ERROR,
                "collection schema does not match: " + schema_error);
  }

  zb_index* index = new zb_index();
  index->collection = collection;
  if (!read_field_types(schema, &index->field_types)) {
    g_api.collection_schema_destroy(schema);
    g_api.collection_close(collection);
    delete index;
    return fail(ZB_ERROR, "cannot read collection field types");
  }
  g_api.collection_schema_destroy(schema);
  *out_index = index;
  return ZB_OK;
}

int32_t ZB_CALL zb_collection_close(zb_index* index) {
  if (index == nullptr) return ZB_OK;
  int32_t status = ZB_OK;
  if (index->collection != nullptr) {
    const zvec_error_code_t code = g_api.collection_close(index->collection);
    if (code != ZVEC_OK) {
      status = fail_from_zvec("cannot close collection", code);
    }
    index->collection = nullptr;
  }
  delete index;
  return status;
}

int32_t ZB_CALL zb_collection_flush(zb_index* index) {
  if (!collection_ready(index)) {
    return fail(ZB_INVALID_ARGUMENT, "index is null or closed");
  }
  const zvec_error_code_t code = g_api.collection_flush(index->collection);
  if (code != ZVEC_OK) return fail_from_zvec("cannot flush collection", code);
  return ZB_OK;
}

int32_t ZB_CALL zb_collection_optimize(zb_index* index) {
  if (!collection_ready(index)) {
    return fail(ZB_INVALID_ARGUMENT, "index is null or closed");
  }
  const zvec_error_code_t code = g_api.collection_optimize(index->collection);
  if (code != ZVEC_OK) return fail_from_zvec("cannot optimize collection", code);
  return ZB_OK;
}

int32_t ZB_CALL zb_collection_doc_count(zb_index* index, uint64_t* out_count) {
  if (!collection_ready(index) || out_count == nullptr) {
    return fail(ZB_INVALID_ARGUMENT, "index or count out is null");
  }
  zvec_collection_stats_t* stats = nullptr;
  const zvec_error_code_t code =
      g_api.collection_get_stats(index->collection, &stats);
  if (code != ZVEC_OK || stats == nullptr) {
    return fail_from_zvec("cannot read collection stats", code);
  }
  *out_count = g_api.collection_stats_doc_count(stats);
  g_api.collection_stats_destroy(stats);
  return ZB_OK;
}

int32_t ZB_CALL zb_collection_upsert(zb_index* index, const zb_doc* docs,
                                     size_t doc_count,
                                     uint64_t* out_error_count,
                                     char** error_messages) {
  if (out_error_count != nullptr) *out_error_count = 0;
  if (error_messages != nullptr) *error_messages = nullptr;
  if (!collection_ready(index) || docs == nullptr) {
    return fail(ZB_INVALID_ARGUMENT, "index or docs is null");
  }
  if (doc_count == 0) return ZB_OK;

  std::vector<zvec_doc_t*> created;
  std::vector<const zvec_doc_t*> handles;
  created.reserve(doc_count);
  handles.reserve(doc_count);
  int32_t status = ZB_OK;
  std::string build_error;

  for (size_t i = 0; i < doc_count && status == ZB_OK; ++i) {
    const zb_doc& source = docs[i];
    zvec_doc_t* doc = g_api.doc_create();
    if (doc == nullptr) {
      build_error = "cannot create document";
      status = ZB_ERROR;
      break;
    }
    created.push_back(doc);
    handles.push_back(doc);
    if (source.pk != nullptr) g_api.doc_set_pk(doc, source.pk);
    for (size_t f = 0; f < source.field_count; ++f) {
      const zb_field& field = source.fields[f];
      if (field.name == nullptr) continue;
      if (field.is_null != 0) {
        const zvec_error_code_t code = g_api.doc_set_field_null(doc, field.name);
        if (code != ZVEC_OK) {
          build_error = std::string("cannot set null field ") + field.name;
          status = ZB_INVALID_ARGUMENT;
          break;
        }
        continue;
      }
      const zvec_data_type_t type = to_zvec_type(field.type);
      if (type == ZVEC_DATA_TYPE_UNDEFINED) {
        build_error = std::string("unknown field type for ") + field.name;
        status = ZB_INVALID_ARGUMENT;
        break;
      }
      const void* value = nullptr;
      int64_t int_value = field.i64;
      double double_value = field.f64;
      size_t size = 0;
      switch (field.type) {
        case ZB_FIELD_STRING:
          // 字符串按“不含结尾 NUL”的字节数交给引擎，与 zb_field.str_len 的约定
          // 一致；Dart 侧写入的缓冲区末尾仍然留了 NUL，引擎按 strlen 读也不会
          // 越界，空串的长度就是 0。
          value = field.str;
          size = field.str_len;
          break;
        case ZB_FIELD_INT64:
          value = &int_value;
          size = sizeof(int_value);
          break;
        case ZB_FIELD_DOUBLE:
          value = &double_value;
          size = sizeof(double_value);
          break;
        case ZB_FIELD_VECTOR:
          value = field.str;
          size = field.str_len;
          break;
        default:
          break;
      }
      if (value == nullptr) {
        build_error = std::string("missing value for ") + field.name;
        status = ZB_INVALID_ARGUMENT;
        break;
      }
      const zvec_error_code_t code =
          g_api.doc_add_field(doc, field.name, type, value, size);
      if (code != ZVEC_OK) {
        build_error = std::string("cannot add field ") + field.name;
        status = ZB_INVALID_ARGUMENT;
        break;
      }
    }
  }

  if (status != ZB_OK) {
    for (zvec_doc_t* doc : created) g_api.doc_destroy(doc);
    return fail(status, build_error);
  }

  size_t success_count = 0;
  size_t error_count = 0;
  zvec_write_result_t* results = nullptr;
  size_t result_count = 0;
  // 用带逐条状态的写入：失败时能带出首条失败的文档与错误文本，而不是只有
  // 一个条数。引擎没有这个符号时退回只报条数的接口。
  zvec_error_code_t code = ZVEC_ERROR_UNKNOWN;
  bool detailed = g_api.collection_upsert_with_results != nullptr &&
                  g_api.write_results_free != nullptr;
  if (detailed) {
    code = g_api.collection_upsert_with_results(
        index->collection, handles.data(), handles.size(), &results,
        &result_count);
  } else {
    code = g_api.collection_upsert(index->collection, handles.data(),
                                   handles.size(), &success_count, &error_count);
  }
  for (zvec_doc_t* doc : created) g_api.doc_destroy(doc);
  if (code != ZVEC_OK) {
    if (detailed && results != nullptr) g_api.write_results_free(results, result_count);
    return fail_from_zvec("cannot upsert documents", code);
  }

  std::string first_failure;
  if (detailed) {
    // 结果数组按输入顺序一一对应：用下标回查原始数组里的主键。
    for (size_t i = 0; i < result_count; ++i) {
      if (results[i].code == ZVEC_OK) continue;
      ++error_count;
      if (first_failure.empty()) {
        const char* pk = i < doc_count ? docs[i].pk : nullptr;
        first_failure = pk != nullptr ? pk : "<unknown>";
        first_failure.append(": ");
        first_failure.append(results[i].message != nullptr ? results[i].message
                                                          : "unspecified");
      }
    }
    success_count = result_count >= error_count ? result_count - error_count : 0;
    if (results != nullptr) g_api.write_results_free(results, result_count);
  }

  if (out_error_count != nullptr) {
    *out_error_count = static_cast<uint64_t>(error_count);
  }
  if (error_count > 0 && error_messages != nullptr) {
    std::string detail =
        std::to_string(error_count) + " document(s) were not written";
    if (!first_failure.empty()) detail.append(", first: ").append(first_failure);
    *error_messages = copy_to_native(detail);
  }
  return ZB_OK;
}

int32_t ZB_CALL zb_collection_delete_by_filter(zb_index* index,
                                               const char* filter) {
  if (!collection_ready(index)) {
    return fail(ZB_INVALID_ARGUMENT, "index is null or closed");
  }
  if (filter == nullptr || filter[0] == '\0') {
    return fail(ZB_INVALID_ARGUMENT, "filter is empty");
  }
  const zvec_error_code_t code =
      g_api.collection_delete_by_filter(index->collection, filter);
  if (code != ZVEC_OK) {
    return fail_from_zvec("cannot delete by filter", code);
  }
  return ZB_OK;
}

int32_t ZB_CALL zb_collection_delete_docs(zb_index* index,
                                          const char* const* keys,
                                          size_t key_count,
                                          uint64_t* out_deleted,
                                          char** out_error_messages) {
  if (out_deleted != nullptr) *out_deleted = 0;
  if (out_error_messages != nullptr) *out_error_messages = nullptr;
  if (!collection_ready(index)) {
    return fail(ZB_INVALID_ARGUMENT, "index is null or closed");
  }
  if (keys == nullptr && key_count > 0) {
    return fail(ZB_INVALID_ARGUMENT, "keys is null");
  }
  if (key_count == 0) return ZB_OK;

  // 主键数组由调用方持有，调用期间一直有效，这里只过滤空指针，不再复制字符串。
  std::vector<const char*> key_list;
  key_list.reserve(key_count);
  for (size_t i = 0; i < key_count; ++i) {
    if (keys[i] != nullptr) key_list.push_back(keys[i]);
  }
  if (key_list.empty()) return ZB_OK;

  uint64_t deleted = 0;
  uint64_t failed = 0;
  std::string first_failure;
  const int32_t status = delete_keys_in_batches(
      index->collection, key_list, "cannot delete documents by pk", &deleted,
      &failed, &first_failure);
  if (status != ZB_OK) return status;
  if (out_deleted != nullptr) *out_deleted = deleted;
  if (failed > 0 && out_error_messages != nullptr) {
    std::string detail =
        std::to_string(failed) + " document(s) were not deleted";
    if (!first_failure.empty()) detail.append(", first: ").append(first_failure);
    *out_error_messages = copy_to_native(detail);
  }
  return ZB_OK;
}

int32_t ZB_CALL zb_collection_search_vector(
    zb_index* index, const char* field, const float* vector, size_t dimension,
    int32_t topk, const char* filter, const char* const* output_fields,
    size_t output_field_count, char** out_json) {
  if (out_json != nullptr) *out_json = nullptr;
  if (!collection_ready(index) || field == nullptr || vector == nullptr) {
    return fail(ZB_INVALID_ARGUMENT, "index, field or vector is null");
  }
  if (dimension == 0 || topk <= 0) {
    return fail(ZB_INVALID_ARGUMENT, "dimension or topk is invalid");
  }

  zvec_vector_query_t* query = g_api.vector_query_create();
  if (query == nullptr) {
    return fail_from_zvec("cannot create vector query", ZVEC_ERROR_UNKNOWN);
  }

  int32_t status = ZB_OK;
  zvec_doc_t** docs = nullptr;
  size_t count = 0;
  std::vector<const char*> fields;
  collect_output_fields(output_fields, output_field_count, &fields);

  do {
    zvec_error_code_t code = g_api.vector_query_set_field(query, field);
    if (code != ZVEC_OK) {
      status = fail_from_zvec("cannot set query field", code);
      break;
    }
    code = g_api.vector_query_set_vector(query, vector,
                                         dimension * sizeof(float));
    if (code != ZVEC_OK) {
      status = fail_from_zvec("cannot set query vector", code);
      break;
    }
    code = g_api.vector_query_set_topk(query, topk);
    if (code != ZVEC_OK) {
      status = fail_from_zvec("cannot set topk", code);
      break;
    }
    if (filter != nullptr && filter[0] != '\0') {
      code = g_api.vector_query_set_filter(query, filter);
      if (code != ZVEC_OK) {
        status = fail_from_zvec("cannot set filter", code);
        break;
      }
    }
    if (!fields.empty()) {
      code = g_api.vector_query_set_output_fields(
          query, const_cast<const char**>(fields.data()), fields.size());
      if (code != ZVEC_OK) {
        status = fail_from_zvec("cannot set output fields", code);
        break;
      }
    }
    code = g_api.vector_query_set_include_vector(query, false);
    if (code != ZVEC_OK) {
      status = fail_from_zvec("cannot disable vector output", code);
      break;
    }
    code = g_api.collection_query(index->collection, query, &docs, &count);
    if (code != ZVEC_OK) {
      status = fail_from_zvec("vector query failed", code);
      break;
    }
    status = finish_json(docs_to_json(docs, count, fields, index->field_types),
                         out_json);
  } while (false);

  if (docs != nullptr && g_api.docs_free != nullptr) {
    g_api.docs_free(docs, count);
  }
  g_api.vector_query_destroy(query);
  return status;
}

int32_t ZB_CALL zb_collection_search_text(
    zb_index* index, const char* field, const char* match_string, int32_t topk,
    const char* filter, const char* const* output_fields,
    size_t output_field_count, char** out_json) {
  if (out_json != nullptr) *out_json = nullptr;
  if (!collection_ready(index) || field == nullptr || match_string == nullptr) {
    return fail(ZB_INVALID_ARGUMENT, "index, field or match string is null");
  }
  if (match_string[0] == '\0' || topk <= 0) {
    return fail(ZB_INVALID_ARGUMENT, "match string or topk is invalid");
  }

  // 单路全文查询：查询只挂 FTS 载荷、不设向量，字段是建了全文索引的那一列。
  // 引擎直接按 BM25 给出前 topk 条，不再发两次相同子查询做名次融合。
  zvec_fts_t* fts = g_api.fts_create();
  if (fts == nullptr) {
    return fail_from_zvec("cannot create fts payload", ZVEC_ERROR_UNKNOWN);
  }

  zvec_fts_query_params_t* fts_params = nullptr;
  zvec_vector_query_t* query = nullptr;
  zvec_doc_t** docs = nullptr;
  size_t count = 0;
  int32_t status = ZB_OK;
  std::vector<const char*> fields;
  collect_output_fields(output_fields, output_field_count, &fields);

  do {
    zvec_error_code_t code = g_api.fts_set_match_string(fts, match_string);
    if (code != ZVEC_OK) {
      status = fail_from_zvec("cannot set match string", code);
      break;
    }
    // 相邻词元默认按 OR 组合：查询串在应用层已经去掉虚词与标点，剩下的实词
    // 之间不该互相约束成必须同时出现，否则长问句在全文一路上一条也命中不了。
    // 排序仍由引擎的 BM25 给出，融合与核对在应用层完成。
    fts_params = g_api.fts_params_create("OR");
    if (fts_params == nullptr) {
      status = fail_from_zvec("cannot create fts params", ZVEC_ERROR_UNKNOWN);
      break;
    }
    query = g_api.vector_query_create();
    if (query == nullptr) {
      status = fail_from_zvec("cannot create query", ZVEC_ERROR_UNKNOWN);
      break;
    }
    code = g_api.vector_query_set_field(query, field);
    if (code == ZVEC_OK) {
      // set_fts_params 转移所有权，成功之后不再单独销毁。
      code = g_api.vector_query_set_fts_params(query, fts_params);
      if (code == ZVEC_OK) fts_params = nullptr;
    }
    if (code == ZVEC_OK) code = g_api.vector_query_set_fts(query, fts);
    if (code == ZVEC_OK) code = g_api.vector_query_set_topk(query, topk);
    if (code == ZVEC_OK) {
      code = g_api.vector_query_set_include_vector(query, false);
    }
    if (code == ZVEC_OK && !fields.empty()) {
      code = g_api.vector_query_set_output_fields(
          query, const_cast<const char**>(fields.data()), fields.size());
    }
    if (code == ZVEC_OK && filter != nullptr && filter[0] != '\0') {
      code = g_api.vector_query_set_filter(query, filter);
    }
    if (code != ZVEC_OK) {
      status = fail_from_zvec("cannot configure text query", code);
      break;
    }
    code = g_api.collection_query(index->collection, query, &docs, &count);
    if (code != ZVEC_OK) {
      status = fail_from_zvec("full text query failed", code);
      break;
    }
    status = finish_json(docs_to_json(docs, count, fields, index->field_types),
                         out_json);
  } while (false);

  if (docs != nullptr && g_api.docs_free != nullptr) {
    g_api.docs_free(docs, count);
  }
  if (query != nullptr) g_api.vector_query_destroy(query);
  if (fts_params != nullptr) g_api.fts_params_destroy(fts_params);
  g_api.fts_destroy(fts);
  return status;
}

int32_t ZB_CALL zb_collection_search_hybrid(
    zb_index* index, const char* text_field, const char* match_string,
    const char* vector_field, const float* vector, size_t dimension,
    int32_t topk, int32_t rank_constant, const char* filter,
    const char* const* output_fields, size_t output_field_count,
    char** out_json) {
  if (out_json != nullptr) *out_json = nullptr;
  if (!collection_ready(index)) {
    return fail(ZB_INVALID_ARGUMENT, "index is null or closed");
  }
  if (topk <= 0) return fail(ZB_INVALID_ARGUMENT, "topk is invalid");
  if (rank_constant < 0) {
    return fail(ZB_INVALID_ARGUMENT, "rank constant is negative");
  }
  if (text_field == nullptr || text_field[0] == '\0' ||
      vector_field == nullptr || vector_field[0] == '\0') {
    return fail(ZB_INVALID_ARGUMENT, "text or vector field is null");
  }
  if ((vector == nullptr) != (dimension == 0)) {
    return fail(ZB_INVALID_ARGUMENT,
                "vector and dimension must be both empty or both present");
  }
  const bool use_text = match_string != nullptr && match_string[0] != '\0';
  const bool use_vector = vector != nullptr && dimension > 0;
  // 两路都没有载荷时不必进入引擎：空查询没有候选，直接给空数组，调用方也
  // 不必区分“没有配向量”与“没有命中”。
  if (!use_text && !use_vector) return finish_json("[]", out_json);

  std::vector<const char*> fields;
  collect_output_fields(output_fields, output_field_count, &fields);

  // zvec 0.9.0 的 MultiQuery 至少要有两路子查询，缺一路时用一条
  // match_string 只有空白、分词后零词元的全文子查询占位。引擎把“分析器
  // 丢掉全部词元”当作零命中查询而不是错误（上游用例
  // MatchStringEmptyTokensReturnsNoResults 覆盖了这一点），占位路不贡献候选，
  // 因此只剩一路时结果与另一路单独排序同名次、同分数。不能用空串占位：
  // 空 match_string 会被引擎按参数不合法拒绝。
  constexpr char kEmptyMatchString[] = " ";
  zvec_fts_t* fts_objects[2] = {nullptr, nullptr};
  zvec_fts_query_params_t* fts_params[2] = {nullptr, nullptr};
  zvec_sub_query_t* sub_queries[2] = {nullptr, nullptr};
  zvec_multi_query_t* multi = nullptr;
  zvec_doc_t** docs = nullptr;
  size_t count = 0;
  int32_t status = ZB_OK;

  // 建一条全文子查询；slot 0 是真正的全文一路或占位，slot 1 只在向量缺席时
  // 用来占位。每条全文子查询各自创建 FTS 载荷与参数对象：set_fts_params 会
  // 转移所有权，两份不能共用同一个句柄。
  auto build_fts_sub_query = [&](int slot, const char* query_text) -> int32_t {
    zvec_fts_t* fts = g_api.fts_create();
    if (fts == nullptr) {
      return fail_from_zvec("cannot create fts payload", ZVEC_ERROR_UNKNOWN);
    }
    fts_objects[slot] = fts;
    zvec_error_code_t code = g_api.fts_set_match_string(fts, query_text);
    if (code != ZVEC_OK) {
      return fail_from_zvec("cannot set match string", code);
    }
    zvec_fts_query_params_t* params = g_api.fts_params_create("OR");
    if (params == nullptr) {
      return fail_from_zvec("cannot create fts params", ZVEC_ERROR_UNKNOWN);
    }
    fts_params[slot] = params;
    zvec_sub_query_t* sub = g_api.sub_query_create();
    if (sub == nullptr) {
      return fail_from_zvec("cannot create sub query", ZVEC_ERROR_UNKNOWN);
    }
    sub_queries[slot] = sub;
    code = g_api.sub_query_set_field(sub, text_field);
    if (code == ZVEC_OK) {
      // set_fts_params 转移所有权：成功之后由子查询负责销毁，这里把局部
      // 指针清掉，失败时仍由本函数的收尾逻辑释放。
      code = g_api.sub_query_set_fts_params(sub, params);
      if (code == ZVEC_OK) fts_params[slot] = nullptr;
    }
    if (code == ZVEC_OK) code = g_api.sub_query_set_fts(sub, fts);
    if (code == ZVEC_OK) code = g_api.sub_query_set_candidates(sub, topk);
    if (code != ZVEC_OK) {
      return fail_from_zvec("cannot configure fts sub query", code);
    }
    return ZB_OK;
  };

  auto build_vector_sub_query = [&](int slot) -> int32_t {
    zvec_sub_query_t* sub = g_api.sub_query_create();
    if (sub == nullptr) {
      return fail_from_zvec("cannot create sub query", ZVEC_ERROR_UNKNOWN);
    }
    sub_queries[slot] = sub;
    zvec_error_code_t code = g_api.sub_query_set_field(sub, vector_field);
    if (code == ZVEC_OK) {
      code = g_api.sub_query_set_vector(
          sub, vector, dimension * sizeof(float));
    }
    if (code == ZVEC_OK) code = g_api.sub_query_set_candidates(sub, topk);
    if (code != ZVEC_OK) {
      return fail_from_zvec("cannot configure vector sub query", code);
    }
    return ZB_OK;
  };

  do {
    // 第一路总是全文：有真实查询串就用它，否则用零词元占位。第二路有向量
    // 时是向量子查询，没有向量时同样用占位全文补齐两路。
    status = use_text ? build_fts_sub_query(0, match_string)
                      : build_fts_sub_query(0, kEmptyMatchString);
    if (status != ZB_OK) break;
    status = use_vector ? build_vector_sub_query(1)
                        : build_fts_sub_query(1, kEmptyMatchString);
    if (status != ZB_OK) break;

    multi = g_api.multi_query_create();
    if (multi == nullptr) {
      status = fail_from_zvec("cannot create multi query", ZVEC_ERROR_UNKNOWN);
      break;
    }
    for (zvec_sub_query_t* sub : sub_queries) {
      const zvec_error_code_t code = g_api.multi_query_add_sub_query(multi, sub);
      if (code != ZVEC_OK) {
        status = fail_from_zvec("cannot add sub query", code);
        break;
      }
    }
    if (status != ZB_OK) break;

    zvec_error_code_t code = g_api.multi_query_set_topk(multi, topk);
    if (code == ZVEC_OK) {
      code = g_api.multi_query_set_rerank_rrf(multi, rank_constant);
    }
    if (code == ZVEC_OK) {
      code = g_api.multi_query_set_include_vector(multi, false);
    }
    if (code == ZVEC_OK && !fields.empty()) {
      code = g_api.multi_query_set_output_fields(
          multi, const_cast<const char**>(fields.data()), fields.size());
    }
    if (code == ZVEC_OK && filter != nullptr && filter[0] != '\0') {
      code = g_api.multi_query_set_filter(multi, filter);
    }
    if (code != ZVEC_OK) {
      status = fail_from_zvec("cannot configure multi query", code);
      break;
    }
    code = g_api.collection_multi_query(index->collection, multi, &docs, &count);
    if (code != ZVEC_OK) {
      status = fail_from_zvec("hybrid query failed", code);
      break;
    }
    status = finish_json(docs_to_json(docs, count, fields, index->field_types),
                         out_json);
  } while (false);

  if (docs != nullptr && g_api.docs_free != nullptr) {
    g_api.docs_free(docs, count);
  }
  if (multi != nullptr) g_api.multi_query_destroy(multi);
  for (zvec_sub_query_t* sub : sub_queries) {
    if (sub != nullptr) g_api.sub_query_destroy(sub);
  }
  for (zvec_fts_query_params_t* params : fts_params) {
    if (params != nullptr) g_api.fts_params_destroy(params);
  }
  for (zvec_fts_t* fts : fts_objects) {
    if (fts != nullptr) g_api.fts_destroy(fts);
  }
  return status;
}

int32_t ZB_CALL zb_collection_fetch(zb_index* index, const char* const* keys,
                                    size_t key_count,
                                    const char* const* output_fields,
                                    size_t output_field_count,
                                    char** out_json) {
  if (out_json != nullptr) *out_json = nullptr;
  if (!collection_ready(index)) {
    return fail(ZB_INVALID_ARGUMENT, "index is null or closed");
  }
  if (keys == nullptr && key_count > 0) {
    return fail(ZB_INVALID_ARGUMENT, "keys is null");
  }
  std::vector<const char*> fields;
  collect_output_fields(output_fields, output_field_count, &fields);
  if (key_count == 0) return finish_json("[]", out_json);

  zvec_doc_t** docs = nullptr;
  size_t count = 0;
  const zvec_error_code_t code = g_api.collection_fetch(
      index->collection, keys, key_count,
      fields.empty() ? nullptr : fields.data(), fields.size(), false, &docs,
      &count);
  if (code != ZVEC_OK) {
    return fail_from_zvec("cannot fetch documents", code);
  }
  const int32_t status =
      finish_json(docs_to_json(docs, count, fields, index->field_types),
                  out_json);
  if (docs != nullptr && g_api.docs_free != nullptr) {
    g_api.docs_free(docs, count);
  }
  return status;
}

int32_t ZB_CALL zb_collection_prune_sources(zb_index* index,
                                            const char* source_field,
                                            const char* const* keep_keys,
                                            size_t keep_count,
                                            uint64_t* out_deleted,
                                            char** out_error_messages) {
  if (out_deleted != nullptr) *out_deleted = 0;
  if (out_error_messages != nullptr) *out_error_messages = nullptr;
  // 全部成功时保持 out_error_messages 为 NULL，只有存在删除失败时才写入错误文本。
  if (!collection_ready(index)) {
    return fail(ZB_INVALID_ARGUMENT, "index is null or closed");
  }
  if (source_field == nullptr) {
    return fail(ZB_INVALID_ARGUMENT, "source field is null");
  }
  if (keep_keys == nullptr && keep_count > 0) {
    return fail(ZB_INVALID_ARGUMENT, "keep keys is null");
  }

  // 键集在调用期间一直有效，用 string_view 省掉数万个 std::string 堆分配；
  // 迭代时只做查找，不复制键名。
  std::unordered_set<std::string_view> keep;
  keep.reserve(keep_count == 0 ? 1 : keep_count * 2);
  for (size_t i = 0; i < keep_count; ++i) {
    if (keep_keys[i] != nullptr) keep.insert(std::string_view(keep_keys[i]));
  }

  zvec_iterator_options_t* options = g_api.iterator_options_create();
  if (options == nullptr) {
    return fail_from_zvec("cannot create iterator options",
                          ZVEC_ERROR_UNKNOWN);
  }
  const char* fields[1] = {source_field};
  zvec_error_code_t code =
      g_api.iterator_options_set_output_fields(options, fields, 1);
  if (code == ZVEC_OK) {
    code = g_api.iterator_options_set_include_vector(options, false);
  }
  if (code != ZVEC_OK) {
    g_api.iterator_options_destroy(options);
    return fail_from_zvec("cannot configure iterator options", code);
  }

  zvec_doc_iterator_t* iterator = nullptr;
  code = g_api.collection_create_iterator(index->collection, options,
                                          &iterator);
  if (code != ZVEC_OK || iterator == nullptr) {
    g_api.iterator_options_destroy(options);
    return fail_from_zvec("cannot create iterator", code);
  }

  // 迭代器持有调用时刻的快照：先收集要删的主键，读完之后再删除，避免一边遍历
  // 一边写。来源键只取这一列，不读正文与向量。
  std::vector<std::string> obsolete;
  int32_t status = ZB_OK;
  while (true) {
    zvec_doc_t* doc = nullptr;
    code = g_api.doc_iterator_next(iterator, &doc);
    if (code != ZVEC_OK) {
      status = fail_from_zvec("cannot iterate collection", code);
      break;
    }
    if (doc == nullptr) break;  // 读到末尾。
    const char* pk = g_api.doc_get_pk(doc);
    bool is_obsolete = false;
    const void* value = nullptr;
    size_t value_size = 0;
    if (pk != nullptr && g_api.doc_has_field(doc, source_field) &&
        g_api.doc_get_field_pointer(doc, source_field, ZVEC_DATA_TYPE_STRING,
                                    &value, &value_size) == ZVEC_OK &&
        value != nullptr) {
      // 字段缺失或为空的文档按保留处理，交给业务层判断，不在清理里删掉。
      // 用 value_size 而不是扫描到 `\0`：迭代器在几万条上跑一遍，省掉每次
      // strlen 是这一段的主要成本；结尾的 0 按不含在键内处理。
      const char* key_bytes = static_cast<const char*>(value);
      size_t key_length = value_size;
      while (key_length > 0 && key_bytes[key_length - 1] == '\0') {
        --key_length;
      }
      is_obsolete =
          keep.find(std::string_view(key_bytes, key_length)) == keep.end();
    }
    if (is_obsolete) obsolete.emplace_back(pk);
    g_api.doc_destroy(doc);
  }

  g_api.doc_iterator_close(iterator);
  g_api.iterator_options_destroy(options);
  if (status != ZB_OK) return status;

  // 删除沿用与 delete_docs 相同的分批与逐条状态统计：部分主键删不掉时把失败
  // 条数与首条原因带回去，调用方才能区分“没有可删的条目”和“删了一部分没删完”。
  std::vector<const char*> obsolete_keys;
  obsolete_keys.reserve(obsolete.size());
  for (const std::string& pk : obsolete) obsolete_keys.push_back(pk.c_str());

  uint64_t deleted = 0;
  uint64_t failed = 0;
  std::string first_failure;
  status = delete_keys_in_batches(index->collection, obsolete_keys,
                                  "cannot delete obsolete documents", &deleted,
                                  &failed, &first_failure);
  if (status != ZB_OK) return status;
  if (out_deleted != nullptr) *out_deleted = deleted;
  if (failed > 0 && out_error_messages != nullptr) {
    std::string detail =
        std::to_string(failed) + " document(s) were not deleted";
    if (!first_failure.empty()) detail.append(", first: ").append(first_failure);
    *out_error_messages = copy_to_native(detail);
  }
  return ZB_OK;
}

}  // extern "C"
