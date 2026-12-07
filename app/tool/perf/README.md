# 界面性能采样

在真机上按场景采 Flutter 的帧数据，用来回答“这次改动之后还有哪里掉帧”。采样读 VM service 的 timeline：UI 线程取 `Frame` 区间，光栅取 raster 线程的 `GPURasterizer::Draw` 区间，按 120Hz 的 8.33ms 预算统计。只用于 profile 构建，debug 的数字没有参考价值。

## 前置

- 手机用 USB 连上并打开 USB 调试，`adb devices` 能看到序列号。
- `flutter run --profile -d <序列号>` 启动应用，从输出里取 `A Dart VM Service on ...` 的地址。
- 本机有 Node 22 以上与 Python 3；脚本从仓库根目录运行，临时文件写在 `.tmp/`。

## 采样

```bash
# 用当前启动的 VM service 地址；也可以用环境变量覆盖
export VM='http://127.0.0.1:53028/wglgisP-WQs=/'
node app/tool/perf/perf.mjs tabs 8
```

场景名见 `perf.mjs` 里的 `scenarios`：`tabs`、`home`、`records`、`discussion`、`materials`、`materialdetail`、`plan`、`settings`、`memory`、`segment`、`pushdetail`、`pushonly`、`poponly`、`longpress`、`menuopen`、`filter`、`login`、`dataversion`、`about`、`persona`、`plugins`、`feedback`、`embedding`、`devmode`、`legal`、`study`。每个场景自带导航准备，按控件文字定位，不依赖固定坐标；第二个参数是采样窗口的秒数。

输出是一段 JSON（帧数、UI 与光栅的 p50/p95/p99/max、超预算帧数、掉帧率、热点事件），同时把原始 timeline 写到 `.tmp/timeline-<场景>.json`。已经采过的结果可以用 `report` 重新统计：

```bash
node app/tool/perf/perf.mjs report .tmp/timeline-pushdetail.json
```

`summarize.mjs` 把 `.tmp/res-*.json` 汇总成一张表。

## 测试数据

`seed/zhixin-seed.db` 是 2026-12-07 采样用的数据副本，直接推到设备上即可复现：18 条讨论（90 条消息）、12 份材料（109 页，其中一份 64 页）、28 个事项、24 条记忆、4 个目标。

```bash
adb shell am force-stop com.zhixin.app
adb push app/tool/perf/seed/zhixin-seed.db /data/local/tmp/zhixin-seed.db
adb shell run-as com.zhixin.app cp /data/local/tmp/zhixin-seed.db files/spaces/local/zhixin.db
adb shell run-as com.zhixin.app rm -f files/spaces/local/zhixin.db-wal files/spaces/local/zhixin.db-shm
```

推完重新 `flutter run --profile` 启动即可。`seed.py` 是生成这份数据时用的脚本，对着一份刚建库的空库跑一次即可复现同样的行数与分布；库里已有数据时不要重复执行，主键会冲突。

## 口径

- 只认 profile 构建，120Hz 屏幕按 8.33ms 一帧算超预算；60Hz 设备按 16.67ms 换算。
- 采样窗口里包含 adb 注入手势的间隔，`fps` 会被等待时间拉低，判断卡顿看 p95/p99 与超预算帧数，不看 fps。
- 页面打开类场景只采“推入 + 首屏”，不按返回，避免在底栏根页按返回把应用退到后台。
