# ADR-0114 zvec 保持上游 SDK，不做裁剪构建

## 状态

已采纳

## 日期

2026-12-14

## 背景

0.5.0 的安装包 75,243,150 字节（71.76 MiB），其中 `lib/arm64-v8a/libzvec_c_api.so` 35,071,936 字节，占整包 46.6%，是单一最大的体积项（[发版说明-0.5.0](../发版说明-0.5.0.md) 第 5 节）。这个库由上游 v0.9.0 的发布包提供，`tool/fetch_zvec.dart` 按 `tool/zvec_sdk.json` 的版本与 SHA-256 下载，`stageZvecNativeLibraries` 只负责放进 `jniLibs`（[ADR-0112](0112-zvec接入改用自建C++桥接层.md)）。安装包体积要下降，zvec 是绕不开的一块，因此需要判断是否自己构建一个更小的版本。

判断依据来自这一轮的重建：取 zvec v0.9.0 源码与全部子模块，按上游 Android CI 的参数（NDK 工具链、`arm64-v8a`、API 30、Release、`ANDROID_STL=c++_static`、三个 `BUILD_ZVEC_*_SHARED` 关）在本机交叉编译出 `libzvec_c_api.so`，再用链接地图把最终产物里的每个输入段归到具体组件。参与归属的有效载荷合计 31,003,609 字节（`.text`、`.rodata`、`.data`、`.bss`、`.gcc_except_table`），组件分布如下。

| 组件 | 字节 | 占有效载荷 |
|---|---:|---:|
| Apache Arrow（core、compute、parquet、acero 与捆绑依赖） | 13,659,829 | 44.1% |
| zvec db 层（存储、collection、SQL 引擎，含内置 jieba 词典与 HMM 模型 2,625,700 字节） | 6,277,666 | 20.2% |
| RocksDB | 3,914,820 | 12.6% |
| 十个索引族合计（其中只有 flat 的 414,067 字节在用） | 2,849,022 | 9.2% |
| zvec core 其余（框架、度量、量化器） | 1,312,432 | 4.2% |
| 其余（turbo、ailego、c_api 绑定层、antlr4、snowball、glog 与链接器生成数据等） | 2,989,840 | 9.7% |

同一份源码换编译与链接选项后为 34,622,384 字节（`-Oz`、`--icf=safe`、`--pack-dyn-relocs=relr`），比上游的 35,071,936 字节小 449,552 字节，即 1.3%。上游本身已经做了这几件事：第三方依赖按 `-Os` 编译、`--gc-sections`、只导出 C API 的版本脚本、Release 构建后 strip，以及一个削减计算内核的 Arrow 补丁。

## 决定

1. 继续使用上游 Release 包里的 `libzvec_c_api.so`，版本与 SHA-256 仍由 `app/tool/zvec_sdk.json` 锁定，下载与打包流程保持不变。
2. 不裁剪索引族、不修改编译与链接选项、不维护分叉的 zvec 构建；安装包体积从这个方向能拿到的余量放弃。
3. 上游若发布官方的精简包，或者按 `RABITQ_SUPPORTED`、`DISKANN_SUPPORTED` 的既有写法增加索引族开关，再重新评估这一条。

## 代价与边界

选定的做法放弃约 2.4 MB 的索引族体积与 1.3% 的编译选项收益，安装包维持在 71.76 MiB。这个量级与全局压缩存放的收益（全部未压缩条目改 deflate 后约 33.3 MB）不在一个数量级，按后者推进更划算。

结论以 zvec 0.9.0、NDK 28 与 `arm64-v8a` 单 ABI 的实测为界。换大版本、上游改变打包方式（例如默认改为拆分共享库），或者安装包的其余部分明显缩小之后，这 2.4 MB 的占比会上升，需要重新测量。

自建构建在 Windows 主机上还要额外维护三处补丁：lz4 的 `make` 构建步骤换成 CMake、给第三方项目补 CMake 4 的策略下限、snowball 的代码生成器改用宿主 clang 编译。这三处上游 CI 跑在 Linux 上不会遇到，分叉升级时必然重来。

## 替代方案

**只保留 flat，去掉其余九个索引族。** 链接地图显示十个索引族合计 2,849,022 字节，去掉不用的九个最多省 2,434,955 字节（7%）。改动落在 `src/core/CMakeLists.txt` 的源文件过滤、`src/core/interface/indexes/` 下的实现与 `src/core/interface/index_factory.cc` 的构造分支三处，属于源码分叉，随上游升级失效，没有采纳。

**只改编译与链接选项。** 实测比上游小 1.3%，与维护成本不成比例，没有采纳。

**内置词典移出 `.so`。** `.rodata` 里的 jieba 词典与 HMM 模型合计 2,625,700 字节，本身已是 LZ4 压缩，改成 assets 之后再 deflate 的净收益很小，还要在运行时改用 `ZVEC_JIEBA_DICT_DIR` 加载，没有采纳。

**换掉 Arrow 或 RocksDB。** Arrow 承担列式落盘（Parquet）、查询计划（acero）与过滤计算（compute），合计 13.7 MB；RocksDB 是 KV 底座 3.9 MB。两者都在存储与查询路径的必经之处，去掉等于重写存储层，没有采纳。

## 影响

- 文档：[zvec 优化审查与方案](../archive/2026/zvec优化审查与方案.md) 第 13 节记这一轮的重建方法、组件归属与结论；[ADR-0112](0112-zvec接入改用自建C++桥接层.md) 的代价一节记有 0.8.0 的 33,081,008 字节，与本条的 35,071,936 字节衔接。
- 代码与流程：`app/tool/zvec_sdk.json`、`app/tool/fetch_zvec.dart` 与 `app/android/app/build.gradle.kts` 的 `stageZvecNativeLibraries` 都不变，发版说明第 5 节的大小与哈希不变。
- 后续：安装包继续变小的方向以压缩存放与前端资源为主，zvec 一侧在换版本时按代价与边界一节的条件复测一次。
