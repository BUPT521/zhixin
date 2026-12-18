# ADR-0136 错误上报改用自建 GlitchTip

## 状态

已采纳（2026-12-18 定，同日部署 7.0.1 并完成切换；取代 [ADR-0130](0130-错误上报改用自建Bugsink并让内测包默认开启.md) 的服务端选择）。

## 日期

2026-12-18

## 背景

[ADR-0130](0130-错误上报改用自建Bugsink并让内测包默认开启.md)在 2026-12-17 部署了 Bugsink 2.7.3，客户端继续使用 `sentry_flutter`。这套实例能接收错误事件并发送告警，但后台只能依靠 SQLite 与两个独立进程运行；同一天作出的判断是 GlitchTip 需要 Web、Worker、PostgreSQL 与 Redis 多个进程，服务器的内存不足以再加一套多进程服务。

GlitchTip 7.0 在 2026-11-09 把 Web、任务执行器与调度器合并进一个 Granian ASGI 进程，PostgreSQL 15 以上即可运行，Valkey 或 Redis 可选；截至 2026-12-18 的 7.0 系列最新版本是 7.0.1。服务器已有 PostgreSQL 17.12，可以在不增加第二套数据库实例的前提下单独建立一个 GlitchTip 数据库与账号。7.0 采用组织角色制，读取问题与事件需要只读令牌并具备相应角色与作用域；部署时实际调用实例的 OpenAPI 文档确认了字段、鉴权头与分页方式。

客户端只使用错误上报，不需要性能追踪、会话回放、日志、可用性监控或产品统计。GlitchTip 不接收 Sentry 的 session 条目，客户端须关闭自动会话跟踪，只保留错误事件、过滤规则与原有开关。管理后台需要在不把 GlitchTip 令牌交给浏览器的前提下查看问题、事件与堆栈。部署时 `errors.chensiyuan.work` 没有 DNS 解析记录，本次不能修改 DNS，因此沿用现有的 `/errors/` 路径前缀；切换前先用 `sentry_flutter` 10.8.0 与 Python `sentry-sdk` 3.0.2 向带 `/errors/1` 的 DSN 发送事件，两条事件都出现在项目 API 之后才切换 nginx。

## 决定

1. 错误上报改用自建 GlitchTip 7.0.1，以 `/opt/glitchtip` 下的独立 Python 虚拟环境、独立 PostgreSQL 数据库 `glitchtip` 与同名账号运行，由单个 systemd 单元 `glitchtip.service` 承载 Granian 进程；不启用 Valkey，任务队列与缓存使用 PostgreSQL，事件保留 180 天。对外入口沿用 `https://zhixin.chensiyuan.work/errors/`，GlitchTip 以 `BASE_PATH=/errors` 运行并监听 `127.0.0.1:8100`；nginx 保留 `/errors` 前缀反代到回环地址，把 `/errors/static/` 转到实例的 `/static/`，并把错误上报请求的 `X-Real-IP`、`X-Forwarded-For` 固定为 `127.0.0.1`，事件不保存用户真实 IP。部署时为 GlitchTip 单独建立了数据库与账号，并按官方文档把 PostgreSQL 的 `max_locks_per_transaction` 调为 512。
2. 客户端继续使用 `sentry_flutter` 与 `SENTRY_DSN` 构建参数，只把 DSN 改为 GlitchTip 项目 DSN，并关闭 `enableAutoSessionTracking`；`tracesSampleRate = 0`、`sendDefaultPii = false`、原生崩溃处理开关、`beforeSend` 过滤与崩溃报告默认值沿用现行口径。`SENTRY_DSN` 写入 GitHub Secret，发版任务缺少它时仍直接失败；最近一次公开发版早于 Bugsink Secret 创建，不存在带旧 DSN 的已发布安装包，不需要双写或双跑。
3. GlitchTip 只接收错误事件与发送告警，不承担留存、活跃或功能使用统计。项目“知新客户端（Flutter）”配置一条“客户端错误邮件告警”，时间窗为 1 分钟、阈值为 1 条事件，邮件接收人为组织成员 `2026211669@bupt.cn`，SMTP 复用现有阿里云企业邮箱配置；新问题与已解决问题再次出现都会命中，静默的问题在静默期间不发送。7.0.1 没有按解除静默的状态变化单独发送邮件的触发器，解除静默后下一条事件满足阈值时才告警；这一点须连同现行能力写入运维手册。不接入外部分析平台，不配置 phone-home 或向其他实例发送数据。
4. 管理后台通过 Go 服务只读代理读取 GlitchTip，只读 API 令牌保存在服务器环境变量中，仅服务端持有，不进仓库、日志或浏览器；错误页签第一版只查看问题、事件与堆栈，不执行解决或静默操作。具体取舍见 [ADR-0137](0137-管理后台只读查看错误上报.md)。
5. 验证新实例能接收事件、发出告警并由管理后台读取后，停用 `bugsink-web` 与 `bugsink-worker`，移除 nginx 中指向 Bugsink 的 `/errors/` 代理，保留 `/opt/bugsink` 数据、配置、单元文件与 nginx 备份以便回退；不迁移 Bugsink 的历史事件。新数据库纳入现有备份范围，备份、恢复与回退步骤写入运维手册。

## 代价与边界

- GlitchTip 7.0 虽然只有一个应用进程，仍需要 PostgreSQL、独立虚拟环境与静态前端资源；内存占用与事件量有关。2026-12-18 切换时主机可用内存约 694 MB，GlitchTip 的 MainPID 约 40 MB、Granian 工作进程 RSS 约 185 MB，systemd 的 `MemoryCurrent` 约 189 MB；后续事件量或并发增加时要重新核对，不能把官方最低要求当作容量承诺。
- GlitchTip 与 Bugsink 都只兼容 Sentry SDK 的部分协议。升级 `sentry_flutter` 或 GlitchTip 前要在测试项目核对事件、堆栈与告警；Flutter 原生崩溃仍受现有 `beforeSend` 边界限制。
- DSN 会随安装包公开，任何人都能向项目投递事件；需要依靠 GlitchTip 项目限额或 nginx 限流应对异常流量，服务器仍须关注磁盘与内存。
- 只读令牌仍可读取错误事件和服务端配置，轮换时须同时更新服务器环境并重启 Go API；令牌泄漏后的处置范围大于普通 DSN。
- 邮件告警依赖阿里云企业邮箱与单个收件地址，SMTP 口令轮换、邮箱退信或厂商策略变化都会使告警中断。
- GlitchTip 只按项目告警的时间窗与事件数判断是否发信，不能表达“仅在解除静默时发送”这样的状态变化；解除静默后的第一条事件仍会按普通问题归并，需要与旧实例的告警语义分开核对。
- 不迁移旧事件意味着 Bugsink 中已有的冒烟事件只保留在本地备份，新实例的统计从切换后开始。回退到 Bugsink 只恢复旧的接收与告警，不包含 GlitchTip 期间的新事件。

## 替代方案

- 继续使用 Bugsink：部署轻、占用低，但版本与查询能力有限，且服务端没有与现有 PostgreSQL 统计统一管理的只读接口；没有继续沿用。
- 升级到官方 Sentry：能力完整，但服务器资源要求超出这台 2 vCPU、1682 MB 内存的实例，且 Docker 不可用；没有采纳。
- 自建 GlitchTip 6.x：仍依赖独立的 Web 与后台任务进程，需要 Valkey 或分开的服务角色；7.0 已合并进程并支持复用 PostgreSQL，选择新装 7.0.1，不经过 6 到 7 的升级链。单独子域 `errors.chensiyuan.work` 因没有 DNS 解析而未采用，改为在已有证书下验证 `/errors/` 前缀后沿用。
- 把错误上报与统计都放在 Go 服务或 GlitchTip：会把错误数据与匿名产品统计混在一个系统里，扩大隐私边界与维护范围；没有采纳。
- 在 Go 服务重写 Sentry 接收、归并、告警与查看页面：需要长期维护协议与前端，超出团队当前需要；没有采纳。

## 影响

- 客户端：[启动与 DSN](../../app/lib/main.dart)、[诊断开关默认值](../../app/lib/platform/diagnostics_store.dart)、[事件过滤](../../app/lib/data/diagnostics/crash_log.dart)、[设置页](../../app/lib/ui/features/settings_page.dart)
- 发版：[release.yml](../../.github/workflows/release.yml)、[应用工程说明](../../app/README.md#发布)
- 服务端：[运维手册](../../server/运维手册.md)、[服务端说明](../../server/README.md)、[隐私政策](../../server/internal/server/privacy.md)
- 文档：[02 产品与交互](../02-产品与交互.md)、[隐私政策草稿](../用户须知与隐私政策草稿.md)
