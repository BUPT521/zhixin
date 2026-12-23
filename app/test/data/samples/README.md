# 当前结构样本

`zhixin_43.db` 与 `zhixin_43.zhixin.zip` 用于核对当前结构的表、索引、外键及备份恢复预检。脚本通过 Drift 的 `AppDatabase` 建库，并按当前清单格式生成数据包。样本只含合成数据。

当表结构或备份格式发生变化时，请在 `app/` 下重新生成样本，核对后随代码一起提交。

```bash
dart run tool/build_schema_samples.dart
dart run tool/build_schema_samples.dart --check
```

不同平台的 SQLite 版本与页布局可能不同，所以 `test/data/db/schema_samples_test.dart` 和检查命令逐项比对结构、行、清单与附件，允许数据库文件的字节布局有差异。
