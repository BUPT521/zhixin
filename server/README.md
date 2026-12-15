# 知新 · API 后端

> 本目录是知新的自建 API 服务，第一期负责账号与登录、整库备份与增量同步、模型请求代理（聊天与嵌入，可以配置多个来源），另外提供应用内的更新检查与反馈接口，以及管理模型来源、用量、账号与反馈的后台。为什么要有服务端、它不负责什么，见 [ADR-0008](../docs/adr/0008-取消单机边界引入账号同步与模型代理.md)；为什么用 Go、怎样分层，见 [ADR-0009](../docs/adr/0009-API后端采用Go与分层框架.md)。接口以 [api/openapi.yaml](api/openapi.yaml) 为准，本文只说明工程结构、约定与本地运行。

## 当前状态

> **S1 至 S2 架构演进提示**：1.0.0 架构已定案（[ADR-0122](../docs/adr/0122-移除系统语音识别、下线内存存储并动态化注册域名限制.md) 至 [0125](../docs/adr/0125-行级游标同步v2与云端PDF解析计费边界.md)）：S2 将把同步协议由基于提交日志的 `/v1/sync/*` 升级为基于 `sync_account` 与 `sync_row`（永久轻量墓碑 + 恢复 `rebaseline`）的 **Sync v2**，新增云端 PDF 解析并纳入 [积分规则](../docs/积分规则.md) 共用计量，下线 9 套 `Memory*` 存储并把 `@bupt.cn` 注册域名接入管理后台热配置，同时在保留 `embedcache` 与 `retention` 完整表和能力的前提下合并过于细碎的单文件内部包。以下段落继续反映目前线上运行代码与 `schema.sql` 现行实现，将在 S2 代码落地后同步更新。

路由由 `api/openapi.yaml` 经 `oapi-codegen` 生成到 `internal/api/`，`internal/server/routes.go` 只把生成的路由转发给各业务包的处理器；契约改了而转发没跟上时编译失败。账号、登录方式验证与找回密码、提交序列的推送、拉取、快照登记与压缩（`/v1/sync/snapshot`，[ADR-0043](../docs/adr/0043-服务端快照登记与提交序列压缩.md)）、整库备份的上传下载与保留份数、附件的上传下载与存在检查、模型代理的转发与额度都已经按契约实现。应用内的更新检查与反馈接口也已经在 2026-11-18 实现：`GET /v1/app/releases` 公开返回发布清单，`POST /v1/feedback` 公开接收反馈并写入 `feedback` 表，两者都不需要登录，取舍见 [ADR-0025](../docs/adr/0025-应用内更新检查与反馈的接口口径.md)。留存统计的服务端部分同日完成：登录账号按服务端收到的请求日期记活跃，未登录设备通过 `POST /v1/telemetry/active` 匿名上报，安装标识只保存 HMAC-SHA256，匿名数据按 180 天滚动删除；模型额度也支持按账号单独调整（`llm_quota` 表），调整不用重启服务（[留存统计](#留存统计)、[模型代理](#模型代理)）。账号管理于 2026-11-26 补上后台入口：管理员可以按邮箱或账号编号搜索账号、调整两类额度与注销账号，注销复用账号本人的清理流程，取舍见 [ADR-0078](../docs/adr/0078-管理后台的账号注销与额度管理.md)。同日后台补上反馈查看：管理员可以按关键字分页查看反馈、读取诊断摘要与删除单条，公开接口仍然只写不读，取舍见 [ADR-0079](../docs/adr/0079-管理后台的反馈查看.md)。留存统计的后台读取也在 2026-11-26 补上：后台增加“留存”页签，`GET /admin/v1/retention` 只读返回每日活跃与按首次出现日分组的 7 日、28 日留存，公开的上报接口仍然只写不读，取舍见 [ADR-0080](../docs/adr/0080-管理后台的留存视图.md)。存储分两种：不设 `ZHIXIN_DATABASE_URL` 时全部在内存里，进程退出后数据丢失，只能用于本地开发与联调；设置之后账号、会话、提交序列、备份元数据、反馈、活跃数据与用量入库（`internal/store/pg`，查询由 `sqlc` 从 `internal/store/queries` 生成），字节放对象存储（`internal/objectstore`）：设了 `ZHIXIN_S3_ENDPOINT` 用 S3 兼容存储，没设时落到 `ZHIXIN_BLOB_DIR` 指定的本地目录，进程重启都不丢。空库首次配置模型时可以设 `ZHIXIN_APPLY_SCHEMA=1` 运行 `configure-models`，服务会按 `internal/store/schema.sql` 建表，完成后将该变量改回 `0`。附件按内容寻址，服务端核对 SHA-256 之后保存，单个上限见配置表的 `ZHIXIN_MAX_ATTACHMENT_BYTES`，一个账号的全部附件另有总量上限 `ZHIXIN_MAX_ACCOUNT_ATTACHMENT_BYTES`，超限时上传返回 413 `storage_full`。

2026-11-18 的加固轮次把服务端的默认行为收紧：启动时自检生产配置（配置了数据库时验证码不能写进日志、验证码与匿名统计的 HMAC 密钥必须固定、带凭据的上游地址必须走 https），公开写入接口在按地址的桶之外增加全局上限，反馈按保留期每日清理，登录失败按规范化的登录方式计预算，密码哈希受 Argon2 内存预算约束，每个账号的会话数有上限并在每天清理过期会话，刷新令牌轮换后只保留固定 60 秒的重试宽限，附件增加账号总量配额，清除云端数据统一为 `DELETE /v1/cloud`，模型代理增加未验证登录方式拒绝、账号并发上限、响应体上限、额度预留与实例总预算，发布清单要求 HTTPS、SHA-256 和 Ed25519 签名。配置项见下表，跨模块取舍与代价见 [ADR-0028](../docs/adr/0028-服务端加固的默认拒绝与预算.md) 和 [ADR-0031](../docs/adr/0031-云端写入与托管模型的资源预算.md)。

2026-11-20 的加固轮次补上了四处写路径的窗口：嵌入缓存按账号记代次，清除云端数据之后，清除之前发出的嵌入请求写不回旧向量；刷新令牌的轮换与重放记录在同一个事务或同一把锁里完成；备份与附件对象每小时窗口之外由后台对账清理没有元数据的遗留字节；注册增加实例级上限，超过保留期仍没有任何已验证登录方式的账号由每日清理删除。取舍与代价见 [ADR-0037](../docs/adr/0037-遗留写路径与公开入口的加固.md)。

`schema.sql` 在 2026-11-17 增加了 `auth_code` 表与 `app_user.email_verified_at`，在 2026-11-18 增加了 `feedback`、`user_active`、`install_active` 与 `llm_quota` 四张表，同日的加固轮次又增加了 `attachment`、`user_purge` 与 `session_refresh_used` 三张表与相应索引（`user_purge` 已在 schema 32 删除，见下文）。模型路由增加了 `llm_provider`、`llm_model` 与 `llm_route`，并按用途记录 `llm_usage` 与额度覆盖值，用途见[表结构](#表结构)。开发阶段不写迁移（[ADR-0001](../docs/adr/0001-开发阶段不向下兼容.md)），已有实例按当前 `schema.sql` 重建库；当时实例里只有联调数据。2026-11-19 又增加了 `embedding_cache` 表，保存按账号隔离的嵌入向量缓存（[ADR-0030](../docs/adr/0030-服务端不建检索索引.md) 第一步）。2026-11-20 增加 `llm_instance_usage`，把实例当天的模型用量从账号用量里分出来，删号不再减少实例预算（[ADR-0036](../docs/adr/0036-实例模型预算与账号用量分开.md)）。同日还增加 `embedding_cache_generation`，记录每个账号的缓存代次，清空云端数据时加一，清除之前发出的嵌入请求因此写不回旧向量（[ADR-0037](../docs/adr/0037-遗留写路径与公开入口的加固.md)）。2026-11-20 又把账号与登录方式拆开：`app_user` 只保留 `id`、`password_hash` 与 `created_at`，邮箱移进新表 `user_identity`，`auth_code` 的主键换成（用途，kind，identifier）且 `user_id` 允许为空（[ADR-0038](../docs/adr/0038-账号与登录方式分开.md)）。2026-11-27 增加 `llm_settlement_failure`，保存结算失败、等待退回预留的记录，它只在失败之后短暂存在（[ADR-0086](../docs/adr/0086-结算失败的预留退回.md)）。同一天的服务端审查删除三列只写不读的字段：`session_refresh_used.replaced_access_hash`、`install_active.app_version` 与 `install_active.platform`，按 [ADR-0057](../docs/adr/0057-服务端改表清空重建.md) 重建库，内测账号需要重新注册。2026-12-01 的 schema 34 把嵌入缓存从按账号隔离的一行向量换成共享池：删除 `embedding_cache`，新增 `embedding_vector`、`embedding_cache_link` 与 `embedding_cache_usage`，原文与向量改存对象存储，查找按池返回、上限改为实例级（[ADR-0030](../docs/adr/0030-服务端不建检索索引.md) 决定第 3 条与实施方案第 5 节）。这次同样按 ADR-0057 停服重建库、不写迁移，全部内测账号需要重新注册，客户端随契约版本 34 一起升级。

2026-12-01 的 schema 34 把嵌入缓存换成共享池之后，2026-12-02 的批 5（[ADR-0102](../docs/adr/0102-表结构变化改走升级路径.md)、[ADR-0103](../docs/adr/0103-附件改按内容哈希存文件.md)）将服务端改为通过 `schema_migrations` 执行编号 SQL 迁移与扩展启动核对，并将同步协议版本 `SyncProtocolVersion` 与客户端库/备份格式版本 `ClientSchemaVersion` 拆开定义（当前均为 36）；同时落地实例建库标记 `server_install`、`sync_state` 的增量计数与协议重基线列（`bytes_used`、`protocol_version`、`generation`）、业务附件引用清单接口 `PUT /v1/sync/assets` 与表 `sync_asset_ref`，以及 `sync_commit_seen.seen_at` 定期清理。此后调整服务端内部表结构不再停服清空账号，新版本发布前由 `deploy-server.yml` 先执行 `zhixin-api migrate` 完成迁移再切换服务。

模型代理按优先级与权重从多个来源选择路由，嵌入接口按路由配置拆批，聊天与嵌入分别记用量，共用账号额度。模型来源与路由可在[管理后台](#管理后台)配置，取舍见 [ADR-0029](../docs/adr/0029-模型来源路由与嵌入代理.md)。

服务端按 [ADR-0030](../docs/adr/0030-服务端不建检索索引.md) 实现了嵌入向量缓存与查找接口：检索索引仍由客户端维护，服务端只承担“模型与文本到向量”这一层，换机、索引重建与切换模型时先查池、只补算未命中的片段。`POST /v1/llm/embeddings/lookup` 按对外模型返回池里已有的向量，`POST /v1/llm/embeddings` 带 `X-Zhixin-Embedding-Cache: 1` 时写入池；池按文本哈希共享，账号维度只留链接，同一段文本只存一份原文与一份向量，查找不按账号过滤，上限是整个实例的字节数，清除云端数据与删除账号时先删链接、再回收只被它用过的条目。客户端已于同日接入：索引刷新先按 SHA-256 归并相同片段，再调查找接口取回命中的向量，只嵌入未命中的部分；写缓存标记只在登录且自动同步开启时带上。旧版客户端不调用查找接口，行为不变。

CI 使用临时 PostgreSQL 实例执行服务端存储测试；在开发机上可以设置 `ZHIXIN_TEST_DATABASE_URL` 执行同一组用例，连接串须指向允许重建表的专用测试库。

账号保留时可以单独清空云端数据：`DELETE /v1/cloud` 依次删除该账号的全部备份、提交序列、附件与对象存储里遗留的字节，成功返回 204，可重复调用，中途失败时重试从剩下的部分继续；清除期间这个账号的写入请求返回 409 `conflict`，客户端退避之后重试，会写设备名册的读请求照常返回、只是不更新名册，账号、会话与本机数据都不受影响。原来的 `DELETE /v1/backups` 与 `DELETE /v1/sync/commits` 仍然保留，分别清空备份与提交序列；客户端设置页的“清除云端数据”改为调用 `DELETE /v1/cloud`，并在完成后显示状态、询问是否恢复自动同步。

第一套实例已经在一台单机 Debian 13 上跑起来，备份与附件的字节放阿里云 OSS 的 S3 兼容接口，部署方式见[部署与凭据](#部署与凭据)。客户端已经接入登录、登录方式验证、找回密码、整库备份、按提交的增量同步与“知新服务”模型来源，首次同步只上传云端还没有的行的取舍见 [ADR-0023](../docs/adr/0023-首次同步上传基线.md) 与[改进方案 3.6](../docs/数据版本系统对照git的改进方案.md)。更新检查与反馈的服务端接口也于 2026-11-18 就绪，应用内的提示与入口由吴闻杰在 M1 接入；接下来的顺序是两台设备的同步走查与限额调整。登录方式验证与找回密码按 [ADR-0009](../docs/adr/0009-API后端采用Go与分层框架.md) 第 5 条已经落地。

PostgreSQL 存取用 `pgx` 加 `sqlc` 生成，契约用 `oapi-codegen` 生成并挂到标准库路由上，登录与刷新令牌用 `golang.org/x/time/rate` 限流，对象存储用 `minio-go` 访问，依赖清单与理由见 [ADR-0015](../docs/adr/0015-服务端引入代码生成与限流依赖.md) 与 [ADR-0016](../docs/adr/0016-对象存储与附件接口.md)。生成代码与客户端一样提交入库，提交前重新生成并核对没有差异；两个工具的版本固定在 [go.mod](go.mod) 的 `tool` 指令里，生成命令在 `server/` 目录下执行，`api/cfg.yaml` 里的输出路径相对这个目录：

```bash
cd server
go tool oapi-codegen -config api/cfg.yaml api/openapi.yaml
go tool sqlc generate
```

## 表结构

服务端 PostgreSQL 的表与索引以 [internal/store/schema.sql](internal/store/schema.sql) 为唯一真相，增量迁移放在 [internal/store/migrations/](internal/store/migrations/)，本节只说明用途；客户端本机 SQLite 的表在 [01](../docs/01-ER数据模型.md)，两份文档不互相复制。自批 5 与 [ADR-0102](../docs/adr/0102-表结构变化改走升级路径.md) 落地后，服务端改表不再停服清空账号重建：空库仍可由 `ZHIXIN_APPLY_SCHEMA=1` 调用 `ApplySchema` 按 `schema.sql` 一次建好表并写入 `server_install` 与全部基线迁移记录，已有实例则由 `zhixin-api migrate`（在部署工作流替换二进制之前运行）与服务启动阶段在 PostgreSQL 咨询锁下按版本号顺序执行尚未应用的 SQL 迁移（针对从无迁移表的 schema 34 存量库会自动登记 `0001_v34_baseline.sql` 后继续后续迁移，空白未建库则直接拒绝，防止错连空库被默默建表）。服务监听前还会把数据库的表、列类型、空性、默认值、主键、唯一约束、外键删除动作与索引同 `schema.sql` 逐项核对，不符时拒绝启动并由自动部署回滚到上一份可执行文件（[ADR-0096](../docs/adr/0096-服务端启动时核对表结构.md)）。

2026-11-18 的加固轮次新增了三张表，其中 `user_purge` 已随 schema 32 删除，现在只剩两张：

| 表 | 用途 | 关键列与约束 |
|---|---|---|
| `attachment` | 附件索引，按账号与内容哈希去重，用于账号附件总量配额；可空的 `orphaned_at` 记旧快照附件让位的时间，让位中的行仍然计入配额 | `user_id` 外键级联删除，`sha256`、`size`、`orphaned_at`，主键 `(user_id, sha256)`；对象字节仍在 `attachments/<账号>/<sha256>`，删号时按前缀清理 |
| `session_refresh_used` | 已用刷新令牌的摘要与重试宽限，支撑轮换与 60 秒宽限 | `token_hash` 主键，`session_id` 与 `user_id` 外键级联删除，`request_id`，`rotated_at`、`grace_until` 与本次轮换发出的刷新令牌摘要；重放不带匹配 `request_id` 或超出宽限时撤销该账号全部会话与模型代理密钥并记录安全事件 |

同轮新增的索引是 `session(refresh_expires)`、`session(user_id, created_at DESC)` 与 `auth_code(expires_at)`。字段与索引以 `schema.sql` 为准，本节只用于说明用途，不复制建表语句。

2026-11-20 增加 `user_identity`，一个账号的联系方式各占一行；`auth_code` 改成按登录方式保存，`user_id` 允许为空，索引相应换成 `auth_code(expires_at)` 与 `auth_code(user_id)`：

| 表 | 用途 | 关键列与约束 |
|---|---|---|
| `user_identity` | 账号的登录方式：邮箱现在唯一在用的种类，手机号与微信的位置已经留好 | `user_id` 外键级联删除，`kind` 的 check 约束为 `email`、`phone`、`wechat`，`identifier` 是规范化之后的值，`verified_at` 为空表示还没有确认；`(kind, identifier)` 唯一，一条联系方式只能属于一个账号；`(user_id, created_at)` 支撑账号页按顺序列出 |
| `auth_code` | 按登录方式保存的验证码，确认登录方式与找回密码共用 | 主键（用途，kind，identifier），`user_id` 外键可空且删号时级联删除，只存 HMAC-SHA256；用途的 check 约束为 `verify_contact`、`reset_password` 与 `login` |

2026-11-20 的加固轮次增加 `embedding_cache_generation`：每个账号一行缓存代次，清空云端数据时加一，嵌入请求在写入事务里比较代次，清除之前发出的请求因此写不回链接（[ADR-0037](../docs/adr/0037-遗留写路径与公开入口的加固.md)）。

2026-11-19 增加了 `embedding_cache` 表，保存按账号隔离的嵌入向量缓存；2026-12-01 的 [ADR-0030](../docs/adr/0030-服务端不建检索索引.md) 决定第 3 条把缓存改成共享池，schema 34 起是三张表，向量本体与原文在对象存储里：

| 表 | 用途 | 关键列与约束 |
|---|---|---|
| `embedding_vector` | 共享嵌入池的元数据：一段文本在同一个对外模型下只有一行，查找按池返回、不按账号过滤；属于派生数据，可以从业务库与嵌入服务重建，不进入数据包与整库备份 | 主键 `(model, text_hash)`，`model` 是对外模型名，`text_hash` 是片段文本的 SHA-256 小写十六进制，`dim` 是向量分量数，`bytes` 是原文对象与向量对象的字节合计，`created_at` 与 `last_used_at`；`(last_used_at)` 支撑实例级上限淘汰 |
| `embedding_cache_link` | 账号与池里条目的链接：哪个账号存过哪一段文本；查找不读它，它只服务于删除与回收 | `user_id` 外键级联删除，主键 `(user_id, model, text_hash)`，`created_at`；`(model, text_hash)` 支撑清除账号之后回收没有链接的条目 |
| `embedding_cache_usage` | 按自然日与对外模型汇总的查找命中与写入计数，和路由用量同一个出口；不含账号、文本与哈希 | 主键 `(day, model)`，`hits` 与 `writes` 累加，删号与清空云端数据都不减少它 |

这三张表的索引同样以 `schema.sql` 为准；池不属于业务数据，重建库之后客户端重新查池、补算未命中的片段即可。原文写对象存储的 `chunks/<文本哈希>`，向量写 `embeddings/<对外模型>/<哈希前两位>/<文本哈希>`，与备份、附件同一个 bucket，对象私有，服务端读写走内网端点；附件仍按账号存放，不复制进池。写入只在带 `X-Zhixin-Embedding-Cache: 1` 时发生：嵌入成功之后先写原文（已存在则跳过）与向量对象，再在同一个事务里写元数据与链接，重复写入不覆盖已有的向量。上限按元数据里的 `bytes` 求和，由实例级的 `ZHIXIN_LLM_EMBEDDING_CACHE_BYTES` 控制，默认 8 GiB，超出时按 `last_used_at` 删除最久未用的条目与对象。写入与对象回收共用一把池级 advisory lock：写入在锁内复核没有元数据的条目对象是否还在、缺了补传，回收在锁内复核元数据确实不在才删向量对象，原文对象也只在没有任何模型引用时删，因此并发淘汰或删模型不会留下“有元数据与链接、没有向量对象”的行。对账每小时比最近两个小时内写入的范围，相邻两次运行因此有重叠、跨日写入不会漏检；每周再做一次全量列举，元数据与对象都按页读取，已知键只保留 64 位哈希，内存不随池大小线性增长，并沿用备份对账的空库保护、数量与比例上限、7 天隔离前缀与 `ZHIXIN_RECONCILE_ENABLED` 开关。查找先一条 SQL 只读取出命中的元数据与最近使用时间，只对 `last_used_at` 早于一天前的条目再写一次时间戳（避免每次命中重写行与 WAL），再按哈希 32 并发打开对象；对象缺失按未命中处理，并删掉那一行元数据与链接。

`llm_route_usage` 按自然日、用途、对外模型、来源编号和来源侧模型名保存统计计数，其中估算 Token 记的是没有来源用量、按输入与已转出输出估算的部分，只用于统计，不参与扣减，字段中没有账号标识或请求内容。2026-11-24 为缓存命中统计增加两列：`input_tokens` 是来源报告的输入量之和，`cached_tokens` 是其中命中上游上下文缓存的部分，来自 Responses 的 `usage.input_tokens_details.cached_tokens`；没有报告输入量的请求这两列为 0，计算命中占比时按有数据的请求单独汇总（方案第 7 节）。2026-11-26 再加八列，同一组数字按这次请求实际执行的第一条路由与前面尝试失败后接手的路由分成两栏：`first_input_tokens`、`first_cached_tokens`、`failover_input_tokens`、`failover_cached_tokens` 是两栏的输入量与命中量，`first_input_reports`、`first_cached_reports`、`failover_input_reports`、`failover_cached_reports` 是两栏的上报条数。上报条数用来分开“来源报了 0”与“来源没有给这个字段”，前者是这次确实没有命中，后者只是这次拿不到命中数据，两者的差额在后台显示为缺报，命中率与上报覆盖率因此各算一套，不会把缺报读成零命中。`input_tokens` 与 `cached_tokens` 仍是两栏之和。2026-12-02 按 [ADR-0072](../docs/adr/0072-计费按路由单价与成本折算.md) 依次落地迁移 `0003_route_pricing.sql`（为 `llm_route` 增加单价三列、为 `llm_route_usage` 增加 `cost_micro_yuan`）与 `0004_cost_micro_yuan_billing.sql`（将 `llm_usage`、`llm_instance_usage`、`llm_settlement_failure`、`llm_charge_pending`、`llm_quota` 与 `nowpay_charge` 统一切换为成本微元并删除遗留的 `embedding_daily_tokens`），路由单价改由管理后台填写并在启动与请求结算时强制非空校验，账号额度扣减、实例预算与积分核销一律按路由成本微元核算。已有实例此前需按当前 `schema.sql` 重建库，自批 5 与后续迁移起改用编号迁移升级（[运维手册](运维手册.md#414-表结构核对与迁移升级记录)）。2026-12-04 按 [ADR-0054](../docs/adr/0054-数据版本位置标记补强.md) 增加迁移 `0005_sync_ref_source_time.sql`，为 `sync_ref` 增加 `source_updated_at` 并按删除时间或更新时间回填存量行，命名版本的写入与删除从此共用本机编辑时间。2026-12-05 按 [ADR-0104](../docs/adr/0104-积分规则统一与不追扣.md) 增加迁移 `0006_points_rules.sql`，把 `llm_quota` 的按账号额度从 `daily_micro_yuan` 改成以积分计的 `daily_points`（按默认面值 2,000 向上取整换算），并为 `nowpay_charge` 的 `status` 约束增加 `waived`；每日免费额度改由 `ZHIXIN_LLM_DAILY_FREE_POINTS` 配置，额度接口不再返回成本微元与面值。2026-12-05 按 [ADR-0106](../docs/adr/0106-登录支持邮箱验证码.md) 增加迁移 `0007_auth_code_login_purpose.sql`，把 `auth_code.purpose` 的约束从两种用途放宽到三种，登录验证码与确认登录方式、找回密码在同一登录方式上各占一行。

2026-11-21 为同步序列的快照与压缩增加了三处结构（[ADR-0043](../docs/adr/0043-服务端快照登记与提交序列压缩.md)）：`sync_head` 增加 `trimmed_through`，记录已经删除到哪个序号，保留下界等于它加一；新增 `sync_snapshot` 保存账号当前的快照指针；新增 `sync_commit_seen` 保存已经接收过的提交身份，压缩删除旧提交之后仍然按它去重。同一天还为提交的一致性摘要给 `sync_commit` 增加可空列 `state_digest`（[改进方案 3.5](../docs/数据版本系统对照git的改进方案.md)）：客户端只在推送完成且本机没有待推送提交时带上，服务端原样保存、不解析，拉取时原样带回，没有带的提交这一列为空。之后为快照附件的回收与设备名册增加了两张表（[ADR-0047](../docs/adr/0047-快照附件回收与压缩前的客户端门槛.md)、[ADR-0048](../docs/adr/0048-设备名册与提交来源的别名.md)）：`sync_snapshot_orphan` 记录被替换下来的旧快照附件，`sync_device` 保存账号的设备名册，压缩之前按名册检查有没有设备还没声明 `snapshot` 能力。已有实例按当前 `schema.sql` 重建库，不写迁移（[ADR-0001](../docs/adr/0001-开发阶段不向下兼容.md)）。

2026-11-23 按 [ADR-0053](../docs/adr/0053-标识按身份顺序指纹分工并收拢提交标识.md)、[ADR-0054](../docs/adr/0054-数据版本位置标记补强.md) 与[数据库结构过度设计审查](../docs/数据库结构过度设计审查.md) 第 8 节批 1 重构了同步一侧的表，并按 [ADR-0057](../docs/adr/0057-服务端改表清空重建.md) 整份重建库、不写迁移。`sync_head` 与 `sync_snapshot` 合成一张 `sync_state`，每账号一行；`sync_snapshot_orphan` 整表删除，让位标记挪到 `attachment.orphaned_at`；`sync_commit` 与 `sync_commit_seen` 的 `request_id` 改名为 `uid`，`sync_commit` 增加可空的分表摘要列 `table_digests`，`sync_commit_seen` 增加 `seq`；`sync_device` 的 `capabilities` 文本列改为布尔列 `snapshot_capable`，并增加 `synced_seq`；新增命名版本表 `sync_ref`；`user_identity.kind` 与 `auth_code.kind` 的 CHECK 收窄到只有 `email`；删掉为每日清理建的 5 个索引。

2026-11-23 的 schema 32（[数据库结构过度设计审查](../docs/数据库结构过度设计审查.md#9-schema-32-复审) 第 9 节）又收口了一次，仍按 [ADR-0057](../docs/adr/0057-服务端改表清空重建.md) 整份重建库、不写迁移。`user_purge` 整表删除，清除云端数据的互斥只保留进程内的 `cloudOperations`，写操作名单加上快照登记、命名版本写入与修改设备别名三个入口，因此清除期间的 409 只在当前进程里成立，服务端按单实例部署。`sync_commit` 增加必填 `kind`，取值与客户端的 `revisionKinds` 一致，即 `baseline`、`write`、`undo`、`restore`、`import`、`maintenance`，契约里的提交对象把它设为必填，缺字段或未知取值返回 400 `invalid_request`，来源仍只看 `device_id` 一类字段；同时删去 `UNIQUE (user_id, uid)`，去重只查 `sync_commit_seen`，最大的一张表少维护一份索引。索引删去 `sync_ref_by_user`、`embedding_cache_by_model` 与 `attachment_user_created`，服务端共 24 张表、9 个索引；`server.ClientSchemaVersion` 升到 32，附件回填命令 `cmd/backfill-attachments`、`ListAttachments` 查询与 `BlobStore` 的回填包装一并删除。

| 表 | 用途 | 关键列与约束 |
|---|---|---|
| `sync_state` | 每账号一行：提交序列的最后位置、保留下界与当前快照指针（[ADR-0057](../docs/adr/0057-服务端改表清空重建.md) 把原来的 `sync_head` 与 `sync_snapshot` 并成这一张） | `user_id` 主键并外键级联删除，`head` 与 `trimmed_through`，可空的 `snapshot_seq`、`snapshot_sha256`、`snapshot_digest` 与 `snapshot_created_at`；四列同时为空表示还没有登记过快照 |
| `sync_commit` | 提交本身，`uid` 是客户端在用户动作发生时生成的提交身份，`kind` 是这条提交做了什么 | `user_id` 外键级联删除，主键 `(user_id, seq)`，`kind` 非空且取值与客户端的提交类型一致，`uid` 不再单独建唯一约束，可空的 `state_digest` 与 `table_digests`（分表摘要） |
| `sync_commit_seen` | 已经接收过的提交身份与它当时的序号，压缩删除旧提交之后仍然按它去重，整批重放时回出原序号 | `user_id` 外键级联删除，主键 `(user_id, uid)`，`seq`；每行几十字节，不进入 256 MiB 的序列预算 |
| `sync_device` | 账号级设备名册，记录设备标识、别名、快照能力、已经应用到的位置与首次、最近出现时间（[ADR-0048](../docs/adr/0048-设备名册与提交来源的别名.md)、[ADR-0054](../docs/adr/0054-数据版本位置标记补强.md)） | `user_id` 外键级联删除，主键 `(user_id, device_id)`，`snapshot_capable` 是布尔列，`synced_seq` 记录设备位置且不超过 head；`(user_id, last_seen DESC)` 支撑设备列表与压缩门槛 |
| `sync_ref` | 账号级命名版本，名字指向一条提交的 `uid`，删除之后留墓碑（[ADR-0054](../docs/adr/0054-数据版本位置标记补强.md)） | `user_id` 外键级联删除，主键 `(user_id, name)`，`commit_uid`、`note`、`updated_at`、`source_updated_at` 与可空的 `deleted_at`；`source_updated_at` 是客户端给的编辑时间，写入与删除共用它判断谁更新，写入只有晚于墓碑时间才复活、删除只有不早于已存行才生效；名字按 NFC 规范化，最长 30 个字符，未删除的名字每账号最多 200 个；墓碑永久保留，不计入条数上限 |

被新快照替换下来的旧附件不再单独建表：`attachment` 表增加可空列 `orphaned_at` 记让位时间，回收时删除让位时间早于宽限期、且不是当前快照指针的附件行（[ADR-0047](../docs/adr/0047-快照附件回收与压缩前的客户端门槛.md)、[数据库结构过度设计审查](../docs/数据库结构过度设计审查.md) 的 V2）。

2026-11-24 增加 `api_key`，保存模型代理的接入密钥（[ADR-0063](../docs/adr/0063-模型代理接入密钥.md)），当时服务端共 25 张表，接入密钥的存储如下。

| 表 | 用途 | 关键列与约束 |
|---|---|---|
| `api_key` | 模型代理的接入密钥，给用户自己的脚本或第三方工具调用 `/v1/llm` 下的模型接口，不参与登录，也不持有学习数据；与访问令牌共用 Bearer 头，靠 `zx_` 前缀区分 | `user_id` 外键级联删除，`key_hash` 唯一且只存整个密钥的 SHA-256，`prefix` 是前 11 位用于展示，`revoked_at` 记录撤销并保留这一行，撤销超过 30 天的行由每日清理删除，`last_used_at` 按十分钟粒度更新；没有有效期列，每账号最多 20 把有效密钥，删号时随外键级联删除 |

增加即刻收的 `nowpay_charge`、`nowpay_purchase` 与 `nowpay_balance` 三张表后，服务端共 28 张表，购买数据与余额副本的归属和用途见[即刻收收款](#即刻收收款)。

| 表 | 用途 | 关键列与约束 |
|---|---|---|
| `nowpay_charge` | 即刻收的积分核销流水，一笔对话结算之后按差额申请一个积分数；`id` 同时是提交给即刻收的 `out_request_no`，结果未知时只能用它查询或重试 | `user_id` 外键可空，删号时解除关联而不删行；`day` 是记账自然日，`points` 与 `cost_micro_yuan` 是这次申请的积分与折算前的成本微元，`status` 的 check 约束为 `pending`、`processing`、`succeeded`、`failed`、`abandoned`、`waived`，`waived` 是余额不够时按规则免扣的部分，不发给即刻收、只计入当天已申请量（[ADR-0104](../docs/adr/0104-积分规则统一与不追扣.md)）；`claimed_at` 是发送之前的本地认领时刻，同一笔流水同一时刻只有一处发得出去（[ADR-0088](../docs/adr/0088-核销流水的本地认领.md)）；`attempts` 与 `last_attempt_at` 是全局补查的尝试次数与上一次尝试时刻，补查按它轮转取数，超过上限的流水落成 `abandoned`，不再重试（[ADR-0089](../docs/adr/0089-补查按尝试轮转并设上限.md)）；`(user_id, day)` 支撑当天已申请量的汇总，部分索引 `(user_id, created_at) WHERE status IN ('pending','processing')` 支撑按账号补查，部分索引 `(last_attempt_at NULLS FIRST, created_at) WHERE status IN ('pending','processing')` 支撑全局补查的轮转 |
| `nowpay_purchase` | 购买入口请求，一行对应客户端的一次点击，按 `client_request_no` 幂等（[ADR-0074](../docs/adr/0074-购买入口按客户端请求号幂等.md)） | `out_request_no` 主键，`user_id` 外键可空，删号时解除关联；`client_request_no` 是客户端每次点击生成的幂等键，`state` 取 `creating`、`ready`、`failed`，`purchase_url` 在 `creating` 时为空；`(user_id, created_at DESC) WHERE user_id IS NOT NULL` 支撑取最近一次可用的入口，`(user_id, client_request_no) WHERE user_id IS NOT NULL AND client_request_no <> ''` 保证同一键只有一行 |
| `nowpay_balance` | 积分余额的本地副本，额度预留按它放行免费额度之外的用量，请求路径上不调用即刻收（[ADR-0069](../docs/adr/0069-积分余额的本地副本与预留放行.md)、[ADR-0073](../docs/adr/0073-余额副本的快照、刷新与放行原因.md)） | `user_id` 主键，外键级联删除，因为副本随账号消失没有保留价值；`remaining_points` 不为负，`synced_at` 是余额对应的快照时刻而不是写入时刻，晚到的旧快照不会覆盖新副本；查询余额、刷新余额与核销结果都覆盖同一个值 |

2026-11-27 增加 `llm_settlement_failure`，服务端共 29 张表。结算失败时预留还留在 `llm_usage` 上，这张表记下这笔预留与这次没有记进去的用量，补退与删除记录在同一个事务里完成，所以它正常时是空的（[ADR-0086](../docs/adr/0086-结算失败的预留退回.md)）。

| 表 | 用途 | 关键列与约束 |
|---|---|---|
| `llm_settlement_failure` | 结算失败、等待补退的预留：下一次请求与每十分钟的补查各补退一次，补退成功立即删除这一行 | `id` 是主键，默认取随机 UUID；`user_id` 外键级联删除，`day` 与 `kind` 定位那笔预留在 `llm_usage` 的哪一行，`api_key_id` 与预留时相同；`reserved_micro_yuan` 大于 0，`cost_micro_yuan` 是这次没有记进已结算用量的成本微元，只用于日志与人工核对；`(user_id, created_at)` 支撑下一次请求之前的补退，`(created_at)` 支撑全局补查 |

2026-11-27 再增加 `llm_charge_pending`，服务端共 30 张表。结算提交用量与申请核销是两步，这张表记下这一天该收的成本微元，补查按它重新申请，收齐之后删除，进程在两步之间退出也不会漏掉（[ADR-0087](../docs/adr/0087-结算之后的核销申请待办.md)）。

| 表 | 用途 | 关键列与约束 |
|---|---|---|
| `llm_charge_pending` | 结算之后还没有申请核销的用量：每十分钟一次的补查按它重新申请，当天已申请的积分追平之后删除这一行 | 主键 `(user_id, day)`，同一个账号同一天只有一行；`user_id` 外键级联删除，`chargeable_micro_yuan` 是当天累计超出免费额度的成本微元，只增不减；`created_at` 支撑补查按时间取一批，超过七天还没有收齐的行删掉并记一条日志 |

2026-12-01 的 schema 34 把嵌入缓存换成共享池的三张表（当时 32 张表、19 条索引）；2026-12-02 的批 5（[ADR-0102](../docs/adr/0102-表结构变化改走升级路径.md)）通过迁移 `0001_v34_baseline.sql` 与 `0002_batch5_schema.sql` 增加 `schema_migrations`、`server_install` 与 `sync_asset_ref` 三张表，为 `sync_state` 增加 `bytes_used`、`protocol_version`、`generation` 三列，为 `sync_commit_seen` 增加 `seen_at` 列及按清理窗口使用的索引 `sync_commit_seen_by_seen_at`，服务端当前共 35 张表、20 条 `CREATE INDEX` 索引；以下列出批 5 新增与扩展的关键表。

| 表 | 用途 | 关键列与约束 |
|---|---|---|
| `schema_migrations` | 编号 SQL 迁移的执行记录（Z12、[ADR-0102](../docs/adr/0102-表结构变化改走升级路径.md)） | `version` 主键，`name` 与 `applied_at`；启动与 `zhixin-api migrate` 在咨询锁下按版本顺序执行未应用迁移 |
| `server_install` | 实例建库标记（Z10）：随空库建表或首次迁移写入固定单行，避免未初始化或错连的空库执行对象对账 | `id = 1` 主键与检查约束，`install_id` 与 `initialized_at` |
| `sync_asset_ref` | 账号级业务附件引用清单（Z11）：由 `PUT /v1/sync/assets` 或快照登记整组替换 | `user_id` 外键级联删除，主键 `(user_id, sha256)`；保留下界大于 1（日志已经压缩）时，不在此清单且非当前快照引用的附件记入 `attachment.orphaned_at` 并在宽限期后清除以释放配额；日志还从第 1 条起保留时只替换清单、不新增回收标记（[ADR-0047](../docs/adr/0047-快照附件回收与压缩前的客户端门槛.md)） |

同时 `sync_state` 新增 `bytes_used`（在推送追加与压缩事务内增减并每日重算核对，不再每次推送都在行锁内全表 `SUM`，见 Z13）、`protocol_version` 与 `generation`（支撑跨同步协议升级后的重基线与设备游标自动重置），`sync_commit_seen` 新增 `seen_at` 列及索引 `sync_commit_seen_by_seen_at`（在序号早于 `trimmed_through` 且超过 30 天保留窗口后由每日维护删除，见 Z14）。

## 目录

```
server/
├── api/openapi.yaml            ← 接口契约，唯一真相
├── cmd/zhixin-api/             ← 入口：读配置、选存储、启动与优雅退出
├── 运维手册.md                  ← 资源清单、授权方式与配置
├── internal/
│   ├── config/                 ← ZHIXIN_* 环境变量与发布清单文件
│   ├── httpx/                  ← problem+json、JSON 解码与大小上限、请求编号、访问日志、异常恢复、请求体落盘校验、429
│   ├── accountadmin/           ← 管理后台的账号列表、注销与额度调整
│   ├── auth/                   ← 账号、argon2id 密码与不透明令牌、鉴权中间件与登录失败预算
│   ├── syncsvc/                ← 每个账号一条线性提交序列，支持快照登记与压缩
│   ├── backup/                 ← 整库备份快照
│   ├── blobs/                  ← 附件对象：按内容寻址的上传、下载与存在检查
│   ├── llmproxy/               ← 模型来源与路由、聊天与嵌入代理、嵌入向量缓存与查找、每日额度、管理接口
│   ├── admin/                  ← 管理令牌校验与后台页面（ui/ 编进可执行文件）
│   ├── secretbox/              ← 来源 key 的 AES-256-GCM 加密
│   ├── release/                ← 发布清单的读取、校验与更新检查接口
│   ├── legal/                  ← 用户须知与隐私政策的正文与 Markdown 转换
│   ├── feedback/               ← 应用内反馈：校验、限流、保存、保留期清理与存储接口
│   ├── feedbackadmin/          ← 管理后台的反馈列表、单条读取与删除
│   ├── retention/              ← 留存统计：匿名活跃上报、登录活跃记录与保留期清理
│   ├── ratelimit/              ← 按地址、账号与全局键的进程内令牌桶
│   ├── objectstore/            ← 字节存储：S3 兼容、本地目录与内存三种实现
│   ├── api/                    ← 生成的路由与类型（来自 api/openapi.yaml）
│   ├── server/                 ← 装配路由与中间件，端到端测试与两台设备的同步走查
│   ├── testutil/               ← 各包处理器测试共用的进程内客户端与 problem 解码
│   ├── store/                  ← 表结构（schema.sql，唯一真相）与 sqlc 查询
│   └── store/pg/               ← PostgreSQL 实现：账号、会话、提交序列、备份、附件索引、用量、反馈、活跃数据、嵌入向量缓存
└── Dockerfile
```

每个业务包自己定义存储接口并带一份内存实现，`server.Stores` 把它们收在一起，`main` 只在一处决定用内存还是 PostgreSQL、对象存储还是本地目录。业务包之间只通过 `auth.MustPrincipal` 取得当前账号，不互相引用存储；鉴权由 `auth.Middleware` 在路由层统一安装，令牌无效返回 401，读取令牌时存储故障走统一的 500 problem，两者都带 `request_id`。删除账号时 `server.DeleteAccountData` 把各存储的清理合成一次操作，任何一步失败都保留账号，以便重试。每个业务包都带处理器测试，共用 `internal/testutil` 的进程内客户端；`server_test.go` 只留装配、中间件顺序、鉴权、限流与 404 这类横切用例。

## 约定

- 路径带 `/v1` 前缀，请求与响应用 JSON。错误一律是 `application/problem+json`，`code` 取 [契约](api/openapi.yaml) 里的 `ProblemCode` 枚举，客户端按 `code` 分支，`detail` 只给开发者看，不能写入学习内容、SQL、令牌或路径。
- 响应统一带 `X-Content-Type-Options: nosniff` 与 `Cache-Control: no-store`：接口响应里可能出现账号信息与学习数据，禁止浏览器猜测内容类型，也禁止中间层缓存。
- JSON 请求体拒绝未知字段与多余内容，超过上限返回 413。读取请求体时，相邻两次读到数据之间受 `ZHIXIN_BODY_IDLE_TIMEOUT` 限制，从请求进入读取中间件到读完受 `ZHIXIN_BODY_TOTAL_TIMEOUT` 限制，任一期限到达都会中断读取。请求体的期限只约束读取，SSE 响应仍可继续写入。
- 中间件顺序固定为 request_id、访问日志、安全响应头、异常恢复、记录路由、鉴权、上传限流、云端写入互斥、临时文件预算、同步并发槽、可缓存标记、业务；401 与 429 都带 `request_id` 并进访问日志。上传限流在鉴权之后、云端写入互斥之外，按账号计数，备份与附件两类请求共用一个桶；未验证账号的 403 与清除期间的 409 同样消耗一次额度，不能拿这两条路径反复请求，未认证的 401 不占用账号额度。
- 鉴权默认要求 Bearer：中间件按路由模式 `r.Pattern` 判断，只有契约里标了 `security: []` 的操作公开，即存活与就绪检查、注册、登录、刷新令牌、找回密码与重设密码、发布清单、反馈与匿名活跃上报，其余一律要求访问令牌。Bearer 的凭据以 `zx_` 开头、共 39 个字符且末尾校验码对得上时按模型代理密钥校验，只接受 `/v1/llm` 下的模型接口，访问其余受保护路由回 403 `key_scope_denied`（[ADR-0063](../docs/adr/0063-模型代理接入密钥.md)）。公开操作表集中在一处（`internal/routepolicy`），内容与契约的 `security: []` 对齐；增删接口时要改契约，并在同一个 push 里同步这张表。令牌无效返回 401，读取令牌时存储故障走统一的 500 problem，两者都带 `request_id`。
- 来源地址只信配置的反向代理网段：`ZHIXIN_TRUSTED_PROXIES` 写逗号分隔的 IP 或 CIDR，只有直接对端落在其中时才取 `X-Forwarded-For` 的最后一项作为客户端地址，前面的项由客户端自己写，不可信；没有配置时只看直接对端，客户端自己写这个头也换不到另一个限流桶。IPv6 地址按 /64 归并成同一个桶，因为一台机器可以用同一个 /64 内的不同地址绕过按地址的限流。
- 登录失败按规范化的登录方式计预算，默认每秒补 0.017 个令牌、最多攒 10 个，超出时短暂返回 429，登录与删号的密码确认共用一个口径；argon2id 密码哈希同时占用的内存受 `ZHIXIN_ARGON2_MEMORY_BUDGET_MIB` 约束，并发哈希数由预算除以单次约 19 MiB 得出，超出时排队而不是继续申请内存。
- 每个账号最多保留 `ZHIXIN_MAX_SESSIONS_PER_USER` 个会话，新登录超过上限时删最旧的，过期会话每天清理一次。刷新令牌轮换之后，旧刷新令牌只在固定的 60 秒宽限内、且客户端带同一个 `request_id` 重试时才被接受；其他重放按盗用处理，撤销这个账号的全部会话与模型代理密钥并记录安全事件，因此客户端每次刷新都要带 `request_id`。
- 删除账号要重新提交当前密码：`DELETE /v1/me` 的请求体是 `{"password":"..."}`，密码错误返回 401 `invalid_credentials`，应用只提示密码错误并保留当前登录。清除云端数据统一走 `DELETE /v1/cloud`，清除期间这个账号的写入返回 409 `conflict`，见[同步协议](#同步协议)。
- 模型代理在账号没有任何一种已验证登录方式时返回 403 `contact_unverified`；每个账号同时最多 `ZHIXIN_LLM_CONCURRENT_PER_USER` 个托管请求，整个实例的在途字节受 `ZHIXIN_LLM_MAX_INSTANCE_BYTES` 约束，非流式响应不超过 `ZHIXIN_LLM_MAX_RESPONSE_BYTES`，流式响应有空闲与总时限；额度在请求开始时预留、按实际用量结算，账号用途额度与实例当日总预算任一用完都返回 429 `quota_exceeded`。
- 附件的单个上限、账号总量上限与 `storage_full` 见[附件与备份的字节](#附件与备份的字节)；发布清单的地址必须是 https、`sha256` 与 `signature` 均必填，见[更新检查](#更新检查)。
- `/admin/v1/` 下的管理操作按匹配到的路由校验独立的管理令牌，配置方式见[管理后台](#管理后台)。
- 契约绑定的参数由生成的路由解析后传入处理器，缺 header 或参数不是整数由统一的错误处理函数返回 problem+json，处理器不再自己解析一遍；存储查询的参数统一用 `sqlc.arg`，日期与时间解析失败直接报错。
- 访问日志只记录路由模式、状态码、字节数与耗时，不记录请求体、查询串与请求头；模型代理不保存请求与回答正文，只记 token 数。
- 服务端将同步协议版本（`server.SyncProtocolVersion`）与整库备份/客户端库结构版本（`server.ClientSchemaVersion`）分开管理（[ADR-0102](../docs/adr/0102-表结构变化改走升级路径.md)）：`GET /readyz` 同时返回 `schema_version`（即 `SyncProtocolVersion`）与 `backup_schema_version`（即 `ClientSchemaVersion`），测试 `TestClientSchemaVersionMatchesDocs` 核对两者都与 [01](../docs/01-ER数据模型.md) 开头一致。客户端只改本地库表结构时只需调整 `ClientSchemaVersion`，不必同步打断云端提交兼容；只有提交载荷或业务表同步行形状改变时才推进 `SyncProtocolVersion`。
- 1.0.0 之前接口仍允许按产品需求演进（[ADR-0001](../docs/adr/0001-开发阶段不向下兼容.md)），但服务端 PostgreSQL 表结构变化自批 5 起改为通过编号迁移脚本平滑升级，不再清空现有账号数据。

## 同步协议

服务端为每个账号保存一条线性的提交序列，不合并、不解析内容。客户端推送时带上自己所知的 `base_seq`，等于服务端 head 才追加，否则返回 409 和最新 head；客户端先拉取 `after=<本机已同步位置>` 的提交，在本机按现有的净变化应用为新的本地提交（撤销与数据版本页因此照常可用），再重新推送。每条提交带 `uid`：它是客户端在用户动作发生时生成的提交身份，标识一条提交，不按命令参数生成，也不复用，服务端按它永久去重，已经收到过的提交会被跳过，所以丢失响应之后原样重试是安全的，同参数的不同提交不会互相顶掉（[ADR-0040](../docs/adr/0040-数据版本的提交身份与同步变基.md)、[ADR-0053](../docs/adr/0053-标识按身份顺序指纹分工并收拢提交标识.md)）。推送响应的 `seqs` 与请求里的 `commits` 按条数与顺序一一对应：新提交是服务端分配的序号，被当作重复跳过的提交回它在 `sync_commit_seen` 里记下的原序号，客户端据此判断整批重放（[ADR-0054](../docs/adr/0054-数据版本位置标记补强.md)）。每条提交必须给出 `kind`，取值与客户端的提交类型一致，即 `baseline`、`write`、`undo`、`restore`、`import` 与 `maintenance`，缺字段或取值不在其中返回 400 `invalid_request`；服务端只校验并原样保存，不据此解析内容，来源只看提交里的设备标识。每条提交还带客户端的同步协议版本，服务端只接受当前 `server.SyncProtocolVersion`（当前为 36），不符时返回 400 `invalid_request`，`extra.schema_version` 给出服务端接受的版本；当账号在服务端已存的提交序列属于较旧的 `protocol_version` 时，服务端拒绝直接混合追加并返回 409 `conflict`（`extra.reason = "schema_rebaseline"`），引导已升级客户端在确认后按本机投影重建云端序列并推进 `generation`，其余设备随后在下一次同步时从 `GET /v1/sync/head` 返回的 `log_schema_version` 与 `generation` 发现重基线并自动从零重新对齐。`GET /v1/sync/head` 同时返回当前 `schema_version`（协议版本）、`log_schema_version` 与 `generation`。同一字段在两台设备上并发修改时，后到达服务端的覆盖先到达的，被覆盖的值留在提交历史里；这条规则在 2026-11-18 的协议走查中确认可用，真机走查待内测阶段补做。客户端还可以在推送最后一条提交上带可选的 `state_digest` 与 `table_digests`，后者是“表名到 64 位十六进制值”的映射，服务端都只保存与回传、不解析，没有带的提交在响应里不出现这两个键。服务端不校验变化明细里的父行是否存在于序列，父行完整性由客户端的自包含补记与首次同步快照回退保证（[ADR-0100](../docs/adr/0100-服务端不校验变化明细的父行.md)）。

客户端第一次同步时先拉取这个账号已有的全部提交并在本机应用，拉取时记下被远端提交触及过的表与主键，只把云端还没有的行作为一份或几份基线提交上传，全新设备不上传任何内容，之后只推送新提交，取舍见 [ADR-0023](../docs/adr/0023-首次同步上传基线.md) 与[改进方案 3.6](../docs/数据版本系统对照git的改进方案.md)。基线提交的来源记为 `system`、动作写“首次同步基线”，服务端与其他提交一样只做校验和保存，不区分基线；本机提交编号不进入提交内容；同步位置存在客户端库里的 `revision_cursor`（`sync.pushed` 与 `sync.server_head`），每个账号和服务实例组合各用一份本机库，重新登录时打开原空间并从原位置继续增量同步。清除全部数据会重建当前空间的本机库，下一次同步从空库开始。整库恢复之后本机补记一条差异提交，下一轮同步跳过旧位置、只把恢复前后的差异推上去，两个位置收敛到当前服务端位置与本机 `HEAD`，恢复之前的改动不会再从旧位置拉回来。提交里引用的附件在推送之后先通过 `POST /v1/blobs/exists` 批量查询服务端已有的哈希再补传缺失附件、拉取之后按每批最多 8 个或 4 MiB 分批下载落库，服务端按内容寻址核对，业务行只保存哈希；拉取时某份附件返回 404 的处理见本节末段。同步空闲时客户端另通过快照登记 `asset_hashes` 或 `PUT /v1/sync/assets` 上报仍在引用的业务附件哈希清单，供服务端更新 `sync_asset_ref` 并在日志已经压缩之后按宽限期回收已被放弃的云端附件字节以释放配额（Z11）。同步推送与备份、附件上传共用按账号的写入速率，单条提交至多 2 MiB，单次请求至多 16 MiB，每账号提交序列预算为 256 MiB（由 `sync_state.bytes_used` 在推送追加与压缩事务内维护，每日定期维护核对重算一次，见 Z13）。超出请求大小返回 413 `payload_too_large`；超出序列预算时先按下一段的规则压缩，压缩之后仍然超出才返回 413 `storage_full`。`sync_commit_seen` 里序号早于 `trimmed_through` 且 `seen_at` 超过 30 天保留期的行由每日维护定期清理（Z14）。客户端按字节和条数分批推送。PostgreSQL 拉取在同一个 `REPEATABLE READ` 只读事务内读取同步状态与提交页，避免并发压缩或清空拆开两次快照，并在返回前再次校验首条序号等于 `position+1`（不等时按已压缩拒绝）；SQL 先按 `pg_column_size` 与元数据累计预算及条数选出连续页，存储层在 `json.Unmarshal` 之前按未压缩字节再次截断超预算的后续行，`trimPullBytes` 保留为最后一道精确校验。客户端以下一页起点之前的最后一个序号继续读取；页预算至少容纳一条提交，配置低于单条提交的 2 MiB 上限时装配处把值抬到 2 MiB，避免每一页都裁成空页而永久返回 413。如果游标的下一条旧提交单独就超出页上限，接口返回 413，由已备份本机数据的用户清除云端序列后重新上传基线。

每条提交还可以带一个可选的 `state_digest`（[改进方案 3.5](../docs/数据版本系统对照git的改进方案.md)）：客户端在推送完成、本机没有待推送提交的那一刻，把当前整库摘要附在最后一条提交上，摘要是全部业务行按“表名、主键、规范化整行”做 SHA-256 再求和的多重集哈希，64 位小写十六进制。服务端原样保存、不解析也不校验，拉取时原样带回；没有带摘要的提交在响应里不出现这个字段。其他设备拉到最新一条带摘要的提交、并且自己也没有待推送提交时比较本机摘要，不一致就在账号页显示“本机与云端不一致”并给出两个修复入口，同时写一条诊断记录；字段对旧客户端可省略，两者仍能互相收发提交。

服务端的提交序列可以压缩，压缩的基准是一份客户端上传的快照（[ADR-0043](../docs/adr/0043-服务端快照登记与提交序列压缩.md)）。已经同步到某个位置、没有待推送提交的设备，把当前投影按检查点格式压缩之后走 `PUT /v1/blobs/{sha256}` 当作附件上传，再用 `PUT /v1/sync/snapshot` 登记“序列 N 的快照是附件哈希 X、整库摘要是 D”。登记时 `seq` 必须在 1 与当前 head 之间，两个哈希都是 64 位小写十六进制，`sha256` 必须是这个账号已经上传、大小不超过单个附件上限的附件；位置比已经登记的快照小时返回 409，`extra.snapshot_seq` 给出当前位置，相同位置按幂等重试接受并刷新指针。服务端只保存最新一份快照指针，被替换下来的旧指针不再引用，附件字节的处理见本节最后一段与[表结构](#表结构)。

登记快照时服务端顺带压缩一次：快照位置及之前、服务端收到时间早于 `ZHIXIN_SYNC_COMPACT_KEEP`（默认 168 小时）的提交删除，保留下界 `earliest_seq` 跟着推进，它表示第一条仍然可以拉取的序号，没有删除过提交时为 1。`GET /v1/sync/head`、`GET /v1/sync/snapshot` 与 `GET /v1/sync/commits` 的响应都带 `earliest_seq` 与当前快照指针 `snapshot`（`seq`、`sha256`、`digest`、`created_at`），`GET /v1/sync/head` 另带压缩开关 `compact`，客户端据此判断要不要先下载快照、要不要上传快照。推送让账号超过 256 MiB 的提交序列预算时，服务端先做一次压缩：有快照就删掉快照位置及之前的全部提交，这一次不按保留期过滤，重新计算之后仍然超出才返回 413 `storage_full`；没有快照的账号维持原来的行为。这里的 256 MiB 只算提交序列与去重表的行，快照附件按附件配额单独计，两者不重复占用。

删除提交之前有两道检查（[ADR-0047](../docs/adr/0047-快照附件回收与压缩前的客户端门槛.md)）。`ZHIXIN_SYNC_COMPACT` 默认关闭，关闭时 `head` 的 `compact` 为假、客户端不上传整库快照，登记快照只写指针、预算压力也不删提交，仍然超出预算就返回 413 `storage_full`；打开之后还要看设备名册，账号最近 `ZHIXIN_SYNC_DEVICE_ACTIVE`（默认 720 小时）内出现过的设备里，只要有一台没有声明 `snapshot` 能力，两条删除路径都只写指针，不删提交，名册里没有任何设备时按可以压缩处理。常规压缩在保留期与快照位置之外还有第三条门槛：不越过同一活跃窗口内设备的最小 `synced_seq`，窗口之内落后的设备因此不会被压缩甩到 410；预算压力下的压缩不看这一条（[ADR-0054](../docs/adr/0054-数据版本位置标记补强.md)）。两端与开关的先后因此是：先部署会声明 `compact` 的服务端，再升级所有设备，最后打开开关；开关打开之前客户端不产生快照附件，“所有设备先升级”这一条由声明与名册共同保证。

业务附件按引用清单回收还要晚一步（[ADR-0047](../docs/adr/0047-快照附件回收与压缩前的客户端门槛.md)）：`PUT /v1/sync/assets` 与快照登记的 `asset_hashes` 总是整组替换 `sync_asset_ref` 并清除仍在清单里的附件的回收标记，但只有 `earliest_seq` 大于 1 时才把不在清单里的附件记成待回收。清单来自客户端当前投影与本机保留的历史，用户清理本机历史或裁剪之后清单会少报；日志还从第 1 条起保留时，任何一台新设备都要回放全部提交，只被更早提交引用的附件因此不能删。压缩之后仍可能出现一份 404：压缩点之后的提交引用过后来被用户删掉的附件。客户端对此不整批失败：`GET /v1/blobs/{sha256}` 返回 404 的那一份不落库，引用它的变化去掉引用之后照常应用，材料行的文件名与文件哈希成对置空、消息的图片数组只去掉缺的那几项，同时记一条 `cloud_sync_asset_missing` 诊断；这一轮不比较整库摘要，因为差异来自附件缺失而不是并发修改。快照重建不走这条降级：整库导入缺一份附件就导不进去，客户端直接说明缺了几份，让用户换一台还留着完整历史的设备重做一次。

客户端的拉取位置落在已经删除的区间时，接口返回明确的错误：`after + 1 < earliest_seq` 说明客户端要的下一条提交已经删除，`GET /v1/sync/commits` 返回 410，`code` 是 `history_compacted`，`extra` 给出 `after`、`earliest_seq`、`head` 与 `snapshot_seq`、`snapshot_sha256`、`snapshot_digest`。客户端按 `snapshot_sha256` 下载快照附件、导入本机、把同步位置改成 `snapshot_seq`，再把未推送的本机提交在快照之上重放，服务端的序列与快照本身不变。`after` 恰好等于 `earliest_seq - 1` 时照常增量返回；`after` 为 0 而保留下界大于 1 的首次同步同样返回 410，新设备应当先读 `head` 或拉取响应里的 `snapshot` 再下载。快照附件与业务附件共用账号附件总量配额；被替换下来的旧快照在宽限期之内继续计入配额，过了 `ZHIXIN_SYNC_SNAPSHOT_GRACE`（默认 24 小时）由下一次登记顺带删除对象存储字节与附件索引行，让位标记就是 `attachment.orphaned_at`，多台设备交替登记时账号占用因此有上限；客户端侧已经接入（[ADR-0046](../docs/adr/0046-客户端按快照浅克隆与重新克隆.md)）：首次同步按 `earliest_seq` 与快照做浅克隆，增量拉取遇到 410 时按快照重新克隆，服务端在 `head` 里声明压缩打开时空闲时把当前投影登记为快照。快照登记由已经同步到当前服务端位置、且没有待推送提交的客户端在同步收尾时做，同位置或更新位置已有快照时客户端跳过；服务端在收到第一份登记之前不删除任何提交。

清空一个账号的云端数据走 `DELETE /v1/cloud`：依次删除全部备份、提交序列、附件索引与对象存储里遗留的字节，可重复调用，失败之后重试从剩下的部分继续，返回 204。清除期间这个账号的写入请求返回 409 `conflict`，账号、会话与本机数据保留；下一次同步重新上传基线。互斥状态保存在进程内，服务端按单实例部署时覆盖全部写入入口（推送、附件上传、备份、快照登记、命名版本与设备别名），会写设备名册的读接口（`GET /v1/sync/head`、`GET /v1/sync/commits` 与 `GET /v1/sync/devices`）同样参与这把互斥：一份这样的请求在途时清除返回 409，清除进行中它们照常返回读取结果，只是跳过名册更新，因此不会在提交序列清空之后把设备行写回去。进程中途退出之后没有数据库标记可以接管，由用户重新发起一次 `DELETE /v1/cloud` 从剩下的部分继续；从崩溃到重试之间另一台设备推送的内容会在重试时一并清除。旧的 `DELETE /v1/sync/commits` 与 `DELETE /v1/backups` 仍然分别可用，只清空提交序列或备份，客户端设置页的“清除云端数据”改用 `DELETE /v1/cloud`。删除账号本身走 `DELETE /v1/me`，需要重新提交密码，删除之后账号、会话与云端数据一并消失。

同步请求还会维护账号的设备名册（[ADR-0048](../docs/adr/0048-设备名册与提交来源的别名.md)）。`GET /v1/sync/head`、`GET /v1/sync/commits`、`POST /v1/sync/commits` 与 `PUT /v1/sync/snapshot` 接受可选的 `X-Device-Id`（不超过 64 字符）与 `X-Sync-Capabilities`（逗号分隔的小写能力名，当前只有 `snapshot`），服务端按能力头整组替换这一台设备的快照能力、按请求推进设备位置，能力或位置确实变化时才更新最近出现时间，没有变化的一轮同步不写名册；别名保持用户设置的值。没有 `X-Device-Id` 的推送按提交里的设备标识补一行，快照能力、位置与别名都留空，旧版本客户端因此也会出现在名册里。带设备标识的拉取请求把 `after` 记成这台设备的 `synced_seq`，推送请求按 `base_seq` 推进它，确有新提交写入时再推进到当前 head，整批重放不推进到 head，任何情况下都不超过当前 head（[ADR-0054](../docs/adr/0054-数据版本位置标记补强.md)）。`GET /v1/sync/devices` 接受同样的两个头，先按请求更新名册再按最近出现时间倒序返回最多 50 条，刚登录、还没同步过的设备打开账号页时因此也能看到自己；`PUT /v1/sync/devices` 修改一台已知设备的别名，别名去掉首尾空白之后 0–64 个字符、空串表示清除，未知设备返回 404 `not_found`。名册随清除云端数据与删除账号一起清空，压缩门槛读的就是这份名册。

命名版本（[ADR-0054](../docs/adr/0054-数据版本位置标记补强.md)）走 `GET /v1/sync/refs` 与 `PUT /v1/sync/refs`：前者返回本账号全部命名版本，墓碑一并返回；后者请求体是两种形状之一，写入时带 `name`、`commit_uid` 与可选的 `note`，删除时带 `name` 与 `delete: true`。后写覆盖先写，不记冲突；名字先做 NFC 规范化，规范化之后最长 30 个字符，未删除的名字每账号最多 200 个，超限返回 400 `invalid_request`。名字已经是墓碑时，比删除时间更早的写入不会让它复活，返回的仍是墓碑。服务端不核对 `commit_uid` 是否存在，也不为命名版本保留被压缩的提交，所以服务端压缩之后新设备上的名字可能只剩标签；这两条接口与其它写接口一样要求登录，清除云端数据期间返回 409。

两台设备的走查在 2026-11-18 按这套协议完成了一遍，用例是 [sync_walkthrough_test.go](internal/server/sync_walkthrough_test.go)，用同一个账号的两次登录模拟两台设备：设备 A 以 `base_seq=0` 上传基线；设备 B 拉取 `after=0`、应用之后推自己的编辑；两台设备交替拉取与推送；两台设备基于同一个 head 修改同一行时，先到的成功、后到的得到 409 与最新 head，后到的设备拉取之后在本机应用为新的提交再推；丢失响应之后用同一个 `uid` 原样重推，head 与历史都不变、响应里的 `seqs` 回原来的序号；设备 A 上传附件之后设备 B 按哈希检查并取回；`DELETE /v1/sync/commits` 之后两台设备都从 0 重新上传基线。走查确认了本节写的规则：服务端只保证序列线性、不合并字段，同一字段并发修改时后到达的覆盖先到达的，被覆盖的值留在提交历史里，可以从数据版本页找回；真机上的两台设备走查仍待内测阶段补做。

## 附件与备份的字节

整库备份是客户端导出的 zip 原样保存，服务端只核对 `X-Content-SHA256`、`schema_version`（必须等于 `ClientSchemaVersion`）与大小，不打开内容。附件走 `/v1/blobs/{sha256}` 与 `/v1/blobs/exists`，路径里的 `sha256` 就是内容的哈希：`PUT` 把请求体写到临时文件并计算哈希，与路径一致才保存，`POST /v1/blobs/exists` 一次接受最多 1000 个哈希（请求体不超过 128 KiB）并从 `attachment` 索引返回当前账号已存在的子集，供客户端在同步上传前替代逐个 `HEAD` 检查，单条 `HEAD` 仍保留给快照登记等单对象检查，`GET` 取回原始字节，客户端拉取时每批最多 8 个或 4 MiB 分批落库；客户端另在同步空闲时通过 `PUT /v1/sync/assets`（或快照登记的 `asset_hashes`）提交当前仍在引用的业务附件清单，服务端整组替换 `sync_asset_ref`，并在日志已经压缩（`earliest_seq` 大于 1）之后据此为已被放弃的附件登记 `orphaned_at`，宽限期到期后连同对象存储字节与索引行一并删除以释放配额，账号总量配额按未删除的 `attachment` 行计算。两者都按账号隔离，键分别是 `backups/<账号>/<id>.zip` 与 `attachments/<账号>/<sha256>`，删除账号时按前缀清理；附件在同一个账号里按内容去重，不同账号之间不共享对象，因此 `HEAD` 与批量存在查询都不会泄露别的账号有没有传过同样的内容。

设置了 `ZHIXIN_S3_ENDPOINT` 时用 S3 兼容存储，没设时写到 `ZHIXIN_BLOB_DIR`，不设数据库时用内存实现。第一套实例与桶在同一个地域，生产配置用内网端点 `oss-cn-beijing-internal.aliyuncs.com`，服务端到对象存储的流量不占公网带宽、也不产生外网流出费用；本机联调与跨地域的实例用公网端点，取舍与实测见[运维手册](运维手册.md#417-对象存储走内网端点)。上传的请求体先落到系统临时目录再入库，单份备份与附件的默认上限分别为 256 MiB 和 32 MiB，两个上传入口在读取请求体之前按单次上限预留临时空间，单个服务进程合计最多预留 1 GiB，用尽时返回 429。启用 PostgreSQL 的实例要求至少一种登录方式已经确认之后才接受同步、备份和附件写入，没有任何已验证方式时返回 403 `contact_unverified`。字节目前仍经 `zhixin-api` 转发；2026-12-01 定为上传经服务端、下载直连对象存储，形态与实测见 [ADR-0016](../docs/adr/0016-对象存储与附件接口.md)。设置了 `ZHIXIN_S3_REFERER` 时每个发往对象存储的请求都带上这个 Referer，bucket 的防盗链白名单因此只需要放站点域名；SDK 调用带 `Authorization` 本来就不受 Referer 校验，统一带上是为了换成预签名、STS 这类不带 `Authorization` 的路径时行为不变。

附件另有账号总量配额。每写入一个新对象之前，服务端按 `attachment` 表核对这个账号已用的字节数加上本次大小是否超过 `ZHIXIN_MAX_ACCOUNT_ATTACHMENT_BYTES`（默认 2 GiB），超过时返回 413 `storage_full`，`extra` 里带 `used_bytes` 与 `limit_bytes`，客户端提示用户清理附件或换一个账号；同一账号重复上传相同内容命中同一个对象与同一行索引，不重复计入总量。配额与用量读的是 `attachment` 索引，每次上传成功时同时写索引行；历史上只按对象前缀写入过字节、没有索引行的实例已随 schema 32 重建库清空，回填命令与 `ListAttachments` 查询一并删除（[数据库结构过度设计审查](../docs/数据库结构过度设计审查.md) 的 V6）。

备份的元数据与字节分两步写：备份上传先写对象再写行，附件上传先写索引行再写对象，删除与保留裁剪先删行再删对象，中断时只会留下没有元数据的对象，不会出现列表里有、下载失败的记录。删对象失败或请求被取消时，待删的 id 已经从库里消失，重试拿不到它们，所以服务在 `ZHIXIN_RECONCILE_ENABLED` 为 `1`（默认开启）时按 `ZHIXIN_BACKUP_RECONCILE_INTERVAL`（默认 24 小时）对账一次：在确认账号表或对应索引表非空后，分别列出 `backups/` 与 `attachments/` 下的对象，对 `backup` 与 `attachment` 表里查不到对应行且写于一小时之前的遗留对象，在每前缀单次不超过 100 个且不超过列出对象 5% 的上限内先移入 `quarantine/<日期>/<原键>`，满 7 天后再由对账循环删除并写结构化日志；超过上限时只写警告日志等待人工确认，一小时宽限期内的对象与 `.part-*` 临时文件不会提前移动。

反方向的维护（索引行在、字节不在）受同一个开关控制：附件上传先预留索引行、再写字节，进程在两步之间退出、或者回滚时查对象也失败，会留下一行而没有对象，而 `POST /v1/blobs/exists` 只看索引行，客户端因此不再补传，这份附件在本账号内下载不到、配额还一直计着。服务每六小时取一批创建超过一小时的行核对对象是否存在，只对确认不存在的行删掉索引行并释放配额；本轮检查不足 20 行、缺失超过列出行的 5%，或者对象存储回的是暂时性错误时一行都不动，只写日志等人工核对，避免对象存储指错桶、库连错时把索引成批删掉。

## 登录方式验证与找回密码

账号与登录方式分开放：`app_user` 只保存密码，邮箱这类联系方式在 `user_identity` 各占一行，取舍与代价见 [ADR-0038](../docs/adr/0038-账号与登录方式分开.md)。`kind` 的 check 约束已经写好 `email`、`phone`、`wechat` 三种，代码现在只写 `email`，注册与登录遇到识别出的手机号或微信按 `invalid_request` 拒绝。

注册分两步：先调用 `POST /v1/auth/register/verification` 向要注册的邮箱发一枚六位验证码，再用 `POST /v1/auth/register` 带上 `code` 与密码完成注册。两步的请求体都用 `identifier` 表示登录方式的值，服务端按值的形状识别种类并规范化：含 `@` 的按邮箱、转小写之后按 RFC 5322 的简单地址校验，符合可选加号加 6 至 20 位数字的按手机号，其余是无效输入。同一条联系方式已经登记时发码与注册都返回 409 `identifier_taken`，已经登记过的邮箱不再发信；注册时验证码不对、过期、输错次数过多或没有发过返回 400 `invalid_code`，账号不写入也不返回令牌（[ADR-0105](../docs/adr/0105-注册时要求邮箱验证.md)）。

内测期间注册还受邮箱后缀限制：`ZHIXIN_REGISTER_EMAIL_DOMAINS` 列出允许的域名，默认只有 `bupt.cn`，按 `@` 之后的完整域名精确匹配，其他后缀在发码与注册两步都返回 400 `email_domain_not_allowed` 并在 `extra.allowed_domains` 带出清单。限制只作用于注册，登录、找回密码与已有账号的云端写入照旧；公测开放注册时把这个变量设成 `*` 并重启，取舍见 [ADR-0085](../docs/adr/0085-内测注册限定学校邮箱.md)。

登录有两种方式：密码与邮箱验证码。`POST /v1/auth/login/verification` 给已经登记过的邮箱发一枚登录验证码，邮箱还没有注册时返回 404 `not_found` 并且不发信；`POST /v1/auth/login/code` 用邮件里的六位数字换一组令牌，验证码不对、过期、输错次数过多或账号不存在都返回 400 `invalid_code`，成功之后那一枚立即作废，这种登录方式还没有确认时一并确认，旧账号因此满足托管额度与云端写入的门槛。登录验证码在 `auth_code` 里与确认登录方式、找回密码各占一行（`purpose` 取 `login`），三种用途的验证码不能互相替代，重新发送只覆盖同一用途的那一枚（[ADR-0106](../docs/adr/0106-登录支持邮箱验证码.md)）。

注册成功时账号与它的邮箱登录方式一起写入，登录方式的 `verified_at` 就是注册时间，`GET /v1/me` 返回的 `verified` 为 `true`：注册验证码已经证明这枚邮箱由注册者持有，新账号从创建起就满足托管额度与云端写入的门槛。注册接口是公开的，除按来源地址限流外还有实例级上限（`ZHIXIN_REGISTER_GLOBAL_RATE` 与 `ZHIXIN_REGISTER_GLOBAL_BURST`），超限时在解码请求体与哈希之前返回 429，换地址也不能把账号刷满库。内测之前创建、仍没有任何已验证登录方式的旧账号继续按 `ZHIXIN_UNVERIFIED_KEEP_DAYS`（默认 7 天）由每日清理删除，登录方式、会话与验证码一并清掉，这一段只兜住历史数据，新注册的账号不会落进未验证状态。

`POST /v1/me/identities/{id}/verification` 给指定的登录方式发一条六位数字验证码，`POST /v1/me/identities/{id}/verification/confirm` 用它把这条登录方式标为已确认；`id` 取自 `GET /v1/me`，只认当前账号名下的登录方式，别人的编号返回 404。已经确认过的再次请求直接返回 204，不重复发信。

`POST /v1/auth/password/forgot` 向账号登记的登录方式发送重设验证码，尚未确认的联系方式也可找回账号。`POST /v1/auth/password/reset` 在同一事务中消费验证码、确认收到验证码的那种登录方式、更新密码并撤销全部旧会话与全部模型代理密钥（[ADR-0063](../docs/adr/0063-模型代理接入密钥.md)）。发信按登录方式分发：现在只有邮箱走 SMTP，没有对应发送方的 kind 返回 501 `not_implemented`，发送通道没有配置时返回 503。两种验证码共用按 `kind:identifier` 的令牌桶，每 24 小时补充 4 枚，最多积存 4 枚。

验证码默认十分钟过期，同一种登录方式同一用途一分钟内只能发一次，输错超过五次就作废；库里只保存 HMAC-SHA256，密钥来自 `ZHIXIN_CODE_SECRET`，不保存六位数字本身。发信走 `ZHIXIN_SMTP_*` 配置，启用后台、数据库或收款的实例必须配置 SMTP 才能正常启动，普通内存联调未配置发信时这两个接口返回 503。`ZHIXIN_MAIL_LOG=1` 只用于本机联调，会把邮件正文写进日志，生产不能打开。确认登录方式、找回密码与重设密码的接口另按登录方式、来源地址与联系方式限流，参数见下表的 `ZHIXIN_CODE_*`；`POST /v1/auth/register/verification` 与 `POST /v1/auth/login/verification` 这两个公开入口只受 `ZHIXIN_AUTH_*` 的按来源地址桶、收件地址预算与实例发信总量约束，不经过 `ZHIXIN_CODE_*` 的那两个桶。

发信总量按实例控制：除了按地址与按收件地址的桶，所有发信再共用一个桶（`ZHIXIN_MAIL_GLOBAL_RATE` 与 `ZHIXIN_MAIL_GLOBAL_BURST`），换大量没有注册过的邮箱地址也绕不过去，超限返回 429 并带 `Retry-After`。桶的默认值按 SMTP 服务商免费额的保守值定，部署时按实际通道调整。每次发信同时占用的 SMTP 连接数不超过 `ZHIXIN_SMTP_MAX_CONCURRENT`，超出的请求排队而不是拒绝。连接失败、超时、4xx 这类临时失败按 `ZHIXIN_SMTP_MAX_ATTEMPTS` 重试，间隔为 1 秒与 3 秒，服务商在响应文本里给出 `Retry-After` 时取较大者，等待超过 `ZHIXIN_SMTP_MAX_RETRY_AFTER`（默认 30 秒）就直接放弃这次发送并把验证码作废，不把请求挂住。连续三次临时失败之后整体暂停发信，暂停从 30 秒起翻倍、最长 5 分钟，暂停期间请求返回 429 而不是 503，发信恢复之后计数归零；请求取消不计入临时失败，用户关掉页面不会触发暂停。

## 模型代理

客户端的模型调用只有“知新服务”一条路径：对话的线格式固定为 Responses（`POST <服务地址>/v1/llm/responses`），地址前缀是 `<服务地址>/v1/llm`，用访问令牌代替 key，客户端已按 Responses 组装请求与读取 SSE 事件（[ADR-0052](../docs/adr/0052-客户端改用OpenAI现行请求格式.md)）；客户端不再提供自填 key 直连提供方，自 2026-11-22 起用户不能绕开服务端调用模型（[ADR-0050](../docs/adr/0050-客户端统一为知新服务.md)）。服务端按请求里的 `model` 查路由表，核对这个账号当天这一类模型的用量是否低于额度，然后把 `model` 换成路由选中的来源侧模型名、换上这个来源的 key 转发，流式响应按事件边界逐块刷新，可转交的提供方错误由客户端读取。正文增量另按每秒约二百四十个字摊开到稳定节奏，来源一次读回多个增量时不再让它们同时出现；来源自己的间隔让节奏追上之后摊开额度重新可用，连续追赶期间额外等待不超过二百毫秒，事件内容、顺序与数量都不改（[ADR-0116](../docs/adr/0116-流式正文增量按稳定节奏下发.md)）。路由表只来自管理后台配置的来源与模型（`llm_provider`、`llm_model`、`llm_route` 三张表），没有环境变量来源（[ADR-0035](../docs/adr/0035-模型来源只保留后台配置.md)）；没有配置任何模型时聊天与嵌入接口返回 503。后台里的来源、模型与路由只由管理员维护，用户看不到也改不了，客户端的“知新服务”指的就是这个代理入口，与管理员配了几家上游无关，换上游或换模型都在后台完成，客户端不用发版。

一个对外模型可以有多条路由，请求按优先级从小到大尝试，最多执行 `ZHIXIN_LLM_MAX_ATTEMPTS` 次。请求声明了 `tools` 或输入里带图片时，服务端先排除没有对应能力标记的路由：一条都没有时回 502 `upstream_failed`，说明缺的是图片输入还是函数调用，不把请求发到读不了它的来源上。连接建立失败或 HTTP 401 会跳过本次请求中同来源的其他候选，模型响应异常只影响对应路由。冷却期间暂停普通请求，冷却到期后每个来源或路由只允许一次并发试探，完成有效请求后恢复常规分流。首段正文或一项工具调用开始转发时由原路由收尾，流式完成、未完成和失败的判定见 [ADR-0059](../docs/adr/0059-模型路由按故障范围切换与恢复.md)。

客户端通过请求头 `X-Zhixin-Session-Id` 发送最长 64 字节的稳定标识，讨论的追问、工具步骤、重试和无工具兜底共用讨论标识，同一次学习计划生成的各批次共用本次生成的标识。服务端按账号散列标识，再结合权重排列同一优先组内的候选，因此只要首选来源可用，同一会话就能优先向它发送请求，上游也有机会复用已经处理过的前缀。如果聊天请求未带有效的知新标识，服务端依次检查第三方会话头与请求体的 `prompt_cache_key`，再按账号和标识生成同样的散列键。各会话头的取值顺序与长度限制见 [Responses 接口契约](api/openapi.yaml)。没有有效标识时，服务端使用账号与首条用户消息的散列值排列候选，没有可用的首条用户消息时继续按权重随机排列。首次尝试失败、由后面的来源接住这轮请求时，服务端按调度键、对外模型与用途记住接手的路由，十分钟内同一讨论继续调用同一模型时优先使用这条路由，已经恢复的主来源因此不会在下一轮追问时马上把请求接回去，备用来源上已经热起来的前缀还能继续用；接手的路由被停用、进入冷却或缺少本次请求需要的能力时，仍按原顺序落到下一条候选，十分钟之后回到按会话与权重排列。接手记录只在代理进程内保存。取舍见 [ADR-0060](../docs/adr/0060-一轮回答的预算与按讨论分配来源.md)。

转发对话时，服务端向 `opencode.ai` 及其子域发送 `x-opencode-session`，向 `api.commandcode.ai` 的 Responses 请求写入 `prompt_cache_key`，两者都使用按账号散列的调度键。DeepSeek 官方按提示词前缀自动缓存，知新转发时省略会话字段。OpenCode Go 要求对话请求带会话标识，因此在没有调度键的请求和后台“测试模型”中使用固定值 `zhixin-probe`。

接入密钥可以在 Responses 请求中使用字符串 `input`，也可以用 `thinking`、`reasoning_effort`、`max_completion_tokens`、`max_tokens` 或文字与 JSON 对象的 `response_format` 补充对应的 Responses 字段，转换顺序见 [接口契约](api/openapi.yaml)。服务端对每条候选路由分别处理请求，例如转发至 DeepSeek 官方时按其定义换算推理强度，并移除该来源忽略的推理摘要、篇幅提示与并行工具开关，因此故障切换后，下一条路由仍会收到它所支持的原始选项。[DeepSeek Responses](https://api-docs.deepseek.com/guides/responses_api/)

客户端在请求头 `X-Zhixin-Round-Budget-Ms` 里带这一轮剩下的时间，单位毫秒，从用户发出提问开始计算，工具调用后的后续请求沿用同一份预算。服务端按 `ZHIXIN_LLM_ROUND_BUDGET_MAX` 截断这个值，再把它用作整段回答、流式空闲等待与每次尝试等待首个有效输出的时限；候选还有多条时，等待首字的份额按还能尝试的候选数平分，所以首发与备用都落在同一轮预算内，不会出现客户端先结束等待、服务端还在等下一条来源的情况。一次尝试在首字时限内没有响应头时换下一条候选；响应头、心跳或开场事件已经到了、首段正文还没有到的时候，服务端先把这段先行事件暂存起来，这一阶段上游断开或超时同样换下一条，客户端看不到换路的过程。非思考类先行事件暂存受首字时限与 1 MiB 两个上限约束，思考增量超出 1 MiB 时清除已暂存思考事件并保留开场事件继续等待首字，超过扫描上限仍无有效输出时按专门错误换路且不累计路由失败计数；非思考类先行事件只有开场内容、没有可用正文或完整函数调用且达到 1 MiB 时结束该次尝试并选下一条候选；交付前收到上游失败或空回答也按同一规则处理，已有用量照常结算。首段正文、拒答或一项完整函数调用交付之后，这次流绑定当前来源，后续转发用 256 KiB 有界队列解耦读取与下发、节奏等待响应取消与写期限并按 `ZHIXIN_LLM_STREAM_HEARTBEAT_INTERVAL` 在事件间隙补发 `: keepalive\n\n` 心跳，后续中断由客户端保存已经收到的部分（[ADR-0119](../docs/adr/0119-流式链路取消、写期限、心跳与首字思考暂存.md)）。达到输出上限时交付截断结果。这一轮预算在没有任何来源交付有效输出之前用完时，服务端中断上游请求并回 504 `upstream_failed`，客户端据此结束这一轮并给出重试入口；候选在交付有效输出之前全部失败、又没有可以转给客户端的上游状态时，代理回 502 `upstream_failed`，并在 `extra.reason` 写 `candidates_exhausted`。没有带这个请求头时（旧客户端与管理端探测）只按本机时限执行。

用访问令牌调用对话时，只接受以下 Responses 字段：`model`、`instructions`、`input`、`max_output_tokens`、`temperature`、`top_p`、`store`、`stream`、`tools`、`tool_choice`、`parallel_tool_calls`、`reasoning` 与 `text`，其余字段直接回 400，`input` 必须是数组。服务端接受 `prompt_cache_key` 作为会话标识，并按前述规则为来源生成对应字段。服务端也接受 `prompt_cache_retention`、`prompt_cache_options`、`service_tier` 与 `include`，在转发前移除这些字段，由服务端与来源决定缓存保留与服务档位，当前来源默认返回 `include` 所请求的推理内容。`store` 可以出现在请求里，服务端一律改写成 `false`，也不保存会话，客户端每一轮都发完整上下文。客户端不再发送 `temperature` 与 `top_p`，管理端的探测与排查仍可带这两个字段。用访问令牌调用时，输出上限取 16 到 32768，与客户端 `buddyMaxOutputTokens` 的上限一致，省略时使用 4096，超出范围时返回 400 `invalid_request`。

用接入密钥调用时，`model` 与 `input` 必填，其余字段可省略，例如省略 `stream` 时返回非流式响应。服务端先处理兼容字段，当输出上限仍然缺失、为 `null` 或无法解析为整数时使用 32768，整数超出 16 到 32768 时取最近的边界，并在转发前删除无法识别的字段。嵌入接口对两种凭据均按严格口径校验，具体决定见 [ADR-0082](../docs/adr/0082-接入密钥的模型调用按放宽的校验口径.md)。

每次尝试按请求里的文字与图片估算输入，口径与客户端 `estimateLlmTextTokens` 相同，图片每张按 2048 计；输出按 4096 与请求上限的较小值预留，然后按 `usage.total_tokens` 结算，缺少 `total_tokens` 时按 `input_tokens` 与 `output_tokens` 相加。流式响应从 `response.completed` 事件里的 `usage` 取用量，拿不到时按输入估算与已经转出的输出估算结算；流式请求收到 2xx 的整段响应时先读正文再决定，带 `usage` 就按 `usage` 结算，能解析成 Responses 响应对象就按正文估算输出，页面、错误体与没有读到正文的尝试仍记 0；来源明确拒绝、连接没有建立与首个有效输出之前的失败记 0，都不再沿用预留量（[ADR-0070](../docs/adr/0070-额度预留与失败结算口径.md)）。来源拒绝请求时，日志记一条 `模型来源拒绝了请求`，带请求编号、来源编号、上游模型、状态码与错误体的前 300 字节；这句只说明来源为什么拒绝，请求内容与响应正文仍然不记录，客户端收到的仍是 `upstream_failed`。嵌入按输入字节预留，结算只认来源报告的用量：连接没有建立、来源拒绝、响应读不出来，以及回了 2xx 却没有带回 `usage` 的批次都记 0，输入字节的估算只进路由统计的估算列，换路由时不按估算追补（[ADR-0084](../docs/adr/0084-聊天与嵌入共用积分.md)）。额度默认值只是占位，实际数字待内测用量出来之后再定。

嵌入走 `POST /v1/llm/embeddings`，请求与响应是 OpenAI 的格式，`input` 只接受字符串或字符串数组，单次最多 `ZHIXIN_LLM_EMBEDDING_MAX_INPUTS` 条，客户端在语义索引页选“知新服务”时，`RemoteEmbeddingClient` 每次请求前取 `<服务地址>/v1/llm` 与当前访问令牌，模型从列表里 `kind` 为 `embedding` 的项中选。路由的 `max_batch` 大于 0 时，服务端按条数拆批，普通请求同时最多发出四批，试探时逐批发出，最后按原顺序合并并从 0 连续编号。一批出现可重试故障时，下一条路由重新执行整次请求，因此每次请求的向量都来自同一条路由。配置了维度时逐条核对向量长度，返回维度不符按路由故障处理，客户端请求的 `dimensions` 与配置不一致时返回 400。`GET /v1/llm/models` 的每一项带 `kind`（`chat` 或 `embedding`），嵌入模型配置了维度时带 `dimensions`。

嵌入只有一个来源，文档向量与查询向量都从这里计算，客户端不在本地计算任何向量（[ADR-0049](../docs/adr/0049-嵌入统一走百炼与查询向量也走云端.md)）。第一套实例的来源是阿里云百炼的 `BAAI/bge-m3`，在管理后台按下面的口径建一次即可：来源基础地址填百炼的 OpenAI 兼容端点，对外模型名写 `zhixin-embedding`（客户端默认取这个名字，与聊天模型 `zhixin-chat` 同一套命名），`kind` 选 `embedding`，`dimensions` 填 1024，路由的上游模型名与每批条数按来源侧的模型名与限额填写。对外模型名在所有客户端上统一，客户端的索引键与嵌入池里的对象键都以它为准，改名等于换一个向量空间，索引与池都不会命中。同一个对外模型下如果再加备用路由，也只能指向 bge-m3 的同一权重部署，服务端只核对维度、核对不了向量空间；混入别的模型或精调版本会让同一个索引里出现两套空间的向量，排序会错但不报错。具体步骤写在[运维手册](运维手册.md#5-常用操作)。

嵌入向量另有一个共享池，目的是消除换机、索引重建与模型在 A、B 之间切换时的重复嵌入与费用（[ADR-0030](../docs/adr/0030-服务端不建检索索引.md) 决定第 2、3 条）。池按对外模型与文本哈希建键，不含账号：同一段文本只有一份原文（`chunks/<文本哈希>`）与一份向量（`embeddings/<对外模型>/<哈希前两位>/<文本哈希>`），公共教材因此只付一次嵌入费用；账号维度只留链接，用来在清除云端数据与删号时回收只被这个账号用过的条目。客户端在自动同步开启、且这次是索引刷新时，给 `POST /v1/llm/embeddings` 带 `X-Zhixin-Embedding-Cache: 1`，服务端在嵌入成功之后先写原文与向量对象，再在同一个事务里写元数据与链接，重复写入不覆盖已有的向量；检索查询的嵌入不带这个头，未登录与同步关闭的用户因此不会留下派生数据；客户端没有其他嵌入来源，本机哈希不联网也不经过服务端。索引刷新先调 `POST /v1/llm/embeddings/lookup`，请求体是 `model` 与 `hashes`（UTF-8 字节的 SHA-256 小写十六进制，单次最多 `ZHIXIN_LLM_EMBEDDING_MAX_INPUTS` 条）；查找按池返回、不按账号过滤，命中返回小端序 FP16 的 base64 向量与 `dimensions`，全部未命中时 `vectors` 为空数组、不是错误，查找不消耗额度、不写 `llm_usage`。服务端的一条 SQL 先取出命中的元数据与字节数，再按哈希 32 并发打开对象；对象缺失按未命中处理，并删掉那一行元数据与链接，下一次嵌入重新建立。池随 `DELETE /v1/cloud` 与删除账号一起回收：先删这个账号的链接，再删没有任何链接的元数据行与两类对象，删除与代次在同一个事务里完成，清除之前发出、清除之后才落库的嵌入请求会因为代次对不上而放弃写入，清除成功的承诺不会因为在途请求而失效。上限是整个实例的字节数，由 `ZHIXIN_LLM_EMBEDDING_CACHE_BYTES` 控制、默认 8 GiB，写入之后按 `last_used_at` 删除最久未用的条目，对象按批删除。同名模型必须保持同一个向量空间：更换部署要换对外模型名，管理后台删除模型或改变维度时会先删掉这个模型的元数据、链接与对象，再保存或删除，旧名字再次出现时不会命中上一个向量空间的向量。查找命中与写入各记一个计数，按模型汇总进后台的路由统计，不记录文本与哈希。

账号没有任何一种已验证登录方式时，聊天与嵌入请求均返回 403 `contact_unverified`，这个检查默认启用，开发联调时可通过 `ZHIXIN_LLM_REQUIRE_VERIFIED_CONTACT=0` 关闭。每个账号同时最多 `ZHIXIN_LLM_CONCURRENT_PER_USER` 个托管请求，超出的请求在读取请求体之前返回 429。整个实例同时在途的请求还共用一份 `ZHIXIN_LLM_MAX_INSTANCE_BYTES` 的字节预算：请求体按声明长度的两倍（长度未知时按请求体上限）、非流式响应与嵌入请求按各自的上限在读进内存之前预留，占不到时同样回 429，实例内存因此不随账号数量上涨。聊天与检索查询按前台请求处理，材料导入、索引重建与补算按后台批次处理：客户端在嵌入请求上用 `X-Zhixin-Workload: batch` 标明后台批次，缺省与 `query` 都按前台处理。每个账号的后台请求最多占用并发上限减去 `ZHIXIN_LLM_FOREGROUND_RESERVED` 的名额、且至少保留一个，实例字节预算里后台批次最多占 `ZHIXIN_LLM_BACKGROUND_INSTANCE_PERCENT`，其余留给前台；占不到容量时后台批次同样回 429，由客户端保留已完成的批次并稍后重试，前台请求因此不会被导入挤掉。非流式响应超过 `ZHIXIN_LLM_MAX_RESPONSE_BYTES` 时按无效响应处理；流式响应超过同一上限时由代理结束转发，已经转出的内容照常交给客户端，客户端没有收到结束事件，按截断保留已收到的正文，这次结束不记来源或路由故障。流式响应的空闲时限与总时限分别由 `ZHIXIN_LLM_STREAM_IDLE_TIMEOUT` 与 `ZHIXIN_LLM_STREAM_TOTAL_TIMEOUT` 决定，两者都不超过本轮剩余预算，响应开始转发后，超时会中断当前来源并结束响应。账号的共享额度与实例当日总预算 `ZHIXIN_LLM_INSTANCE_DAILY_MICRO_YUAN` 任一用完都返回 429 `quota_exceeded`，响应里的 `extra.reason` 说明是账号免费额度与积分都用完（`account`）、积分不够这一次（`points`）、实例预算用完（`instance`），还是余额副本缺失或过期、服务端刚排了一次查询（`syncing`），客户端据此给购买入口或只说稍后重试（[ADR-0071](../docs/adr/0071-核销只读已结算用量与额度用完的原因.md)、[ADR-0073](../docs/adr/0073-余额副本的快照、刷新与放行原因.md)）。实例预算读的是 `llm_instance_usage` 里按自然日记的成本微元账本，只累计免费额度内的用量，超出免费额度、由积分承担的部分不计入，付费用量因此不会占掉给免费额度兜底的预算（[ADR-0070](../docs/adr/0070-额度预留与失败结算口径.md)）。删号与清空云端数据都不减少这本账，提供方已经计费的部分因此不会重新变成可用额度。最后一次上游尝试返回 429 时，代理按 429 `rate_limited` 返回并原样转出上游的 `Retry-After`，客户端据此提示稍后重试；其余上游拒绝仍按 `upstream_failed` 处理，两者都不带上游响应正文。

聊天与嵌入共用按账号计算的每日免费额度，额度以积分配置与展示（`ZHIXIN_LLM_DAILY_FREE_POINTS`，默认 40 分），额度判定时乘积分面值折成成本微元，并按自然日、用途与接入密钥分开记录到 `llm_usage`，因此两类请求共同占用额度，后台仍能核对各自的成本微元与原始 token。聊天与嵌入统一按选定路由的单价计算成本微元（见 [ADR-0072](../docs/adr/0072-计费按路由单价与成本折算.md)），服务启动校验与后台保存模型时要求已启用模型下的可用路由必须配置单价，运行时缺少单价的路由会拒绝执行（503 `unavailable`）；结算只认上游报告的用量，没有带回用量时记 0，输入估算只进路由统计；额度判定计入已结算成本与在途预留，核销与用量展示只读已结算成本，见 [ADR-0084](../docs/adr/0084-聊天与嵌入共用积分.md)。结算失败时这笔预留不会一直占着额度：失败当场记一条待补偿记录并补退一次，下一次请求之前与每十分钟一次的补查再各补退一次，退不掉的由每天一次的清理去掉两天之前的在途预留，见 [ADR-0086](../docs/adr/0086-结算失败的预留退回.md)。当天免费部分另记在 `llm_instance_usage`，与账号用量在同一个事务更新。管理员可以在账号管理页调整一份每日免费积分，覆盖值以积分保存在 `llm_quota.daily_points`（取值 1 到 1,000,000），默认取 `ZHIXIN_LLM_DAILY_FREE_POINTS`；改动从下一次请求生效，当天调低额度可能使当天已结算成本超出新上限并进入核销，因此额度调整宜在自然日切换后进行。`GET /v1/llm/quota` 返回当天已用积分（合计向上取整、分用途保留一位小数）、每日免费积分，开通收款后也返回已核销与可用积分；余额副本缺失时可用积分留空，见 [ADR-0073](../docs/adr/0073-余额副本的快照、刷新与放行原因.md)。

```sql
-- 调高或新建一个账号的每日免费积分
INSERT INTO llm_quota (user_id, daily_points, note)
VALUES ('<账号 id>', 100, '内测高频用户')
ON CONFLICT (user_id) DO UPDATE
SET daily_points = EXCLUDED.daily_points,
    note = EXCLUDED.note,
    updated_at = now();

-- 回到默认值
DELETE FROM llm_quota WHERE user_id = '<账号 id>';
```

用户自己的脚本或第三方工具不保存登录凭据，改用模型代理密钥（[ADR-0063](../docs/adr/0063-模型代理接入密钥.md)）。用登录令牌调 `POST /v1/me/api-keys`（请求体 `{"name": "脚本", "password": "当前密码"}`）签发一把：签发只凭访问令牌就能换一把不过期的密钥，所以与删号、清空云端数据一样要再提交一次当前密码，密码错误返回 401，连续输错超过按账号的失败预算时返回 429。响应里的 `key` 形如 `zx_` 加 32 位随机字符再加 4 位校验码，共 39 个字符，明文只出现这一次，库里只存 SHA-256；`GET /v1/me/api-keys` 列出编号、名字、前缀、是否撤销、创建时间与最近使用时间，`DELETE /v1/me/api-keys/{id}` 撤销一把，`DELETE /v1/me/api-keys` 撤销全部，撤销之后立刻失效，重复撤销单把回 404。密钥放在 `Authorization: Bearer <key>` 里，调用方式与访问令牌相同，但作用域只有 `/v1/llm` 下的五条模型接口，访问同步、备份、附件与账号管理一律回 403 `key_scope_denied`。额度、并发、实例预算与“登录方式已验证”的门槛都按账号算，密钥不单独记录额度，也没有单把密钥的额度或速率；密钥没有有效期，只能显式撤销，每账号最多保留 20 把有效密钥，上限在存储层与写入一起判定，并发签发不会突破，撤销超过 30 天的行由每日清理删除；重设密码与刷新令牌重放检测都会撤销这个账号的全部密钥，删号时随外键级联删除，用量按 `llm_usage` 的密钥列分开记，最近使用时间按十分钟粒度写入、进程内也跳过这十分钟内的重复写库，因此有十分钟的滞后。只用密钥的请求不计入账号日活。工具收到 401 时应当停止，不要照着客户端的方式刷新令牌。`api_key` 是新表，第一套实例上线这条改动时按 [ADR-0057](../docs/adr/0057-服务端改表清空重建.md) 在计划内停服重建库，重建会清空现有账号。

## 即刻收收款

共用的模型积分按支付宝「即刻收」直连模式的积分包卖出，见 [ADR-0067](../docs/adr/0067-聊天额度改走即刻收积分包.md)。商品、收费模式、档位与价格都在「即刻收」小程序里配置，审核发布之后把商品详情页的 `out_product_id` 填进配置；应用不能自己定价，也不能生成商品 ID。商品必须配置成 `billing_mode=QUANTITY` 且 `quota_unit=POINT` 的积分包，购买与核销只接受这种商品：单位不匹配时购买回 409，余额接口回 409，核销结果不按积分记账、也不写副本，日志写明实际的单位。三档的名称、价格与发放积分见 [00 第 7 章](../docs/00-产品定义.md#7-边界) 与 [ADR-0068](../docs/adr/0068-聊天积分包的档位与价格.md)，应用不保存价格，改档位只改小程序。概览接口与额度接口只返回积分，积分面值只留在服务端内部（`ZHIXIN_MICRO_YUAN_PER_POINT`），客户端结合每日免费积分把档位折算成可用天数、把当天用量按服务端给的积分显示，不向终端用户透出成本微元。网关、RSA2 签名与公共参数沿用支付宝开放平台的同一套应用凭证，`internal/payment` 的签名与验签是唯一实现，`internal/nowpay` 只按接口名提交 `biz_content`；网关错误沿 `ErrGateway` 包装出具体步骤（超时、连接、HTTP 状态、解析或验签），日志能看出卡在哪一步。

服务端用到五个接口：`charge.query` 查收费能力与档位，`quota.query` 查积分余额，`purchase.create` 取托管购买页链接，`quota.verify` 核销，`quota.refresh` 用原请求号查询核销结果。买断与时长包要用的 `purchase.consult` 没有接，因为商品按积分包配置。即刻收的响应把中文按 GB18030 回，请求里写 `charset=utf-8` 也不改，所以网关先验签再转码，调用方拿到的是 UTF-8；签名覆盖的始终是原始字节。

契约里只有三条接口：`GET /v1/me/model-quota-purchases` 返回商品状态与积分余额，`POST /v1/me/model-quota-purchases` 取购买链接（请求体带 `client_request_no`，同一个键重试复用同一张链接，换一次点击换新链接，不传键时服务端生成随机键），`GET /v1/me/model-quota-purchases/quota` 只查余额（[ADR-0074](../docs/adr/0074-购买入口按客户端请求号幂等.md)）。概览接口并行查商品与余额，商品能力在进程内缓存 60 秒；余额查不到时不回 503，而是照常返回商品与 `balance_unavailable=true`，客户端提示“暂时查不到余额”，见 [ADR-0073](../docs/adr/0073-余额副本的快照、刷新与放行原因.md)。支付宝的异步通知不再接收，`POST /v1/payments/alipay/notify` 已从契约删除；通知与查单处理器、Android 侧的 SDK 通道、订单表与钱包表都已删除，`internal/payment` 只保留签名、验签与网关调用。

`nowpay_charge` 保存积分核销流水，`id` 就是提交给即刻收的 `out_request_no`，结果未知时只能用它查询或重试；`nowpay_purchase` 保存购买入口请求，一行对应客户端的一次点击，按 `client_request_no` 幂等；`nowpay_balance` 保存积分余额的本地副本，额度预留按它放行。三张表的 DDL 见 [schema.sql](internal/store/schema.sql)。核销还配了两个后台任务：每十分钟一次的全局补查把创建超过五分钟、仍未终结的流水排进核销队列（每次五十条，按上一次尝试时刻轮转，反复失败的流水试过就排到后面，删号之后失去归属的行不取，它们补查不到结果；同一笔流水补查满一百次仍然没有结论时落成 `abandoned`，不再重试，见 [ADR-0089](../docs/adr/0089-补查按尝试轮转并设上限.md)），每天一次的维护任务按 `ZHIXIN_TIMEZONE` 记录当天的实例用量与流水状态计数，按账号核对上一自然日的应核销、已申请和已确认积分，再按保留期分批删除过期的购买入口（三十天）、终态流水（`succeeded`、`failed`、`abandoned` 与 `waived`）与失去归属又没有结论的流水（一百八十天），参数与核对语句见[运维手册](运维手册.md#411-即刻收积分包的上线与回滚)。

额度预留先看当天免费额度，聊天与嵌入在共享免费额度之外共用余额副本折成的成本微元（[ADR-0069](../docs/adr/0069-积分余额的本地副本与预留放行.md)）。余额查询通过 `quota.query` 获取余额，核销或补查在终态响应带剩余积分时也能更新副本。核销返回 `NOW_PAY_QUOTA_INSUFFICIENT` 时安排一次余额查询，查询成功后才按实际余额更新副本。`quota.query` 的响应带 `as_of_time` 时用它做副本的快照时刻，没有时用查询发起的时刻；`SUCCEEDED` 与 `FAILED` 带剩余积分时，快照时刻取响应给出的时刻与这次确认时刻里较晚的一个，刚确认的这一笔不会被算成“快照之后才确认”，`PROCESSING` 的剩余积分不覆盖副本，因为还不知道它有没有扣住那笔预占（[ADR-0073](../docs/adr/0073-余额副本的快照、刷新与放行原因.md)）。副本超过一分钟没有同步或者还没有副本时，预留排一次异步查询，这一轮仍按现有副本判断；如果这一轮本来就放行不了，429 的原因写 `syncing`，客户端只提示稍后重试，不引导购买。请求路径上因此不调用即刻收；免费额度以内的请求不读副本，也不触发查询。服务端在同一份汇总中读取余额副本与核销流水，余额先扣除所有记账日的待确认核销与快照之后确认成功的核销。当天超出免费额度的已结算成本和在途预留，优先由当天已申请且未失败的积分覆盖，其余用量继续占用余额。账号页和管理后台显示余额中尚未占用的整积分，预留时按剩余的成本微元判断可用量，见 [ADR-0073](../docs/adr/0073-余额副本的快照、刷新与放行原因.md)。

核销在交付之后。聊天或嵌入结算提交之后，服务端按当天已结算成本微元算出应当由积分承担的成本微元（先减免费额度，超出部分才折成积分），按“一个积分等于 `ZHIXIN_MICRO_YUAN_PER_POINT` 微元”向上取整，再由 `ReservePoints` 在同一个事务、同一把当日核销锁里按可用积分收口并写一条 `pending` 流水。结算事务会先把这一天该收的成本微元写进 `llm_charge_pending`，这一步是申请核销的待办：提交与申请之间退出进程、或者申请那一步读失败时，每十分钟一次的补查按待办重新申请，跨日也能补，收齐之后删除（[ADR-0087](../docs/adr/0087-结算之后的核销申请待办.md)）。收口规则：先算当天还没有申请的差额（累计应扣减去当天已经申请的积分，含免扣），再按可用积分截断这个差额，已经申请过的积分不再从可用积分里减一次；可用的部分写一条 `pending` 流水，可用积分为零或者差额超过可用积分时，不够的部分写一条 `waived` 免扣记录，不发给即刻收、不占可用积分，用户之后充值也不会再为这段用量申请（[ADR-0104](../docs/adr/0104-积分规则统一与不追扣.md)）；副本行缺失、余额表未就绪或读取失败时不知道可用积分，保持整额申请，一次读取失败不会少记账（[ADR-0073](../docs/adr/0073-余额副本的快照、刷新与放行原因.md)）。流水排进核销队列，由独立的核销协程调用 `quota.verify`；余额刷新走另一条容量 64 的队列，超时 8 秒，队列满时丢弃并退回合并窗口，由下一次请求重新排一次查询，不占核销的时间预算。入队之前本地先去重，发送之前再在流水上认领一次：请求前的补查、十分钟一次的全局补查与写流水之后的入队都可能把同一笔流水排一次，同一时刻只允许一份、只允许一处发出去，认领不到的那一份直接丢弃，见 [ADR-0088](../docs/adr/0088-核销流水的本地认领.md)。`SUCCEEDED` 记成功；`FAILED` 与 `NOW_PAY_QUOTA_INSUFFICIENT` 记失败，下一次结算重新算差额；`PROCESSING`、超时与网关错误保持原状态，下一轮对话开工前用 `quota.refresh` 补查；补查超过尝试上限仍然没有结论的流水落成 `abandoned`，本地按已经申请处理，不再自动核销（[ADR-0089](../docs/adr/0089-补查按尝试轮转并设上限.md)）。核销不提供撤销与返还，交付失败时只能由下一次结算的差额或人工处理。

| 环境变量 | 用途 |
|---|---|
| `ZHIXIN_ALIPAY_APP_ID` | 支付宝应用 ID，与即刻收商品属于同一商户 |
| `ZHIXIN_ALIPAY_PRIVATE_KEY` | RSA2 应用私钥，支持 PEM 或 Base64 DER |
| `ZHIXIN_ALIPAY_PUBLIC_KEY` | 支付宝公钥，支持 PEM 或 Base64 DER |
| `ZHIXIN_MICRO_YUAN_PER_POINT` | 一个积分覆盖的成本微元数，代码默认 `2000`；核销、按账号免费积分的折算与后台对账共用，比例的来源只有配置校验，应用不再接收这个比例 |
| `ZHIXIN_NOWPAY_PRODUCT_ID` | 「即刻收」小程序里的商品 ID；为空表示不卖积分包 |
| `ZHIXIN_NOWPAY_CALLBACK_URL` | 可选，购买页返回后的跳转地址，必须是 HTTPS；它不是到账通知 |

配置了商品 ID 时，服务会检查 `nowpay_charge`、`nowpay_purchase` 和 `nowpay_balance` 三张表，缺少任一张表，或者购买入口缺少 `client_request_no`、`state`、`updated_at` 或幂等键索引，都会拒绝启动。部署之前按[运维手册](运维手册.md#411-即刻收积分包的上线与回滚)执行增量 SQL，配置商品后再重启并核对 `/readyz` 返回 200。核对购买通道时用已验证邮箱的账号在真机上买一笔最小档位：`GET /v1/me/model-quota-purchases` 的 `balance_points` 增加，客户端回到前台后余额跟着刷新，`nowpay_balance` 出现这个账号的一行；再发一次对话，`nowpay_charge` 出现一条 `succeeded` 的流水，`quota.query` 的剩余积分按路由单价算出的成本微元折算后减少；同一轮重复发请求不会多扣，`PROCESSING` 时补查用的是同一行的 `id`。核对付费放行时把当天的免费额度用完（或在后台把账号额度调小）再发一次对话：请求应正常回答而不是回 429，`llm_usage` 的当天用量会超过免费额度，结算之后出现核销流水，`nowpay_balance` 的 `remaining_points` 随之减少。删掉这个账号的副本行再发一次对话，第一次回 429 且 `extra.reason` 是 `syncing`、日志里有一次余额查询，第二次正常回答；把副本的 `synced_at` 改到一小时前再发，第一次同样回 `syncing` 并排一次查询。

购买入口按幂等键核对：用同一个 `client_request_no` 连续请求两次 `POST /v1/me/model-quota-purchases`，两次的 `out_request_no` 相同、`nowpay_purchase` 只有一行、即刻收侧只创一次单；换一个键再请求，请求号与链接都不同；并发发两个同键请求，最终也只有一行。商品单位核对：把小程序里的商品改成计次或买断之后，购买与余额接口都回 409，核销结果不按积分记账，日志写明实际的 `quota_unit`。发布失败时不要回滚到旧口径的二进制，处置边界见[运维手册](运维手册.md#411-即刻收积分包的上线与回滚)。


## 管理后台

设置 `ZHIXIN_ADMIN_TOKEN`（至少 32 个字符，可以用 `openssl rand -base64 32` 生成）之后，浏览器打开 `<服务地址>/admin/`，输入这个令牌即可管理模型来源与路由，查看用量、留存、账号与积分，查看并删除反馈；没有设置时整个 `/admin` 返回 404。页面与脚本编进可执行文件，令牌只保存在浏览器标签页的 `sessionStorage` 里。页面上能做的事都对应 `/admin/v1/` 下的接口，契约写在 `openapi.yaml` 的 `admin` 标签下，用 `Authorization: Bearer <管理令牌>` 调用：

| 接口 | 用途 |
|---|---|
| `GET /admin/v1/providers` | 列出来源、key 末四位与健康状态（连续失败次数、最近错误、冷却到何时） |
| `POST /admin/v1/providers` | 新建来源，编号放在请求体里；编号已存在时返回 409，不覆盖原来源 |
| `PUT /admin/v1/providers/{id}` | 修改已有来源；编号不存在时返回 404。`api_key` 省略时保留原值，空字符串表示清除 |
| `DELETE /admin/v1/providers/{id}` | 删除来源；还有路由指向它时返回 409，`extra.models` 列出这些模型 |
| `POST /admin/v1/providers/{id}/test` | 用来源自己的 key 请求一次 `/models`，返回可用的模型名，编辑路由时可以直接选 |
| `GET /admin/v1/models` | 列出模型的可调用状态与每条路由的状态，包括来源停用、密钥解密失败和冷却 |
| `POST /admin/v1/models` | 新建模型，名称放在请求体里；名称已存在时返回 409，不覆盖原模型的路由 |
| `PUT /admin/v1/models/{name}` | 修改已有模型，路由整体替换；名称不存在时返回 404 |
| `DELETE /admin/v1/models/{name}` | 删除模型，路由随之删除 |
| `POST /admin/v1/models/{name}/test` | 发出最小请求并报告实际尝试顺序、失败原因、耗时与嵌入维度，同时传入 `provider_id` 与 `upstream_model` 时只探测指定路由 |
| `GET /admin/v1/usage?days=7` | 返回按日分用途的用量、各路由区间总量与有记录日期的用量，另按模型返回嵌入池的查找命中与写入条数（`cache`，不含账号、文本与哈希）；`days` 允许 1 至 30，默认 7 |
| `GET /admin/v1/key-usage?days=7` | 只读对账：返回区间内每把接入密钥的已结算与在途用量、缓存命中、尝试与失败次数、最近使用与撤销状态，对话与嵌入分开，访问令牌的调用记在 `key_id` 为空的一行 |
| `GET /admin/v1/retention?days=30` | 只读：返回区间内每天的匿名安装数与登录账号数，以及按首次出现日分组的 7 日与 28 日留存；`days` 允许 1 至 180，默认 30 |
| `GET /admin/v1/accounts?query=&limit=&offset=` | 按注册时间倒序分页列出账号，返回登录方式、免费积分覆盖值、生效值与实例默认值；`query` 匹配账号编号或邮箱片段 |
| `GET /admin/v1/accounts/{id}` | 读取一个账号的上述字段、今日已结算用量与积分视图：今天已核销的积分、可用积分、余额副本的快照时刻与最近五条流水 |
| `PUT /admin/v1/accounts/{id}/quota` | 整体替换这个账号的每日免费积分覆盖值；`daily_points` 省略或为 null 时回到实例默认值，额度与备注都为空时删除覆盖行 |
| `DELETE /admin/v1/accounts/{id}/quota` | 删除覆盖行，这个账号回到实例默认免费积分 |
| `POST /admin/v1/accounts/{id}/points/refresh` | 同步查询一次即刻收的积分余额并覆盖本地副本，返回刷新后的积分视图；实例没有开通收款时返回 409，即刻收不可用时返回 502 |
| `DELETE /admin/v1/accounts/{id}` | 注销账号；请求体必须带与路径一致的 `user_id`，清理与账号本人删号相同 |
| `GET /admin/v1/feedback?query=&limit=&offset=` | 按提交时间倒序分页列出反馈；`query` 匹配编号、正文、联系邮箱、版本与平台，列表不带诊断摘要，用 `has_diagnostics` 标明有没有 |
| `GET /admin/v1/feedback/{id}` | 读取一条反馈的正文、联系邮箱、版本、平台与诊断摘要；不存在时返回 404 |
| `DELETE /admin/v1/feedback/{id}` | 删除一条反馈，用于误提交或用户要求提前删除；保留期清理仍按每天一次执行 |

来源的 key 用 `ZHIXIN_SECRET_KEY`（32 字节的 base64，`openssl rand -base64 32`）加密入库，附加数据是来源编号与完整地址，后台修改地址的任一部分时都必须重新填写 key。生产后台的来源必须使用公网 HTTPS，连接前解析域名并核对实际连接的地址。打开后台并使用数据库时这个密钥必须配置，否则启动失败；内存存储时缺省用一把随进程消失的随机密钥。启用后台、数据库或收款的实例在启动时读取模型目录，只要有一个已保存的来源密钥无法解密，或者没有任何一个启用的模型连到可用来源，服务就会退出。空库首次配置或更换加密密钥后，先按[运维手册](运维手册.md#3-配置)用 `zhixin-api configure-models` 从本机打开后台，录入模型和路由，或重新填写显示为 `key_error` 的来源密钥，再正常启动。服务运行期间，模型与来源的修改仍然在后台保存后立即生效。

“模型调度”页可以在模型名、备注、来源与来源侧模型名里搜索，按用途筛选，并只显示需要处理的模型：模型停用、没有可用路由，或者有冷却、试探、密钥异常、来源停用、来源缺失的路由。每条路由可以直接停用或启用，模型也可以不打开弹窗就整体停用；这两种改动按模型整体保存，与弹窗里保存调用同一个接口。列表按主用组与各备用组显示同组配置比例、当前健康权重占比及备用组的接手条件，并分别列出来源与路由的连续失败次数及冷却时间。点“复制”把这个模型的路由填进新增表单，填一个新的名称即可得到一套相同的路由。新增来源或模型时，编号或名称已经存在会被拒绝并提示去编辑，原有配置不会被覆盖；修改接口只更新已有条目，目标不存在时返回 404。

编辑路由时，在“路由组”下拉框选择主用组或已有备用组，也可以新建一个最后尝试的备用组。希望一条路由只在前组失败或不可用时接替请求，可以将其放在下一优先级。每条路由另有“工具”与“图片”两个复选框，对应 `supports_tools` 与 `supports_images`：关掉之后，带 `tools` 或图片的请求不会走这条路由；默认勾选，与加这项筛选之前的行为一致，管理员按实际调用核对之后再取消不支持的那一项。每条路由还可以配置输入、缓存命中输入与输出单价（单位为微元每百万 token，嵌入路由只填输入单价，聊天路由三项同时填写或同时留空）；已启用模型下如有可用路由未填单价，服务启动时会输出一条告警日志提醒补填。同组配置比例按所有已启用路由计算，表示会话落到各条路由的比例，不再表示每次请求的抽签比例。首选预览同时使用表单配置和最近读取的来源及路由状态，按权重给出当前首选概率；实际落到哪一条还取决于讨论标识，所以后台把配置比例、首选预览与实测请求量分开显示，来源停用、密钥异常、冷却或试探在途时对应路由退出当前候选。也可以模拟单个来源、主用组来源或全部来源冷却，保存时提交表单中的路由配置。

保存之后路由立即生效；服务不周期重读模型路由，直接改库之后要在管理后台保存一次或重启服务。令牌校验失败按来源地址限流（`ZHIXIN_ADMIN_RATE`、`ZHIXIN_ADMIN_BURST`），超限期间这个地址的管理请求全部返回 429。后台没有操作审计，令牌等同于管理员本人，生产上应在 nginx 里把 `/admin` 限制在管理员的地址，或者只经 SSH 隧道访问，做法见[运维手册](运维手册.md#3-配置)。

嵌入模型的几条路由必须是同一个模型的不同部署，例如两家服务商提供的 `BAAI/bge-m3`，服务端只能核对维度，向量空间是否一致由管理员保证。取舍与代价见 [ADR-0029](../docs/adr/0029-模型来源路由与嵌入代理.md)。

在“模型调度”页，“测试模型”按正常的候选次序执行，并列出每次实际尝试与失败原因。单条路由旁的“探测”可以在冷却期间提前试探，已有试探在途或者模型、路由、来源已停用时会跳过发送。两种测试都会更新相应的进程内健康状态，探测用量由来源侧计量，知新的账号额度和路由用量不计入探测。

“路由统计”按 `ZHIXIN_TIMEZONE` 显示今天、最近 7 天或最近 30 天的上游调用，管理员可以按用途、对外模型、来源与来源侧模型筛选，再从趋势中选择一天查看明细。路由旁的“用量”会直接应用该路由的筛选条件。统计从 `llm_route_usage` 读取，首次尝试与后续切换按请求实际尝试的顺序计数，嵌入拆批按一次路由尝试记录。明细区分成功、输出截断与取消，并标出按估算计入的部分，同时汇总各路由按单价折算的成本微元（`cost_micro_yuan`）及约合人民币金额供管理员核对；同一套单价与成本微元口径同步用于账号额度、实例预算与即刻收积分核销。缓存命中率只在同一统计范围内上游输入量和缓存字段的上报完整时显示，混有缺报记录时显示缺报数，因为现有日汇总无法从输入量总数中分出缺报尝试的输入量。提供方费用以其账单为准，计数定义见 [ADR-0034](../docs/adr/0034-模型路由用量汇总.md)。

“密钥用量”从 `llm_usage` 读取聊天与嵌入的已结算成本微元、在途预留、尝试次数与未成功次数，按独立的日期范围汇总，也可以用完整账号编号筛选，查看每天的趋势或结算明细。约合积分按 `ZHIXIN_MICRO_YUAN_PER_POINT` 折算两类请求合计的成本微元，实际核销按账号的免费额度和核销流水计算。服务端在发起上游尝试前取消时退回预留，只有已经发起的尝试才进入统计，因此上游拒绝并按 0 结算的尝试仍可见。访问令牌调用单列一行，已清理的密钥仍保留用量，后台只显示账号编号。计费和统计定义见 [ADR-0070](../docs/adr/0070-额度预留与失败结算口径.md)、[ADR-0076](../docs/adr/0076-管理后台按密钥的对账视图.md)与 [ADR-0083](../docs/adr/0083-后台密钥视图记录失败的调用.md)。

“账号管理”页按邮箱或账号编号搜索账号，列表显示登录方式、验证状态、注册时间、生效的每日免费积分以及是否单独调整过。打开“账号详情”时可以核对各登录方式的验证状态和当天已结算用量，也可以进入按该账号筛选的历史用量。管理员可以修改账号的每日免费积分并写一条备注，留空表示回到实例默认值；“恢复默认”删除整行覆盖值。弹窗下半部分显示积分：今天已核销的积分、可用积分、余额副本的快照时刻与最近五条核销流水，“刷新余额”同步查询一次即刻收并更新副本。积分一节只读，真正的余额在支付宝一侧，后台不提供补分、扣分或退款，实例没有开通收款或账号还没有副本时分别说明，不把缺失的余额写成零。注销账号要再输入一次邮箱或账号编号，请求体里同时提交账号编号；删除会清掉登录方式、会话、接入密钥、积分余额副本、备份、提交序列、附件与对象存储字节，无法恢复，剩余积分也不能退款。页面显示完整邮箱，是因为管理员要靠它辨认和联系账号本人；密钥用量页以编号提供返回账号列表的入口。账号管理页读的是 `app_user`、`user_identity`、`llm_quota`、`llm_usage`、`nowpay_balance` 与 `nowpay_charge`，不新增表，搜索、额度调整与积分查看的取舍见 [ADR-0078](../docs/adr/0078-管理后台的账号注销与额度管理.md) 与 [ADR-0081](../docs/adr/0081-管理后台的积分查看.md)。

“反馈”页按编号、正文、联系邮箱、版本或平台搜索，列表显示提交时间、版本与平台、正文前三行与联系邮箱；打开一条反馈时读取全文与诊断摘要，删除按钮放在弹窗里，二次确认之后才提交。列表不返回诊断摘要，正文在列表里只显示前三行，是为了让一页二十条仍然便于浏览；诊断摘要至多 64 KiB，只在单条读取时返回。反馈不绑定账号，删除一条不通知提交人，保留期到期的行仍由每日清理删除。页面读的是 `feedback` 一张表，不新增表与列，取舍见 [ADR-0079](../docs/adr/0079-管理后台的反馈查看.md)。

## 更新检查

`GET /v1/app/releases` 公开返回发布清单，登录之前也能调用。清单是一份 JSON 文件，路径由 `ZHIXIN_RELEASE_FILE` 给出，启动时读入并校验：字段是否齐全、平台名是否只含小写字母、数字与连字符、版本名与最低版本名是否为 `x.y.z`（可以带 `-dev` 或 `+构建号` 后缀）、`build` 是否大于 0、地址是否为绝对的 https 地址、`sha256` 是否必填且为 64 位小写十六进制、`signature` 是否是必填的 64 字节 Ed25519 签名 base64、平台是否重复。这些校验只检查客户端能不能解析，用来在启动时挡住写错的清单；哪个版本更新、是否低于最低版本仍由客户端判断，服务端不比较版本（ADR-0025）。路径为空时接口返回空数组。配置的文件不存在或内容不合法时，服务拒绝启动。发版流程使用 `RELEASE_SIGNING_KEY_BASE64` 中的 Ed25519 私钥对安装包 SHA-256 的小写十六进制字符串签名，应用使用随包提供的公钥验签。应用的更新检查入口见 [02 第 3.14 节](../docs/02-产品与交互.md#314-账号与云同步)。

```json
{
  "releases": [
    {
      "platform": "android",
      "version": "0.3.0",
      "build": 4,
      "published_at": "2026-11-24",
      "url": "https://zhixin.chensiyuan.work/downloads/zhixin-0.3.0.apk",
      "sha256": "…64 位小写十六进制…",
      "signature": "…64 字节 Ed25519 签名的 base64…",
      "size": 74529199,
      "min_version": "0.3.0",
      "notes": "升级会清空本机数据，服务端账号需要重新注册"
    }
  ]
}
```

服务端只原样给出这些字段，不比较客户端版本，也不判断客户端是否低于建议的最低版本；客户端按平台取版本最高的一项，自己比较 `version` 与 `build`，低于 `min_version` 时用“建议尽快更新”的措辞提示，并说明云端同步与在线模型可能不可用，仍然提供“以后再说”，不阻断使用。发布新版本时把安装包放到清单里的地址，用发版流程给出的 sha256 与 signature 改清单，再重启服务；次版本与公测包还要在标签上建 GitHub Release，附件与下载站用同一个哈希（[03 第 3 节](../docs/03-团队分工与协作.md#3-交付节奏)）；清单、签名与安装包要在同一步更新，客户端核对清单里的哈希格式与签名，对不上时不提示更新。检查阶段不下载安装包，用户确认后由系统浏览器下载一次，系统安装器核对签名后覆盖安装。清单格式随后端一起演进，开发阶段不承诺兼容（[ADR-0001](../docs/adr/0001-开发阶段不向下兼容.md)），取舍见 [ADR-0025](../docs/adr/0025-应用内更新检查与反馈的接口口径.md)。

## 应用内反馈

`POST /v1/feedback` 公开接收一条反馈，登录与否都能提交，服务端不读 `Authorization`，也不把反馈绑定到账号。正文 `content` 必填，去掉两端空白后 1 至 4000 字；`contact` 可选，必须是普通邮箱地址，用于回复；`app_version`、`platform` 与 `diagnostics` 可选，上限分别是 64 字、32 字与 64 KiB。诊断摘要由客户端先在本地说明会提交哪些内容，再截取用户看过的片段，不自动上传整份诊断记录。提交按来源地址限流，参数见下表的 `ZHIXIN_FEEDBACK_*`；来源地址通过之后再消耗实例额度，参数见 `ZHIXIN_FEEDBACK_GLOBAL_*`。实例最多保留 10,000 条反馈，满时返回 429，按保留期清理后可继续接收。

反馈写入 PostgreSQL 的 `feedback` 表，内存存储时只在进程里保留，重启即丢。公开接口只写不读；后台的“反馈”页与 `/admin/v1/feedback` 下的三个接口负责查看、读取单条与删除，读的是同一张表，也不把反馈绑定到账号，取舍见 [ADR-0079](../docs/adr/0079-管理后台的反馈查看.md)。保留期由 `ZHIXIN_FEEDBACK_KEEP_DAYS` 控制，默认 365 天，`feedback.PruneLoop` 在启动时清一次、之后每天清一次，平时不需要手工删除；后台不可用或要立刻清理时才执行下面的语句。

```sql
SELECT id, created_at, app_version, platform, contact, content, diagnostics
FROM feedback ORDER BY created_at DESC LIMIT 50;

DELETE FROM feedback WHERE created_at < now() - interval '365 days';
```

删除账号不影响已经提交的反馈，因为反馈本来就不属于账号；删除云端数据也不涉及这张表。正文与诊断摘要不写日志，与访问日志同一口径。

## 用户须知与隐私政策

`GET /legal/terms` 与 `GET /legal/privacy` 公开返回用户须知与隐私政策，不需要登录，也不进 `api/openapi.yaml` 的路由与鉴权中间件，直接挂在 `mux` 上，所以未知的 `/legal/*` 仍走兜底 404 的 problem+json。正文以 [docs/用户须知与隐私政策草稿.md](../docs/用户须知与隐私政策草稿.md) 为准；`internal/legal` 的 `terms.md` 与 `privacy.md` 保存的是 2026-11-26 这一版应用内正文，内容与草稿一致、章节层级按应用内渲染保留（`## 一、`），随二进制发布，运行时不读文件、没有配置项；客户端不再保存副本。定稿时以草稿为准重写这两份文件，并同时提升客户端的 `kTermsVersion`（[ADR-0111](../docs/adr/0111-用户须知改由服务端提供.md)）。

响应按 `Accept` 协商：带 `text/markdown` 时返回 `text/markdown; charset=utf-8` 与 Markdown 原文，客户端在应用内自己渲染；其余请求（浏览器通常发 `*/*`）返回 `text/html; charset=utf-8`，是一个完整的页面，带 `lang="zh-CN"`、字符集与视口声明、内联样式，不引用外部资源与脚本。两种格式都用 `httpx.Cacheable` 声明 `Cache-Control: public, max-age=600`，并带 `Vary: Accept`，因为同一路径按 `Accept` 返回两种内容，共享缓存要分开存放；正文只随版本变化，十分钟的缓存省掉客户端每次启动的往返。Markdown 由 `internal/legal` 转成 HTML，默认全部转义，只把标题、段落、列表、表格、引用、水平线与行内的加粗、代码、`http` 或 `https` 链接换成标签，其余写法按段落文字输出，链接协议不在 `http` 与 `https` 内时只保留显示文字，不生成 `a`。

## 留存统计

S4 与 S5 要求统计一周与四周留存（[03 第 4 节](../docs/03-团队分工与协作.md#4-成功标准)），采集口径见 [ADR-0019](../docs/adr/0019-留存统计用匿名上报.md)，[00 第 7 章](../docs/00-产品定义.md#7-边界)写明不含学习内容。服务端分两路记录，都不解析学习内容：

- 登录账号的活跃：鉴权中间件在每次访问令牌校验成功之后调用 `retention.Service.RecordUserActive`，按 `ZHIXIN_TIMEZONE` 的自然日记一行到 `user_active`，同一个账号同一天只在第一次写库；模型代理密钥的请求不计入，日活仍按本人打开应用计算（[ADR-0063](../docs/adr/0063-模型代理接入密钥.md)）。不需要客户端额外上报，也不需要客户端带日期。
- 未登录设备的活跃：`POST /v1/telemetry/active` 公开接收 `install_id`。服务端自己决定日期，不使用客户端时钟；安装标识校验格式之后算 HMAC-SHA256，库里只存哈希与日期，同一个标识同一天重复上报是幂等的。按来源地址限流，参数见配置表的 `ZHIXIN_TELEMETRY_*`，并受整个实例的全局写入上限 `ZHIXIN_TELEMETRY_GLOBAL_*` 约束；密钥来自 `ZHIXIN_TELEMETRY_SECRET`，为空时每次启动随机生成，重启后同一个安装会被当成新的，因此生产必须固定。请求体只接受 `install_id`，旧客户端多带的 `app_version` 与 `platform` 会被拒绝为 400 `invalid_request`，客户端与服务端一起升级。

```json
{"install_id": "0f8fad5b-d9cb-469f-a165-70867728950e"}
```

匿名活跃按 180 天滚动删除，登录账号活跃按 400 天滚动删除：进程启动时清一次，之后每天清一次，`install_active` 里早于 180 天的行与 `user_active` 里早于 400 天的行由 `retention.PruneLoop` 删掉，同时账号活跃在删号时也会随外键级联删除。两张表都不保存原始安装标识、IP、设备编号或账号之外的标识。后台的“留存”页读同一批数据：`GET /admin/v1/retention` 返回区间内每天的匿名安装数与登录账号数，以及按首次出现日分组的 7 日与 28 日留存，口径见 [ADR-0080](../docs/adr/0080-管理后台的留存视图.md)；匿名安装只统计首次出现日落在区间内的批次，首次当天不算回访。后台不可用或要逐行核对时仍可直接查库，语句与页面的判定一致：

```sql
-- 每日活跃：匿名安装数与登录账号数
SELECT day, count(*) AS active_installs FROM install_active GROUP BY day ORDER BY day;
SELECT day, count(*) AS active_users FROM user_active GROUP BY day ORDER BY day;

-- 一周留存：按首次出现的日子分组，7 天内再次活跃的比例；四周把 7 改成 28
WITH first_seen AS (
  SELECT install_hash, min(day) AS first_day FROM install_active GROUP BY install_hash
)
SELECT f.first_day,
       count(*) AS installs,
       count(*) FILTER (
         WHERE EXISTS (
           SELECT 1 FROM install_active a
           WHERE a.install_hash = f.install_hash
             AND a.day > f.first_day
             AND a.day <= f.first_day + 7
         )
       ) AS returned_7d
FROM first_seen f
GROUP BY f.first_day
ORDER BY f.first_day;
```

客户端的上报任务、安装标识的生成与保存、首次使用说明与设置页开关按 ADR-0019 已经接入：启动之后的空闲任务里尝试一次，每天最多成功一次，失败静默重试一次并写本机诊断；首次启动用一次说明讲清采集内容与用途，设置页“使用统计”可以随时关闭，关闭后不再上报。登录账号的活跃不需要客户端参与，两路数据因此都会进表；统计只用于按周与按月看留存，不统计功能使用，也不与其他数据关联。

## 配置

全部配置来自环境变量，唯一的例外是发布清单的内容从 `ZHIXIN_RELEASE_FILE` 指向的文件读取；仓库里不保存任何地址、口令与 key。取值为布尔的配置项只接受 `0` 与 `1`，写其他值（例如 `true`）时按配置错误处理并在启动时报错，不会静默关闭对应的开关。

| 变量 | 默认值 | 说明 |
|---|---|---|
| `ZHIXIN_ADDR` | `:8080` | 监听地址 |
| `ZHIXIN_DATABASE_URL` | 空 | 空表示内存存储；设置之后用 PostgreSQL |
| `ZHIXIN_BLOB_DIR` | `data/blobs` | 没配置对象存储时，备份与附件字节的落盘目录；只在设置了数据库时读取 |
| `ZHIXIN_S3_ENDPOINT` | 空 | S3 兼容存储的 `host[:port]`，不带协议；设置之后备份与附件都走对象存储 |
| `ZHIXIN_S3_BUCKET` | `zhixin` | 对象存储的 bucket，启动时不在就报错 |
| `ZHIXIN_S3_ACCESS_KEY` | 空 | 对象存储的 access key，设置了 endpoint 时必填 |
| `ZHIXIN_S3_SECRET_KEY` | 空 | 对象存储的 secret key，设置了 endpoint 时必填 |
| `ZHIXIN_S3_REGION` | 空 | 对象存储的 region，MinIO 一般留空 |
| `ZHIXIN_S3_USE_SSL` | `0` | 设为 `1` 时用 https 访问对象存储 |
| `ZHIXIN_S3_REFERER` | 空 | 发往对象存储的每个请求都带这个 Referer；bucket 的防盗链白名单只放站点域名时填它 |
| `ZHIXIN_APPLY_SCHEMA` | `0` | 设为 `1` 时启动按 `schema.sql` 建表，用于空库 |
| `ZHIXIN_TIMEZONE` | `Asia/Shanghai` | 额度按这个时区的自然日计 |
| `ZHIXIN_ACCESS_TTL` | `1h` | 访问令牌有效期 |
| `ZHIXIN_REFRESH_TTL` | `720h` | 刷新令牌有效期，必须长于访问令牌 |
| `ZHIXIN_AUTH_RATE` | `0.2` | 发注册验证码、注册与登录按来源地址的令牌桶补充速率（个/秒），设 `0` 关闭 |
| `ZHIXIN_AUTH_BURST` | `10` | 发注册验证码、注册与登录的桶容量，三者共用一个桶 |
| `ZHIXIN_REGISTER_EMAIL_DOMAINS` | `bupt.cn` | 注册允许的邮箱域名，逗号分隔，按 `@` 之后的完整域名精确匹配；`*` 表示不限制。内测期间默认只允许学校邮箱，公测开放注册时设为 `*` 并重启（[ADR-0085](../docs/adr/0085-内测注册限定学校邮箱.md)） |
| `ZHIXIN_LOGIN_FAIL_RATE` | `0.017` | 登录失败按规范化登录方式的补充速率（个/秒），约每分钟一次；注册、登录与删号共用这个预算 |
| `ZHIXIN_LOGIN_FAIL_BURST` | `10` | 登录失败的桶容量，连续失败十次之后开始返回 429 |
| `ZHIXIN_ARGON2_MEMORY_BUDGET_MIB` | `256` | 密码哈希同时占用的内存预算（MiB），并发哈希数由它除以单次约 19 MiB 得出 |
| `ZHIXIN_MAX_SESSIONS_PER_USER` | `20` | 每个账号保留的会话数上限，新登录超过时删最旧的 |
| `ZHIXIN_RATE_LIMIT_KEYS` | `100000` | 每个进程内限流器保留的最大桶数，超出时清理空闲桶或淘汰最久未用的键 |
| `ZHIXIN_REFRESH_RATE` | `1` | 刷新令牌按账号与来源地址的补充速率，设 `0` 关闭 |
| `ZHIXIN_REFRESH_BURST` | `30` | 刷新令牌的桶容量 |
| `ZHIXIN_UPLOAD_RATE` | `0.5` | 备份与附件上传按账号的补充速率，设 `0` 关闭 |
| `ZHIXIN_UPLOAD_BURST` | `5` | 备份与附件上传的桶容量，两类请求共用一个桶 |
| `ZHIXIN_SMTP_ADDR` | 空 | 发信服务器，格式为 `host:port`，端口为数字。启用后台、数据库或收款时必填 |
| `ZHIXIN_SMTP_FROM` | 空 | 发件人地址；设置了 `ZHIXIN_SMTP_ADDR` 时必填 |
| `ZHIXIN_SMTP_USERNAME` | 空 | SMTP 用户名，留空表示不鉴权 |
| `ZHIXIN_SMTP_PASSWORD` | 空 | SMTP 口令；有用户名时必填 |
| `ZHIXIN_SMTP_TLS` | `starttls` | `starttls`、`implicit`（465 端口）或 `none`（仅本机联调） |
| `ZHIXIN_SMTP_MAX_CONCURRENT` | `4` | 同时占用的 SMTP 连接数，超出的请求排队 |
| `ZHIXIN_SMTP_MAX_ATTEMPTS` | `3` | 一次发信对临时失败（连接错误、4xx）的总尝试次数 |
| `ZHIXIN_SMTP_MAX_RETRY_AFTER` | `30s` | 一次发信愿意等待服务商限速的上限；超过就直接放弃并把验证码作废 |
| `ZHIXIN_MAIL_GLOBAL_RATE` | `0.05` | 整个实例的发信补充速率（封/秒），设 `0` 关闭，见下文“发信总量” |
| `ZHIXIN_MAIL_GLOBAL_BURST` | `20` | 实例级发信桶的容量 |
| `ZHIXIN_MAIL_LOG` | `0` | 设为 `1` 时把邮件写进日志；只用于本机联调，配置了数据库时启动会拒绝 |
| `ZHIXIN_CODE_SECRET` | 空 | 验证码 HMAC 的密钥；为空时每次启动随机生成，重启后旧验证码失效，配置了数据库时必填 |
| `ZHIXIN_CODE_TTL` | `10m` | 验证码有效期 |
| `ZHIXIN_CODE_COOLDOWN` | `60s` | 同一账号两次发送验证码的最小间隔 |
| `ZHIXIN_CODE_RATE` | `0.02` | 确认登录方式、找回密码与重设密码按账号或地址的补充速率（个/秒），设 `0` 关闭；注册发码与登录发码两个公开入口不受这两项约束，见上文“登录方式验证与找回密码” |
| `ZHIXIN_CODE_BURST` | `1` | 确认登录方式、找回密码与重设密码的桶容量 |
| `ZHIXIN_FEEDBACK_RATE` | `0.02` | 应用内反馈按来源地址的补充速率（个/秒），设 `0` 关闭 |
| `ZHIXIN_FEEDBACK_BURST` | `3` | 应用内反馈的桶容量 |
| `ZHIXIN_FEEDBACK_GLOBAL_RATE` | `2` | 整个实例的反馈写入补充速率（个/秒），与按地址的桶同时生效 |
| `ZHIXIN_FEEDBACK_GLOBAL_BURST` | `30` | 全局反馈桶容量 |
| `ZHIXIN_FEEDBACK_KEEP_DAYS` | `365` | 反馈保留天数，更早的行由每日清理删除；设 `0` 关闭每日清理 |
| `ZHIXIN_TELEMETRY_SECRET` | 空 | 匿名安装标识的 HMAC 密钥；为空时每次启动随机生成，重启后留存数字偏高，配置了数据库时必填 |
| `ZHIXIN_TELEMETRY_RATE` | `0.2` | 匿名活跃上报按来源地址的补充速率（个/秒），设 `0` 关闭 |
| `ZHIXIN_TELEMETRY_BURST` | `20` | 匿名活跃上报的桶容量；同一出口地址后面可能有多台设备，容量留得比反馈大 |
| `ZHIXIN_TELEMETRY_GLOBAL_RATE` | `5` | 整个实例的匿名上报写入补充速率（个/秒） |
| `ZHIXIN_TELEMETRY_GLOBAL_BURST` | `100` | 全局匿名上报桶容量 |
| `ZHIXIN_TRUSTED_PROXIES` | 空 | 逗号分隔的反向代理 IP 或 CIDR；只有直接对端落在其中时才取 `X-Forwarded-For` 的末项，为空表示只看直接对端，见[约定](#约定) |
| `ZHIXIN_RELEASE_FILE` | 空 | 发布清单文件路径；为空时更新检查返回空数组，见[更新检查](#更新检查) |
| `ZHIXIN_MAX_JSON_BYTES` | `1048576` | 普通 JSON 请求体上限；同步推送为它的 16 倍，最高 16 MiB |
| `ZHIXIN_BODY_IDLE_TIMEOUT` | `60s` | 读取请求体时两次读到数据之间的最长等待，超时中断本次请求 |
| `ZHIXIN_BODY_TOTAL_TIMEOUT` | `30m` | 从请求进入读取中间件到请求体读完的最长时间，超时中断读取 |
| `ZHIXIN_MAX_BACKUP_BYTES` | `268435456` | 单份备份上限，与客户端历史的 256 MB 容量预算一致 |
| `ZHIXIN_MAX_ATTACHMENT_BYTES` | `33554432` | 单个附件的上限，客户端上传前按它预检 |
| `ZHIXIN_MAX_ACCOUNT_ATTACHMENT_BYTES` | `2147483648` | 一个账号全部附件的总量上限，超限上传返回 413 `storage_full` |
| `ZHIXIN_UPLOAD_TEMP_BUDGET_BYTES` | 较大的单次上传上限 × 4 | 实例内备份和附件共用的临时文件预算，每个请求按对应上传上限预留。配置值小于任一单次上传上限时服务拒绝启动，运行中预算不足时返回 503 `unavailable` |
| `ZHIXIN_SYNC_MAX_CONCURRENT` | `4` | 实例内同步提交拉取和推送共用的并发上限，名额用完时返回 503 `unavailable` |
| `ZHIXIN_SYNC_PULL_MAX_BYTES` | `4194304` | 一次拉取同步提交的累计字节上限，最大 16 MiB，只决定一页取多少条；不低于单条提交的 2 MiB 上限，配置更小时装配处抬到 2 MiB；下一条超过上限时返回 413 |
| `ZHIXIN_SYNC_COMPACT_KEEP` | `168h` | 快照位置之下仍然保留提交的时间窗口：登记快照时删除更早的已覆盖提交。窗口越长，落后设备越少重新克隆，序列占地也越大（[ADR-0043](../docs/adr/0043-服务端快照登记与提交序列压缩.md)） |
| `ZHIXIN_SYNC_COMPACT` | `0` | 打开快照压缩：关闭时登记快照只写指针、推送超出预算直接返回 413；打开之后名册里的活跃设备都声明了 `snapshot` 才删提交（[ADR-0047](../docs/adr/0047-快照附件回收与压缩前的客户端门槛.md)） |
| `ZHIXIN_SYNC_SNAPSHOT_GRACE` | `24h` | 旧快照附件的回收宽限期：让位时间早于它的旧字节在下一次登记时删除（[ADR-0047](../docs/adr/0047-快照附件回收与压缩前的客户端门槛.md)） |
| `ZHIXIN_SYNC_DEVICE_ACTIVE` | `720h` | 压缩门槛看设备是否活跃、以及设备位置门槛看哪些设备的时间窗口：最近这段时间内出现过的设备都声明了 `snapshot` 才删提交，常规压缩也不越过这些设备的最小 `synced_seq`（[ADR-0047](../docs/adr/0047-快照附件回收与压缩前的客户端门槛.md)、[ADR-0054](../docs/adr/0054-数据版本位置标记补强.md)） |
| `ZHIXIN_BACKUPS_KEPT` | `5` | 每个账号保留的备份份数 |
| `ZHIXIN_BACKUP_RECONCILE_INTERVAL` | `24h` | 备份与附件对象对账的周期：在库非空时列出 `backups/` 与 `attachments/` 下的对象，将超过一小时且无元数据行的遗留对象按每前缀最多 100 个且不超过 5% 的上限移入 `quarantine/`，并在满 7 天后清理；设 `0` 表示只在启动时对账一次 |
| `ZHIXIN_RECONCILE_ENABLED` | `1` | 对象存储对账总开关（涵盖备份、附件与嵌入池，包含启动那一次）；设为 `0` 时完全关闭对账，不再启动对账任务 |
| `ZHIXIN_REGISTER_GLOBAL_RATE` | `0.05` | 注册的实例级上限（个/秒），与按来源地址的桶同时生效，换地址也不能把未验证账号灌满库 |
| `ZHIXIN_REGISTER_GLOBAL_BURST` | `10` | 注册实例级上限的桶容量 |
| `ZHIXIN_UNVERIFIED_KEEP_DAYS` | `7` | 没有任何已验证登录方式的账号保留天数，超过之后由每日清理删除，释放联系方式与账号行 |
| `ZHIXIN_LLM_DAILY_FREE_POINTS` | `40` | 聊天与嵌入共用的账号每日免费积分。账号未设置覆盖值时使用这个值，额度判定时乘积分面值折成成本微元；按账号调整的取值为 1 到 1,000,000 |
| `ZHIXIN_LLM_MAX_REQUEST_BYTES` | `8388608` | 代理请求体上限，图片以 base64 内联 |
| `ZHIXIN_LLM_MAX_INSTANCE_BYTES` | `536870912` | 整个实例同时在途的托管请求可占用的内存，按字节计；输出上限放大到 32768 token 之后从 256 MiB 提到 512 MiB（[ADR-0055](../docs/adr/0055-模型调用协议与上限统一.md)） |
| `ZHIXIN_LLM_EMBEDDING_MAX_INPUTS` | `256` | 一次嵌入请求最多的输入条数，查找接口的 `hashes` 上限相同 |
| `ZHIXIN_LLM_EMBEDDING_CACHE_BYTES` | `8589934592` | 整个实例的嵌入池上限（字节，默认 8 GiB）：按元数据里的 `bytes` 求和，写入之后按 `last_used_at` 删除最久未用的条目与对象，磁盘与出口流量按实际用量监控，见 [ADR-0030](../docs/adr/0030-服务端不建检索索引.md) 实施方案第 5 节 |
| `ZHIXIN_LLM_MAX_ATTEMPTS` | `3` | 一次请求实际执行的路由尝试上限 |
| `ZHIXIN_LLM_HEADER_TIMEOUT` | `60s` | 嵌入等待来源响应头的时间，超时换下一个来源；流式聊天改看 `ZHIXIN_LLM_FIRST_OUTPUT_TIMEOUT`，后者为空时退回这个值 |
| `ZHIXIN_LLM_FIRST_OUTPUT_TIMEOUT` | `20s` | 一次流式聊天尝试等待首个有效输出的上限；候选有多条时再按本轮剩余预算平分，超时换下一条候选 |
| `ZHIXIN_LLM_ROUND_BUDGET_MAX` | `5m` | 客户端本轮剩余预算的上限，超过时按这个值截断；整段回答、空闲等待与首字等待都不超过它 |
| `ZHIXIN_ADMIN_TOKEN` | 空 | 管理后台的令牌，至少 32 个字符；为空时 `/admin` 一律 404 |
| `ZHIXIN_ADMIN_RATE` | `0.05` | 管理令牌校验失败按来源地址的补充速率（个/秒），设 `0` 关闭 |
| `ZHIXIN_ADMIN_BURST` | `5` | 管理令牌校验失败的桶容量 |
| `ZHIXIN_SECRET_KEY` | 空 | 加密来源 key 的 32 字节密钥（base64）；打开后台并使用数据库时必填 |
| `ZHIXIN_LLM_INSTANCE_DAILY_MICRO_YUAN` | `6400000` | 整个实例一天的成本微元总预算（约 6.4 元）；只累计免费额度内的用量，超出部分由积分承担、不占这个预算，用尽之后免费额度内的托管请求返回 429 |
| `ZHIXIN_LLM_REQUIRE_VERIFIED_CONTACT` | `1` | 设为 `1` 时没有任何已验证登录方式的账号不能使用托管额度，聊天与嵌入入口均返回 403 `contact_unverified` |
| `ZHIXIN_LLM_CONCURRENT_PER_USER` | `4` | 同一账号同时进行的托管请求上限 |
| `ZHIXIN_LLM_FOREGROUND_RESERVED` | `2` | 每个账号为聊天与检索查询保留的并发名额，后台批次只能用其余名额；后台至少保留一个，设 `0` 表示不为前台保留；具体比例按并发走查调整 |
| `ZHIXIN_LLM_BACKGROUND_INSTANCE_PERCENT` | `60` | 实例在途字节预算中后台批次最多占用的百分比，其余留给前台；`0` 与 `100` 表示不单独限制 |
| `ZHIXIN_LLM_MAX_RESPONSE_BYTES` | `33554432` | 一次响应的字节上限；非流式响应超过时按 `upstream_failed` 处理，流式响应超过时结束转发，已转出的内容照常交付，这次尝试不记来源故障 |
| `ZHIXIN_LLM_STREAM_IDLE_TIMEOUT` | `90s` | 流式响应两次收到数据之间的最长等待 |
| `ZHIXIN_LLM_STREAM_TOTAL_TIMEOUT` | `30m` | 一次流式聊天或嵌入请求的总时限；有本轮预算时取它与剩余预算中较小的一个 |
| `ZHIXIN_LLM_STREAM_WRITE_TIMEOUT` | `15s` | 流式向客户端写出单条事件或心跳并刷新的最长等待；超时按客户端取消处理并归还并发名额 |
| `ZHIXIN_LLM_STREAM_HEARTBEAT_INTERVAL` | `10s` | 流式转发在完整事件之间没有字节可写时补发 `: keepalive\n\n` 注释心跳的间隔；设 `0` 关闭 |

## 部署与凭据

第一套实例跑在一台单机 Debian 13 上，不做容器化，原因与取舍见 [ADR-0009](../docs/adr/0009-API后端采用Go与分层框架.md) 第 7 条。`zhixin-api` 由 systemd 拉起，只监听回环地址，前面的 nginx 终止 TLS 并反向代理到它；数据库用发行版包安装的 PostgreSQL 17；备份与附件的字节放 S3 兼容的对象存储，第一套实例用阿里云 OSS，端点、地域、bucket 与密钥都写在服务器的环境变量里，不配置对象存储时回落到 `ZHIXIN_BLOB_DIR` 指向的本机目录，只用于本地开发。域名由管理员在 DNS 里指向这台机器，证书由 certbot 申请并自动续期。需要注入的环境变量就是上面配置表里的那些，仓库里不写口令与 key；资源清单、地址、接入方式与操作步骤见[运维手册](运维手册.md)。

加固轮次之后，启动时会自检生产配置：配置了数据库时 `ZHIXIN_MAIL_LOG` 必须为 `0`，`ZHIXIN_CODE_SECRET` 与 `ZHIXIN_TELEMETRY_SECRET` 必须固定，带认证的 SMTP 连接不允许 `none`，任何一项不满足都拒绝启动；第一套实例因此需要在 `api.env` 里补上两个固定密钥。带 key 的模型上游公网地址必须是 https，这条在后台保存来源时校验，不再随启动检查。按地址的限流要分清真实用户，`ZHIXIN_TRUSTED_PROXIES` 写 `127.0.0.1/32,::1/128`（nginx 只从回环地址连进来）；服务直接对外监听时保持为空。改了 `ZHIXIN_TRUSTED_PROXIES` 或其它配置之后重启服务生效，部署前按[运维手册](运维手册.md#4-加固后的运维动作)的核对清单逐项确认。

部署已经与仓库联动：`main` 收到 `server/**` 的推送后，[deploy-server.yml](../.github/workflows/deploy-server.yml) 先跑与服务端 CI 相同的一组检查，通过之后交叉编译、上传，在可读取 `/etc/zhixin/api.env` 时于替换在线可执行文件前先执行 `./<新文件> migrate` 在 PostgreSQL 咨询锁下完成 `schema_migrations` 编号迁移与全结构核对（失败则立即中止并保留在线服务），随后再切换文件、重启并核对 `/readyz`，重启失败时自动换回上一份可执行文件，也可以从 Actions 手动运行；服务自身在启动监听前同样执行一次 `Migrate` 与结构核对作为第二道保障（空白未建库时会直接报错退出而不建表），账号、secrets、回滚与轮换步骤见[运维手册](运维手册.md#49-自动部署与回滚)，取舍见 [ADR-0032](../docs/adr/0032-main推送后自动部署服务端.md) 与 [ADR-0102](../docs/adr/0102-表结构变化改走升级路径.md)。环境变量 `api.env` 的变更仍在服务器上手工修改后重启；全新空库首次部署时按[运维手册](运维手册.md#3-配置)设置 `ZHIXIN_APPLY_SCHEMA=1` 执行 `ApplySchema` 完成建表、`server_install` 建库标记与基线迁移登记，随后将 `ZHIXIN_APPLY_SCHEMA` 改回 `0`，已有的 schema 34 线上库首次跑批 5 迁移时由迁移器自动登记 `0001_v34_baseline.sql` 并平滑执行 `0002_batch5_schema.sql` 升级到 35 张表，不再停服清空账号。清除云端数据期间的互斥只在进程内有效，服务端仍按单实例部署，换成多实例部署时要另做跨进程协调。保留期 `ZHIXIN_SYNC_COMPACT_KEEP` 有默认值 168 小时，不配置也照常运行，内测期间希望落后设备少重新克隆时可以调到 720 小时并写进 `api.env`，重启后生效。日常备份是 `pg_dump`，加上对象存储里 `backups/` 与 `attachments/` 两个前缀下的字节；删号与删除备份都会按前缀清理，所以两处要一起备。

服务器只有一位管理员（[04 第 5 节](../docs/04-长期路线图.md#5-决定) D7），不设第二位。数据库口令、对象存储密钥、TLS 证书与备份介质的存放位置，以及主机失联、数据库损坏、对象存储不可用三种情况下的恢复步骤，由管理员写在仓库之外的私有目录；仓库只保留需要哪些变量与恢复的先后顺序。公测准备阶段做一次恢复演练，用备份重建一台可用实例，演练日期与结果写进结题材料。

## 本地运行与检查

需要 Go 1.27。

```bash
cd server
go run ./cmd/zhixin-api              # 内存存储，监听 :8080
curl localhost:8080/healthz
curl localhost:8080/v1/app/releases  # 没有配置发布清单时是空数组
curl -X POST localhost:8080/v1/feedback \
  -H 'Content-Type: application/json' \
  -d '{"content":"记录页按下一步没有反应","app_version":"0.2.0-dev+3","platform":"android"}'
curl -X POST localhost:8080/v1/telemetry/active \
  -H 'Content-Type: application/json' \
  -d '{"install_id":"0f8fad5b-d9cb-469f-a165-70867728950e"}'
```

本地可以用管理模式录入来源和模型，并从后台执行模型自测，因为内存目录随进程退出而清空，需要经客户端联调模型时应使用 PostgreSQL 保存目录，再正常启动服务。

```bash
export ZHIXIN_ADMIN_TOKEN=$(openssl rand -base64 32)
go run ./cmd/zhixin-api configure-models
# 在另一个终端将 TOKEN 设为上一步生成的令牌，再执行以下命令。
curl -H "Authorization: Bearer $TOKEN" -X POST localhost:8080/admin/v1/providers \
  -H 'Content-Type: application/json' \
  -d '{"id":"deepseek","base_url":"https://api.deepseek.com/v1","api_key":"sk-..."}'
curl -H "Authorization: Bearer $TOKEN" -X POST localhost:8080/admin/v1/models \
  -H 'Content-Type: application/json' \
  -d '{"name":"zhixin-chat","kind":"chat","routes":[{"provider_id":"deepseek","upstream_model":"deepseek-chat"}]}'
curl -H "Authorization: Bearer $TOKEN" -X POST localhost:8080/admin/v1/models/zhixin-chat/test
```

设置 `ZHIXIN_DATABASE_URL` 之后启动就用 PostgreSQL，备份与附件默认写到 `ZHIXIN_BLOB_DIR`。要连 MinIO 时设置 `ZHIXIN_S3_ENDPOINT`、`ZHIXIN_S3_BUCKET`、`ZHIXIN_S3_ACCESS_KEY` 与 `ZHIXIN_S3_SECRET_KEY`，bucket 要先建好，`/readyz` 会检查它是否存在。

2026 年 11 月 15 日用 PostgreSQL 17 与从 `RELEASE.2025-10-15T17-29-55Z` 构建的 MinIO 本地联调，服务端为 `9bf7474`。附件校验哈希，重复上传只保留一个对象，另一账号无法读取。约 18 MiB 的备份可上传并逐字节下载，保留两份时最旧对象会清理。删除备份和删除账号后直接列出 bucket，确认相应对象已清除。

提交前执行与 CI 相同的四条命令：

```bash
gofmt -l .        # 应当没有输出
go mod tidy -diff
go vet ./...
go test ./...
```

改了 `schema.sql`、`internal/store/migrations/` 或 `internal/store/queries/` 下的查询要先重新运行 `sqlc`，改了 `openapi.yaml` 要先重新运行 `oapi-codegen`，生成结果随源文件一起提交；CI 会重新生成并用 `git diff --exit-code` 核对，本地少了这一步时编译与测试仍可能通过，推上去却会在生成核对上失败。

端到端测试在 [server_test.go](internal/server/server_test.go)，用 `httptest` 起完整的处理链，覆盖注册登录、令牌作废、没有配置发信时的登录方式验证行为、同步的线性与幂等、备份的哈希校验与保留份数、附件的上传下载与哈希校验、账号之间的隔离、附件大小上限与账号总量配额、删除账号时清理数据、`DELETE /v1/cloud` 的清除与清除期间的 409，以及模型代理的转发、key 替换、用量记录、未验证登录方式的 403、账号并发上限、额度拒绝与按账号调整，访问日志只记录路由、状态、字节数与耗时，查询串、请求头与请求体都不进日志（`TestAccessLogOmitsQueryHeadersAndBody`）；更新检查与反馈也在这里核对公开访问、清单内容与限流，匿名活跃上报核对公开访问与幂等。两台设备的同步走查在 [sync_walkthrough_test.go](internal/server/sync_walkthrough_test.go)，按[同步协议](#同步协议)的顺序走完基线、交替推送、并发冲突、重试、附件与清空之后重新上传，`go test ./internal/server -run TestTwoDeviceSyncWalkthrough -v` 会打印每一步的结果。快照登记与压缩的用例在 [syncsvc](internal/syncsvc/snapshot_test.go) 的存储、服务与处理器三层，PostgreSQL 侧的指针、保留期压缩与去重表在 [store/pg](internal/store/pg/store_test.go)。验证码与找回密码的流程在 [codes_test.go](internal/auth/codes_test.go) 用进程内发信实现覆盖，[feedback](internal/feedback/handler_test.go) 包覆盖反馈的字段边界、限流、全局写入上限、保留期清理与存储故障，[release](internal/release/release_test.go) 包覆盖清单的读取、强制 https 与 sha256、签名格式与不合法输入，[retention](internal/retention/service_test.go) 包覆盖安装标识校验、哈希与密钥、按天去重、全局写入上限与保留期清理，[report_test.go](internal/retention/report_test.go) 另核对后台留存视图的日期补零、队列分组与越界天数；PostgreSQL 存储用例覆盖验证码、登录方式与已验证时间、`feedback` 表、两张活跃表、额度覆盖行与附件索引的读写。[objectstore](internal/objectstore/objectstore_test.go) 与 [blobs](internal/blobs/blobs_test.go) 另有单元测试，覆盖本地目录与内存两种实现的对象读写、前缀清理与长度校验；S3 另按本节的本地联调记录验证。P2 加固的用例跟着改动分布在各自包里：缓存代次在 [llmproxy](internal/llmproxy/embedding_cache_test.go) 与 [cloudpurge](internal/cloudpurge/cloudpurge_test.go)，遗留对象对账在 [backup](internal/backup/reconcile_test.go) 与 [objectstore](internal/objectstore/objectstore_test.go)，刷新事务与未验证账号保留期在 [auth](internal/auth/hardening_test.go) 与 [store/pg](internal/store/pg/refresh_atomic_test.go)；接入层的注册上限与启动清理在 [p2_hardening_test.go](internal/server/p2_hardening_test.go)。

模型路由测试覆盖来源优先级、权重与冷却、失败后换来源、嵌入拆批及合并和按用途计量。PostgreSQL 存储用例另覆盖来源、模型与路由的配置读写。

本机没有设置 `ZHIXIN_TEST_DATABASE_URL` 时，`internal/store/pg` 的用例会整体跳过，`go test ./...` 因此在没有数据库的机器上也能通过；改动 `schema.sql`、查询或这张用例自己的删表清单时，要在有 PostgreSQL 的环境（CI 或服务器上的临时库）再跑一次 `go test ./internal/store/pg`，否则生成的表结构对不上只会在 CI 或线上暴露。2026-11-20 新增 `user_identity` 时就漏改过删表清单，本地全绿、CI 失败。
