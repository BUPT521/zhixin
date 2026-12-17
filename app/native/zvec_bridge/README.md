# zvec 桥接层

这一层把 zvec 的 C API 收成一组窄接口，交给 Dart 通过 `dart:ffi` 调用，替换掉
原来 pub.dev 上的 `zvec` Dart 包。这样做的原因与代价见
[ADR-0112](../../../docs/adr/0112-zvec接入改用自建C++桥接层.md)：

- zvec 的 Dart 包停在 0.8.0，而上游已经到 0.9.0，性能、内存与中文全文检索的
  修复都在 0.9.0 里；直接用 C API 就不必等包更新。
- Dart 包装层暴露不了的接口（文档迭代器、单路全文、请求级参数）在 C API 里
  都能用；`pruneSources` 已经改用文档迭代器逐条读取与删除，不再拼接
  `not_in` 过滤表达式。
- 换 SDK 只换动态库与 `app/tool/zvec_sdk.json` 里的版本号，Dart 侧只在
  0.9.x 的接口边界变化时改动。

## 目录

```
include/zvec_bridge.h     对外 C ABI；Dart 侧只认这里声明的函数与结构体
src/zvec_bridge.cc        实现：加载动态库、翻译结构体、把结果写成 JSON
third_party/zvec/c_api.h  取自 zvec v0.9.0 的 C API 头文件（Apache-2.0）
```

## 编译与加载

- 编译由 `app/hook/build.dart` 的原生资产钩子完成：`flutter test` 与
  `flutter build` 时都用本机工具链（Windows 是 MSVC，Linux 是 clang/gcc，
  Android 是 NDK 的 clang）编译成代码资产，Dart 侧用
  `@Native(assetId: 'package:zhixin/data/vector/zvec_bridge.dart')` 找到它。
- zvec 自己的动态库不在这个仓库里：`app/tool/fetch_zvec.dart` 按
  `app/tool/zvec_sdk.json` 的版本与 SHA-256 下载解压，Windows 本机测试把它
  写进 `ZVEC_LIBRARY_PATH`，Android 打包由 `app/android/app/build.gradle.kts`
  的 `fetchZvecSdk` 任务下载并放进 `jniLibs/arm64-v8a/`。
- Android 上桥接层把 libc++ 静态链进自己（`cppLinkStdLib: 'c++_static'`）：
  APK 里没有 `libc++_shared.so`，动态依赖会让加载桥接层时直接失败；zvec 的
  `libzvec_c_api.so` 自己只依赖 `libc`、`libdl`、`liblog` 与 `libm`。
- 运行期是否加载成功由 `zb_load` 决定：它解析全部用到的 C API 符号，缺符号或
  版本低于 0.9.0 时直接失败，并把函数指针表清空，不会留一个半可用的状态。
- 0.9.0 发布包里的 `zvec_c_api.dll` 与 `libzvec_c_api.so` 只依赖系统库，同目录的
  `zvec.dll`、`zvec_core.dll`、`zvec_ailego.dll` 不需要随包，也不必加进 `PATH`；
  测试与 APK 都只需要这一个文件。

## 约定

- `zb_*` 函数返回 `int32_t` 状态码：0 成功、2 表示 collection 被占用（调用方
  退避重试）、3 参数不合法、4 尚未加载、5 版本不兼容、6 资源不足（内存或文件
  句柄）、7 权限不足、8 引擎暂不可用、9 操作不受支持，其余是普通错误；错误文本
  用 `zb_last_error` 取，内容是当前线程最近一次失败。4 与 6 到 9 表示运行环境
  不行而不是索引内容损坏：调用方保留磁盘上的索引、把失败按可重试处理，只有其余
  错误才按结构损坏改名重建。
- 桥接层与 Dart 绑定的 ABI 版本为 `ZB_ABI_VERSION = 3`，由 `zb_abi_version`
  返回；Dart 侧启动时核对一次。2 版为 `zb_collection_prune_sources` 增加了错误
  消息出参，参数个数与旧绑定不同，版本不一致时直接失败，不按旧布局读内存。
  3 版新增 `zb_collection_search_hybrid`：全文子查询与向量子查询交给一次
  `zvec_collection_multi_query`，由引擎按 RRF 融合，供服务层以后从两路查询
  加应用层融合切换到原生混合查询。
- `zb_collection_create` 与 `zb_collection_open` 接受可选的
  `zb_collection_options`：`enable_mmap` 与 `max_buffer_size` 为负时沿用引擎
  默认值，选项创建或设置失败时直接返回错误，不退回默认值继续建表或打开。
- 查询结果是 JSON 数组，每条含 `pk`、`score` 与 `fields`；字段类型在打开
  collection 时从 schema 读一次，取值函数按类型选，字符串按 UTF-8 原样转义。
  `score` 不是有限值时写成 0：JSON 没有 NaN 与 Inf，原样写出会让 Dart 侧整份
  `jsonDecode` 失败。
- `zb_collection_search_hybrid` 一次发起全文与向量两路子查询，每路取前
  `topk` 条候选（`num_candidates = topk`），在 MultiQuery 上设置 RRF 常数、
  输出字段与 `include_vector = false`，融合后再截到 `topk`。两路都可以缺席：
  空 `match_string` 或空向量时，缺的那一路由一条空白查询串的全文子查询占位
  （分词后零词元，引擎按零命中处理，不贡献候选）；原因与代价是 zvec 0.9.0
  要求 MultiQuery 至少两路，空串又不能直接作为全文查询。分数口径与 Dart 侧
  `fuseCandidates` 相同：每路按名次贡献 `1 / (常数 + 名次)`，常数默认 60，
  同一主键的两路贡献相加。
- 字符串字段写入时 `str_len` 按不含结尾 NUL 的字节数给，缓冲区末尾仍然留一个
  NUL：Dart 侧显式写入这个 0，不依赖分配器清零。给多了会把结尾的 NUL 当成正文
  的一部分，给少了会截断最后一个多字节字符。
- `zb_collection_prune_sources` 用 C API 的文档迭代器读一遍 `source_key`，把不在
  保留集合里的文档按主键分批删除；迭代器持有快照，所以先读完再删，结果也不经过
  JSON。返回值与 `zb_collection_delete_docs` 同一口径：返回 0 表示清理流程走完，
  `out_deleted` 是确实删掉的条数，部分主键删不掉时仍返回 0，失败条数与首条原因由
  `out_error_messages` 带出；只有迭代或整批删除本身失败才返回非 0，原因用
  `zb_last_error` 取。
- 桥接层不持有知新的状态：目录、状态文件、重试、降级与业务规则都在
  `app/lib/data/vector/zvec_vector_index.dart` 里。
- 源码里的注释是中文，文件按 UTF-8 保存；`hook/build.dart` 会按平台给编译器加
  源文件编码参数（Windows 用 MSVC 的 `/utf-8`，其余平台用
  `-finput-charset=UTF-8`），否则 MSVC 按本地代码页读源文件时可能把中文注释
  的字节读成续行符。
