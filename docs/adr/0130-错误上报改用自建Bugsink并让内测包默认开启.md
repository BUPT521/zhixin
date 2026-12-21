# ADR-0130 错误上报改用自建 Bugsink 并让内测包默认开启

## 状态

已取代（服务端由 [ADR-0136](0136-错误上报改用自建GlitchTip.md) 改为 GlitchTip；事件脱敏范围、原生崩溃边界、默认开关与告警收件人继续沿用）。

## 日期

2026-12-17

## 背景

[ADR-0005](0005-崩溃与诊断上报改用自建sentry.md)与[ADR-0006](0006-诊断报告的采集范围.md)定下自建 Sentry 与脱敏后的采集范围，客户端已经接入 `sentry_flutter`，但仓库里一直没有实例地址、部署脚本与 `SENTRY_DSN`，发版任务无法取得 DSN 时静默跳过初始化。真机走查发现的错误只写在本机 `diagnostics.json`，用户不提交反馈时，维护者无法取得远端事件。

第一套服务器是 2 vCPU、1682 MB 内存、2 GB swap、40 GB 磁盘的阿里云 ECS，Docker 已停用，Docker Hub 不可达。官方 Sentry 自建文档要求 4 核、16 GB 内存、16 GB swap 与 20 GB 可用磁盘，这台机器的配置低于这一要求。Bugsink 2.7.3 是单个 Django 应用，使用 SQLite 与 Snappea 后台进程，兼容 Sentry SDK 的错误上报协议，内存占用在一百兆量级，支持按新问题、回归与解除静默发送邮件。团队需要的是客户端错误归类与告警，不需要性能追踪、会话回放或指标，Bugsink 的能力边界与这个需求一致。

## 决定

1. 在 `https://zhixin.chensiyuan.work/errors/` 部署 Bugsink，复用现有 nginx 与证书，只代理到 `127.0.0.1:8000`；数据放在 `/opt/bugsink/data`，由 `bugsink-web` 与 `bugsink-worker` 两个 systemd 单元运行。服务器不新增容器与数据库实例。
2. 客户端继续使用 `SENTRY_DSN` 构建参数，值指向 Bugsink 项目的 DSN；DSN 写入仓库 Secret，发版任务缺少它时直接失败，不再生成一个无法上报的安装包。
3. 发版任务增加 `crash_reporting_default` 选项。内测包选 `true`，新安装同意须知后默认开启崩溃报告；公开包按当时的隐私口径选择，用户始终可以在设置里关闭。客户端以 `CRASH_REPORTING_DEFAULT` 编译参数决定新安装的默认值，已有开关文件优先。隐私政策的采集口径有实质变化，`kTermsVersion` 从 1 提升到 2，已经同意旧版的设备在下次启动时重新确认。
4. 应用主动记录的失败默认上报，包括匿名活跃上报、更新检查、旧布局清理与提示词加载；未捕获的 Flutter 与 Platform 异常由 Sentry 的全局集成上报，本机记录继续保留，避免同一异常重复上报。采集范围仍按 ADR-0006：错误类型、程序定义的分类、SQLite 数字错误码、代码位置与版本，正文、SQL、参数、路径、附件、截图与面包屑不进入事件。nginx 把 `/errors/` 的 `X-Real-IP` 与 `X-Forwarded-For` 固定为 `127.0.0.1`，Bugsink 事件里的 `remote_addr` 不保存用户真实地址。
5. 新问题、回归与解除静默的邮件发到 `2026211669@bupt.cn`，SMTP 复用服务器的阿里云企业邮箱配置；不接入第三方分析平台，不开启 Bugsink 的 phone-home。

## 代价与边界

- Bugsink 使用单个 SQLite 数据库，没有高可用与多副本；数据库损坏或磁盘写满时事件会丢，需要按运维手册备份 `/opt/bugsink/data`。
- Bugsink 不是官方 Sentry，兼容的是 Sentry SDK 的错误上报协议；SDK 升级后新增的信封条目可能被忽略，升级前要在测试项目里核对一次事件与告警。
- 服务器只有 1682 MB 内存，Bugsink 只配两个 Web worker 与两个后台线程；事件量增大时要先看内存与磁盘，再决定是否扩容或限流。
- 邮件告警依赖阿里云企业邮箱与单个收件地址，SMTP 口令轮换或邮箱退信时告警会中断；需要第二个收件人时在 Bugsink 里增加用户或项目成员。
- DSN 会随安装包公开，任何人都能向项目投递事件；Bugsink 的默认限额按每五分钟一千条生效，异常流量增大时按项目限额或 nginx 限流处理。
- Java、ANR 与 NDK 崩溃仍不进入远端事件，原因是原生 SDK 的入口绕过 Dart 的 `beforeSend`，现有脱敏规则覆盖不到；这类问题继续依赖本机诊断文件。
- 内测包默认开启意味着同意须知后即开始上报，隐私政策、应用内说明与 ADR-0006 的默认值表述要同时改；公开包改回默认关闭时只改发版选项与隐私文案，不改客户端代码。

## 替代方案

- 官方 Sentry：能力完整，但最低资源要求是这台机器的十倍左右，Docker Hub 又不通，没有采纳。
- GlitchTip：同样兼容 Sentry SDK，文档建议 512 MB，但需要 Web、Worker、PostgreSQL 与 Redis 多个进程；这台机器已经在运行 API、PostgreSQL、OpenList 与 AstrBot，余量不足以再加一套多进程栈，没有采纳。
- 在现有 Go 服务里增加错误接收接口：不需要新进程，但要自己实现 Sentry 信封协议、问题归并、告警与查看页面，维护量大于部署 Bugsink，没有采纳。

## 影响

- 客户端：[启动与 DSN](../../app/lib/main.dart)、诊断开关默认值（`app/lib/platform/diagnostics_store.dart`）、[事件过滤](../../app/lib/data/diagnostics/crash_log.dart)、[设置页](../../app/lib/ui/features/settings_page.dart)
- 发版：[release.yml](../../.github/workflows/release.yml)、[应用工程说明](../../app/README.md#发布)
- 服务端：[运维手册](../../server/运维手册.md#419-自建错误上报bugsink)、[隐私政策](../../server/internal/server/privacy.md)
- 文档：[02 产品与交互](../02-产品与交互.md#311-外观设置与诊断)、[隐私政策草稿](../用户须知与隐私政策草稿.md)
