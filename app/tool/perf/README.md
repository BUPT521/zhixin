# 界面性能采样

在真机上按场景采 Flutter 的帧数据，用来回答“这次改动之后还有哪里掉帧”。采样读 VM service 的 timeline：UI 线程取 `Frame` 区间，光栅取 raster 线程的 `GPURasterizer::Draw` 区间，按 120Hz 的 8.33ms 预算统计。只用于 profile 构建，debug 的数字没有参考价值。

## 前置

- 手机用 USB 连上并打开 USB 调试，`adb devices` 能看到序列号；手机保持解锁亮屏，锁屏时应用不产生帧，采到的结果为空。多台设备时设置 `ADB_SERIAL`（`perf.mjs` 与 `sample-repeat.ps1` 都读取它，`ANDROID_SERIAL` 也兼容）；没有设置时使用 adb 默认设备，脚本不再硬编码序列号。
- 手机里已经装好要测的 profile 包（`flutter run --profile` 或 `flutter build apk --profile` 之后安装）；profile 进程启动时会在 logcat 里打印 VM service 地址，脚本据此建立端口转发，不要求 flutter run 一直连着。
- 本机有 Node 22 以上与 Python 3；脚本从仓库根目录运行，临时文件写在 `.tmp/`，目录不存在时会自动创建。
- 开发者模式与语义索引相关场景（`devmode`、`embedding`）需要先在“关于”页连点版本号七次解锁开发者模式；没有解锁时这两项会在设置页找不到入口。

## 采样

```bash
# 用当前启动的 VM service 地址；也可以用环境变量覆盖
export VM='http://127.0.0.1:53028/wglgisP-WQs=/'
export ADB_SERIAL='<设备序列号>'   # 只接一台设备时可省略
node app/tool/perf/perf.mjs tabs 8
```

场景名见 `perf.mjs` 里的 `scenarios`：`tabs`、`home`、`records`、`discussion`、`materials`、`materialdetail`、`plan`、`settings`、`memory`、`segment`、`pushdetail`、`pushonly`、`poponly`、`longpress`、`menuopen`、`filter`、`login`、`about`、`persona`、`feedback`、`embedding`、`devmode`、`legal`、`study`。每个场景自带导航准备，按控件文字定位，不依赖固定坐标；第二个参数是采样窗口的秒数。

输出是一段 JSON（帧数、UI 与光栅的 p50/p95/p99/max、超预算帧数、掉帧率、热点事件），同时把原始 timeline 写到 `.tmp/timeline-<场景>.json`。已经采过的结果可以用 `report` 重新统计：

```bash
node app/tool/perf/perf.mjs report .tmp/timeline-pushdetail.json
```

`summarize.mjs` 把 `.tmp/res-*.json` 汇总成一张表。

## 重复采样

一次采样会带着上一个场景留下的页面与动画状态，页面打开类场景的第一次推入还要额外承担一次性的管线准备；只采一次时，这些残留很容易盖过改动本身。`sample-repeat.ps1` 让每个样本都从一次应用重启开始，固定等待预热结束再采：

```powershell
pwsh app/tool/perf/sample-repeat.ps1 -Tag before -Scenarios pushonly,poponly,longpress -Repeat 3
pwsh app/tool/perf/sample-repeat.ps1 -Tag after -Scenarios pushonly,poponly,longpress -Repeat 3
```

每个样本从 logcat 里读本次进程的 VM service 地址，结果写到 `results/<日期>/<Tag>/<场景>-<序号>.json`。同一目录里带序号的结果取中位数再比较：

```bash
node app/tool/perf/medians.mjs app/tool/perf/results/2026-12-08/baseline-ab app/tool/perf/results/2026-12-08/after-ab
```

步骤、参数与前置条件见同目录的 `sample-repeat.md`。

## 对比

`compare.mjs` 直接比较两份单次结果，表格里写改动后的值与差值。场景帧数相差较大时，看光栅 P95 与超预算帧的绝对数，不要看掉帧率：短过渡的总帧数本来就少，同样两帧超预算在 18 帧和 23 帧里的比例不一样。

## 测试数据

`seed/zhixin-seed.db` 是 schema 37 的采样数据副本，直接推到设备上即可复现：4 个目标、12 份材料（109 页，其中一份 64 页）、18 条讨论与 90 条消息、18 道题与 18 条作答、28 个学习事项、24 条记忆。

```bash
adb shell am force-stop com.zhixin.app
adb push app/tool/perf/seed/zhixin-seed.db /data/local/tmp/zhixin-seed.db
adb shell run-as com.zhixin.app cp /data/local/tmp/zhixin-seed.db files/spaces/local/zhixin.db
adb shell run-as com.zhixin.app rm -f files/spaces/local/zhixin.db-wal files/spaces/local/zhixin.db-shm
```

推完重新启动应用即可。`seed.py` 是生成这份数据时用的脚本：把一份 schema 37 空库（应用首次启动后复制出的库，业务表没有数据）写到本机文件，执行 `python app/tool/perf/seed.py <库文件路径>`，默认库文件是 `zx-local.db`。脚本只接受空的 schema 37 库，库里已有业务数据时会直接退出，避免主键冲突；它会写入 `app_meta.schema_version = 37` 与 `sync_protocol_version = 2`。

## 结果目录

`results/<日期>/` 下按采样批次分目录，看数据之前先确认它来自哪一份、哪种口径：

| 目录 | 采样提交 | 口径 |
|---|---|---|
| `before/` | `bb049a1` | 第四轮单次全量，22 个场景各一次，见 `docs/动画流畅性优化方案.md` 第 11 节 |
| `after/` | `63b40b0` | 第五轮单次全量，场景与顺序同上；其中长按菜单采自带后来回退的快照实现，菜单相关场景实测无差异 |
| `baseline-ab/` | `bb049a1` | 第五轮对照基线，每个样本重启应用，关键场景 3 次、页面打开场景 1 次 |
| `after-ab/` | `63b40b0` | 第五轮对照，场景与次数同上 |

上表是 2026-12-08 的采样记录，当时的界面仍是 0.x；1.0.0 的底栏、页面与场景名已经变化（例如 `dataversion` 与 `plugins` 已移除，`filter` 改按“筛选学习记录”入口），这些结果只作历史对照，不直接与当前界面比较。单次全量与重复采样是两套口径：前者场景之间互相影响、样本少，适合看整体位置；后者每个样本独立，适合判断一次改动到底有没有用。

## 口径

- 只认 profile 构建，120Hz 屏幕按 8.33ms 一帧算超预算；60Hz 设备按 16.67ms 换算。
- 采样窗口里包含 adb 注入手势的间隔，`fps` 会被等待时间拉低，判断卡顿看 p95/p99 与超预算帧数，不看 fps。
- 页面打开类场景只采“推入 + 首屏”，不按返回，避免在底栏根页按返回把应用退到后台。
- 页面打开与路由过渡的总帧数随过渡时长变化，比较不同版本时以每次操作里超预算帧的绝对数为准。
