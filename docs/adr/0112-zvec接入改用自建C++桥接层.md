# ADR-0112 zvec 接入改用自建 C++ 桥接层并升级到 0.9.0

## 状态

已采纳。2026-12-11 决定并实施：删除 pub.dev 上的 `zvec` Dart 包，改用仓库内 `app/native/zvec_bridge` 的 C++ 桥接层直接调用 zvec 0.9.0 的 C API；客户端三条检查（`dart format`、`flutter analyze`、全量 `flutter test`）与 Android 的 debug、release 包构建已在开发机通过，CI 的 Linux 与 NDK 安装步骤已同步，iOS 打包与真机复测待补。2026-12-12 按 [zvec 优化审查与方案](../archive/2026/zvec优化审查与方案.md) 的四个批次补上了并发锁、写入长度约定、Schema 校验、单路全文查询、窗口批量写入、逐条写入错误、集合选项与 FTS 过滤器的实现。2026-12-14 在 PLK110 上补完 0.9.0 的真机复测：二十万条 1024 维、生产集合选项下查询 p50 38.1 毫秒、索引 821.8 MB、进程峰值 1196 MB，内积度量与四查询线程都没有收益，度量与线程数保持原值，数字见[向量检索基准](../archive/2026/向量检索基准.md#12-090-与集合选项下的真机复测2026-12-14)。iOS 打包按同日决定暂不做，恢复 iOS 交付时再补。

## 日期

2026-12-11

## 背景

语义索引按 [ADR-0022](0022-语义索引改用zvec.md) 与 [ADR-0024](0024-关键词检索并入zvec.md) 使用 zvec，`app/pubspec.yaml` 把 `zvec` Dart 包固定为 `0.8.0`。pub.dev 上这个包的最新版本仍是 0.8.0（2026-11-04 发布），而上游在 2026-12-07 发布了 0.9.0：过滤与向量查询更快、全文检索修正了空白造成的误命中、索引构建与数据的常驻内存下降，C API 还补上了分组查询与更多查询参数。0.8.1 与 0.9.0 的多项修复（Optimize 破坏旋转量化索引、读并发、集合锁释放、PQ 分数）都属于“索引正确性”一类，继续停在 0.8.0 等于把这些已知缺陷留在应用里。

同时，Dart 包暴露的能力比 C API 少：没有封装文档迭代器与集合统计以外的元数据，`MultiQuery` 要求至少两路子查询，单路全文查询也没有对应入口。`pruneSources` 因此只能把来源键拼成很长的 `not in (...)`，按一万个键分块（[向量检索基准](../archive/2026/向量检索基准.md)第 9 节），而 C API 已经具备迭代器。升级路径被包的发版节奏卡住，这是这次改造的直接原因。

## 决定

1. 删除 `zvec` Dart 包依赖。新增 `app/native/zvec_bridge`：C++17 实现，对外只暴露一组 C ABI（`include/zvec_bridge.h`），内部负责加载 zvec 动态库、翻译字段与文档结构体、把查询结果整理成 JSON；Dart 侧的 `app/lib/data/vector/zvec_bridge.dart` 只做 FFI 调用与 JSON 解码。`ZvecVectorIndex` 的公开接口、状态文件、两个 collection 的划分、写入顺序、退避重试与损坏重建都不变，索引数据可以从业务库重建，因此不做迁移。
2. 桥接层由 Flutter 的原生资产钩子 `app/hook/build.dart` 编译成代码资产，Dart 用 `@Native(assetId: 'package:zhixin/data/vector/zvec_bridge.dart')` 找到它；构建机需要 C++ 工具链（Windows 是 MSVC，Linux 是 clang 或 gcc，Android 是 NDK 的 clang）。源码按 UTF-8 保存，钩子按平台给编译器加 `/utf-8` 或 `-finput-charset=UTF-8`，避免 MSVC 按本地代码页读源文件时把中文注释的字节读成续行符。
3. zvec 的原生库不进仓库、链接期不参与编译：`app/tool/fetch_zvec.dart` 按 `app/tool/zvec_sdk.json` 的版本与 SHA-256 下载发布包并解压，`zb_load` 在运行期解析全部用到的 C API 符号；版本低于 0.9.0 或缺符号时直接失败，并把函数指针表清空，不留半可用的状态。0.9.0 的 `zvec_c_api.dll` 与 `libzvec_c_api.so` 只依赖系统库，测试与 APK 都只需要这一个文件，同目录的 `zvec.dll` 等不必随包。C API 头文件逐字取自 v0.9.0 发布包，放在 `third_party/zvec/c_api.h`，附 Apache-2.0 许可原文。
4. Android 打包新增两个 Gradle 任务：`fetchZvecSdk` 调用同一个脚本下载 `android-arm64` 的 SDK，`stageZvecNativeLibraries` 把 `libzvec_c_api.so` 放进 `jniLibs/arm64-v8a/`；CI 缓存 `~/.cache/zvec-sdk`，并在打包任务里安装 Flutter 默认版本的 NDK（28.2.13676358）。
5. zvec 升级到 0.9.0。0.9.0 的关系表达式上限、查询参数默认值与 0.8.0 不同，但桥接层只使用“建表、按来源写入、按过滤条件删除、向量检索、单路全文检索、按主键取回、统计与收尾整理”这几条路径，行为对应用层不变。`pruneSources` 不再把来源键拼成 `not in (...)`：桥接层新增 `zb_collection_prune_sources`，用文档迭代器读一遍快照里的来源键、按主键分批删除，开销只与索引条数有关，不再受关系表达式的列表长度限制。全文检索在 2026-12-12 由“同一份子查询发两次做名次融合”改为单路查询：查询只挂全文载荷、不设向量，一次倒排扫描按 BM25 给出前若干条（[zvec 优化审查与方案](../archive/2026/zvec优化审查与方案.md) 的 ZV-06）。
6. 许可页按 zvec v0.9.0 的 NOTICE 重写（Apache-2.0、Unicode License V3、pyglass 与 cppjieba 的 MIT），不再依赖 Dart 包自动收集。

## 代价与边界

- 桥接层与 C API 的接口由自己维护：zvec 0.9.x 的签名或枚举变化时要同步改 `c_api.h`、`zvec_bridge.cc` 与 Dart 绑定，升级流程比改一个版本号重；`zb_load` 的符号清单与 `zvec_check_version(0, 9, 0)` 是防止半可用状态的两道闸。
- 构建链路多了一步 C++ 编译，`flutter test` 与 `flutter build` 都依赖本机 C++ 工具链；Windows 只有 MSVC 且安装不完整时，测试会在构建钩子阶段失败而不是在被跳过的用例里报错。CI 的 Ubuntu 任务与 Android 打包任务相应增加了编译器与 NDK 的依赖。
- 清理走文档迭代器时每次会封存一个写入段，并读一遍全部来源键（2 万条约 0.2 秒，条数线性增长）；它在全量刷新收尾时执行，增量刷新不调用，所以不在热路径上。同一份 2 万条数据上对比：旧的 `not_in` 表达式只扫描 0.16 秒、删 1000 条 0.14 秒，迭代器是 0.18 秒与 0.06 秒——只扫描时略慢，真删时更快，换来的是不再受表达式长度限制。结果不经过 JSON，主键与来源键都在桥接层内部比较与删除。
- 查询结果经 JSON 从原生层取回：单次检索最多几百条命中，解析成本可以忽略；以后要是有大批量结果返回，再换成二进制或分块接口。
- iOS 打包还没接：`fetch_zvec.dart` 已支持 `ios` 目标，但把 XCFramework 放进 Runner 的 podspec 与签名流程未做；项目当前只出 Android 包，iOS 侧在此之前继续没有语义索引。2026-12-14 决定这一步暂不做，恢复 iOS 交付时按同一份桥接层补上。
- 用 0.8.0 建的旧索引在 0.9.0 下能否直接打开没有实测：打不开时 `open` 按结构损坏改名重建；能打开时旧索引继续可用，但全文排序沿用 0.8.0 写入时的短语位置与文档长度统计，直到用户在设置页重建索引；这属于排序细节，不影响命中与来源核对。
- [向量检索基准](../archive/2026/向量检索基准.md) 里的数字是在 0.8.0 上测的。2026-12-14 在 PLK110 上用 0.9.0 按应用的集合选项复测：二十万条 1024 维、索引 821.8 MB、查询 p50 38.1 毫秒、进程峰值 1196 MB，与 0.8.0 的 42.7 毫秒同一量级，ADR-0022 决定第 3 条引用的耗时、磁盘与内存口径继续成立。同一次复测排除了两项改法：内积度量在同一批数据上 p50 40.8 毫秒、前 40 条命中与余弦一致，没有收益；查询线程从 1 提到 4，p50 升到 41.5 毫秒、p95 从 52.4 毫秒升到 92.3 毫秒，手机上调高线程只增加争用。度量保持余弦、查询线程保持 1、内存映射保持打开。
- 桥接层的 C++ 源码注释保留中文，靠构建钩子的编码参数保证可编译；如果换到只有 clang 的 Windows 工具链，`/utf-8` 参数需要按编译器调整。
- 2026-12-12 的实现给桥接层加了几条与引擎能力绑定的约定，升级 zvec 时要一起核对：文本 collection 的正文索引带 `lowercase` 与 `ascii_folding` 两个词元过滤器（过滤器名或默认值变化会改变命中），集合打开时打开内存映射并把写入缓冲定为 256 MiB（`enable_mmap`、`max_buffer_size` 只对之后打开或新建的 collection 生效，旧索引不会自动改变），写入与删除走 `zvec_collection_upsert_with_results` 与 `zvec_collection_delete_with_results` 的逐条状态（0.9.0 之前没有这两个符号时会退回只报条数的接口）。

## 替代方案

- 继续用 `zvec` Dart 包，等它发 0.9.0：包的发版节奏不可控，且迭代器与单路全文仍拿不到，`pruneSources` 的 `not_in` 拼接要继续留着。没有采纳。
- 只在 Dart 里手写 `dart:ffi` 绑定直连 C API，不写 C++ 桥接层：能力等价，但每个调用点都要在 Dart 里自己管结构体、数组、所有权与错误文本，契约测试与索引实现会变得难读；把整理结果与错误映射放进 C++ 之后，Dart 侧只剩 JSON 解码。没有采纳。
- 静态链接 zvec 的 C++ SDK（`zvec/db/*.h`）：C++ ABI 与预编译产物的 STL、编译器版本强绑定，MSVC 与各版本 NDK 之间不保证兼容。没有采纳。
- 把 `libzvec_c_api.so` 与 `zvec_c_api.dll` 直接放进仓库：仓库体积增加三十多 MB，每次升级都要提交二进制，且与“构建时下载并校验”的现有做法不一致。没有采纳。
- 用 sqlite-vec 或自建 HNSW 替换 zvec：前者的精确检索慢一个数量级，后者要自己维护索引与全文这两套实现，与 [ADR-0022](0022-语义索引改用zvec.md) 和 [向量检索基准](../archive/2026/向量检索基准.md) 的结论相反。没有采纳。

## 影响

- 代码：`app/native/zvec_bridge/`（桥接层、C API 头文件与许可）、`app/hook/build.dart`（原生资产钩子）、`app/lib/data/vector/zvec_bridge.dart`（FFI 绑定）、`app/lib/data/vector/zvec_vector_index.dart`（改用桥接层）、`app/lib/platform/zvec_license.dart`（0.9.0 的许可正文）、`app/tool/fetch_zvec.dart` 与 `app/tool/zvec_sdk.json`（下载、校验与版本）、`app/android/app/build.gradle.kts`（下载与 jniLibs 任务，以及 NDK 依赖）、`app/pubspec.yaml`（删除 `zvec` 包，加入 `ffi` 与构建钩子依赖）、`app/test/data/zvec_bridge_smoke_test.dart`（桥接层冒烟用例）。
- 文档：[ADR-0022](0022-语义索引改用zvec.md) 的状态与版本口径、[语义索引接入 zvec 方案](../archive/2026/语义索引接入zvec方案.md) 的运行与构建两节、[向量检索基准](../archive/2026/向量检索基准.md) 的版本说明、[app/README](../../app/README.md) 的运行与检查两节、[CONTRIBUTING](../../CONTRIBUTING.md) 第 7 节的 CI 说明。
- 流程：`.github/workflows/app-verify.yml` 的测试任务改用 `tool/fetch_zvec.dart` 下载并设置 `ZVEC_LIBRARY_PATH`；`.github/workflows/ci.yml` 与 `release.yml` 的打包任务缓存 `~/.cache/zvec-sdk` 并安装 NDK。升级 zvec 的操作只有三处：`tool/zvec_sdk.json` 的版本与 SHA-256、`third_party/zvec/c_api.h`、`.github/workflows/ci.yml` 里的 NDK 版本（只在 Flutter 默认值变化时改）。
