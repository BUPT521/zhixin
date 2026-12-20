# 知新 · zvec 实现审查与优化方案

> **状态：阶段优化档案（2026-12-15 更新）。** 本文记录 zvec 0.9.0 与 C++ 桥接层的性能排查与四轮整改结果，全部有效机制继续沿用；1.0.0 将原本拆分的文本与向量双 collection 合并为单个文档混合 collection 并取消 `memory_index`，详见 [ADR-0124](../../adr/0124-单集合混合检索、记忆统计简化与能力原生化.md)。正文第 1 至 12 节的双 collection 分析与参数为单集合改造前的记录，现行实现以 ADR-0124 为准。

> 当前状态：四个批次与三轮复核的改动都已合入 `main`（2026-12-12 基于提交 `8f7af664` 的只读审查，同日按四个批次实现；第 10 节记同日第二轮八组，第 11 节记 2026-12-13 第三轮十九组）。2026-12-14 第四轮在 PLK110 上补完 0.9.0 的真机复测与批 3 的前后对照，ZV-18 按数据保持余弦度量与单查询线程，iOS 打包按同日决定暂不做；仍未做的只剩全量刷新按窗口加载正文与单条检索的向量协议两处，见第 12 节。本文记录自研 C++ 桥接层与 zvec 0.9.0 接入之后的并发隐患、性能瓶颈与功能遗漏，按优先级给出改法、代价与实施批次。既有的存储选型（Flat FP32 不量化、文本与向量拆成两个 collection、0 号片段承担来源提交记录）见 [ADR-0022](../../adr/0022-语义索引改用zvec.md)、[ADR-0030](../../adr/0030-服务端不建检索索引.md) 与 [ADR-0112](../../adr/0112-zvec接入改用自建C++桥接层.md)，本文在此基础上优化实现路径，不推翻既有架构决定。第 9 节记下四个批次的实施结论与第四轮之前未完成的部分，第 12 节记下这一轮补完的复测与对照，第 13 节记同日按源码重建做的安装包体积归属，结论是不裁剪 zvec（[ADR-0114](../../adr/0114-zvec保持上游SDK不做裁剪构建.md)）。

## 1. 范围与总体判断

本次审查覆盖 `app/native/zvec_bridge/`（`zvec_bridge.h`、`zvec_bridge.cc` 与 `c_api.h`）、`app/lib/data/vector/`（`zvec_bridge.dart`、`zvec_vector_index.dart`、`vector_store_isolate.dart`、`vector_protocol.dart`、`vector_index.dart`）、`app/lib/application/search_index*.dart`、`app/lib/data/db/drift/queries/evidence_scope.dart`、`app/lib/domain/rules/embedding.dart`、`app/android/app/build.gradle.kts` 以及 `app/tool/fetch_zvec.dart`。结论以静态阅读为准；其中“单路全文查询接口可行性”“内积度量的加速幅度”与“0.9.0 真机耗时”标记为待验证，需要依托带 `ZVEC_LIBRARY_PATH` 的测试与真机复测确认。

当前实现已经完成从 `zvec` Dart 包到自研桥接层的迁移，生命周期、损坏重建与迭代器清理的主逻辑完整。主要问题集中在四个方面：其一，进程级初始化缺少互斥锁、字符串长度在 Dart 与 C++ 之间存在减一加一错位、查询侧 `IN` 列表没有分块保护，存在并发与边界隐患；其二，全文检索仍沿用 0.8.0 时期的双子查询自融合，且每次查询都跨边界回传生产路径并不使用的正文 `content`，检索各路之间也完全串行；其三，刷新写入按来源逐条调 `upsert` 并盲目执行过滤删除，Dart FFI 层对向量逐元素循环拷贝，全量刷新期间全库原文与切片长期驻留内存；其四，桥接层尚未透传 `zvec_collection_options_t`、详细写入错误数组与 FTS 过滤器参数。

## 2. 优化条目总览

| 编号 | 条目 | 主要位置 | 核心问题 | 优先级 |
|---|---|---|---|---|
| ZV-01 | `zb_initialize` 等进程级入口加锁 | `zvec_bridge.cc`、`zvec_vector_index.dart` | 多 Isolate 并发初始化与读取全局句柄存在竞态 | P0 |
| ZV-02 | 修正 `upsert` 字符串长度计算 | `zvec_bridge.dart`、`zvec_bridge.cc` | `pointer.length - 1` 与 C++ `+ 1` 错位且空串无符号溢出 | P0 |
| ZV-03 | 查询侧 `source_key in (...)` 分块保护 | `zvec_vector_index.dart` | 记忆召回与带入来源增多后可能触及 `IN` 列表上限 | P0 |
| ZV-04 | 打开已有集合时校验 Schema | `zvec_bridge.cc`、`zvec_vector_index.dart` | 仅靠同名 `.json` 判断模型与维度，失配会延迟报错 | P0 |
| ZV-05 | 收紧 Android Gradle `abiFilters` | `build.gradle.kts` | 非指定 `--target-platform` 构建会产成缺少 C 库的 ABI 产物 | P0 |
| ZV-06 | `searchText` 评估改用单路全文查询 | `zvec_bridge.cc`、`zvec_vector_index.dart` | 同一全文查询发两次并做 RRF，重复扫描倒排索引 | P1 |
| ZV-07 | 生产检索跳过回传 `content` 正文 | `zvec_vector_index.dart`、`search_index_service.dart`、`search_index_memory.dart` | 生产调用方均丢弃 `candidate.content`，却承担全部 JSON 与跨线程拷贝 | P1 |
| ZV-08 | 并行执行嵌入、全文与向量检索 | `search_index_service.dart` | 文本与向量在两个独立 Isolate，检索却全程串行等待 | P1 |
| ZV-09 | 合并或并发 `stats()` 多次往返 | `search_index_service.dart` | `entryCount`、`sourceCount` 与 `meta` 三次串行跨 Isolate 调用 | P1 |
| ZV-10 | 去除无效过滤删除并按窗口批量 `upsert` | `zvec_vector_index.dart`、`search_index_refresh.dart` | 新来源与单片段来源仍执行 `deleteByFilter`，且未利用 96 片段窗口批量写入 | P1 |
| ZV-11 | 消除 FFI 逐元素拷贝与多余中间列表 | `zvec_bridge.dart`、`zvec_vector_index.dart`、`vector_protocol.dart` | 向量逐元素写原生指针，跨 Isolate 与归一化重复分配 `List<double>` | P1 |
| ZV-12 | 降低全量刷新堆内存驻留并减少业务库重读 | `search_index_refresh.dart` | 全库正文与切片长期驻留内存，本地写文本前逐条重查业务库 | P1 |
| ZV-13 | 精简 `indexedSources` 查询范围与字段 | `search_index_refresh.dart`、`zvec_vector_index.dart` | 向量刷新多查不可发送键，每次 `fetch` 重复带回 `pk` 已含的 `source_key` | P1 |
| ZV-14 | 优化 `finishRefresh` 的 `optimize` 阈值与空刷盘 | `zvec_vector_index.dart` | 迭代器封段与批量删除不触发 `optimize`，无变化时仍 `flush` | P1 |
| ZV-15 | 接入 `zvec_collection_upsert_with_results` | `zvec_bridge.cc`、`zvec_bridge.dart` | 仅报失败条数且 Dart 侧丢弃 `errorMessages`，难以排查单条失败原因 | P2 |
| ZV-16 | 减少桥接层热路径内存分配 | `zvec_bridge.cc` | `prune_sources` 为键集建堆字符串，JSON 序列化多一次整串拷贝 | P2 |
| ZV-17 | 透传集合选项与 FTS 管道参数 | `zvec_bridge.h`、`zvec_bridge.cc` | 未暴露 `enable_mmap`、`max_buffer_size` 与 FTS `lowercase`/`cut_mode` | P2 |
| ZV-18 | 评估单位向量内积度量与查询线程数 | `zvec_vector_index.dart` | 向量已单位化仍算余弦模长，20 万条下 `queryThreads` 固定为 1 | P2 |
| ZV-19 | 清理兼容残留与补齐待测平台项 | `zvec_vector_index.dart`、`ADR-0112` | 清理 `_deleteLegacyDatabase` 残留，补齐 0.9.0 真机基准与 iOS 接入 | P2 |

---

## 3. 并发与正确性隐患（P0）

**ZV-01 进程级初始化与状态读取缺少互斥锁。** 位置：`app/native/zvec_bridge/src/zvec_bridge.cc:761-841` 与 `app/lib/data/vector/zvec_vector_index.dart:138-158`。`zb_load` 使用 `g_load_mutex` 加锁，而 `zb_initialize`、`zb_is_loaded`、`zb_is_initialized` 与 `zb_shutdown` 直接读写 `g_library`、`g_api` 并调用引擎的 `zvec_initialize`。因为文本、向量与记忆三个 collection 各自在独立 Isolate 中打开，首次并发启动时会同时进入 `zb_initialize` 并各自构造文件日志配置。改法是在 `zvec_bridge.cc` 中让 `zb_initialize`、`zb_is_loaded`、`zb_is_initialized` 与 `zb_shutdown` 共用互斥锁，并在应用入口或文档中明确进程内仅首次初始化的 `logDirectory` 生效，避免后到 Isolate 的日志目录被静默忽略。

**ZV-02 `upsert` 字符串字节长度在 Dart 与 C++ 之间存在错位与空串溢出。** 位置：`app/lib/data/vector/zvec_bridge.dart:667-671` 与 `app/native/zvec_bridge/src/zvec_bridge.cc:1050-1055`。Dart 侧写入 `strLen = pointer.length - 1`，C++ 侧再写 `size = field.str_len + 1`。经核对 `package:ffi` 的 `Utf8Pointer.length` 实现，它返回的是不含结尾 `\0` 的 UTF-8 字节数并且会再扫描一遍字符串；两边一减一加虽然在非空字符串上抵消为不含 `\0` 的字节数，但与 C++ 注释所写的“按含结尾 NUL 的长度交给引擎”不一致，且当字符串为空串 `""` 时，`pointer.length - 1` 得到 `-1`，经无符号 `size_t` 转为最大值后再加一才会溢出绕回 `0`。改法是在 Dart 侧用 `utf8.encode(field.string!)` 一次性写入缓冲区并将准确的字节长度交给 C++，由 C++ 侧按明确约定传入 `zvec_doc_add_field_by_value`，同时消除额外的 `strlen` 扫描。

**ZV-03 查询侧 `source_key in (...)` 过滤表达式未作长度分块保护。** 位置：`app/lib/data/vector/zvec_vector_index.dart:734-751` 与 `app/lib/application/search_index_memory.dart:137-145`。`pruneSources` 已在 [ADR-0112](../../adr/0112-zvec接入改用自建C++桥接层.md) 中改用文档迭代器以绕开 `IN` 列表长度上限，但 `_sourceKeysFilter` 与 `_conversationFilter` 仍将所有 `sourceKeys` 拼入单条 `source_key in (...)`。记忆召回会将当前范围内全部有效记忆标识写入 `SourceKeysVectorPrefilter`，随着用户长期记忆或对话带入来源增加，超长列表可能触发 0.9.0 关系表达式上限而抛出异常，导致记忆排序静默退回二元组或检索降级。改法是按安全上限将键列表分块为 `(source_key in (...) or source_key in (...))`，或者在记忆候选覆盖绝大多数记忆时直接跳过索引预过滤而在回表后过滤。

**ZV-04 打开已有 collection 时未校验实际 Schema。** 位置：`app/native/zvec_bridge/src/zvec_bridge.cc:927-953` 与 `app/lib/data/vector/zvec_vector_index.dart:93-109`。`zb_collection_open` 打开目录后只读取字段名称与标量类型表，既不核对预期字段是否缺失，也不核对向量维度与索引类型，完全依赖同级 `<hash>.json` 状态文件判断兼容性。改法是在 `zb_collection_open` 或 `ZvecVectorIndex.open` 中核对关键字段（`embedding`/`content`、`source_key` 等）及向量维度的实际值，不一致时按结构损坏触发重建，避免错误延迟到写入或检索阶段才暴露。

**ZV-05 Android `defaultConfig` 缺少 `ndk.abiFilters` 约束。** 位置：`app/android/app/build.gradle.kts:77-89,174-185` 与 `app/tool/zvec_sdk.json`。Gradle 任务 `stageZvecNativeLibraries` 仅将 `libzvec_c_api.so` 复制进 `arm64-v8a`，而 `zvec_sdk.json` 也不提供 `android-x64` 构建产物。虽然 CI 与 `app/tool/build_debug.ps1` 默认传入 `--target-platform android-arm64`，但直接执行不带平台参数的 `flutter build apk` 时，原生资产钩子会为多个 ABI 编译 `libzvec_bridge.so` 而 APK 内缺少对应架构的 `libzvec_c_api.so`。改法是在 `defaultConfig` 中显式配置 `ndk { abiFilters.clear(); abiFilters += "arm64-v8a" }`：Flutter 的 Gradle 插件在 apply 时先 clear 再填入自己支持的三个 ABI，只写加号加不减，最终仍是三个 ABI，使 Gradle 产物与 [ADR-0003](../../adr/0003-最低系统版本与打包架构.md) 口径保持一致。

---

## 4. 检索与查询路径优化（P1）

**ZV-06 评估将 `searchText` 从双子查询 RRF 改为单路全文查询（待验证）。** 位置：`app/native/zvec_bridge/src/zvec_bridge.cc:1218-1323` 与 `app/lib/data/vector/zvec_vector_index.dart:651-688`。当前 `zb_collection_search_text` 将同一份 `zvec_fts_t` 写入两个相同的 `zvec_sub_query_t` 后交给 `zvec_collection_multi_query` 做 RRF 融合，等价于重复执行两次同一倒排扫描与 BM25 打分，同时抹平了原生相关性分差。0.9.0 的 `c_api.h:1359-1361` 写明 `zvec_vector_query_t` 底层即为 `zvec::SearchQuery`，且提供了 `zvec_vector_query_set_fts`（`c_api.h:2303`）与 `zvec_vector_query_set_fts_params`（`c_api.h:2225`）。需在真实 `zvec_c_api` 上验证 `zvec_collection_query` 是否支持不设置向量、仅挂载 FTS 的单路查询；如果支持，直接替换 `multi_query` 可减少约一半全文检索开销并简化桥接层代码。

**ZV-07 生产检索按需不回传 `content` 正文。** 位置：`app/lib/data/vector/zvec_vector_index.dart:678-684`、`app/lib/application/search_index_service.dart:610-617` 与 `app/lib/application/search_index_memory.dart:147-155`。`ZvecVectorIndex.searchText` 在 `outputFields` 中固定取回 `'content'`；当范围不可下推时 `k` 可达 400，几百段中文正文都要经历 C++ JSON 字符串转义、`zvec_malloc` 拷贝、Dart `jsonDecode` 与 Isolate 间 `Map` 拷贝。而生产代码中，`SearchIndexService.search` 随后会从 SQLite 读回当前行并按 `fresh.text` 重算摘要，`_memorySearchIds` 只使用 `sourceKey` 与 `sourceVersion`，`candidate.content` 仅在契约测试中参与断言。改法是为 `searchText` 增加 `includeContent` 参数（生产查询传 `false`），直接省去大字段的读取与跨边界序列化。

**ZV-08 并行发起嵌入请求与两个 Isolate 的检索查询。** 位置：`app/lib/application/search_index_service.dart:512-578`。目前 `SearchIndexService.search` 串行等待 `embedding.embed(query)`、再等 `textStore.entryCount()`、再等 `textStore.searchText(...)`、最后再等 `vectorStore.search(...)`。因为文本集合与向量集合各自运行在独立的后台 Isolate，且 `textStore.searchText` 不依赖查询向量，所以可以在发起 `embedding.embed(query)` 网络请求的同时并行投递 `textStore.searchText`（返回前照常核对 `cancelToken` 与 `generation`）；此外 `entryCount()` 也可以与查询并发或在结果为空时再查询，拿到向量后再并行驱动两路索引读取。

**ZV-09 合并或并发 `stats()` 的多次跨 Isolate 往返。** 位置：`app/lib/application/search_index_service.dart:663-673`。`stats()` 在同一个 `_useCurrentStore` 串行队列内依次 `await` 了 `entryCount()`、`sourceCount()` 与 `meta('built_at')` 三次消息往返。改为 `Future.wait` 并发请求或在协议层提供一个一次性返回索引摘要的请求，可以减少设置页与诊断读取的线程切换次数。

---

## 5. 写入与全量刷新路径优化（P1）

根据 [二十万条向量的向量检索基准](向量检索基准.md#9-应用索引重建路径的耗时拆分桌面2026-11-30) 第 9 节，桌面端全量重建中跨线程写入占 47%、收尾整理占 20%、业务库重读占 11%，这一节的五项改动直接针对这三段开销。

**ZV-10 消除 `replaceSource` 的无效过滤删除，并按 96 片段窗口合并批量写入。** 位置：`app/lib/data/vector/zvec_vector_index.dart:464-516` 与 `app/lib/application/search_index_refresh.dart:195-239,390-543`。现有实现存在两处浪费：第一，哪怕是索引中不存在的新来源（`existing == null`）或只有 1 个片段的来源（`count == 1`），`replaceSource` 也会固定调用一次 `deleteByFilter("source_key = '...' and chunk >= $count")`；第二，虽然刷新流水线已经按 `_refreshWindowChunks = 96` 组织窗口，但在拿齐窗口内所有向量后仍逐个来源调一次 `store.replaceSource`。改法分为两步：先在知道 `existing` 信息时仅对 `existing.chunks > count` 的来源删除多余片段，且直接按明确主键列表 `['$sourceKey#$count', ...]` 调用 `zvec_collection_delete` 代替过滤表达式解析；再为 `VectorIndex` 与后台协议增加窗口批量写入接口（先一次批量 `upsert` 窗口内所有 `1..n-1` 号片段，再批量按主键删除缩减来源的多余旧片段，最后一次批量 `upsert` 所有 `0` 号提交片段），在保留“0 号片段作来源提交记录”语义的同时，减少跨 Isolate 往返、提高单批 `upsert` 吞吐并减少碎段生成。

**ZV-11 消除 Dart FFI 向量逐元素循环拷贝与多余的 `List<double>` 分配。** 位置：`app/lib/data/vector/zvec_bridge.dart:658-666,724-727`、`app/lib/data/vector/zvec_vector_index.dart:530-533,611` 与 `app/lib/data/vector/vector_protocol.dart:158,330-338`。`ZvecCollection.upsert` 与 `searchVector` 通过 `for` 循环逐元素对 `(pointer + i).value` 赋值，1024 维向量每条产生上千次原生指针写；同时 `_makeDoc` 与 `search` 先经 `normalizeVector` 构造 64 位的 `List<double>` 再转 `Float32List`，跨 Isolate 协议也传输 `List<List<double>>`。改法是用 `pointer.asTypedList(len).setAll(0, vector)` 完成原生内存块拷贝，并将向量在进入 Isolate 前直接归一化为 `Float32List`（大批次刷新可使用 `TransferableTypedData`），减半跨线程数据体积并去掉中间分配。

**ZV-12 降低全量刷新期间的堆内存驻留并减少文本写入前的逐条 SQL 重读。** 位置：`app/lib/application/search_index_refresh.dart:120,173-204`。全量刷新开始时调用 `repository.semanticSources()` 一次性读出全部原文进入 `sources`，紧接着在 174–185 行对全部来源提前执行 `semanticChunks` 并将切片保存至 `pending`，致使整库原文与重叠切片在数分钟的嵌入等待期间同时驻留主 Isolate 堆内存；此外本地文本集合写入前对每个待写来源都再调用一次 `repository.semanticSource` 核对版本，占桌面基准总耗时的 11%。改法是在判完 `needsText`/`stale` 后对已跳过或已写完文本且无需嵌入的条目及时清理正文字段与切片（或按窗口分批加载来源正文），并将仅发生在本地同步读写之间的逐条重读改为按窗口批量核对版本号，迟到校验仍保留在异步网络嵌入之后。

**ZV-13 缩小 `vectorStore.indexedSources` 的查询键集并省略冗余字段 `source_key`。** 位置：`app/lib/application/search_index_refresh.dart:274-276` 与 `app/lib/data/vector/zvec_vector_index.dart:398-411`。在非增量路径上，`search_index_refresh.dart` 向向量集合的 `indexedSources` 传入了全量的 `textKeep`，导致不允许外发（本就会被跳过并由 `pruneSources` 清理）的来源键也参与 500 条一批的 `fetch`；同时 `indexedSources` 的 `outputFields` 请求了 `'source_key'`，但 `docs_to_json` 必然返回 `pk`（即 `'$key#0'`）。非增量分支改传 `vectorKeep`，并且 `indexedSources` 改为只请求 `['source_version', 'chunk_count']`、从 `hit.pk` 去掉末尾 `#0` 还原键名，可省去约 1/3 的标量读取与 JSON 序列化。

**ZV-14 将段清理纳入 `optimize` 触发条件并跳过无变化的 `flush`。** 位置：`app/lib/data/vector/zvec_vector_index.dart:455-460` 与 `app/native/zvec_bridge/third_party/zvec/c_api.h:3905-3907`。`c_api.h` 明确指出在可写集合上调用 `zvec_collection_create_iterator` 会封存当前写入段产生小段；而当前 `finishRefresh` 只在 `writtenEntries > 200` 时才执行 `optimize()`。如果一次全量刷新写入较少但经过 `pruneSources` 清理了大量过期文档，迭代器封段与主键删除会产生大量删除标记与碎段而不触发合并；反之在增量窗口无任何写入与删除时仍无条件执行 `flush()`。改法是把删除条数传递进 `finishRefresh` 并按写入加删除总数判断是否 `optimize`，在写入与删除都为零时只更新状态文件而不重复刷盘。

---

## 6. C++ 桥接层与引擎能力补齐（P2）

**ZV-15 接入 `zvec_collection_upsert_with_results` 返回具体失败原因。** 位置：`app/native/zvec_bridge/src/zvec_bridge.cc:1091-1108`、`app/lib/data/vector/zvec_bridge.dart:692-696` 与 `app/native/zvec_bridge/third_party/zvec/c_api.h:3707-3709`。当前 `zb_collection_upsert` 只返回失败条数计数文本，Dart 侧在拿到 `errorMessages` 后又直接 `_zbStringFree` 释放并丢弃，发生部分写入失败时只能看到笼统的条数提示。改用 0.9.0 新增的 `zvec_collection_upsert_with_results` 后，桥接层可以收集首个失败文档的错误码与错误文本经 `error_messages` 传回 Dart 异常，便于定位维度不一致、磁盘满或编码异常等问题。

**ZV-16 减少桥接层热路径分配与序列化拷贝。** 位置：`app/native/zvec_bridge/src/zvec_bridge.cc:566-576,710-718,1372-1376`。可以做三处轻量优化：第一，`zb_collection_prune_sources` 在调用期间 `keep_keys` 指针全程有效，使用 `std::unordered_set<std::string_view>` 可省去数万个 `std::string` 堆分配；第二，`append_fields_json` 在遍历命中文档前先根据 `output_fields` 预查好字段类型数组，避免外层每条命中内层每个字段都构造临时 `std::string` 去查 `std::map`；第三，`docs_to_json` 构造完 `std::string` 后又通过 `copy_to_native` 再次 `zvec_malloc` 并拷贝一次，未来若单次返回或 `fetch` 批量继续放大，可改为直接在缓冲中编码或改用紧凑二进制格式替代 JSON。

**ZV-17 透传集合选项与 FTS 分词管道参数。** 位置：`app/native/zvec_bridge/src/zvec_bridge.cc:447-454,905-939` 与 `app/native/zvec_bridge/third_party/zvec/c_api.h:1227-1257,2885-2935`。当前创建和打开集合都将 `zvec_collection_options_t` 置为 `nullptr`，没有暴露 `enable_mmap` 与 `max_buffer_size`；对于 20 万条近 800 MB 的大索引和低内存机型，写死 2 GB 内存上限缺乏弹性，缺少在移动端权衡内存映射与写入缓冲的手段。同时 `make_field_schema` 创建 FTS 索引时将 `filters` 和 `extra_params` 传为 `nullptr`，没有透传 `"lowercase"`、`"ascii_folding"` 等词元过滤器及 jieba 的 `cut_mode`（`search`/`mix`/`full`/`hmm`），中英混排或大小写术语检索完全依赖引擎默认管道，后续需要核对默认行为并按需开放配置。

**ZV-18 评估单位向量下改用内积度量与调整 `queryThreads`（待验证）。** 位置：`app/lib/data/vector/zvec_vector_index.dart:151,178,532,611`。当前向量写入与检索前均已由 `normalizeVector` 归一化，而索引仍使用 `COSINE` 度量；改用内积 `ZVEC_METRIC_TYPE_IP`（`c_api.h:869`）理论上可在 Flat 精确扫描时省去向量模长计算与除法，但会改变原始分值方向并涉及 `MemoryVectorIndex` 契约对齐。另外 `queryThreads` 目前写死为 `1`，在 20 万条 Flat 精确检索（0.8.0 真机 p50 为 43–63 ms）场景下可实测适当提高查询线程（保持 `optimizeThreads: 1`）的延迟改善与对 UI 帧率的影响。

---

## 7. 清理与待验证项（P2）

**ZV-19 历史兼容残留清理与 ADR-0112 待补验证。** 位置：`app/lib/data/vector/zvec_vector_index.dart:275-347` 与 [ADR-0112](../../adr/0112-zvec接入改用自建C++桥接层.md#代价与边界)。如 [过度设计审查](过度设计审查.md#6-数据层与检索) 第 6.9 项所记，`_deleteLegacyDatabase` 负责删除早已下线的旧 SQLite 索引文件，属于兼容残留；`_cleanupSiblings` 先逐个 `openCollection` 探测是否加锁再关闭和删除的逻辑也可随并发切换保护策略一并简化。此外，ADR-0112 遗留的“zvec 0.9.0 在真机（PLK110）上的过滤查询性能与内存占用复测”以及“iOS XCFramework 打包接入（若后续恢复 iOS 交付）”仍需单独补齐并回写 [向量检索基准](向量检索基准.md)。

---

## 8. 建议实施批次与验收

上述条目按风险与接口耦合度拆为四个顺序独立的批次，每批单独提交前均需通过 `app/` 下的格式检查、`flutter analyze`，以及配置 `ZVEC_LIBRARY_PATH` 后的全量 `flutter test`（Windows 本机可通过 `dart run tool/fetch_zvec.dart` 获取 C 库并设置环境变量）。

| 批次 | 包含条目 | 主要改动范围 | 验收与说明 |
|---|---|---|---|
| 批 1：并发与边界修复 | ZV-01 至 ZV-05 | `zvec_bridge.cc`、`zvec_bridge.dart`、`zvec_vector_index.dart`、`build.gradle.kts` | 不改上层业务接口；补齐空串写入、并发初始化、长 `source_key in (...)` 分块、Schema 不匹配重建及 `arm64-v8a` APK 校验 |
| 批 2：检索路径优化 | ZV-06 至 ZV-09 | `zvec_bridge.cc`、`zvec_vector_index.dart`、`search_index_service.dart`、`search_index_memory.dart` | 先用烟雾测试验证 `zvec_collection_query` 单路 FTS 行为；确认 `search` 与记忆召回行为与契约测试全绿 |
| 批 3：写入与刷新优化 | ZV-10 至 ZV-14 | `vector_index.dart`、`vector_protocol.dart`、`zvec_vector_index.dart`、`zvec_bridge.dart`、`search_index_refresh.dart` | 保持“0 号片段作提交记录”的中断恢复契约不变；桌面重建耗时与峰值堆内存的前后对照已完成，写入约 2.1 倍、收尾不变，见第 12 节 |
| 批 4：桥接增强与复测 | ZV-15 至 ZV-19 | `zvec_bridge.h`、`zvec_bridge.cc`、`zvec_vector_index.dart`、真机基准文档 | 逐条写入错误信息与集合、FTS 选项已接入；真机上的 0.9.0 过滤查询、内积度量与 `queryThreads` 对照已复测，度量与线程数保持原值，见第 12 节 |

---

## 9. 实施结论与未完成项

四个批次已于 2026-12-12 全部合入 `main`：批 1 是 `15cf2149`，批 2 是 `52c6b911`，批 3 是 `20a9490f`，批 4 是 `6089f239`。每批都通过 `dart format`、`flutter analyze`，以及 `ZVEC_LIBRARY_PATH` 指向 zvec 0.9.0 的全量 `flutter test`；最后一次全量是 1739 条用例全部通过。

已落地但对原条目作了调整的地方有三处。第一，ZV-11 只把窗口批量写入的协议改成 `Float32List`，单条 `replaceSource` 与 `search` 仍传 `List<double>`：这两处是低频路径，换成 typed data 要牵动线上格式与多个测试夹具，收益与改动面不成比例。第二，ZV-12 的“按窗口批量核对版本”没有做，仓库层只有逐条与全量两个读法，没有按 locator 批量读版本的接口，因此按条目给的退路保留逐条核对，迟到校验照旧。第三，ZV-12 的“按窗口分批加载来源正文”没有做，切片仍在构建待写列表时一次算完，释放的是原文与已判定不需要的切片，峰值随待嵌入来源数增长而不是随整库增长。

到这里为止没做完的部分，2026-12-14 的第四轮处理掉了三项，见第 12 节：ZV-18 的内积度量与查询线程、ADR-0112 遗留的 0.9.0 真机复测、批 3 的耗时与内存对照；iOS 打包按同日决定暂不做。仍然保留现状的两项都是代码改动，取舍上还没到值得动的程度：

- **ZV-12 按窗口分批加载来源正文。** 全量刷新开始时 `repository.semanticSources()` 一次读出全部原文，紧接着对全部来源算切片，在嵌入等待期间原文与切片同时驻留在主 Isolate 堆上。要真正做到按窗口加载，需要新增一个只读定位与版本的仓储接口，并把文本与向量两段的判定都挪进窗口循环，正文因此要读两遍；当前的退路是切片算完立即释放原文、判定不需要向量之后再释放切片，峰值已经只随待嵌入来源数增长。二十万片段时这段正文约一百 MB 量级，改动面与收益还没拉平，保留现状。
- **ZV-11 单条检索的向量协议。** 窗口写入早就按 `Float32List` 传，单条 `search` 仍收 `List<double>`，一次查询多一次转换与 4 KB 左右的拷贝；第 10 节的测量里逐来源消息开销只占重建的 2%，改协议要牵动线上格式与多处测试夹具，收益小于改动面，保留现状。

---

## 10. 第二轮审查（2026-12-12）

四批合入之后又复核了一遍“已经落地、但没有达到目的”的地方，改动集中在八组，都通过 `dart format`、`flutter analyze` 与 `ZVEC_LIBRARY_PATH` 指向 zvec 0.9.0 的全量 `flutter test`（1744 条用例全部通过）。

| 组 | 改动 | 位置 |
|---|---|---|
| 打包收窄 ABI | `abiFilters` 先 `clear()` 再 `+= "arm64-v8a"`：Flutter 的 Gradle 插件在 apply 时先清空再填入三个 ABI，只写加号最终仍是三个 | `app/android/app/build.gradle.kts` |
| 门禁不再空跑 | 解压后找不到 C 库时以非零退出码失败、stdout 不再打印路径；CI 再核对一次路径存在 | `app/tool/fetch_zvec.dart`、`app-verify.yml` |
| 检索两路并行 | 查询向量拿到后立刻投出向量一路，文本与向量在各自 isolate 上并行，总耗时取较慢的一路 | `search_index_service.dart` |
| 检索等待有上界 | 索引这一段与整次检索共用一个预算，落在刷新收尾之后的检索按超时返回，页面不再无限等待；只限调用方的等待，不取消已经在执行的那一次请求 | `search_index_service.dart` |
| 死句柄重开 | 句柄报已关闭或抛 `VectorStoreClosedException` 时丢弃并按同一路径重开，不必重启应用 | `search_index_service.dart`、`vector_store*.dart` |
| 条数并入回包 | `searchText` 的回包同时带片段条数，检索关键路径上少一次跨线程往返 | `vector_store.dart`、`vector_store_isolate.dart`、`vector_protocol.dart` |
| 向量失败可见 | 向量一路失败记本机诊断；`stats()` 单独读向量集合，设置页因此能报出“这一份读不出来” | `search_index_service.dart`、`embedding_settings_page.dart` |
| 文本批量写入 | 文本集合改用窗口 `writeSources`，全量重建从每个来源一次往返降到每九十几片一次；三处增量删除各合成一批 | `search_index_refresh.dart` |

超时只改变调用方等多久，不改变后台在做什么。界面线程与后台索引线程之间的协议只有请求与回包，没有取消这一条：超时之后，那条请求仍在后台 isolate 的串行队列里执行完，回包照常产生，只是界面侧不再等它；引擎停住不返回时，后面的检索排在它后面，各自等到自己的预算用完再按超时返回，于是连续几次检索会依次超时。刷新收尾同样不设上限：清理、刷盘与合并段占着同一份 collection 的串行队列，检索按预算返回，收尾不会被打断；桌面基准里文本集合 4500 个片段的收尾用 1.7 秒、3 万个片段用 5.2 秒（[向量检索基准](向量检索基准.md#9-应用索引重建路径的耗时拆分桌面2026-11-30)），这段时间里发起的检索只能等到它做完或者超时。要真正缩短这一段，得改引擎的调用方式，例如合并段按更小的批次执行，或者放到另一个进程里执行，这一轮没有做。

桥接层同时补了四处：集合选项创建或设置失败时上报，不再静默退回引擎默认值；打开已有集合时核对索引类型与 FLAT 向量索引的度量，缺 FTS 索引或换了度量在打开阶段就失败；`zb_collection_prune_sources` 与 `delete_docs` 共用一份分批删除与逐条状态统计，部分主键删不掉时把失败条数与首条原因交回 Dart；Windows 改用 `LoadLibraryW` 加载，桌面路径含中文时不再失败。`zb_collection_prune_sources` 的参数变化把 `ZB_ABI_VERSION` 升到 2，两边不一致时启动即失败，不按旧布局读内存。

许可与 CI 一并处理：许可页补 cppjieba（MIT，随 zvec 0.9.0 分发，发布包里没有许可原文，按上游 `thirdparty/` 与 C 库里的源码路径复核）；三处 zvec 缓存的键带上下载平台，测试任务与打包任务不再互相顶掉归档；release 包也核对 `libzvec_c_api.so` 与桥接层动态依赖。

两项保留原状。被占用仍按错误文本里是否含 `lock` 判断，只是非锁失败也先退避一次再按结构损坏隔离，彻底改用错误码要等 0.9.0 给出稳定的占用状态码。FTS 的 `default_operator`、Flat 的查询参数与 stats 的索引完整度属检索质量实验，没有基准数据不动。

---

## 11. 第三轮审查（2026-12-13）

这一轮按“先修正确性，再拆并发与热路径”的顺序复核，改动分十九组，全部通过 `dart format`、`flutter analyze` 与带 `ZVEC_LIBRARY_PATH` 指向 zvec 0.9.0 的全量 `flutter test`。

| 组 | 改动 | 位置 |
|---|---|---|
| 文本索引总是维护 | `AppMaintenance` 不再以“配置了嵌入来源”为条件：文本 collection 与关键词检索不依赖嵌入来源，写入提交与数据代次变化两处照常刷新；启动时在配置了嵌入或已经建过文本索引时刷新，第一次建索引放在第一次写入提交之后，新装用户启动时不必为一个空库打开索引 | `app_maintenance.dart`、`app_composition.dart` |
| 恢复后立即重建 | 版本恢复、单项撤销与整库恢复不再等三秒静默期，先取消排着的刷新再按当前数据重建，静默期里不会在一份对不上的索引上查询 | `app_composition.dart` |
| 关闭与换空间 | `release()` 与 `close()` 直接关句柄，不再排在 `_StoreHandle` 的串行队列之后，并等一次进行中的打开结束再关它；换空间改名与删除空间目录遇到占用时按 100 到 800 毫秒退避重试，Windows 上文件句柄释放比关闭调用晚一步，不再把一次已经完成的换空间判成失败 | `search_index_service.dart`、`app_paths.dart` |
| 三份 collection 各自一条队列 | 文本、向量与记忆各一条串行队列，一份的全量写入与收尾（刷盘、合并段）不再挡住另一份的打开、查询与记忆召回 | `search_index_service.dart`、`search_index_memory.dart`、`search_index_refresh.dart` |
| 候选按来源去重 | 检索候选在交给仓库核对之前按来源标识去重，`verify` 也按同一口径去重：长页的多个片段不再占满 `limit` 个名额；范围可下推时单路 `k` 从四倍放大到八倍，给去重留出余量 | `search_index_service.dart`、`evidence_repository.dart` |
| 记忆同步批量写 | 记忆同步改按片段窗口 `writeSources`，上百条记忆不再是一百多次跨线程往返；记忆候选覆盖全部有效记忆时省略预过滤，取四倍片段再按记忆编号去重并截回 `limit` | `search_index_memory.dart` |
| 版本核对批量读 | 全量刷新写文本前按窗口一次读回来源版本（`semanticSourceVersions`，按来源种类各发一条 `IN` 查询），不再对每条来源发一次单行查询 | `evidence_repository.dart`、`search_index_refresh.dart` |
| 收尾顺序 | `finishRefresh` 先刷盘、按写入加删除的总量决定合并段，最后才写 `built_at` 与 `source_count`：刷盘失败或进程中途退出时不会留下“已完成”的状态 | `zvec_vector_index.dart` |
| 环境失败与内容损坏分开 | 桥接层新增 6 到 9 四个状态码（资源不足、权限不足、暂不可用、不受支持），打开 collection 遇到这些错误时保留目录并把失败交给调用方，只有其余错误才按结构损坏改名重建 | `zvec_bridge.h`、`zvec_bridge.cc`、`zvec_bridge.dart`、`zvec_vector_index.dart` |
| Schema 校验补项 | 打开已有 collection 时同时核对可空性、FTS 分词器、词元过滤器与分词参数；schema 只读一次，校验与字段类型表用同一份 | `zvec_bridge.cc` |
| JSON 与空指针防护 | 分值不是有限值时写成 0，避免一条坏分让 Dart 侧整份 `jsonDecode` 失败；字符串末尾的 0 显式写入；各入口校验句柄带着还开着的 collection | `zvec_bridge.cc`、`zvec_bridge.dart` |
| 全文查询按实词 | 全文一路把查询按本地切词规则去掉虚词与标点后用空格拼起来，相邻词元固定按 OR 组合：整句问句直接交给 FTS 会因虚词、标点与 AND 约束一条也命不中 | `search_terms.dart`、`search_index_service.dart`、`search_index_memory.dart`、`zvec_bridge.cc` |
| 命中不再读定位 JSON | 检索结果不再取回 `locator_json`：命中由来源键还原定位（`locatorForSourceKey`），几百条候选每条少一次解串与一段字符串拷贝；记忆索引与检索索引共用文本 collection 的读取路径，`memory:<编号>` 不是证据标识，按前缀单独还原，认不出定位的命中保留下来、由用到定位的一路自己跳过，读取层不丢条目。写入仍保留这一列，旧 collection 的这一列是非空字段，缺了它引擎会按“字段缺失”拒掉整条文档，保留它就不必抬升文本处理版本、让既有用户整库重新嵌入 | `vector_index.dart`、`zvec_vector_index.dart`、`vector_store_isolate.dart`、`embedding.dart` |
| 切块按句子边界 | 切点优先落在段落、换行、句号、分号、感叹号与问号之后，块长在三百二十字上下小幅波动；块序号与来源版本不变，已经写进索引的旧块仍然可检索，文本处理版本不动，块数变了的来源在下一次刷新时按新规则重写（只重写块数变化的来源，不是整库重嵌）。摘要的片段位置改为按同一套规则重算（`semanticChunkStartOf`），不再按固定步长估 | `embedding.dart`、`search_index_service.dart`、`search_index_refresh.dart` |
| 写入与关闭的边角 | 批量写入时字段名在当次调用里只编码一次；查询向量跨线程改按 `Float32List` 传（批量写入早就是），字节数减半；关闭请求里关库失败也走完回执与关闭命令通道，后台线程退出后发请求不再让等待方永久挂着 | `zvec_bridge.dart`、`vector_protocol.dart`、`vector_store_isolate.dart` |
| 桥接层按长度写字符串 | `append_json_string_n` 按引擎给出的字节数转义，不再逐字节扫描到结尾；结尾的 0 统一削掉，字符串中间的 0 按 `\u0000` 转义。`prune_sources` 同样用 `value_size` 组成键，几万条清理时省掉每条一次 `strlen` | `zvec_bridge.cc` |
| 端侧内存分级 | 引擎内存上限按物理内存四分之一、夹在 256 MiB 与 2 GiB 之间，读不到 `/proc/meminfo` 时沿用 2 GiB；文本与记忆集合的写入缓冲降到 64 MiB，向量集合保持 256 MiB | `data/vector/memory_budget.dart`、`zvec_vector_index.dart` |
| 回归用例 | 桥接层补空串写入与读回、全文分词管道与可空性不一致时打开失败两条用例；检索规则补切词、全文查询串、摘要与切块位置的用例；索引设置页读取失败用例改成在应用启动前占住索引目录，不再删除已经被打开的数据目录 | `zvec_bridge_smoke_test.dart`、`search_terms_test.dart`、`records_search_scope_test.dart` |
| 摘要按片段定位 | 语义一路命中的长页没有字面词时，摘要按命中片段在原文里的位置取窗口（按同一套切块规则重算片段起点，压缩空白后的位置按比例还原），不再固定从页首截一百个字 | `search_terms.dart`、`embedding.dart`、`search_index_service.dart` |

这一轮没有动的项与理由：

- **`created_at` 列。** 每条片段写一份时间串，全仓没有读取处。它不能只停写：新 collection 里这一列是必填字段，缺了它引擎会按“字段缺失”拒掉整条文档（`locator_json` 已经实测过这一行为），要删就得同时抬升文本处理版本、连旧 collection 一起重建。省下的体积（约每片段二十来字节）与整库重嵌的代价不成比例，保留写入。
- **`text_hash` 的片段复用。** 它有触发场景：材料页可以「更正这一页」，改长页末尾时前面几块的哈希不变，理论上可以复用旧向量。但向量只从 JSON 通道读回，取回旧向量要给桥接层加一条二进制通道（新导出函数、ABI 版本与协议各一处），一次更正省下的只是几段嵌入；按改动面与收益比决定保留列、不复用。这一列也不能只停写：向量 collection 里是必填字段。
- **全量刷新写文本前的版本核对。** 这一轮把逐条 `semanticSource` 换成按窗口一次批量读取（`semanticSourceVersions`，按来源种类各发一条 `IN` 查询），语义不变；逐条读取只剩嵌入之后的那次迟到核对，它只处理本窗口待写的来源，条数与嵌入批次同量级。
- **归一化与协议传输。** 嵌入来源已经返回单位向量，刷新与查询又各算一遍范数；`SearchRequest` 仍传 `List<double>`，批量写入协议没有用 `TransferableTypedData`。前者每片段只多一遍乘加，后者要改线上协议与多处夹具，收益小于改动面。
- **端侧内存分级。** 引擎内存上限改为按物理内存的四分之一取值、夹在 256 MiB 与 2 GiB 之间（`data/vector/memory_budget.dart` 读 `/proc/meminfo` 的 `MemTotal`，读不到时沿用 2 GiB）；集合写入缓冲按角色分化，文本与记忆集合 64 MiB，向量集合保持 256 MiB。剩下的是 `queryThreads` 与内积度量：两者都会改变分值或延迟特性，仍需要真机数据。
- **查询线程与内积度量。** 仍是 `queryThreads: 1` 与余弦度量（ZV-18 未完成项），原因与第 9 节相同。
- **清理旧模型目录时的占用探测。** `_isCollectionInUse` 仍整份打开再关闭，切换模型后残留大索引会多一次 manifest 与 mmap 加载；它只发生在换模型时，暂不改。
- **`optimize` 的空窗执行。** 收尾仍独占所在 collection 的队列数秒，同一时间落入的检索只能等预算用完；要真正错开得改引擎的调用方式或换进程，不在这一轮。
- **无 macOS 与 iOS 的实机验证。** 动态库路径按 `fetch_zvec.dart` 的产物补齐（macOS 找可执行文件旁的 `libzvec_c_api.dylib`，iOS 不按路径打开），非 Windows 工具链加了默认隐藏可见性；这几处只能在 macOS 或 Linux 上编译验证，本机只验到 Windows。

第 9 节列的真机与基准项在 2026-12-14 的第四轮里处理完，见第 12 节；iOS 打包按同日决定暂不做。

## 12 第四轮：真机复测与前后对照（2026-12-14）

这一轮不改实现，只补数据：ZV-18 的内积度量与查询线程、ADR-0112 遗留的 0.9.0 真机复测、批 3 的前后对照，另外核对了 FTS 分词参数的生产取值。脚本与完整数字见[向量检索基准](向量检索基准.md)第 11、12 节，这里只记结论。

**ZV-18 保持余弦与单查询线程，内积与四线程都没有收益。** 在 PLK110 上按应用的集合选项建二十万条 1024 维索引（821.8 MB），余弦查询 p50 38.1 毫秒、p95 52.4 毫秒；换成内积 p50 40.8 毫秒，前 40 条命中的来源键与余弦完全一致；查询线程从 1 提到 4，p50 升到 41.5 毫秒、p95 升到 92.3 毫秒。度量与线程数按测量结果保持原值，[ADR-0112](../../adr/0112-zvec接入改用自建C++桥接层.md) 的代价与边界一节已回写。

**0.9.0 真机复测完成，0.8.0 的数字继续成立。** 同一份索引上过滤查询按 `chunk = 1`（三分之一命中）走 p50 23.2 毫秒，按 `source_key in (...)` 放 128 个键走 p50 0.87 毫秒；写完之后进程常驻内存 772 MB、整轮峰值 1196 MB。与 0.8.0 的 42.7 毫秒 p50 同一量级，ADR-0022 决定第 3 条引用的耗时、磁盘与内存口径不需要改。索引超出可用内存会退化：同一脚本写到六十万片段（2.46 GB）时查询 p50 到 3.9 秒，这是规模边界，不是本轮要解决的问题。

**批 3 的对照给出了写入这一段的比例。** 同一份桌面脚本在批 3 之前的提交 `52c6b911` 与当前代码上各跑两遍，1500 个来源、4500 个片段：文本写入从 1473 毫秒降到 792 毫秒，向量写入从 1017 毫秒降到 382 毫秒，合起来约 2.1 倍；收尾从 1358 毫秒到 1455 毫秒，没有变化；RSS 增量两边都是 200 MB 左右。收尾与嵌入仍是重建的大头，与第 10 节的判断一致。

**FTS 分词参数保持引擎默认。** ZV-17 问的是要不要把 `cut_mode` 等参数透传给生产路径。核对结果：显式传入的参数会原样存进集合，不传时引擎存下的表示无法用任何一种候选字符串（`search`、`mix`、`full`、`hmm`、空对象）比对成功，也就是说生产路径一旦改成显式传参，既有 collection 在打开时的 schema 核对都会判为不符并按结构损坏重建，代价是一次整库重新嵌入。默认分词管道在检索里没有观察到问题，因此继续传空、由引擎决定，桥接层的参数透传能力保留给以后的检索质量实验。

这一轮没有改代码，`flutter analyze`、带 `ZVEC_LIBRARY_PATH` 的全量 `flutter test` 与真机基准都通过；新增的 [zvec_device_bench_test.dart](../../../app/integration_test/zvec_device_bench_test.dart) 与 `integration_test` 依赖是这一轮唯一的工程改动。

## 13. 安装包体积归属（2026-12-14）

0.5.0 的安装包 75,243,150 字节里，`lib/arm64-v8a/libzvec_c_api.so` 占 35,071,936 字节（46.6%），是单一最大的体积项。要不要自己构建一个更小的 zvec，取决于这 33 MB 究竟由什么组成，这一节用重建回答这个问题。

做法是取 zvec v0.9.0 源码与全部子模块，按上游 Android CI 的参数（NDK 工具链、`arm64-v8a`、API 30、Release、`ANDROID_STL=c++_static`、三个 `BUILD_ZVEC_*_SHARED` 关）交叉编译出 `libzvec_c_api.so`，链接时加 `-Wl,-Map` 生成映射表，再把表中进入最终产物的每个输入段按来源归档汇总。参与归属的有效载荷合计 31,003,609 字节，包括 `.text`、`.rodata`、`.data`、`.bss` 与 `.gcc_except_table`，`.eh_frame`、重定位表与 ELF 头不计入。

| 组件 | 字节 | 占有效载荷 |
|---|---:|---:|
| Apache Arrow core | 5,968,848 | 19.3% |
| zvec db 层（存储、collection、SQL 引擎） | 6,277,666 | 20.2% |
| Apache Arrow compute（过滤与标量计算内核） | 4,241,661 | 13.7% |
| RocksDB | 3,914,820 | 12.6% |
| Parquet | 2,111,330 | 6.8% |
| zvec core 其余（框架、度量、量化器） | 1,312,432 | 4.2% |
| 链接器生成的数据 | 919,253 | 3.0% |
| Apache Arrow acero（查询执行计划） | 751,933 | 2.4% |
| 索引族 cluster | 638,301 | 2.1% |
| Arrow 捆绑依赖（boost、thrift、re2、utf8proc） | 586,057 | 1.9% |
| zvec turbo（距离与 SIMD 内核） | 433,863 | 1.4% |
| snowball 词干 | 426,957 | 1.4% |
| 索引族 hnsw | 419,298 | 1.4% |
| 索引族 flat | 414,067 | 1.3% |
| antlr4 runtime（SQL 解析器） | 368,929 | 1.2% |
| 索引族 diskann | 334,130 | 1.1% |
| c_api 绑定层 | 310,939 | 1.0% |
| 索引族 ivf | 233,491 | 0.8% |
| 索引族 vamana | 229,855 | 0.7% |
| zvec ailego（基础库） | 215,560 | 0.7% |
| 索引族 hnsw_sparse | 196,389 | 0.6% |
| 索引族 hnsw_rabitq | 158,138 | 0.5% |
| 索引族 flat_sparse | 115,656 | 0.4% |
| glog 与 gflags | 115,490 | 0.4% |
| 索引族 ivf_rabitq | 109,697 | 0.4% |
| lz4、rabitq、roaring、FastPFOR | 198,849 | 0.6% |

合并同类项的结果是：Arrow 的五个库合计 13,659,829 字节（44.1%），RocksDB 3,914,820 字节（12.6%），zvec 自身代码约 8.55 MB（27.6%），其中 2,625,700 字节是 `.rodata` 里已经 LZ4 压缩的 jieba 词典与 HMM 模型；十个索引族合计 2,849,022 字节（9.2%），而生产路径只创建 flat 一种索引，flat 自己只有 414,067 字节。其余九族能省下 2,434,955 字节（7%），但需要同时改 `src/core/CMakeLists.txt` 的源文件过滤、`src/core/interface/indexes/` 下的实现与 `src/core/interface/index_factory.cc` 的构造分支，属于源码分叉，随上游升级失效。

编译选项一侧同样见底。同一份源码改用 `-Oz`、`--icf=safe` 与 `--pack-dyn-relocs=relr` 链接后为 34,622,384 字节，比上游的 35,071,936 字节小 449,552 字节（1.3%）。上游本来就用 `-Os` 编译第三方依赖、链接时加 `--gc-sections`、按版本脚本只导出 C API、Release 构建后 strip，还给 Arrow 打了一个削减计算内核的补丁，可挤的空间已经很薄。

Arrow 与 RocksDB 这两块 17.6 MB 动不了：Parquet 负责列式落盘，Acero 承担查询执行计划，compute 提供过滤与标量计算，RocksDB 是 KV 底座，去掉任何一个都等于重写存储层。内置词典移出 `.so` 的净收益也不足 0.5 MB，因为词典本身已经是压缩数据，而 `.so` 在安装包里本来就是不压缩存放的。

结论是不做裁剪构建，继续使用上游 SDK 并锁定版本与校验和，理由与代价写在 [ADR-0114](../../adr/0114-zvec保持上游SDK不做裁剪构建.md)。重建只在本机做实验：Windows 主机上还要额外处理三处（lz4 的 `make` 构建步骤换成 CMake、给第三方项目补 CMake 4 的策略下限、snowball 的代码生成器改用宿主 clang 编译），上游 CI 在 Linux 上不会遇到，构建树不进仓库。