# 结构版本样本

这里存放每个已发布结构版本的样本库与一份 `.zhixin.zip`，供跨版本升级与兼容用例使用（《表结构冻结前统一修改清单》第 7 节第 7 条）。

| 文件 | 结构版本 | 来源 |
|---|---|---|
| `zhixin_35.db`、`zhixin_35.zhixin.zip` | 35 | 0.5.0 正式版 |
| `zhixin_42.db`、`zhixin_42.zhixin.zip` | 42 | 1.0.0 冻结前的开发版结构 |
| `zhixin_43.db`、`zhixin_43.zhixin.zip` | 43 | 当前结构 |

- `schema_35.sql`、`schema_42.sql` 是两个旧版本的建表与索引语句，分别取自 `v0.5.0` 标签与 42 结构切换提交（`f4321b4f`）的 `docs/01` 第 4、6 章；0.5.0 打开库时临时生成的采集暂存表与触发器没有录进样本。
- 43 的样本由 drift 的 `AppDatabase` 直接建库，不另抄建表语句；改表结构之后用下面的脚本重新生成，`schema_doc_test` 之外多一处“样本与结构一致”的核对。
- 两份旧样本的清单字段按各自年代的导出格式写：35 是 0.5.0 版本库备份的 `kind`、`image_count`、`images`；42 是单包的 `asset_count`、`assets`；43 起另有 `format_version`。

生成与核对（在 `app/` 下执行）：

```bash
dart run tool/build_schema_samples.dart           # 重新生成
dart run tool/build_schema_samples.dart --check   # 核对仓库里的样本
```

用例在 `test/data/db/schema_samples_test.dart`（样本与脚本一致、35 与 42 升到 43 后的表、索引、外键与关键数据、43 样本与 drift 结构一致且能通过恢复预检）与 `test/data/db/schema_compat_test.dart`（旧读取器读新版行、旧模型读改写后新列与新 JSON 键仍在）。

样本全部是合成数据，不含真实学习记录、个人信息与 API key；导出时间、行序与压缩包条目的修改时间是固定值，重复生成得到同样的逻辑内容（SQLite 文件头里的库版本号随平台版本变化，核对按表与行逐项比较，不比较文件字节）。不要手改这些文件，改生成脚本后重新生成。
