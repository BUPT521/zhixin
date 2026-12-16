# 逐场景重复采样

`perf.mjs` 每次采样会带着上一个场景留下的页面与动画状态，跨场景比较时会有残留影响；页面打开类场景第一次推入还会额外承担一次性的管线准备。这个脚本让每个样本都从一次应用重启开始，固定等待预热结束再采，结果按 `results/<日期>/<目录名>/<场景>-<序号>.json` 保存，同一场景采多次之后取中位数。

## 前置

- 手机已用 USB 连接并授权调试，且处于解锁、亮屏状态；锁屏时应用不产生帧，采到的结果为空。
- 已用 `flutter build apk --profile`（或 `flutter run --profile`）装好要测的包。脚本自己用 `adb shell am start` 重启应用，不依赖 flutter run 的连接。
- 从仓库根目录执行；需要 Node 22 以上、Python 3 与 adb 在 PATH 里。

## 用法

```powershell
# 每个场景采样 3 次：push 与 pop 的路由过渡、长按菜单
pwsh app/tool/perf/sample-repeat.ps1 -Tag before -Scenarios pushonly,poponly,longpress -Repeat 3

# 页面打开类场景各采样 1 次
pwsh app/tool/perf/sample-repeat.ps1 -Tag after -Scenarios login,persona,study -Repeat 1
```

参数：`-Tag` 是结果目录名（例如 `before`、`after`），`-Scenarios` 是 `perf.mjs` 里的场景名，`-Repeat` 是每个场景采几次，`-Date` 默认当天，`-Serial` 指定设备序列号，省略时取 `ADB_SERIAL` 环境变量；都没有设置时使用 adb 的默认设备，本机只接一台设备即可。`perf.mjs` 同样读取 `ADB_SERIAL`（兼容 `ANDROID_SERIAL`），没有设置时不传 `-s`，也不再硬编码某台设备的序列号。

## 采样过程

每个样本先 `am force-stop`，再 `am start` 拉起应用，从 logcat 里读本次进程的 VM service 地址并按它建立 adb 端口转发，等 6 秒（空闲预热已经走完、页面停止动画）之后才开始记录。记录窗口与超预算口径同 `perf.mjs`：120Hz 设备按 8.33ms 一帧算超预算。

## 结果对比

同一目录里带序号的结果要先取中位数再比较：

```bash
node app/tool/perf/medians.mjs app/tool/perf/results/2026-12-08/baseline-ab app/tool/perf/results/2026-12-08/after-ab
```

中位数只用来压掉单次的抖动，原始样本仍保留在结果目录里。

