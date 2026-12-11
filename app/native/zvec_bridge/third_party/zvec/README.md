# zvec C API 头文件

本目录只有一份文件：`c_api.h`，取自 zvec v0.9.0 的发布包
（`https://github.com/alibaba/zvec/releases/tag/v0.9.0`，发布包内路径
`include/zvec/c_api.h`，只把行尾统一成仓库使用的 LF），用来给
`../../src/zvec_bridge.cc` 编译期提供 C API 的类型与常量。桥接层编译时不链接
zvec 的库，运行期按路径加载（`zb_load`），所以升级 zvec 只需要换发布包里的
动态库；头文件的差异由 `zb_load` 里的 `zvec_check_version(0, 9, 0)` 与符号解析
兜住。

zvec 以 Apache License 2.0 发布，许可原文见 [LICENSE](LICENSE)。升级时同步更新
这份头文件与 `app/tool/zvec_sdk.json` 里的版本号和 SHA-256，并跑一遍
`app/test/data/zvec_bridge_smoke_test.dart` 与
`app/test/data/vector_index_contract_test.dart`。
