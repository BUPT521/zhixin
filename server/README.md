# 知新 · API 后端

> 本目录是知新的自建 API 服务，负责账号与登录、整库备份与行级增量同步（Sync v2）、模型请求代理（聊天、嵌入与云端 PDF 解析，可以配置多个来源）、运行时配置，另外提供应用内的更新检查与反馈接口，以及管理模型来源、用量、账号、反馈与实例设置的后台。为什么要有服务端、它不负责什么，见 [ADR-0008](../docs/adr/0008-取消单机边界引入账号同步与模型代理.md)；为什么用 Go、怎样分层，见 [ADR-0009](../docs/adr/0009-API后端采用Go与分层框架.md)。接口以 [api/openapi.yaml](api/openapi.yaml) 为准，本文只说明工程结构、约定与本地运行。

## 当前状态

> **现状摘要（2026-12-21）**：1.0.0 架构已定案（[ADR-0154](../docs/adr/0154-1.0.0前进一步精简范围并保留zvec.md) 至 [ADR-0156](../docs/adr/0156-服务端瘦身、两扇门与开放门纯付费及隐私同版修订.md)），S2 代码已经落地。服务端数据库结构按编号迁移到 `0023_legacy_baseline.sql`，现行 [schema.sql](internal/store/pg/schema.sql) 共 35 张表、24 条显式索引；`/readyz` 的 `schema_version` 与常量 `ClientSchemaVersion` 同为 43，`min_client_schema_version` 与 `MinClientSchemaVersion` 同为 43，`sync_protocol_version` 与 `SyncProtocolVersion` 为 2，旧字段 `backup_schema_version` 与 `schema_version` 同值，只保留一版过渡。迁移 `0023` 给升级前已经有云端行的账号打上 `sync_account.legacy_baseline`，这类账号在推送与拉取上先收到 409 `conflict` 与 `extra.reason=legacy_baseline`，用户在一台已经投影到 43 的设备上确认用本机整库重建云端之后标记清除。同步协议是 Sync v2：`GET /v2/sync/state`、`POST /v2/sync/push`、`GET /v2/sync/pull` 与 `POST /v2/sync/rebaseline` 以及分块重建的 `POST /v2/sync/rebaseline/start`、`POST /v2/sync/rebaseline/{session_id}/chunk` 与 `POST /v2/sync/rebaseline/{session_id}/commit`，设备名册走 `GET/PUT /v1/sync/devices`；按页精细解析（云端 PaddleOCR）走 `POST /v1/materials/pdf/parse`，相同原件的已解析页可按 7 天缓存复用，PDF 首次导入的轻量解析在客户端完成，精细解析与聊天、嵌入共用每日免费积分与购买积分；注册邮箱域名由 `GET/PUT /admin/v1/settings` 热更新。以下段落按 2026-12-21 的代码与 `schema.sql` 说明现行实现，遥测口径以 [ADR-0138](../docs/adr/0138-匿名遥测恢复版本平台并统计功能使用.md) 与 [ADR-0139](../docs/adr/0139-全设备日活与统一功能入口口径.md) 为准；S2 之前删除的旧同步结构与快照机制在各小节的“历史记录”里保留，只作留档。

路由由 `api/openapi.yaml` 经 `oapi-codegen` 生成到 `internal/api/`，`internal/server/routes.go` 只把生成的路由转发给各业务包的处理器；契约改了而转发没跟上时编译失败。账号、登录方式验证与找回密码、Sync v2 的同步状态、行级推送、拉取、重基线与分块重建（`/v2/sync/state`、`/v2/sync/push`、`/v2/sync/pull`、`/v2/sync/rebaseline` 与 `/v2/sync/rebaseline/start`、`/v2/sync/rebaseline/{session_id}/chunk`、`/v2/sync/rebaseline/{session_id}/commit`，[ADR-0125](../docs/adr/0125-行级游标同步v2与云端PDF解析计费边界.md)）与设备名册（`/v1/sync/devices`）、整库备份的上传下载与保留份数、附件的上传下载与存在检查、模型代理的转发、额度与云端 PDF 解析（`/v1/materials/pdf/parse`）都已经按契约实现。应用内的更新检查与反馈接口也已经在 2026-11-18 实现：`GET /v1/app/releases` 公开返回发布清单，`POST /v1/feedback` 公开接收反馈并写入 `feedback` 表，两者都不需要登录，取舍见 [ADR-0025](../docs/adr/0025-应用内更新检查与反馈的接口口径.md)。留存统计的服务端部分同日完成：登录账号按服务端收到的请求日期记活跃，未登录设备通过 `POST /v1/telemetry/active` 匿名上报，安装标识只保存 HMAC-SHA256，匿名数据按 180 天滚动删除；模型额度也支持按账号单独调整（`llm_quota` 表），调整不用重启服务（[留存统计](#留存统计)、[模型代理](#模型代理)）。账号管理于 2026-11-26 补上后台入口：管理员可以按邮箱或账号编号搜索账号、调整每日免费积分与注销账号，注销复用账号本人的清理流程，取舍见 [ADR-0078](../docs/adr/0078-管理后台的账号注销与额度管理.md)。同日后台补上反馈查看：管理员可以按关键字分页查看反馈、读取诊断摘要与删除单条，公开接口仍然只写不读，取舍见 [ADR-0079](../docs/adr/0079-管理后台的反馈查看.md)。留存统计的后台读取也在 2026-11-26 补上：后台增加“留存”页签，`GET /admin/v1/retention` 只读返回每日活跃与按首次出现日分组的 7 日、28 日留存，公开的上报接口仍然只写不读，取舍见 [ADR-0080](../docs/adr/0080-管理后台的留存视图.md)。服务端通过 `ZHIXIN_DATABASE_URL` 连接 PostgreSQL，账号、会话、同步行与设备名册、备份元数据、反馈、活跃数据与用量入库（`internal/store/pg`，查询由 `sqlc` 从 `internal/store/queries` 生成），字节放对象存储（`internal/objectstore`）：设了 `ZHIXIN_S3_ENDPOINT` 用 S3 兼容存储，没设时落到 `ZHIXIN_BLOB_DIR` 指定的本地目录，进程重启都不丢。空库首次配置模型时可以设 `ZHIXIN_APPLY_SCHEMA=1` 运行 `configure-models`，服务会按 `internal/store/pg/schema.sql` 建表，完成后将该变量改回 `0`。附件按内容寻址，服务端核对 SHA-256 之后保存，单个上限见配置表的 `ZHIXIN_MAX_ATTACHMENT_BYTES`，一个账号的全部附件另有总量上限 `ZHIXIN_MAX_ACCOUNT_ATTACHMENT_BYTES`，超限时上传返回 413 `storage_full`。

2026-11-18 的加固轮次把服务端的默认行为收紧：启动时自检生产配置（验证码不能写进日志、验证码与匿名统计的 HMAC 密钥必须固定、带凭据的上游地址必须走 https），公开写入接口在按地址的桶之外增加全局上限，反馈按保留期每日清理，登录失败按规范化的登录方式计预算，密码哈希受 Argon2 内存预算约束，每个账号的会话数有上限并在每天清理过期会话，刷新令牌轮换后只保留固定 60 秒的重试宽限，附件增加账号总量配额，清除云端数据统一为 `DELETE /v1/cloud`，模型代理增加未验证登录方式拒绝、账号并发上限、响应体上限、额度预留与实例总预算，发布清单要求 HTTPS、SHA-256 和 Ed25519 签名。配置项见下表，跨模块取舍与代价见 [ADR-0028](../docs/adr/0028-服务端加固的默认拒绝与预算.md) 和 [ADR-0031](../docs/adr/0031-云端写入与托管模型的资源预算.md)。

2026-11-20 的加固轮次补上了四处写路径的窗口：嵌入缓存按账号记代次（该机制已随迁移 0017 移除），清除云端数据之后，清除之前发出的嵌入请求写不回旧向量；刷新令牌的轮换与重放记录在同一个事务或同一把锁里完成；备份与附件对象每小时窗口之外由后台对账清理没有元数据的遗留字节；注册增加实例级上限，超过保留期仍没有任何已验证登录方式的账号由每日清理删除。取舍与代价见 [ADR-0037](../docs/adr/0037-遗留写路径与公开入口的加固.md)。

服务端表结构自 2026-12-02 的批 5（[ADR-0102](../docs/adr/0102-表结构变化改走升级路径.md)）起统一通过 `schema_migrations` 执行编号 SQL 迁移，不再停服清空账号，新版本发布前由 `deploy-server.yml` 先执行 `zhixin-api migrate` 完成迁移再切换服务；同步协议版本（`SyncProtocolVersion`，当前为 2）与客户端库结构版本（`ClientSchemaVersion`，当前为 43）分开定义，`/readyz` 用 `schema_version` 返回后者、用 `sync_protocol_version` 返回前者，另用 `min_client_schema_version`（`MinClientSchemaVersion`，当前为 43）给出仍然接受的最低结构版本，`backup_schema_version` 与 `schema_version` 同值，只保留一版过渡。现行结构到 `0023_legacy_baseline.sql` 为止共 35 张表、24 条显式索引，2026-11 至 2026-12-21 期间的表结构演进、同步表替换与已删除的表记录在[表结构](#表结构)的历史记录里。

模型代理按优先级与权重从多个来源选择路由，嵌入接口按路由配置拆批，聊天、嵌入与云端 PDF 解析分别记用量，合用账号的每日免费积分与购买积分。模型来源与路由可在[管理后台](#管理后台)配置，取舍见 [ADR-0029](../docs/adr/0029-模型来源路由与嵌入代理.md)。

服务端按 [ADR-0030](../docs/adr/0030-服务端不建检索索引.md) 不建检索索引，检索索引仍由客户端维护，服务端只承担“模型与文本到向量”这一层。嵌入自 2026-12-21 起改为无状态代理（[ADR-0156](../docs/adr/0156-服务端瘦身、两扇门与开放门纯付费及隐私同版修订.md) 决定 1，迁移 `0017_drop_embedcache.sql`）：`POST /v1/llm/embeddings` 每次把请求转发给选中的来源并返回本次向量，服务端不保存原文、向量或按账号的缓存，`POST /v1/llm/embeddings/lookup` 与 `X-Zhixin-Embedding-Cache` 请求头已从契约删除。客户端索引刷新先按 SHA-256 归并相同片段，再向来源嵌入全部片段，换机与索引重建不再有服务端命中可复用；不同账号导入同一份公开材料会各自向来源请求一次。历史 `chunks/` 与 `embeddings/` 对象按[运维手册](运维手册.md#414-表结构核对与迁移升级记录)手工清理。

CI 使用临时 PostgreSQL 17 实例执行服务端存储测试；开发机上的业务测试需要设置 `ZHIXIN_TEST_DATABASE_URL` 指向允许重建表的专用测试库，未设置时依赖 PostgreSQL 的用例会跳过。

账号保留时可以单独清空云端数据：`DELETE /v1/cloud` 的请求体必须重新提交当前密码 `{"password":"..."}`，依次删除该账号的全部备份、同步行与设备名册、附件索引与对象存储里的字节，以及对象存储里遗留的字节，成功返回 204，可重复调用，中途失败时重试从剩下的部分继续；清除期间这个账号的写入请求返回 409 `conflict`，客户端退避之后重试，会写设备名册的读请求照常返回、只是不更新名册，账号、会话与本机数据都不受影响。清除之后 `sync_account` 的 `head` 归零、`generation` 加 1，客户端按新世代从零对齐。原来的 `DELETE /v1/backups` 仍然保留，只清空备份，同样要在请求体提交当前密码；旧的提交序列删除接口已随旧同步协议一并移除。客户端设置页的“清除云端数据”调用 `DELETE /v1/cloud`，并在完成后显示状态、询问是否恢复自动同步。

第一套实例已经在一台单机 Debian 13 上跑起来，备份与附件的字节放阿里云 OSS 的 S3 兼容接口，部署方式见[部署与凭据](#部署与凭据)。客户端已经接入登录、登录方式验证、找回密码、整库备份、Sync v2 行级增量同步与“知新服务”模型来源；两台设备的同步走查由 [sync_walkthrough_test.go](internal/server/sync_walkthrough_test.go) 覆盖，真机走查与限额调整待内测阶段补做。更新检查与反馈的服务端接口也于 2026-11-18 就绪，应用内的提示与入口由吴闻杰在 M1 接入。登录方式验证与找回密码按 [ADR-0009](../docs/adr/0009-API后端采用Go与分层框架.md) 第 5 条已经落地。

PostgreSQL 存取用 `pgx` 加 `sqlc` 生成，契约用 `oapi-codegen` 生成并挂到标准库路由上，登录与刷新令牌用 `golang.org/x/time/rate` 限流，对象存储用 `minio-go` 访问，依赖清单与理由见 [ADR-0015](../docs/adr/0015-服务端引入代码生成与限流依赖.md) 与 [ADR-0016](../docs/adr/0016-对象存储与附件接口.md)。生成代码与客户端一样提交入库，提交前重新生成并核对没有差异；两个工具的版本固定在 [go.mod](go.mod) 的 `tool` 指令里，生成命令在 `server/` 目录下执行，`api/cfg.yaml` 里的输出路径相对这个目录：

```bash
cd server
go tool oapi-codegen -config api/cfg.yaml api/openapi.yaml
go tool sqlc generate
```

## 表结构

服务端 PostgreSQL 的表与索引以 [internal/store/pg/schema.sql](internal/store/pg/schema.sql) 为唯一真相，增量迁移放在 [internal/store/pg/migrations/](internal/store/pg/migrations/)，本节只说明用途；客户端本机 SQLite 的表在 [01](../docs/01-ER数据模型.md)，两份文档不互相复制。自批 5 与 [ADR-0102](../docs/adr/0102-表结构变化改走升级路径.md) 落地后，服务端改表不再停服清空账号重建：空库仍可由 `ZHIXIN_APPLY_SCHEMA=1` 调用 `ApplySchema` 按 `schema.sql` 一次建好表并写入 `server_install` 与全部基线迁移记录，已有实例则由 `zhixin-api migrate`（在部署工作流替换二进制之前运行）与服务启动阶段在 PostgreSQL 咨询锁下按版本号顺序执行尚未应用的 SQL 迁移（针对从无迁移表的 schema 34 存量库会自动登记 `0001_v34_baseline.sql` 后继续后续迁移，空白未建库则直接拒绝，防止错连空库被默默建表）。服务监听前还会把数据库的表、列类型、空性、默认值、主键、唯一约束、外键删除动作与索引同 `schema.sql` 逐项核对，不符时拒绝启动并由自动部署回滚到上一份可执行文件（[ADR-0096](../docs/adr/0096-服务端启动时核对表结构.md)）。

现行结构为 35 张表、24 条显式索引，迁移到 `0023_legacy_baseline.sql`。按用途分成七组：账号与会话是 `app_user`、`user_identity`、`auth_code`、`session`、`session_refresh_used` 与 `api_key`；同步是 `sync_account`、`sync_row`、`sync_row_asset`、`sync_device`、`sync_rebaseline_session` 与 `sync_rebaseline_staging`；备份与附件是 `backup`、`attachment` 与 `pdf_page_cache`；模型与计费是 `llm_provider`、`llm_model`、`llm_route`、`llm_health`、`llm_usage`、`llm_instance_usage`、`llm_settlement_failure`、`llm_charge_pending` 与 `llm_quota`；即刻收是 `nowpay_charge`、`nowpay_purchase` 与 `nowpay_balance`；留存与反馈是 `feedback`、`user_active`、`install_active`、`device_active` 与 `install_feature_active`；实例与配置是 `schema_migrations`、`server_install` 与 `app_setting`。分组只用于阅读，表名、列与索引以 `schema.sql` 为准，测试 `TestDropListCoversSchema` 核对删表清单覆盖全部表。

同步六张表与运行时配置表如下。`sync_row` 里的墓碑是永久保留的轻量行：`deleted_at` 非空时 `payload` 为空，拉取照常返回，供其他设备删除本地行；单账号的活跃行与墓碑合计不超过 256 MiB。`llm_usage.kind` 取 `chat`、`embedding` 或 `pdf`，云端 PDF 解析按 `pdf` 单独成行，额度与每日免费积分仍按账号合计。

| 表 | 用途 | 关键列与约束 |
|---|---|---|
| `sync_account` | 每账号一行：全局行游标与重基线世代（[ADR-0125](../docs/adr/0125-行级游标同步v2与云端PDF解析计费边界.md)） | `user_id` 主键并外键级联删除，`head` 是已分配的最大 `server_seq`，`generation` 初始为 1 且每次重基线与清除云端数据都加 1，`updated_at` 记录最近一次写入；`legacy_baseline` 由迁移 `0023_legacy_baseline.sql` 增加，默认 `false`，升级前已经有云端行的账号在迁移时置为 `true`，推送与拉取据此返回 409 `legacy_baseline`，确认重建云端的事务清空 `sync_row` 时一并置回 `false` |
| `sync_row` | 账号同步业务行与永久轻量墓碑：同一个业务主键只保留最新一行；`deleted_at` 非空即墓碑（[ADR-0120](../docs/adr/0120-抛弃类Git本地版本引擎改用行级增量同步与单一备份.md)、[ADR-0125](../docs/adr/0125-行级游标同步v2与云端PDF解析计费边界.md)） | `user_id` 外键级联删除，主键 `(user_id, table_name, row_id)`，`server_seq` 是账号内跨表单调递增的游标，`updated_at`、可空 `deleted_at` 与 `payload`；墓碑的 `payload` 为空，胜出判定比较 `max(updated_at, deleted_at)`；索引 `idx_sync_row_cursor (user_id, server_seq)` 支撑增量拉取 |
| `sync_row_asset` | 活跃同步行引用的附件 | 主键为 `(user_id, table_name, row_id, sha256)`，删除同步行时级联删除，回收按 `(user_id, sha256)` 查找 |
| `sync_device` | 账号级设备名册：设备标识、用户设置的别名与已经应用到的服务端游标（[ADR-0048](../docs/adr/0048-设备名册与提交来源的别名.md)） | `user_id` 外键级联删除，主键 `(user_id, device_id)`，`alias` 默认空串，`synced_seq` 不超过 `head`，`schema_version` 记录设备最近上报的客户端库结构版本（迁移 `0021_sync_device_schema_version.sql` 新增，`INTEGER NOT NULL DEFAULT 0 CHECK (schema_version >= 0)`，状态查询与拉取写入，推送与重基线只更新同步位置，0 表示尚未上报），`first_seen`、`last_seen`；索引 `sync_device_by_user_seen (user_id, last_seen DESC)` 支撑按最近出现时间倒序列表；Sync v2 不维护快照能力列 |
| `sync_rebaseline_session` | 两阶段分块重建云端的暂存会话 | `user_id` 外键级联删除，主键 `(user_id, session_id)`，`session_id` 为 UUID，记录 `expected_generation`、`expected_head`、`created_at` 与 `expires_at`；索引 `sync_rebaseline_session_expiry_idx (user_id, expires_at)` 供过期清理 |
| `sync_rebaseline_staging` | 分块上传、尚未提交的基线行 | 主键 `(user_id, session_id, position)`，`position` 按到达顺序从 1 递增，`table_name`、`row_id`、`updated_at`、可空 `deleted_at` 与 `payload` 与 `sync_row` 同形；复合外键指向会话并级联删除，提交时按 `position` 顺序写入 `sync_row` |
| `app_setting` | 实例运行时配置：保存无需重启即可生效的管理端设置，当前为注册邮箱域名白名单 `register_email_domains`（[ADR-0122](../docs/adr/0122-移除系统语音识别、下线内存存储并动态化注册域名限制.md)） | `key` 主键，`value` 非空，`updated_at`；启动时这里保存的值覆盖 `ZHIXIN_REGISTER_EMAIL_DOMAINS`，读取失败或存量值无法解析时回退环境变量 |

2026-11-18 的加固轮次新增了三张表，其中 `user_purge` 已随 schema 32 删除，现在只剩两张：

| 表 | 用途 | 关键列与约束 |
|---|---|---|
| `attachment` | 附件索引，按账号与内容哈希去重，用于账号附件总量配额 | `user_id` 外键级联删除，`sha256`、`size`、`created_at`、`probe_at`、`generation`（迁移 `0018_attachment_generation.sql` 新增的单调递增正整数代次，用于区分并发重传续期、失败回滚与孤儿回收），主键 `(user_id, sha256)`；对象字节仍在 `attachments/<账号>/<sha256>`，删号时按前缀清理；行上不保存回收标记，未引用回收按 `sync_row_asset` 判断，见[附件与备份的字节](#附件与备份的字节) |
| `session_refresh_used` | 已用刷新令牌的摘要与重试宽限，支撑轮换与 60 秒宽限 | `token_hash` 主键，`session_id` 与 `user_id` 外键级联删除，`request_id`，`rotated_at`、`grace_until` 与本次轮换发出的刷新令牌摘要；重放不带匹配 `request_id` 或超出宽限时撤销该账号全部会话与模型代理密钥并记录安全事件 |

与这两张表相关的现行索引是 `session(user_id, created_at DESC)` 与 `session_refresh_used(session_id)`。字段与索引以 `schema.sql` 为准，本节只用于说明用途，不复制建表语句。

2026-11-20 增加 `user_identity`，一个账号的联系方式各占一行；`auth_code` 改成按登录方式保存，`user_id` 允许为空，现行索引是 `user_identity(user_id, created_at)` 与 `auth_code(user_id)`：

| 表 | 用途 | 关键列与约束 |
|---|---|---|
| `user_identity` | 账号的登录方式：邮箱是当前唯一在用的种类 | `user_id` 外键级联删除，`kind` 的 check 约束只允许 `email`，`identifier` 是规范化之后的值，`verified_at` 为空表示还没有确认；`(kind, identifier)` 唯一，一条联系方式只能属于一个账号；`(user_id, created_at)` 支撑账号页按顺序列出 |
| `auth_code` | 按登录方式保存的验证码，确认登录方式与找回密码共用 | 主键（用途，kind，identifier），`user_id` 外键可空且删号时级联删除，只存 HMAC-SHA256；用途的 check 约束为 `verify_contact`、`reset_password` 与 `login` |

2026-11-20 的加固轮次曾为嵌入缓存增加 `embedding_cache_generation`：每个账号一行缓存代次，清空云端数据时加一，清除之前发出的嵌入请求因此写不回链接（[ADR-0037](../docs/adr/0037-遗留写路径与公开入口的加固.md)）；2026-12-01 的 schema 34 把按账号隔离的缓存换成共享池，向量本体与原文写在对象存储的 `chunks/<文本哈希>` 与 `embeddings/<对外模型>/<哈希前两位>/<文本哈希>` 下。

2026-12-21 按 [ADR-0156](../docs/adr/0156-服务端瘦身、两扇门与开放门纯付费及隐私同版修订.md) 决定 1，嵌入改为无状态代理，迁移 `0017_drop_embedcache.sql` 删除 `embedding_vector`、`embedding_cache_link`、`embedding_cache_generation` 与 `embedding_cache_usage` 四张表以及服务端写入原文与向量的双文件回收，`ZHIXIN_LLM_EMBEDDING_CACHE_BYTES` 配置一并移除。历史 `chunks/` 与 `embeddings/` 对象不再写入，也不再由对账任务覆盖，发布后按[运维手册](运维手册.md#414-表结构核对与迁移升级记录)手工清理；原文与向量不进入整库备份。

路由用量自 2026-12-21 起改由结构化日志记录（[ADR-0156](../docs/adr/0156-服务端瘦身、两扇门与开放门纯付费及隐私同版修订.md) 决定 2，迁移 `0016_drop_llm_route_usage.sql`）：代理每向上游发出一次路由尝试写一条 `msg` 为 `llm route usage` 的日志，字段包括 `request_id`、`day`（`ZHIXIN_TIMEZONE` 的自然日）、`kind`（`chat`、`embedding` 或 `pdf`）、对外 `model`、`provider_id`、`upstream_model`、`first_attempt`、`outcome`（`success`、`truncated`、`canceled` 或 `failed`）、`unbilled`、`tokens`、`estimated_tokens`、`input_tokens`、`cached_tokens`、`cached_reported` 与 `cost_micro_yuan`；日志只含上述计数与标识，不含账号、请求内容或回答正文。按自然日与路由汇总的 `llm_route_usage` 表、后台“路由统计”页与 `GET /admin/v1/usage` 一并删除，历史统计不再保留，排障时按日志字段筛选，用法见[运维手册](运维手册.md#6-排障)。该表自 schema 32 起陆续增加输入量、缓存命中、首次尝试与故障切换两栏以及成本微元列，这些列随迁移 0016 删除；计价与积分口径仍按 [ADR-0072](../docs/adr/0072-计费按路由单价与成本折算.md) 与 [ADR-0104](../docs/adr/0104-积分规则统一与不追扣.md) 保留在 `llm_usage`、`llm_route` 与 `llm_quota`。其余现行结构的编号迁移保持不变：`0003_route_pricing.sql` 与 `0004_cost_micro_yuan_billing.sql` 为 `llm_route` 增加单价三列并把各用量表切换为成本微元，`0006_points_rules.sql` 把 `llm_quota` 改为按积分计并为 `nowpay_charge.status` 增加 `waived`，`0007_auth_code_login_purpose.sql` 把 `auth_code.purpose` 放宽到 `verify_contact`、`reset_password` 与 `login` 三种用途，明细见[运维手册](运维手册.md#414-表结构核对与迁移升级记录)。

2026-11-24 增加 `api_key`，保存模型代理的接入密钥（[ADR-0063](../docs/adr/0063-模型代理接入密钥.md)），当时服务端共 25 张表，接入密钥的存储如下。

| 表 | 用途 | 关键列与约束 |
|---|---|---|
| `api_key` | 模型代理的接入密钥，给用户自己的脚本或第三方工具调用开放门 `/v1/open` 下的模型接口，不参与登录，也不持有学习数据；与访问令牌共用 Bearer 头，靠 `zx_` 前缀区分 | `user_id` 外键级联删除，`key_hash` 唯一且只存整个密钥的 SHA-256，`prefix` 是前 11 位用于展示，`revoked_at` 记录撤销并保留这一行，撤销超过 30 天的行由每日清理删除，`last_used_at` 按十分钟粒度更新；没有有效期列，每账号最多 20 把有效密钥，删号时随外键级联删除 |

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

2026-12-02 的批 5（[ADR-0102](../docs/adr/0102-表结构变化改走升级路径.md)）通过迁移 `0001_v34_baseline.sql` 与 `0002_batch5_schema.sql` 增加 `schema_migrations` 与 `server_install` 两张表。当时为旧同步协议建立的表与列已经在 `0008_v37_sync_v2.sql` 中替换为 `sync_account`、`sync_row` 与 `app_setting`；现行共 35 张表、24 条显式索引，以下列出迁移与建库相关的两张表。

| 表 | 用途 | 关键列与约束 |
|---|---|---|
| `schema_migrations` | 编号 SQL 迁移的执行记录（Z12、[ADR-0102](../docs/adr/0102-表结构变化改走升级路径.md)） | `version` 主键，`name` 与 `applied_at`；启动与 `zhixin-api migrate` 在咨询锁下按版本顺序执行未应用迁移 |
| `server_install` | 实例建库标记（Z10）：随空库建表或首次迁移写入固定单行，避免未初始化或错连的空库执行对象对账 | `id = 1` 主键与检查约束，`install_id` 与 `initialized_at` |

S2 落地的迁移 `0008_v37_sync_v2.sql` 新建 `sync_account`、`sync_row` 与 `app_setting`，把已有账号从旧世代初始化为新世代并清零游标；删除五张旧同步表与 `sync_device`、`attachment` 上的两个旧列；把 `llm_usage`、`llm_settlement_failure` 与 `llm_route_usage` 的用途约束扩展到 `pdf`（`llm_route_usage` 已由迁移 0016 删除）。2026-12-19 客户端库结构先升到 v38 并增加 PPTX 材料来源，随后按 ADR-0133 升到 v39 并给 `material_page` 增加可空的 `semantic_blocks_json` 列；服务端结构在后续批次继续按编号迁移到 `0023_legacy_baseline.sql`，`ClientSchemaVersion` 与 `MinClientSchemaVersion` 都是 43、`SyncProtocolVersion` 为 2，`/readyz` 的 `schema_version` 与 `min_client_schema_version` 为 43、`sync_protocol_version` 为 2、`backup_schema_version` 为 43。被删除的表与列逐项列在下面的历史记录里。

2026-12-18 的迁移 `0009_llm_provider_protocol.sql` 为 `llm_provider` 增加 `protocol` 列，取值为 `openai` 或 `dashscope`，默认 `openai`。已有来源升级之后仍按 OpenAI 兼容协议调用；要使用百炼原生文本向量接口的来源在管理后台显式选择 `dashscope`。这一步不增删表，表结构仍为 33 张。

2026-12-18 的迁移 `0010_telemetry_features.sql`（[ADR-0138](../docs/adr/0138-匿名遥测恢复版本平台并统计功能使用.md)）把 `install_active.app_version` 与 `install_active.platform` 恢复成可空列；旧线上库若仍保留 2026-11-27 删除前的 `NOT NULL DEFAULT ''` 原列，迁移会去掉非空与默认值，使旧客户端只发安装标识时仍能写入，统计时忽略空字符串。同一迁移新增 `install_feature_active(install_hash, day, feature)`，主键为三列，`feature` 检查为八项白名单。表结构增至 34 张。2026-12-21 的迁移 `0015_telemetry_feature_names.sql` 把白名单里的 `records` 改名为 `library`、`review_plan` 改名为 `todo`，并迁移已有行。

2026-12-18 的迁移 `0011_device_active.sql`（[ADR-0139](../docs/adr/0139-全设备日活与统一功能入口口径.md)）新建全设备日活表 `device_active(install_hash, day, app_version, platform)`，主键为 `(install_hash, day)`，版本与平台可空；把已有 `install_active` 行连同版本、平台复制进去，并为只有 `install_feature_active` 行的安装补一行版本、平台为空的设备活跃，再把 `install_active` 收窄为 `(install_hash, day, created_at)` 并删除版本、平台两列。设备日活不保存账号，也不与 `user_active` 关联；表结构增至 35 张。

### 历史记录：表结构演进与已删除的表

以下内容记录 S2 之前的表结构变化，只作留档；现行结构以上面的说明与 `schema.sql` 为准。

2026-11-17 至 2026-11-20 的建库与加固轮次陆续增加 `auth_code`、`feedback`、`user_active`、`install_active`、`llm_quota`、`attachment`、`session_refresh_used`、`llm_provider`、`llm_model`、`llm_route`、`llm_usage`、`embedding_cache`、`llm_instance_usage` 与 `embedding_cache_generation`，并增加 `app_user.email_verified_at`；`user_purge` 在 schema 32 删除。2026-11-20 把账号与登录方式拆开，`app_user` 只保留 `id`、`password_hash` 与 `created_at`，邮箱移进 `user_identity`，`auth_code` 的主键换成（用途，kind，identifier）（[ADR-0038](../docs/adr/0038-账号与登录方式分开.md)）。2026-11-27 增加 `llm_settlement_failure`，同日删除 `session_refresh_used.replaced_access_hash`、`install_active.app_version` 与 `install_active.platform` 三列并按 [ADR-0057](../docs/adr/0057-服务端改表清空重建.md) 重建库。2026-12-01 的 schema 34 把按账号隔离的 `embedding_cache` 换成共享池三张表（[ADR-0030](../docs/adr/0030-服务端不建检索索引.md)）；2026-12-02 的批 5 增加 `schema_migrations`、`server_install` 与 `sync_asset_ref`，此后服务端改表改用编号迁移。

2026-11-21 至 2026-11-23 围绕提交序列、快照压缩、命名版本与设备名册建立了 `sync_head`、`sync_snapshot`、`sync_snapshot_orphan`、`sync_commit_seen`、`sync_state`、`sync_commit`、`sync_ref` 与 `sync_device`，并在 `attachment` 上增加 `orphaned_at`；2026-12-02 的批 5 又给 `sync_state` 增加 `bytes_used`、`protocol_version`、`generation`，给 `sync_commit_seen` 增加 `seen_at`，给 `sync_device` 保留 `snapshot_capable` 与 `synced_seq`；2026-12-04 的迁移 `0005_sync_ref_source_time.sql` 为 `sync_ref` 增加 `source_updated_at`，命名版本的写入与删除从此共用本机编辑时间（[ADR-0054](../docs/adr/0054-数据版本位置标记补强.md)）。这些表和列在 `0008_v37_sync_v2.sql` 中全部删除，同步侧保留 `sync_account`、`sync_row`、`sync_row_asset` 与 `sync_device`，2026-12-21 又增加 `sync_rebaseline_session` 与 `sync_rebaseline_staging` 两张暂存表；对应的 `PUT /v1/sync/assets`、`PUT /v1/sync/snapshot`、`GET /v1/sync/head`、`GET /v1/sync/commits`、`DELETE /v1/sync/commits` 与 `GET/PUT /v1/sync/refs` 接口一并从契约移除，旧协议的操作说明只保留在[同步协议](#同步协议)的历史记录里。

2026-12-21 的三条迁移 `0015_telemetry_feature_names.sql`、`0016_drop_llm_route_usage.sql` 与 `0017_drop_embedcache.sql` 把遥测功能位改名为 `library` 与 `todo`，删除按自然日与路由汇总的 `llm_route_usage`，并删除共享嵌入池的 `embedding_vector`、`embedding_cache_link`、`embedding_cache_generation` 与 `embedding_cache_usage` 四张表；路由用量改由结构化日志记录，嵌入改为无状态代理。历史上写入对象存储 `chunks/` 与 `embeddings/` 前缀的对象不再产生，遗留字节按[运维手册](运维手册.md#414-表结构核对与迁移升级记录)清理。

同日的两条迁移 `0018_attachment_generation.sql` 与 `0019_sync_reclaim_indexes.sql` 不增删表，表数量仍为 32 张：`0018` 为 `attachment` 增加正整数代次列 `generation`，用于区分并发重传续期、失败回滚与孤儿回收；`0019` 新增 `attachment_created_idx`、`sync_row_material_source_hash_idx`、`sync_row_material_page_image_hash_idx` 与 `sync_row_attachment_list_idx` 四条索引，显式索引总数由 21 条增至 25 条，以支撑未引用附件回收的排序与部分表达式查找。

迁移 `0020_sync_row_asset.sql` 先为现有活跃行回填附件引用，再删除 `0019` 在 `sync_row` 上建立的三条索引，保留附件创建时间索引。迁移期间同步写入会等待回填事务结束。

迁移 `0021_sync_device_schema_version.sql` 为 `sync_device` 增加 `schema_version INTEGER NOT NULL DEFAULT 0 CHECK (schema_version >= 0)` 一列，记录各设备最近上报的客户端库结构版本，0 表示这台设备还没有上报过；这一步不增删表与索引，表数量仍为 33 张。

2026-12-21 的迁移 [0022](internal/store/pg/migrations/0022_sync_rebaseline_staging.sql) 新建两阶段分块重建云端的暂存会话表 `sync_rebaseline_session` 与暂存行表 `sync_rebaseline_staging`，表结构由 33 张增至 35 张，显式索引由 23 条增至 24 条；现有 `sync_row`、`sync_row_asset`、`sync_device` 与单步重基线的结构保持不变。

2026-12-21 的迁移 [0023](internal/store/pg/migrations/0023_legacy_baseline.sql) 给 `sync_account` 增加 `legacy_baseline BOOLEAN NOT NULL DEFAULT false`，并把迁移时 `head > 0` 的账号全部置为 `true`；同一迁移删除 `sync_rebaseline_session` 里的旧会话，因为旧会话记录的是 42 的页面主键。标记为真的账号在推送与拉取时返回 409 `conflict`、`extra.reason` 为 `legacy_baseline`，服务端保留升级前的云端行与附件引用，只有确认重建云端之后才在同一事务里清空 `sync_row`、写入新基线、递增 `generation` 并把标记置回 `false`；重建本身不受这个标记限制。这一步不增删表与索引，表数量仍为 35 张。

## 目录

```
server/
├── api/openapi.yaml            ← 接口契约，唯一真相
├── cmd/zhixin-api/             ← 入口：读配置、连接 PostgreSQL、装配对象存储、启动与优雅退出
├── 运维手册.md                  ← 资源清单、授权方式与配置
├── internal/
│   ├── config/                 ← ZHIXIN_* 环境变量、发布清单文件与来源 key 的 AES-256-GCM 加密
│   ├── httpx/                  ← problem+json、JSON 解码与大小上限、请求编号、访问日志、异常恢复、请求体落盘校验、429、进程内令牌桶限流
│   ├── admin/                  ← 管理令牌校验、后台页面（ui/ 编进可执行文件）、账号管理、反馈查看、留存视图、列表分页与设置
│   ├── api/                    ← 生成的路由与类型（来自 api/openapi.yaml）
│   ├── auth/                   ← 账号、argon2id 密码与不透明令牌、鉴权中间件、登录失败预算与注册域名校验
│   ├── backup/                 ← 整库备份与保留份数，以及 `backups/` 前缀的遗留对象对账
│   ├── blobs/                  ← 附件对象：按内容寻址的上传、下载、存在检查与 `attachments/` 前缀的遗留对象对账
│   ├── cloudpurge/             ← 清除云端数据的步骤编排
│   ├── feedback/               ← 应用内反馈：校验、限流、保存、保留期清理与存储接口
│   ├── llmproxy/               ← 模型来源与路由、聊天、嵌入与云端 PDF 解析代理、每日额度与积分、管理接口
│   ├── nowpay/                 ← 即刻收的积分包购买、核销与余额副本
│   ├── objectstore/            ← 字节存储：S3 兼容、本地目录与内存三种实现
│   ├── payment/                ← 支付宝开放平台的签名、验签与网关调用
│   ├── periodic/               ← 周期任务的公共循环
│   ├── release/                ← 发布清单的读取、校验与更新检查接口
│   ├── retention/              ← 留存统计：匿名活跃上报、登录活跃记录与保留期清理
│   ├── routepolicy/            ← 公开操作表，与契约的 security: [] 对齐
│   ├── server/                 ← 装配路由与中间件，端到端测试与两台设备的同步走查
│   ├── store/                  ← sqlc 查询源（queries/）与生成代码（db/）
│   ├── store/db/               ← sqlc 生成的查询代码
│   ├── store/pg/               ← PostgreSQL 实现与表结构（schema.sql、migrations/）：账号、会话、同步行与设备名册、动态配置、备份、附件索引、用量、反馈与活跃数据
│   ├── syncsvc/                ← Sync v2 行级游标同步、重基线、设备名册与未引用附件回收
│   └── testutil/               ← 各包处理器测试共用的辅助工具
│       ├── authtest/           ← 注册与确认登录方式的测试辅助
│       └── pgtest/             ← 为业务测试提供独立 PostgreSQL schema 的辅助
└── Dockerfile
```

每个业务包定义自己的存储接口，`server.ProductionStores` 在服务启动和集成测试中使用同一套 PostgreSQL 实现。按 [ADR-0122](../docs/adr/0122-移除系统语音识别、下线内存存储并动态化注册域名限制.md)，业务测试需要专用的 PostgreSQL 17 测试库，备份、附件与向量的字节可由测试用的内存对象存储保存。业务包之间只通过 `auth.MustPrincipal` 取得当前账号，不互相引用存储；鉴权由 `auth.Middleware` 在路由层统一安装，令牌无效返回 401，读取令牌时存储故障走统一的 500 problem，两者都带 `request_id`。删除账号时 `server.DeleteAccountData` 把各存储的清理合成一次操作，任何一步失败都保留账号，以便重试。每个业务包都带处理器测试，共用 `internal/testutil` 的进程内客户端；`server_test.go` 只留装配、中间件顺序、鉴权、限流与 404 这类横切用例。

## 约定

- 业务接口带 `/v1` 前缀，Sync v2 的同步接口挂在 `/v2/sync` 下（`/v2/sync/state`、`/v2/sync/push`、`/v2/sync/pull` 与 `/v2/sync/rebaseline`），设备名册是 `/v1/sync/devices`，管理接口在 `/admin/v1` 下，法律文本直接挂在 `/legal` 上；请求与响应用 JSON。错误一律是 `application/problem+json`，`code` 取 [契约](api/openapi.yaml) 里的 `ProblemCode` 枚举，客户端按 `code` 分支，`detail` 只给开发者看，不能写入学习内容、SQL、令牌或路径。
- 响应统一带 `X-Content-Type-Options: nosniff` 与 `Cache-Control: no-store`：接口响应里可能出现账号信息与学习数据，禁止浏览器猜测内容类型，也禁止中间层缓存。
- JSON 请求体拒绝未知字段与多余内容，超过上限返回 413。读取请求体时，相邻两次读到数据之间受 `ZHIXIN_BODY_IDLE_TIMEOUT` 限制，从请求进入读取中间件到读完受 `ZHIXIN_BODY_TOTAL_TIMEOUT` 限制，任一期限到达都会中断读取。请求体的期限只约束读取，SSE 响应仍可继续写入。
- 中间件顺序固定为 request_id、访问日志、安全响应头、异常恢复、记录路由、鉴权、上传限流、云端写入互斥、临时文件预算、同步并发槽、可缓存标记、业务；401 与 429 都带 `request_id` 并进访问日志。上传限流在鉴权之后、云端写入互斥之外，按账号计数，备份、附件、同步推送、重基线与分块上传共用一个桶；未验证账号的 403 与清除期间的 409 同样消耗一次额度，不能拿这两条路径反复请求，未认证的 401 不占用账号额度。
- 鉴权默认要求 Bearer：中间件按路由模式 `r.Pattern` 判断，只有契约里标了 `security: []` 的操作公开，即存活与就绪检查、注册、登录、刷新令牌、找回密码与重设密码、发布清单、反馈与匿名活跃上报，其余一律要求访问令牌。Bearer 的凭据以 `zx_` 开头、共 39 个字符且末尾校验码对得上时按模型代理密钥校验，只接受 `/v1/open` 下的模型接口，访问 `/v1/llm` 等其余受保护路由回 403 `key_scope_denied`（[ADR-0063](../docs/adr/0063-模型代理接入密钥.md)、[ADR-0156](../docs/adr/0156-服务端瘦身、两扇门与开放门纯付费及隐私同版修订.md)）。公开操作表集中在一处（`internal/routepolicy`），内容与契约的 `security: []` 对齐；增删接口时要改契约，并在同一个 push 里同步这张表。令牌无效返回 401，读取令牌时存储故障走统一的 500 problem，两者都带 `request_id`。
- 来源地址只信配置的反向代理网段：`ZHIXIN_TRUSTED_PROXIES` 写逗号分隔的 IP 或 CIDR，只有直接对端落在其中时才取 `X-Forwarded-For` 的最后一项作为客户端地址，前面的项由客户端自己写，不可信；没有配置时只看直接对端，客户端自己写这个头也换不到另一个限流桶。IPv6 地址按 /64 归并成同一个桶，因为一台机器可以用同一个 /64 内的不同地址绕过按地址的限流。
- 登录失败按规范化的登录方式计预算，默认每秒补 0.017 个令牌、最多攒 10 个，超出时短暂返回 429，登录与删号的密码确认共用一个口径；argon2id 密码哈希同时占用的内存受 `ZHIXIN_ARGON2_MEMORY_BUDGET_MIB` 约束，并发哈希数由预算除以单次约 64 MiB 得出，超出时排队而不是继续申请内存。仍使用旧参数（`m=19456,t=2,p=1`）摘要的账号在密码登录成功时把摘要升级为现行参数；配置了 `ZHIXIN_LEGACY_PASSWORD_DEADLINE` 且已到截止时间时，密码校验通过后返回 403 `password_upgrade_required`，不发会话也不改写摘要，客户端提示改用邮箱验证码登录并重设密码。
- 每个账号最多保留 `ZHIXIN_MAX_SESSIONS_PER_USER` 个会话，新登录超过上限时删最旧的，过期会话每天清理一次。刷新令牌轮换之后，旧刷新令牌只在固定的 60 秒宽限内、且客户端带同一个 `request_id` 重试时才被接受；其他重放按盗用处理，撤销这个账号的全部会话与模型代理密钥并记录安全事件，因此客户端每次刷新都要带 `request_id`。
- 删除账号、清除云端数据与清空备份都要重新提交当前密码：`DELETE /v1/me`、`DELETE /v1/cloud` 与 `DELETE /v1/backups` 的请求体都是 `{"password":"..."}`，密码错误返回 401 `invalid_credentials`，应用只提示密码错误并保留当前登录。清除云端数据统一走 `DELETE /v1/cloud`，清除期间这个账号的写入返回 409 `conflict`，见[同步协议](#同步协议)。
- 聊天、嵌入与云端 PDF 解析在账号没有任何一种已验证登录方式时都返回 403 `contact_unverified`；每个账号同时最多 `ZHIXIN_LLM_CONCURRENT_PER_USER` 个托管请求，整个实例的在途字节受 `ZHIXIN_LLM_MAX_INSTANCE_BYTES` 约束，非流式响应不超过 `ZHIXIN_LLM_MAX_RESPONSE_BYTES`，流式响应有空闲与总时限；额度在请求开始时预留、按实际用量结算，账号用途额度与实例当日总预算任一用完都返回 429 `quota_exceeded`。
- 附件的单个上限、账号总量上限与 `storage_full` 见[附件与备份的字节](#附件与备份的字节)；发布清单的地址必须是 https，记录的两项签名与顶层 `manifest` 外层签名都必填，加载时用可信密钥文件验证并核对有效期、序号与历史状态，见[更新检查](#更新检查)。
- `/admin/v1/` 下的管理操作按匹配到的路由校验独立的管理令牌，配置方式见[管理后台](#管理后台)。
- 契约绑定的参数由生成的路由解析后传入处理器，缺 header 或参数不是整数由统一的错误处理函数返回 problem+json，处理器不再自己解析一遍；存储查询的参数统一用 `sqlc.arg`，日期与时间解析失败直接报错。
- 访问日志只记录路由模式、状态码、字节数与耗时，不记录请求体、查询串与请求头；模型代理不保存请求与回答正文，只记 token 数。
- 服务端把同步协议版本（`server.SyncProtocolVersion`）与客户端库结构版本（`server.ClientSchemaVersion`）分开管理（[ADR-0102](../docs/adr/0102-表结构变化改走升级路径.md)、[ADR-0159](../docs/adr/0159-结构版本范围与冻结后的兼容升级.md)）：`GET /readyz` 返回 `schema_version`（服务端认识的最新结构版本，当前为 43）、`min_client_schema_version`（仍然接受的最低结构版本，当前为 43）、`sync_protocol_version`（当前为 2）与 `backup_schema_version`（旧字段，与 `schema_version` 同值，只保留一版过渡），同步状态、推送、拉取、重基线与分块重建、备份上传都按 `X-Schema-Version` 判断请求版本是否落在 `[min_client_schema_version, schema_version]` 之内，越界时在读写云端数据之前返回 400 `invalid_request` 并带出当前区间，测试 `TestClientSchemaVersionMatchesDocs` 核对 `ClientSchemaVersion` 与 `SyncProtocolVersion` 都和 [01](../docs/01-ER数据模型.md) 开头一致。客户端只改本地库表结构时只需调整 `ClientSchemaVersion`，不必打断云端同步兼容；只有同步行形状或同步协议请求、响应的语义改变时才推进 `SyncProtocolVersion`。
- 1.0.0 之前接口仍允许按产品需求演进（[ADR-0001](../docs/adr/0001-开发阶段不向下兼容.md)），但服务端 PostgreSQL 表结构变化自批 5 起改为通过编号迁移脚本平滑升级，不再清空现有账号数据。

## 同步协议

S2 起服务端与客户端只走 Sync v2：每个账号在 `sync_account` 里有一行同步状态（游标 `head` 与世代 `generation`），业务数据按表名与行主键存进 `sync_row`，同一主键只保留最新一行或一条永久墓碑。客户端在本机 `app_meta` 里保存 `sync_last_seq` 与 `sync_generation`，先 `GET /v2/sync/state` 读取 `(head, generation, schema_version, min_client_schema_version, sync_protocol_version)`，再按拓扑顺序 `POST /v2/sync/push` 推送脏行、按游标 `GET /v2/sync/pull` 拉取行与墓碑；整库恢复之后，小库用 `POST /v2/sync/rebaseline` 单步重建云端基线，行数较多时用 `POST /v2/sync/rebaseline/start`、`POST /v2/sync/rebaseline/{session_id}/chunk` 与 `POST /v2/sync/rebaseline/{session_id}/commit` 两阶段分块重建。状态、推送、拉取、重基线与三个分块重建接口都接受可选的 `X-Device-Id` 与 `X-Schema-Version` 请求头，客户端用后者上报本机库结构版本，缺失时按 42 处理（43 之前发出的客户端不带这个头），当前最低版本已经升到 43，因此不带这个头的请求会在读写云端数据之前被拒绝并提示升级应用；上报版本低于 `min_client_schema_version` 或高于 `schema_version` 时，服务端在读写云端数据之前返回 400 `invalid_request`，`extra.reason` 为 `schema_range`，`extra` 同时带 `schema_version` 与 `min_client_schema_version`。设备名册走 `GET/PUT /v1/sync/devices`。设计取舍见 [ADR-0125](../docs/adr/0125-行级游标同步v2与云端PDF解析计费边界.md)，字段与错误码以[契约](api/openapi.yaml)为准。

推送（`POST /v2/sync/push`）的请求体是 `generation` 与 `rows`，每行带 `table_name`、`row_id` 与 `updated_at`，删除时带 `deleted_at`、不带 `payload`。`sync_account.legacy_baseline` 为真的账号先返回 409 `conflict`，`extra.reason` 为 `legacy_baseline`，用户确认重建云端之后这个标记清除、推送才继续。服务端再核对 `generation` 等于云端 `sync_account.generation`，不一致返回 409 `conflict`，`extra.reason` 写 `generation_mismatch` 并带出云端 `generation` 与 `head`，客户端先拉取对齐再重推。通过校验之后在同一个事务里比较 `max(updated_at, deleted_at)`：时间戳按 UTC 存储，严格晚于已存行的写入胜出并分配新的 `server_seq`，相等或更早的写入跳过，响应里 `applied` 为假、`server_seq` 是已存行的序号，客户端据此判断这条写入在并发冲突中较旧。带 `deleted_at` 的行记为墓碑，`payload` 置空并永久保留，其他设备拉取之后据此删除本地行。单批 1 至 200 行、单行 `payload` 至多 2 MiB、整次请求至多 16 MiB，超出返回 413 `payload_too_large`；账号的活跃行与墓碑合计超过 256 MiB 时返回 413 `storage_full`。推送与其余云端写入共用账号级的写入速率与同步并发槽，账号没有任何已验证登录方式时返回 403 `contact_unverified`。

拉取（`GET /v2/sync/pull`）按 `(user_id, server_seq)` 游标返回序号大于 `after_seq` 的行，按序号升序，墓碑一并返回。`sync_account.legacy_baseline` 为真的账号在这里同样先收到 409 `conflict` 与 `extra.reason=legacy_baseline`，升级前的云端行在确认重建之前不会交给任何设备。`after_seq` 与 `generation` 默认 0，`limit` 取 1 至 1000、默认 200；响应带 `head`、`generation`、`has_more` 与 `reset_required`。客户端 `generation` 为 0 时按首次拉取处理；大于服务端世代返回 409 `conflict`（`generation_mismatch`）；非 0 且小于服务端世代时，服务端忽略旧游标、从 0 返回全量行并把 `reset_required` 置真；当前客户端收到 `reset_required` 时在落地页抛出 `StateError`，需要按新世代重新对齐，不会自动清空本机同步行。一次拉取的字节受 `ZHIXIN_SYNC_PULL_MAX_BYTES` 约束（默认 4 MiB，最低按单行 2 MiB 抬高，最大 32 MiB），达到预算就在该行截断并把 `has_more` 置真；游标的下一条单独就超出页预算时返回 413 `payload_too_large`，需要客户端先备份本机数据再走重基线。拉取带 `X-Device-Id` 时把本页起点记入设备名册，`reset_required` 或首次拉取时位置记 0，因此设备位置不沿用旧世代的游标。

重基线（`POST /v2/sync/rebaseline`）用于整库恢复：客户端先补传附件，再提交当前全量业务行，请求体同样是 `rows`，0 到 50000 行、总量至多 32 MiB。服务端在单个事务内清空该账号的 `sync_row`，按提交顺序写入新基线行并把 `server_seq` 从 1 重新编号，`head` 等于行数、`generation` 加 1，同时把 `legacy_baseline` 置回 `false`，随后复位设备位置：发起重基线的设备记在当前 `head`，其余设备记 0。响应返回新的 `head` 与 `generation`，其他设备下一次拉取会拿到 `reset_required` 并全量重对齐，仍用旧世代的推送返回 409、不会与旧数据混合。重基线与清除云端数据一样受账号级云端写入互斥保护，生产实例要求至少一种登录方式已经验证。

分块重建用于行数超过单步上限的整库恢复。客户端先补传附件，再调用 `POST /v2/sync/rebaseline/start` 提交 `expected_generation` 与 `expected_head`；服务端锁定账号并核对当前世代与头游标，不等时返回 409 `conflict`，`extra.reason` 写 `generation_mismatch` 并带回当前 `generation` 与 `head`，相等时建立有效期 1 小时的暂存会话，响应带 `session_id`、`expires_at`、`max_rows`（50000）与 `max_bytes`（32 MiB）。随后客户端调用 `POST /v2/sync/rebaseline/{session_id}/chunk` 按暂存顺序分块上传，单块 1 至 2000 行、序列化后至多 16 MiB，响应带 `received_rows` 与 `received_bytes` 两个截至本块的累计值；累计超过 50000 行或 32 MiB 时返回 413 `payload_too_large` 并回滚本块，会话不存在或已过期返回 404 `not_found`。最后调用 `POST /v2/sync/rebaseline/{session_id}/commit`，服务端在单个事务内再次锁定账号并核对 start 时记下的世代与头游标，任一变化返回 409 `conflict`（`extra.reason` 为 `baseline_changed`），核对与累计上限检查通过之后按暂存顺序写入 `sync_row`、从 1 重新编号 `server_seq`、令 `head` 等于写入行数、`generation` 加 1、把 `legacy_baseline` 置回 `false`、复位设备位置并删除会话，响应与单步接口相同；同一个主键按单步重建的 LWW 规则去重，`sync_row_asset` 由既有触发器依据写入后的载荷刷新。提交成功后会话即不存在，重复提交返回 404 `not_found`；过期未提交的会话与暂存行由每天一次的清理任务删除。三个新接口与单步接口一样校验结构版本范围并受账号云端写入的登录方式验证与互斥保护，单步接口继续保留给行数较少的重建。

设备名册由同步请求维护（[ADR-0048](../docs/adr/0048-设备名册与提交来源的别名.md)）。同步请求带可选的 `X-Device-Id`（不超过 64 字节）时，服务端把设备记入名册；拉取按本页起点推进这台设备的 `synced_seq`，该值只增不减且不超过 `head`，状态查询与拉取同时把上报的 `X-Schema-Version` 记入 `schema_version`，推送与重基线只更新同步位置、不改这一列，重基线时发起设备记在当前 `head`、其余设备归零。`GET /v1/sync/devices` 先记录本次请求的设备，再按 `last_seen` 倒序返回最多 50 条，每条带 `device_id`、`alias`、`synced_seq` 与 `last_seen`，刚登录还没同步过的设备打开账号页时因此也能看到自己；`PUT /v1/sync/devices` 修改一台已知设备的别名，别名去掉首尾空白之后 0 至 64 个字符，空串表示清除，未知设备返回 404 `not_found`。名册只记录发过同步请求的设备，随清除云端数据与删除账号一起清空。

清除云端数据（`DELETE /v1/cloud`）需要用请求体 `{"password":"..."}` 重新提交当前密码，依次删除备份、同步行与设备名册、附件索引与对象存储字节，可重复调用，失败之后从剩下的部分继续，成功返回 204；同步这一步把 `head` 归零、`generation` 加 1，客户端下一次同步按新世代从零对齐。清除期间这个账号的写入返回 409 `conflict`，会写设备名册的读接口（`GET /v2/sync/state`、`GET /v2/sync/pull` 与 `GET /v1/sync/devices`）照常返回、只是跳过名册更新，因此清除之后不会再被在途读请求写回设备行。互斥状态保存在进程内，服务端按单实例部署，进程中途退出之后由用户重发一次清除；从崩溃到重试之间另一台设备推送的内容会在重试时一并清除。删除账号本身走 `DELETE /v1/me`，需要重新提交密码，删除之后账号、会话与云端数据一并消失；清空全部整库备份走 `DELETE /v1/backups`，同样需要密码确认。

客户端只需提交同步行。服务端在同一事务内按合并后的完整载荷刷新 `sync_row_asset`，因此旧设备只修改标题时，新设备添加的图片仍受保护。扫描范围与清理步骤见[附件与备份的字节](#附件与备份的字节)。

**历史记录**：S2 之前的同步按提交序列组织，客户端带上 `base_seq` 推送提交，服务端在 `sync_state` 上追加并按快照压缩，拉取返回 `earliest_seq` 与 `snapshot`，游标落在已删除区间时返回 410 `history_compacted` 并按快照重建；另有一套命名版本 `GET/PUT /v1/sync/refs`、业务附件清单 `PUT /v1/sync/assets` 与设备能力头 `X-Sync-Capabilities`。这些接口、表与 410 重建流程已随 `0008_v37_sync_v2.sql` 删除，表结构的变化见[表结构](#表结构)的历史记录。现行两台设备的走查用例是 [sync_walkthrough_test.go](internal/server/sync_walkthrough_test.go)，覆盖基线推送、时间戳 LWW 冲突收敛、永久墓碑同步、附件哈希共享与云端重基线对齐；[batch5_test.go](internal/server/batch5_test.go) 另覆盖未引用附件回收与 `TestSyncV2RebaselineGenerationMismatch`。真机上的两台设备走查待内测阶段补做。

## 附件与备份的字节

整库备份是客户端导出的 zip 原样保存，服务端只核对 `X-Content-SHA256`、`X-Schema-Version`（落在 `min_client_schema_version` 与 `schema_version` 之间，当前两者都是 43）与大小，不打开内容，上传版本越界时返回 400 `invalid_request`，`extra` 带当前区间的 `schema_version` 与 `min_client_schema_version`；备份记录保存上传时的结构版本，下载时用响应头 `X-Schema-Version` 返回。附件走 `/v1/blobs/{sha256}` 与 `/v1/blobs/exists`，路径里的 `sha256` 就是内容的哈希：`PUT` 把请求体写到临时文件并计算哈希，与路径一致才保存，`POST /v1/blobs/exists` 一次接受最多 1000 个哈希（请求体不超过 128 KiB）并从 `attachment` 索引返回当前账号已存在的子集，供客户端在同步上传前替代逐个 `HEAD` 检查，单条 `HEAD` 仍保留给单对象检查，`GET` 取回原始字节，客户端拉取时每批最多 8 个或 4 MiB 分批落库。两者都按账号隔离，键分别是 `backups/<账号>/<id>.zip` 与 `attachments/<账号>/<sha256>`，删除账号时按前缀清理；附件在同一个账号里按内容去重，不同账号之间不共享对象，因此 `HEAD` 与批量存在查询都不会泄露别的账号有没有传过同样的内容。

未引用附件的回收由服务端每天扫描一次（[ADR-0125](../docs/adr/0125-行级游标同步v2与云端PDF解析计费边界.md)）：创建时间早于 `ZHIXIN_ATTACHMENT_ORPHAN_GRACE`（默认 24 小时）且没有被任何活跃 `sync_row` 引用的附件，连同索引行与对象存储字节一起删除，账号总量配额随之释放。服务端只读取顶层以 `_hash` 结尾的单个哈希与以 `_hashes_json` 结尾的数组，按完整的小写 SHA-256 值去重。墓碑和空载荷不保留引用。扫描按创建时间取一批最多 500 条，回收之前在同一行锁内复核引用与宽限期，避免与并发推送互相干扰。

设置了 `ZHIXIN_S3_ENDPOINT` 时用 S3 兼容存储，没设时写到 `ZHIXIN_BLOB_DIR`。第一套实例与桶在同一个地域，生产配置用内网端点 `oss-cn-beijing-internal.aliyuncs.com`，服务端到对象存储的流量不占公网带宽、也不产生外网流出费用；本机联调与跨地域的实例用公网端点，取舍与实测见[运维手册](运维手册.md#417-对象存储走内网端点)。上传的请求体先落到系统临时目录再入库，单份备份与附件的默认上限分别为 256 MiB 和 32 MiB，两个上传入口在读取请求体之前按单次上限预留临时空间，单个服务进程合计最多预留 1 GiB，用尽时返回 503 `unavailable`。实例要求至少一种登录方式已经确认之后才接受同步、备份和附件写入，没有任何已验证方式时返回 403 `contact_unverified`。字节目前仍经 `zhixin-api` 转发；2026-12-01 定为上传经服务端、下载直连对象存储，形态与实测见 [ADR-0016](../docs/adr/0016-对象存储与附件接口.md)。设置了 `ZHIXIN_S3_REFERER` 时每个发往对象存储的请求都带上这个 Referer，bucket 的防盗链白名单因此只需要放站点域名；SDK 调用带 `Authorization` 本来就不受 Referer 校验，统一带上是为了换成预签名、STS 这类不带 `Authorization` 的路径时行为不变。

附件另有账号总量配额。每写入一个新对象之前，服务端按 `attachment` 表核对这个账号已用的字节数加上本次大小是否超过 `ZHIXIN_MAX_ACCOUNT_ATTACHMENT_BYTES`（默认 2 GiB），超过时返回 413 `storage_full`，`extra` 里带 `used_bytes` 与 `limit_bytes`，客户端提示用户清理附件或换一个账号；同一账号重复上传相同内容命中同一个对象与同一行索引，不重复计入总量。配额与用量读的是 `attachment` 索引，每次上传成功时同时写索引行；历史上只按对象前缀写入过字节、没有索引行的实例已随 schema 32 重建库清空，回填命令与 `ListAttachments` 查询一并删除（[数据库结构过度设计审查](../docs/archive/2026/数据库结构过度设计审查.md) 的 V6）。

备份的元数据与字节分两步写：备份上传先写对象再写行，附件上传先写索引行再写对象，删除与保留裁剪先删行再删对象，中断时只会留下没有元数据的对象，不会出现列表里有、下载失败的记录。删对象失败或请求被取消时，待删的 id 已经从库里消失，重试拿不到它们，所以服务在 `ZHIXIN_RECONCILE_ENABLED` 为 `1`（默认开启）时按 `ZHIXIN_BACKUP_RECONCILE_INTERVAL`（默认 24 小时）对账一次：在确认账号表或对应索引表非空后，分别列出 `backups/` 与 `attachments/` 下的对象，对 `backup` 与 `attachment` 表里查不到对应行且写于一小时之前的遗留对象，在每前缀单次不超过 100 个且不超过列出对象 5% 的上限内先移入 `quarantine/<日期>/<原键>`，满 7 天后再由对账循环删除并写结构化日志；超过上限时只写警告日志等待人工确认，一小时宽限期内的对象与 `.part-*` 临时文件不会提前移动。

附件上传先预留配额并写入索引，再保存对象。如果进程在两步之间退出，批量查询仍会返回这条索引，客户端就会跳过补传。为此，服务端在同一个对账开关下每六小时核对最多 100 条附件索引，优先检查等待最久的记录。[迁移 0013](internal/store/pg/migrations/0013_attachment_probe.sql) 新增的 `probe_at` 记录最近一次领取检查任务或重新预留配额的时间，首次检查前按创建时间排序。只有等待超过一小时的记录才会入选。服务端在访问对象存储前就写入领取时间，因此重启后仍能继续轮查，但检查中断的记录也要等到下次轮到时才会重试。

当本轮不足 20 条、缺失比例超过 5% 或对象存储返回临时错误时，服务端保留整批索引。其余情况下，只有对象存储明确报告缺失且领取时间仍与本轮一致时，服务端才删除索引并释放配额。如果用户在检查期间重新上传同一附件，新的预留时间会使先前的检查结果失效。

## 登录方式验证与找回密码

账号与登录方式分开放：`app_user` 只保存密码，邮箱这类联系方式在 `user_identity` 各占一行，取舍与代价见 [ADR-0038](../docs/adr/0038-账号与登录方式分开.md)。`user_identity.kind` 与 `auth_code.kind` 的 CHECK 约束都只允许 `email`，代码也只接受邮箱；注册与登录遇到识别出的手机号仍按 `invalid_request` 拒绝。

注册分两步：先调用 `POST /v1/auth/register/verification` 向要注册的邮箱发一枚六位验证码，再用 `POST /v1/auth/register` 带上 `code` 与密码完成注册。两步的请求体都用 `identifier` 表示登录方式的值，服务端按值的形状识别种类并规范化：含 `@` 的按邮箱、转小写之后按 RFC 5322 的简单地址校验，符合可选加号加 6 至 20 位数字的按手机号，其余是无效输入。同一条联系方式已经登记时发码与注册都返回 409 `identifier_taken`，已经登记过的邮箱不再发信；注册时验证码不对、过期、输错次数过多或没有发过返回 400 `invalid_code`，账号不写入也不返回令牌（[ADR-0105](../docs/adr/0105-注册时要求邮箱验证.md)）。

内测期间注册还受邮箱后缀限制：默认只允许 `bupt.cn`，按 `@` 之后的完整域名精确匹配，其他后缀在发码与注册两步都返回 400 `email_domain_not_allowed` 并在 `extra.allowed_domains` 带出清单。限制只作用于注册，登录、找回密码与已有账号的云端写入照旧。允许的域名清单保存在 `app_setting` 里，运行期间由管理员通过 `GET/PUT /admin/v1/settings` 热更新，保存后立即生效、重启后仍然有效；`ZHIXIN_REGISTER_EMAIL_DOMAINS` 只是 `app_setting` 没有值时的初始默认值，公测开放注册时提交空数组或 `["*"]` 即可，不必重启，取舍见 [ADR-0085](../docs/adr/0085-内测注册限定学校邮箱.md) 与 [ADR-0122](../docs/adr/0122-移除系统语音识别、下线内存存储并动态化注册域名限制.md)。

登录有两种方式：密码与邮箱验证码。`POST /v1/auth/login/verification` 给已经登记过的邮箱发一枚登录验证码，邮箱还没有注册时返回 404 `not_found` 并且不发信；`POST /v1/auth/login/code` 用邮件里的六位数字换一组令牌，验证码不对、过期、输错次数过多或账号不存在都返回 400 `invalid_code`，成功之后那一枚立即作废，这种登录方式还没有确认时一并确认，旧账号因此满足托管额度与云端写入的门槛。登录验证码在 `auth_code` 里与确认登录方式、找回密码各占一行（`purpose` 取 `login`），三种用途的验证码不能互相替代，重新发送只覆盖同一用途的那一枚（[ADR-0106](../docs/adr/0106-登录支持邮箱验证码.md)）。密码登录先核对密码；摘要仍是旧 Argon2id 参数时按 `ZHIXIN_LEGACY_PASSWORD_DEADLINE` 判断，未到截止时间就在建立会话的同一事务里升级摘要，已到截止时间则返回 403 `password_upgrade_required`，客户端提示用户改用邮箱验证码登录后重设密码，这一步不发放会话。

注册成功时账号与它的邮箱登录方式一起写入，登录方式的 `verified_at` 就是注册时间，`GET /v1/me` 返回的 `verified` 为 `true`：注册验证码已经证明这枚邮箱由注册者持有，新账号从创建起就满足托管额度与云端写入的门槛。注册接口是公开的，除按来源地址限流外还有实例级上限（`ZHIXIN_REGISTER_GLOBAL_RATE` 与 `ZHIXIN_REGISTER_GLOBAL_BURST`），超限时在解码请求体与哈希之前返回 429，换地址也不能把账号刷满库。内测之前创建、仍没有任何已验证登录方式的旧账号继续按 `ZHIXIN_UNVERIFIED_KEEP_DAYS`（默认 7 天）由每日清理删除，登录方式、会话与验证码一并清掉，这一段只兜住历史数据，新注册的账号不会落进未验证状态。

`POST /v1/me/identities/{id}/verification` 给指定的登录方式发一条六位数字验证码，`POST /v1/me/identities/{id}/verification/confirm` 用它把这条登录方式标为已确认；`id` 取自 `GET /v1/me`，只认当前账号名下的登录方式，别人的编号返回 404。已经确认过的再次请求直接返回 204，不重复发信。

`POST /v1/auth/password/forgot` 向账号登记的登录方式发送重设验证码，尚未确认的联系方式也可找回账号。`POST /v1/auth/password/reset` 在同一事务中消费验证码、确认收到验证码的那种登录方式、更新密码并撤销全部旧会话与全部模型代理密钥（[ADR-0063](../docs/adr/0063-模型代理接入密钥.md)）。发信按登录方式分发：现在只有邮箱走 SMTP，没有对应发送方的 kind 返回 501 `not_implemented`，发送通道没有配置时返回 503。两种验证码共用按 `kind:identifier` 的令牌桶，每 24 小时补充 4 枚，最多积存 4 枚。

验证码默认十分钟过期，同一种登录方式同一用途一分钟内只能发一次，输错超过五次就作废；库里只保存 HMAC-SHA256，密钥来自 `ZHIXIN_CODE_SECRET`，不保存六位数字本身。发信走 `ZHIXIN_SMTP_*` 配置，正常启动服务时必须配置 SMTP，并保持 `ZHIXIN_MAIL_LOG=0`，避免验证码写入日志。确认登录方式、找回密码与重设密码的接口另按登录方式、来源地址与联系方式限流，参数见下表的 `ZHIXIN_CODE_*`；`POST /v1/auth/register/verification` 与 `POST /v1/auth/login/verification` 这两个公开入口只受 `ZHIXIN_AUTH_*` 的按来源地址桶、收件地址预算与实例发信总量约束，不经过 `ZHIXIN_CODE_*` 的那两个桶。

发信总量按实例控制：除了按地址与按收件地址的桶，所有发信再共用一个桶（`ZHIXIN_MAIL_GLOBAL_RATE` 与 `ZHIXIN_MAIL_GLOBAL_BURST`），换大量没有注册过的邮箱地址也绕不过去，超限返回 429 并带 `Retry-After`。桶的默认值按 SMTP 服务商免费额的保守值定，部署时按实际通道调整。每次发信同时占用的 SMTP 连接数不超过 `ZHIXIN_SMTP_MAX_CONCURRENT`，超出的请求排队而不是拒绝。连接失败、超时、4xx 这类临时失败按 `ZHIXIN_SMTP_MAX_ATTEMPTS` 重试，间隔为 1 秒与 3 秒，服务商在响应文本里给出 `Retry-After` 时取较大者，等待超过 `ZHIXIN_SMTP_MAX_RETRY_AFTER`（默认 30 秒）就直接放弃这次发送并把验证码作废，不把请求挂住。连续三次临时失败之后整体暂停发信，暂停从 30 秒起翻倍、最长 5 分钟，暂停期间请求返回 429 而不是 503，发信恢复之后计数归零；请求取消不计入临时失败，用户关掉页面不会触发暂停。

## 模型代理

客户端的模型调用只有“知新服务”一条路径：对话的线格式固定为 Responses（`POST <服务地址>/v1/llm/responses`），地址前缀是 `<服务地址>/v1/llm`，用访问令牌代替 key，客户端已按 Responses 组装请求与读取 SSE 事件（[ADR-0052](../docs/adr/0052-客户端改用OpenAI现行请求格式.md)）；客户端不再提供自填 key 直连提供方，自 2026-11-22 起用户不能绕开服务端调用模型（[ADR-0050](../docs/adr/0050-客户端统一为知新服务.md)）。服务端按请求里的 `model` 查路由表，核对这个账号当天已用额度与在途预留是否仍在每日免费积分和可用积分之内，然后把 `model` 换成路由选中的来源侧模型名、换上这个来源的 key 转发，流式响应按事件边界逐块刷新，可转交的提供方错误由客户端读取。正文增量另按每秒约二百四十个字摊开到稳定节奏，来源一次读回多个增量时不再让它们同时出现；来源自己的间隔让节奏追上之后摊开额度重新可用，连续追赶期间额外等待不超过二百毫秒，事件内容、顺序与数量都不改（[ADR-0116](../docs/adr/0116-流式正文增量按稳定节奏下发.md)）。路由表只来自管理后台配置的来源与模型（`llm_provider`、`llm_model`、`llm_route` 三张表），没有环境变量来源（[ADR-0035](../docs/adr/0035-模型来源只保留后台配置.md)）；没有配置任何模型时聊天与嵌入接口返回 503。后台里的来源、模型与路由只由管理员维护，用户看不到也改不了，客户端的“知新服务”指的就是这个代理入口，与管理员配了几家上游无关，换上游或换模型都在后台完成，客户端不用发版。

模型调用分成两扇门，共用同一台代理引擎的选路、健康、上游适配与结算（[ADR-0156](../docs/adr/0156-服务端瘦身、两扇门与开放门纯付费及隐私同版修订.md) 决定 3、4）。应用门 `/v1/llm/*` 只接受账号会话令牌：对话、嵌入、模型列表与额度查询，加上 `/v1/materials/pdf/parse` 云端 PDF 精细解析，保留 `X-Zhixin-Round-Budget-Ms`、`X-Zhixin-Session-Id` 两个知新扩展与正文的摊开节奏，额度先扣当天每日免费积分、再扣购买积分。开放门 `/v1/open/*` 只接受个人 API Key：`POST /v1/open/responses`、`POST /v1/open/embeddings` 与 `GET /v1/open/models` 分别是标准 OpenAI Responses、Embeddings 与模型列表形状，不读知新的流式扩展，流式正文原速转发、不经过摊开节奏；额度只使用购买积分，不享每日免费积分，也不计入实例的免费成本预算（`llm_instance_usage`），没有可用购买积分或实例没有开通收款时返回 429 `quota_exceeded`，`extra.reason` 固定为 `points`，应用门的 `account`、`instance` 与 `syncing` 三种原因不用于开放门。开放门另有按密钥的独立令牌桶（`ZHIXIN_LLM_OPEN_RATE`、`ZHIXIN_LLM_OPEN_BURST`），用尽时返回 429 `rate_limited`，应用门不受这个桶影响。两扇门共用账号的并发上限、实例内存预算与“登录方式已验证”的门槛；用量都记进 `llm_usage`，按 `api_key_id` 分开，后台“按密钥计费”只看开放门。用会话令牌调用开放门返回 403 `key_required`，用模型代理密钥调用应用门或云端 PDF 精细解析返回 403 `key_scope_denied`。

上游适配层在两扇门之前统一处理 DeepSeek 来源偶发的正文 DSML 工具标记（[ADR-0156](../docs/adr/0156-服务端瘦身、两扇门与开放门纯付费及隐私同版修订.md) 决定 5），因此应用门与开放门的对话请求走同一条处理路径，代码见 `internal/llmproxy/dsml.go` 与 `dsml_stream.go`。适配器按来源主机 `api.deepseek.com` 或上游模型名的 `deepseek-`、`deepseek/` 前缀识别需要处理的来源，其余来源不启用；只有响应体出现 DSML 标记时才缓冲解析，把标记里的调用还原为标准 `function_call` 输出项事件，并随新增事件调整写回客户端的序号，原生工具调用优先，本次请求未允许的函数不还原；没有标记的响应原样直传，不增加额外等待。非流式响应同样只在出现标记时重写，重写前的响应体计入实例内存预算。客户端的 `app/lib/ai/dsml_tool_calls.dart` 已随批次 3 删除，客户端不再解析正文标记。

[迁移 0012](internal/store/pg/migrations/0012_llm_health.sql) 创建 `llm_health` 表，来源按来源标识记录状态，路由还区分对外模型、来源侧模型与用途。各实例在选择候选和发送请求前读取共享状态，试探时在同一事务内锁定来源与路由，结束时只更新状态有变化的记录。试探租约比整段回答时限多一分钟，默认 31 分钟。如果实例退出且未释放租约，其他实例可在租约到期后接替，原试探的迟到结果不能覆盖新试探。冷却到期时刻以自算退避与上游 `Retry-After` 中较晚的值为基础，再向上加入最多 20% 的随机抖动，且总冷却不超过 5 分钟；共享记录保存抖动后的时刻，各实例读回同一值。随机抖动不改变“每个故障范围同时只允许一次试探”的租约语义。

当本机还没有对应范围的健康记录时，首次读取最多等待一秒，以便建立数据库连接，其余单次读写最多等待 250 毫秒。如果读写失败，服务端按本进程的状态继续调度，此时不同实例可能同时试探同一来源。共享存储恢复后，各实例重新读取共享状态，降级期间取得的本地试探结果不回写。此处的降级只涉及路由健康状态，账号验证与额度预留仍需访问数据库。

一个对外模型可以有多条路由，请求按优先级从小到大尝试，最多执行 `ZHIXIN_LLM_MAX_ATTEMPTS` 次。请求声明了 `tools` 或输入里带图片时，服务端先排除没有对应能力标记的路由：一条都没有时回 502 `upstream_failed`，说明缺的是图片输入还是函数调用，不把请求发到读不了它的来源上。连接建立失败或 HTTP 401 会跳过本次请求中同来源的其他候选，模型响应异常只影响对应路由。冷却期间暂停普通请求，冷却到期后每个来源或路由只允许一次并发试探，完成有效请求后恢复常规分流。首段正文或一项工具调用开始转发时由原路由收尾，流式完成、未完成和失败的判定见 [ADR-0059](../docs/adr/0059-模型路由按故障范围切换与恢复.md)。

客户端通过请求头 `X-Zhixin-Session-Id` 发送最长 64 字节的稳定标识，讨论的追问、工具步骤、重试和无工具兜底共用讨论标识。服务端按账号散列标识，再结合权重排列同一优先组内的候选，因此只要首选来源可用，同一会话就能优先向它发送请求，上游也有机会复用已经处理过的前缀。如果聊天请求未带有效的知新标识，服务端依次检查第三方会话头与请求体的 `prompt_cache_key`，再按账号和标识生成同样的散列键。各会话头的取值顺序与长度限制见 [Responses 接口契约](api/openapi.yaml)。没有有效标识时，服务端使用账号与首条用户消息的散列值排列候选，没有可用的首条用户消息时继续按权重随机排列。首次尝试失败、由后面的来源接住这轮请求时，服务端按调度键、对外模型与用途记住接手的路由，十分钟内同一讨论继续调用同一模型时优先使用这条路由，已经恢复的主来源因此不会在下一轮追问时马上把请求接回去，备用来源上已经热起来的前缀还能继续用；接手的路由被停用、进入冷却或缺少本次请求需要的能力时，仍按原顺序落到下一条候选，十分钟之后回到按会话与权重排列。接手记录只在代理进程内保存。取舍见 [ADR-0060](../docs/adr/0060-一轮回答的预算与按讨论分配来源.md)。

转发对话时，服务端向 `opencode.ai` 及其子域发送 `x-opencode-session`，向 `api.commandcode.ai` 的 Responses 请求写入 `prompt_cache_key`，两者都使用按账号散列的调度键。DeepSeek 官方按提示词前缀自动缓存，知新转发时省略会话字段。OpenCode Go 要求对话请求带会话标识，因此在没有调度键的请求和后台“测试模型”中使用固定值 `zhixin-probe`。

接入密钥可以在 Responses 请求中使用字符串 `input`，也可以用 `thinking`、`reasoning_effort`、`max_completion_tokens`、`max_tokens` 或文字与 JSON 对象的 `response_format` 补充对应的 Responses 字段，转换顺序见 [接口契约](api/openapi.yaml)。服务端对每条候选路由分别处理请求，例如转发至 DeepSeek 官方时按其定义换算推理强度，并移除该来源忽略的推理摘要、篇幅提示与并行工具开关，因此故障切换后，下一条路由仍会收到它所支持的原始选项。[DeepSeek Responses](https://api-docs.deepseek.com/guides/responses_api/)

流式请求只接受媒体类型为 `text/event-stream` 的 2xx 响应，允许附带 `charset=utf-8` 等合法参数。来源返回其他类型时，代理在向客户端发送响应头之前换路。对于 `application/json`，代理最多用 250 毫秒读取整段响应以核算用量，且不超过本次尝试剩余的首字时限。如果这段时间内没有读到完整响应，按未取得用量处理。

代理和应用按 UTF-8 字节数限制单条 SSE 事件，每条最多 1 MiB，计入字段名、注释、各行内容和行末换行符，不计分隔事件的空行。来源应将长回答拆成多条增量事件，单条事件内的多行 `data` 合并计算。事件超限或编码无效时，代理在首个有效输出前尝试其他来源，交付开始后按来源断线处理。应用直接收到此类事件时按响应格式错误结束本次尝试，保留已经收到的正文。

流式回答开始交付后，如果来源在发出终止事件前断开，代理会保留已经交付的完整事件，丢弃末尾残缺的 JSON，并在下游连接仍可写时补发一条 `event: response.failed`。事件的 `data` 包含 `type`、`sequence_number` 和 `response`，其中 `response.status` 为 `failed`，`response.error.code` 为 `upstream_disconnected`。如果来源已经发出 `response.completed`、`response.failed`、`response.incomplete` 或 `[DONE]`，代理不再补发。客户端应保留已收到的部分正文，只有收到成功终止标记才将回答视为完整，因为连接断开时最后一条事件也可能无法送达。

部署停机时，服务端先停止接收新连接，在途请求共用 20 秒的停机窗口。流式回答默认有 15 秒自然结束，到期后代理取消仍在进行的上游请求，余下时间用于写回和结算。如果流已开始交付且没有终止事件，代理按上述格式补发 `response.failed`，错误码为 `server_shutdown`。如果仍在等待首个有效输出，代理返回 HTTP 503。停机中断不增加来源或路由的失败计数，来源中途断线仍计为路由失败（[ADR-0143](../docs/adr/0143-流式链路剩余补项分两批交付.md)）。

客户端在请求头 `X-Zhixin-Round-Budget-Ms` 里带这一轮剩下的时间，单位毫秒，从用户发出提问开始计算，工具调用后的后续请求沿用同一份预算。服务端按 `ZHIXIN_LLM_ROUND_BUDGET_MAX` 截断这个值，再把它用作整段回答、流式空闲等待与每次尝试等待首个有效输出的时限；候选还有多条时，等待首字的份额按还能尝试的候选数平分，所以首发与备用都落在同一轮预算内，不会出现客户端先结束等待、服务端还在等下一条来源的情况。一次尝试在首字时限内没有响应头时换下一条候选；响应头、心跳或开场事件已经到了、首段正文还没有到的时候，服务端先把这段先行事件暂存起来，这一阶段上游断开或超时同样换下一条，客户端看不到换路的过程。非思考类先行事件暂存受首字时限与 1 MiB 两个上限约束，思考增量超出 1 MiB 时清除已暂存思考事件并保留开场事件继续等待首字，超过扫描上限仍无有效输出时按专门错误换路且不累计路由失败计数；非思考类先行事件只有开场内容、没有可用正文或完整函数调用且达到 1 MiB 时结束该次尝试并选下一条候选；交付前收到上游失败或空回答也按同一规则处理，已有用量照常结算。首段正文、拒答或一项完整函数调用交付之后，这次流绑定当前来源，后续转发用 256 KiB 有界队列解耦读取与下发、节奏等待响应取消与写期限并按 `ZHIXIN_LLM_STREAM_HEARTBEAT_INTERVAL` 在事件间隙补发 `: keepalive\n\n` 心跳，后续中断由客户端保存已经收到的部分（[ADR-0119](../docs/adr/0119-流式链路取消、写期限、心跳与首字思考暂存.md)）。达到输出上限时交付截断结果。这一轮预算在没有任何来源交付有效输出之前用完时，服务端中断上游请求并回 504 `upstream_failed`，客户端据此结束这一轮并给出重试入口；候选在交付有效输出之前全部失败、又没有可以转给客户端的上游状态时，代理回 502 `upstream_failed`，并在 `extra.reason` 写 `candidates_exhausted`。没有带这个请求头时（旧客户端与管理端探测）只按本机时限执行。

用访问令牌调用对话时，只接受以下 Responses 字段：`model`、`instructions`、`input`、`max_output_tokens`、`temperature`、`top_p`、`store`、`stream`、`tools`、`tool_choice`、`parallel_tool_calls`、`reasoning` 与 `text`，其余字段直接回 400，`input` 必须是数组。服务端接受 `prompt_cache_key` 作为会话标识，并按前述规则为来源生成对应字段。服务端也接受 `prompt_cache_retention`、`prompt_cache_options`、`service_tier` 与 `include`，在转发前移除这些字段，由服务端与来源决定缓存保留与服务档位，当前来源默认返回 `include` 所请求的推理内容。`store` 可以出现在请求里，服务端一律改写成 `false`，也不保存会话，客户端每一轮都发完整上下文。客户端不再发送 `temperature` 与 `top_p`，管理端的探测与排查仍可带这两个字段。用访问令牌调用时，输出上限取 16 到 32768，与客户端 `buddyMaxOutputTokens` 的上限一致，省略时使用 4096，超出范围时返回 400 `invalid_request`。

用接入密钥调用开放门时，`model` 与 `input` 必填，其余字段可省略，例如省略 `stream` 时返回非流式响应。服务端先处理兼容字段，当输出上限仍然缺失、为 `null` 或无法解析为整数时使用 32768，整数超出 16 到 32768 时取最近的边界，并在转发前删除无法识别的字段。放宽口径只用于开放门，具体决定见 [ADR-0082](../docs/adr/0082-接入密钥的模型调用按放宽的校验口径.md)。

每次尝试按请求里的文字与图片估算输入，口径与客户端 `estimateLlmTextTokens` 相同，图片每张按 2048 计；输出按 4096 与请求上限的较小值预留，然后按 `usage.total_tokens` 结算，缺少 `total_tokens` 时按 `input_tokens` 与 `output_tokens` 相加。流式响应从 `response.completed` 事件里的 `usage` 取用量，拿不到时按输入估算与已经转出的输出估算结算；流式请求收到 2xx 的整段响应时先读正文再决定，带 `usage` 就按 `usage` 结算，能解析成 Responses 响应对象就按正文估算输出，页面、错误体与没有读到正文的尝试仍记 0；来源明确拒绝、连接没有建立与首个有效输出之前的失败记 0，都不再沿用预留量（[ADR-0070](../docs/adr/0070-额度预留与失败结算口径.md)）。来源拒绝请求时，日志记一条 `模型来源拒绝了请求`，带请求编号、来源编号、上游模型、状态码与错误体的前 300 字节；这句只说明来源为什么拒绝，请求内容与响应正文仍然不记录，客户端收到的仍是 `upstream_failed`。嵌入按估算的输入 Token 数预留，估算按字符类别加权：英文连续字母每 3 个记 1 个、ASCII 数字与标点每个记 1 个、普通空白每 4 个记 1 个、紧挨数字的空白每个记 1 个、其他 BMP 非 ASCII 字符每个记 1 个、辅助平面字符每个记 2 个；2026-12-20 用公开 Qwen3 tokenizer 与真实教材实测校准，普通中英文估算约为实测的 1.3 至 1.8 倍，无空格的高熵字母串与扩展区生僻字仍可能低估，依据与边界见 `internal/llmproxy/estimate.go` 的 `estimateEmbeddingTextTokens`。结算只认来源报告的用量：连接没有建立、来源拒绝、响应读不出来，以及回了 2xx 却没有带回 `usage` 的批次都记 0，估算的 Token 数只写进路由用量日志的 `estimated_tokens` 字段，换路由时不按估算追补（[ADR-0084](../docs/adr/0084-聊天与嵌入共用积分.md)）。额度默认值只是占位，实际数字待内测用量出来之后再定。

应用门的嵌入走 `POST /v1/llm/embeddings`，请求与响应沿用 OpenAI Embeddings 的形状，并增加必填的 `purpose`：`query` 表示检索查询，`document` 表示材料、题目等进入索引的文本。开放门的嵌入走 `POST /v1/open/embeddings`，`purpose` 可省略，省略时按 `document` 处理，其余未识别的字段在转发前删除，其余形状与拆分规则相同。`input` 只接受字符串或字符串数组，单次最多 `ZHIXIN_LLM_EMBEDDING_MAX_INPUTS` 条，`dimensions` 需为正整数并与模型配置一致，`encoding_format` 接受 `float` 或 `base64`。客户端在语义索引页选“知新服务”时，`RemoteEmbeddingClient` 每次请求前取 `<服务地址>/v1/llm` 与当前访问令牌，模型从列表里 `kind` 为 `embedding` 的项中选。路由的 `max_batch` 大于 0 时，服务端按条数拆批，普通请求同时最多发出四批，试探时逐批发出，最后按原顺序合并并从 0 连续编号。一批出现可重试故障时，下一条路由重新执行整次请求，因此每次请求的向量都来自同一条路由。配置了维度时逐条核对向量长度，返回维度不符按路由故障处理。`GET /v1/llm/models` 与 `GET /v1/open/models` 的每一项带 `kind`（`chat` 或 `embedding`），嵌入模型配置了维度时带 `dimensions`。

文档向量与查询向量都经知新服务计算，客户端不计算正式向量（[ADR-0049](../docs/adr/0049-嵌入统一走百炼与查询向量也走云端.md)）。自 [ADR-0133](../docs/adr/0133-材料向量化改用Qwen3.7-Flash并分离全文与向量写入.md) 起，服务端使用百炼托管的 `qwen3.7-text-embedding-flash`，对外模型名为 `zhixin-embedding-v2`，维度为 1024。管理后台的来源协议选择 `dashscope`，基础地址填以 `/api/v1` 结尾的百炼原生地址，路由的上游模型名填 `qwen3.7-text-embedding-flash`，`max_batch` 填 20，路由单价按实际价格填写。服务端把 `purpose` 映射为百炼原生参数 `text_type`，固定 `output_type` 为 `dense`，并把 `dimension` 设为模型配置的维度；OpenAI 兼容来源仍然只接收原有字段，不会收到 `purpose`。同一个对外模型的全部嵌入路由必须使用同一种来源协议，原生协议只用于嵌入模型，管理后台保存模型或切换来源协议时会核对这两项。同名模型及同一对外模型下的备用路由都只能指向同一模型权重并经过实测确认向量空间一致，不同模型、权重或量化版本不能作为自动备用；更换模型、维度、来源协议或路由上游模型时，应使用新的对外模型名并重建客户端索引。具体步骤写在[运维手册](运维手册.md#5-常用操作)。

嵌入是无状态代理（[ADR-0156](../docs/adr/0156-服务端瘦身、两扇门与开放门纯付费及隐私同版修订.md) 决定 1）：`POST /v1/llm/embeddings` 每次把请求转发给选中的来源并原样返回向量，服务端不保存原文、向量或跨账号缓存，也不再提供查找接口；客户端按 SHA-256 归并相同片段后直接嵌入，换机、索引重建与更换模型都重新向来源请求。不同账号导入同一份公开材料会各自产生一次嵌入请求，来源侧费用按各账号用量结算。同名模型必须保持同一个向量空间：客户端把模型、维度与文本处理版本写进索引键，换模型后按新索引键重建；管理后台保存模型或切换来源协议时仍核对同一对外模型下的来源协议与维度是否一致。

### 流式回答的等待统计

运维人员需要判断回答停顿发生在来源读取还是代理下发时，可以在服务端导出指定时段的日志，交给 [stream_stats.py](ops/stream_stats.py) 按来源、公开模型和上游模型汇总。在能读取该服务日志的机器上，从 `server/` 目录执行下列命令，每条路由输出一行 JSON。

```sh
journalctl -u zhixin-api --since '1 hour ago' --no-pager -o cat | python3 ops/stream_stats.py
```

每次进入 SSE 读取的来源尝试结束时，代理写一条 `stream_stats` 日志，首字前换路的失败尝试与接手的来源分别计数。统计只使用配置中的路由标识、固定结果码、时长和计数，不记录正文、账号、会话标识、凭据或来源错误原文。日志与访问日志共用 [journald 的 200M 滚动上限](运维手册.md)，没有固定保留天数，流量增大时可查的时间范围会缩短。

| 汇总字段 | 计算范围 |
|---|---|
| `attempts`、`results` | 进入流式读取的次数与各结果码的次数，不含连接失败或非 SSE 响应 |
| `gaps` | 相邻非空数据事件的读取间隔，包含首字前事件，排除注释心跳和重复播放的暂存事件。队列满时读取也会停顿，所以间隔可能包含下游写入阻塞 |
| `waits`、`recoveries`、`wait_canceled` | 每次主动等待的实际耗时、已使用等待额度后因来源停顿而恢复额度的次数、等待过程中取消或到期的次数 |
| `compactions`、`overflows` | 首字前清理可丢弃事件的次数，以及暂存或扫描超限导致尝试结束的次数，后者按 `prelude_limit` 与 `scan_limit` 区分 |
| `tail` | 从读取协程结束到代理完成转发或中止的时长，含队列剩余等待和写回耗时。首字前失败时 `tail_us` 为空，不参与分布 |
| `runes_per_second` | 读取到的正文字符总数除以各次首末数据事件间隔的总秒数，包含思考和工具事件占用的时间。总时长为零时留空 |

`gaps`、`waits` 和 `tail` 分别给出样本数 `Count`、总时长 `TotalUS`、最大时长 `MaxUS` 与六段互斥的计数 `Bins`。时长以微秒计，前五段的上限依次为 1、10、50、200 和 1000 毫秒，等于上限的样本计入该段，最后一段统计超过一秒的样本。

### 云端 PDF 解析

`POST /v1/materials/pdf/parse` 是用访问令牌调用的按需精细解析入口（[ADR-0132](../docs/adr/0132-材料轻量解析改用端侧PDFium并保留云端PaddleOCR精细解析.md)）：PDF 首次导入由客户端用 PDFium 在端侧完成轻量文字提取，只有命中页需要 OCR、复杂公式或版面识别时，客户端才把已经通过 `PUT /v1/blobs/{sha256}` 上传的 PDF 交给这个接口，由当前实例配置的解析服务处理未命中页面，并将实际成本计入统一的积分账本（[ADR-0125](../docs/adr/0125-行级游标同步v2与云端PDF解析计费边界.md)）。请求体必须带 `sha256`、`page_from` 与 `page_to`：`sha256` 是附件的 64 位小写十六进制哈希，`page_from` 与 `page_to` 是 1-based 闭区间端点，取值都是 1 到 5000，且 `page_from` 不大于 `page_to`；请求体不接受 `title`、`estimated_pages` 或其他字段。响应只有 `pages` 与 `cost_points`：`pages` 只包含请求范围内的页，按 `page_no` 去重并升序排列，每一项带 `page_no`、`content`、可选的 `label`（页标签或章节标题）与可选的 `image_hash`；`cost_points` 是这次实际成本按积分面值折算并四舍五入到一位小数的积分。

第 8 版须知确认后的客户端随请求发送 `X-Zhixin-PDF-Reuse: 1`。服务端读取当前账号的原件，校验实际长度与 SHA-256 后，按文件摘要、解析配置和页码复用 7 天内的结果。全命中时 `cost_points` 为 0，部分命中时只向上游请求连续缺页段。缺少请求头或配置 `ZHIXIN_PDF_PARSER_PROFILE=off` 时不读写缓存。缓存查询失败返回 503，写入失败时保留本次结果。缺页超过 32 段、缓存读取超出 64 MiB 或累计结果超出 64 MiB 时返回 413，客户端可缩小页码范围。迁移 `0014_pdf_page_cache.sql` 的保留与删除规则见 [ADR-0157](../docs/adr/0157-同一原件的跨账号逐页解析复用.md)。

解析后端随结果返回的页图字节先由服务端写入该账号附件存储，单张至多 8 MiB、合计至多 32 MiB、最多 500 张，每条字节核对 SHA-256 与哈希键一致，写入的页图计入账号附件配额；随后服务端只在 `image_hash` 里保留该账号附件中确实存在、客户端能按 `GET /v1/blobs/{sha256}` 下载并校验的哈希，其余页的 `image_hash` 清空，客户端因此不会因为一份缺失的页图让整次解析失败。解析后端通过 `POST` 接收 PDF 原始字节，请求头带 `X-Content-SHA256`、`X-Page-From`、`X-Page-To` 与 `Authorization: Bearer <key>`，上游只应处理请求范围内的页面；服务端只读取响应的 `pages`、`images`（哈希到 base64 字节的映射）与 `cost_micro_yuan`，忽略 `title`、`outline_json`、`page_count` 等其他字段；发往上游的字节与读取的响应各限制 64 MiB。请求字段不合法（`sha256` 不是 64 位小写十六进制、页码不在 1 到 5000 之间或 `page_from` 大于 `page_to`、带有其他字段）返回 400 `invalid_request`；`ZHIXIN_PDF_PARSER_URL` 为空时接口返回 503 `unavailable` 且不扣积分；解析后端超时由 `ZHIXIN_PDF_PARSER_TIMEOUT` 控制，超时与解析失败都返回 502 `upstream_failed` 并按失败结算 0；附件尚未上传或无法打开返回 404 `not_found`；扣减额度后打不开附件或解析失败的预留会立即退回。

解析后端由 `ZHIXIN_PDF_PARSER_PROVIDER` 选择。`paddleocr` 模式直接调用 PaddleOCR 官方托管 API（[ADR-0151](../docs/adr/0151-云端PDF精细解析改由PaddleOCR官方托管API承接.md)）：用 `ZHIXIN_PADDLEOCR_ACCESS_TOKEN` 把 PDF 以 multipart 提交到 `https://paddleocr.aistudio-app.com/api/v2/ocr/jobs`，模型固定为 `PP-StructureV3`，请求打开表格与公式识别、关闭可视化与 Markdown 图片回传，随后轮询状态并下载 `resultUrl.jsonUrl` 指向的逐页 JSONL，取其中 `markdown.text` 作为 `content`。当前材料页按纯文本显示并支持查找与引文高亮，不解析 Markdown 或 HTML，所以写回前会把 HTML 表格转成按行排列、单元格以 ` | ` 分隔的文本，并去掉标题标记与表格外层容器标签；公式 LaTeX 与其余正文原样保留。每次任务最多请求 100 页，更大的页范围按顺序拆成多个任务；返回页数必须与请求范围一致，否则整次请求按上游失败结算 0。托管结果不返回 `label` 与页图，`images` 为空，客户端保留原 PDF 后本地渲染。官方 API 每天每个模型有 3,000 页免费额度，额度用完时上游返回 429，服务端按 502 `upstream_failed` 处理且不自动重试；官方错误、超时与响应格式不符同样结算 0。服务端本进程最多同时上传两份 PDF，上传最多等待 2 分钟，整次解析仍由 `ZHIXIN_PDF_PARSER_TIMEOUT` 限制。访问令牌只发给官方 API 的提交与状态请求，不发给结果文件的签名 URL，也不写进日志。

云端 PDF 解析记 `llm_usage` 的 `pdf` 用途（代码常量 `KindPDF`），与聊天、嵌入共用同一份账号每日免费积分与同一个已购买积分余额；额度在请求开始时按未命中页数乘以每页单价预留，结算时只按新识别且正文非空的不同页码数乘以每页单价，退回其余预留，上游报告的成本不参与结算。实例当日总预算同样只累计免费额度内的部分，超出部分由积分承担。`GET /v1/llm/quota` 返回的 `used_points` 是聊天、嵌入与 PDF 三类已结算成本的合计，另有 `chat_used_points`、`embedding_used_points` 与 `pdf_used_points` 分项；额度不足返回 429 `quota_exceeded`，`extra.reason` 按聊天、嵌入的同一套口径说明，邮箱未验证返回 403 `contact_unverified`，并发名额不足返回 429。`ZHIXIN_PDF_PARSER_PAGE_MICRO_YUAN` 默认 2000 微元，按默认面值相当于每页 1 分；`ZHIXIN_PDF_PARSER_KEY` 只用于向上游鉴权，与模型来源的 key 分开保存。解析失败按 0 结算，不扣减账号额度与实例预算。

账号没有任何一种已验证登录方式时，聊天、嵌入与云端 PDF 解析请求均返回 403 `contact_unverified`，这个检查默认启用，开发联调时可通过 `ZHIXIN_LLM_REQUIRE_VERIFIED_CONTACT=0` 关闭。每个账号同时最多 `ZHIXIN_LLM_CONCURRENT_PER_USER` 个托管请求，超出的请求在读取请求体之前返回 429。整个实例同时在途的请求还共用一份 `ZHIXIN_LLM_MAX_INSTANCE_BYTES` 的字节预算：请求体按声明长度的两倍（长度未知时按请求体上限）、非流式响应与嵌入请求按各自的上限在读进内存之前预留，占不到时同样回 429，实例内存因此不随账号数量上涨。聊天与检索查询按前台请求处理，材料导入、索引重建与补算按后台批次处理：客户端在嵌入请求上用 `X-Zhixin-Workload: batch` 标明后台批次，缺省与 `query` 都按前台处理。每个账号的后台请求最多占用并发上限减去 `ZHIXIN_LLM_FOREGROUND_RESERVED` 的名额、且至少保留一个，实例字节预算里后台批次最多占 `ZHIXIN_LLM_BACKGROUND_INSTANCE_PERCENT`，其余留给前台；占不到容量时后台批次同样回 429，由客户端保留已完成的批次并稍后重试，前台请求因此不会被导入挤掉。非流式响应超过 `ZHIXIN_LLM_MAX_RESPONSE_BYTES` 时按无效响应处理；流式响应超过同一上限时由代理结束转发，已经转出的内容照常交给客户端，客户端没有收到结束事件，按截断保留已收到的正文，这次结束不记来源或路由故障。流式响应的空闲时限与总时限分别由 `ZHIXIN_LLM_STREAM_IDLE_TIMEOUT` 与 `ZHIXIN_LLM_STREAM_TOTAL_TIMEOUT` 决定，两者都不超过本轮剩余预算，响应开始转发后，超时会中断当前来源并结束响应。账号的共享额度与实例当日总预算 `ZHIXIN_LLM_INSTANCE_DAILY_MICRO_YUAN` 任一用完都返回 429 `quota_exceeded`，响应里的 `extra.reason` 说明是账号免费额度与积分都用完（`account`）、积分不够这一次（`points`）、实例预算用完（`instance`），还是余额副本缺失或过期、服务端刚排了一次查询（`syncing`），客户端据此给购买入口或只说稍后重试（[ADR-0071](../docs/adr/0071-核销只读已结算用量与额度用完的原因.md)、[ADR-0073](../docs/adr/0073-余额副本的快照、刷新与放行原因.md)）。实例预算读的是 `llm_instance_usage` 里按自然日记的成本微元账本，只累计免费额度内的用量，超出免费额度、由积分承担的部分不计入，付费用量因此不会占掉给免费额度兜底的预算（[ADR-0070](../docs/adr/0070-额度预留与失败结算口径.md)）。删号与清空云端数据都不减少这本账，提供方已经计费的部分因此不会重新变成可用额度。最后一次上游尝试返回 429 时，代理按 429 `rate_limited` 返回并原样转出上游的 `Retry-After`，客户端据此提示稍后重试；其余上游拒绝仍按 `upstream_failed` 处理，两者都不带上游响应正文。

聊天、嵌入与云端 PDF 解析共用按账号计算的每日免费额度，额度以积分配置与展示（`ZHIXIN_LLM_DAILY_FREE_POINTS`，默认 40 分），额度判定时乘积分面值折成成本微元，并按自然日、用途与接入密钥分开记录到 `llm_usage`，因此三类请求共同占用额度，后台仍能核对各自的成本微元与原始 token。聊天与嵌入统一按选定路由的单价计算成本微元（见 [ADR-0072](../docs/adr/0072-计费按路由单价与成本折算.md)），PDF 解析按每页单价计算，服务启动校验与后台保存模型时要求已启用模型下的可用路由必须配置单价，运行时缺少单价的路由会拒绝执行（503 `unavailable`）；结算只认上游报告的用量，没有带回用量时记 0，输入估算只进路由用量日志；额度判定计入已结算成本与在途预留，核销与用量展示只读已结算成本，见 [ADR-0084](../docs/adr/0084-聊天与嵌入共用积分.md)。结算失败时这笔预留不会一直占着额度：失败当场记一条待补偿记录并补退一次，下一次请求之前与每十分钟一次的补查再各补退一次，退不掉的由每天一次的清理去掉两天之前的在途预留，见 [ADR-0086](../docs/adr/0086-结算失败的预留退回.md)。当天免费部分另记在 `llm_instance_usage`，与账号用量在同一个事务更新。管理员可以在账号管理页调整一份每日免费积分，覆盖值以积分保存在 `llm_quota.daily_points`（取值 1 到 1,000,000），默认取 `ZHIXIN_LLM_DAILY_FREE_POINTS`；改动从下一次请求生效，当天调低额度可能使当天已结算成本超出新上限并进入核销，因此额度调整宜在自然日切换后进行。`GET /v1/llm/quota` 返回当天已用积分（合计向上取整、分用途保留一位小数，含 `pdf_used_points`）、每日免费积分，开通收款后也返回已核销与可用积分；余额副本缺失时可用积分留空，见 [ADR-0073](../docs/adr/0073-余额副本的快照、刷新与放行原因.md)。

开放门的用量不走这套免费额度：每日免费积分只冲抵应用门自己的用量，判定免费额度是否用完时把 `api_key_id != ''` 的用量从当日用量里剥离；开放门的用量也不进 `llm_instance_usage` 这本实例免费成本账本，整额按购买积分结算（[ADR-0156](../docs/adr/0156-服务端瘦身、两扇门与开放门纯付费及隐私同版修订.md) 决定 4）。核销按“应用门超出免费额度的部分 + 开放门全部用量”计算，因此账号的免费额度还有剩余时，开放门的用量照样单独收分。`GET /v1/llm/quota` 的 `used_points` 仍按账号汇总两扇门的用量，开放门的调用会体现在这个数里，但不会消耗 `free_points`。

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

用户自己的脚本或第三方工具不保存登录凭据，改用模型代理密钥（[ADR-0063](../docs/adr/0063-模型代理接入密钥.md)）。用登录令牌调 `POST /v1/me/api-keys`（请求体 `{"name": "脚本", "password": "当前密码"}`）签发一把：签发只凭访问令牌就能换一把不过期的密钥，所以与删号、清空云端数据一样要再提交一次当前密码，密码错误返回 401，连续输错超过按账号的失败预算时返回 429。响应里的 `key` 形如 `zx_` 加 32 位随机字符再加 4 位校验码，共 39 个字符，明文只出现这一次，库里只存 SHA-256；`GET /v1/me/api-keys` 列出编号、名字、前缀、是否撤销、创建时间与最近使用时间，`DELETE /v1/me/api-keys/{id}` 撤销一把，`DELETE /v1/me/api-keys` 撤销全部，撤销之后立刻失效，重复撤销单把回 404。密钥放在 `Authorization: Bearer <key>` 里，调用方式与访问令牌相同，但作用域只有开放门 `/v1/open` 下的三条模型接口，访问同步、备份、附件、账号管理、云端 PDF 精细解析与应用门 `/v1/llm/*` 一律回 403 `key_scope_denied`；反过来，访问令牌调用开放门一律回 403 `key_required`。开放门的额度只使用购买积分，不享每日免费积分，也不计入实例的免费成本预算（[ADR-0156](../docs/adr/0156-服务端瘦身、两扇门与开放门纯付费及隐私同版修订.md) 决定 3、4）；并发上限、实例内存预算与“登录方式已验证”的门槛仍按账号算，密钥不单独记录额度，但开放门另有按密钥的独立令牌桶（`ZHIXIN_LLM_OPEN_RATE`、`ZHIXIN_LLM_OPEN_BURST`）；密钥没有有效期，只能显式撤销，每账号最多保留 20 把有效密钥，上限在存储层与写入一起判定，并发签发不会突破，撤销超过 30 天的行由每日清理删除；重设密码与刷新令牌重放检测都会撤销这个账号的全部密钥，删号时随外键级联删除，用量按 `llm_usage` 的密钥列分开记，最近使用时间按十分钟粒度写入、进程内也跳过这十分钟内的重复写库，因此有十分钟的滞后。只用密钥的请求不计入账号日活。工具收到 401 时应当停止，不要照着客户端的方式刷新令牌。`api_key` 是新表，第一套实例上线这条改动时按 [ADR-0057](../docs/adr/0057-服务端改表清空重建.md) 在计划内停服重建库，重建会清空现有账号。

## 即刻收收款

共用的模型积分按支付宝「即刻收」直连模式的积分包卖出，见 [ADR-0067](../docs/adr/0067-聊天额度改走即刻收积分包.md)。商品、收费模式、档位与价格都在「即刻收」小程序里配置，审核发布之后把商品详情页的 `out_product_id` 填进配置；应用不能自己定价，也不能生成商品 ID。商品必须配置成 `billing_mode=QUANTITY` 且 `quota_unit=POINT` 的积分包，购买与核销只接受这种商品：单位不匹配时购买回 409，余额接口回 409，核销结果不按积分记账、也不写副本，日志写明实际的单位。三档的名称、价格与发放积分见 [00 第 7 章](../docs/00-产品定义.md#7-边界) 与 [ADR-0068](../docs/adr/0068-聊天积分包的档位与价格.md)，应用不保存价格，改档位只改小程序。概览接口与额度接口只返回积分，积分面值只留在服务端内部（`ZHIXIN_MICRO_YUAN_PER_POINT`），客户端结合每日免费积分把档位折算成可用天数、把当天用量按服务端给的积分显示，不向终端用户透出成本微元。网关、RSA2 签名与公共参数沿用支付宝开放平台的同一套应用凭证，`internal/payment` 的签名与验签是唯一实现，`internal/nowpay` 只按接口名提交 `biz_content`；网关错误沿 `ErrGateway` 包装出具体步骤（超时、连接、HTTP 状态、解析或验签），日志能看出卡在哪一步。

服务端用到五个接口：`charge.query` 查收费能力与档位，`quota.query` 查积分余额，`purchase.create` 取托管购买页链接，`quota.verify` 核销，`quota.refresh` 用原请求号查询核销结果。买断与时长包要用的 `purchase.consult` 没有接，因为商品按积分包配置。即刻收的响应把中文按 GB18030 回，请求里写 `charset=utf-8` 也不改，所以网关先验签再转码，调用方拿到的是 UTF-8；签名覆盖的始终是原始字节。

契约里只有三条接口：`GET /v1/me/model-quota-purchases` 返回商品状态与积分余额，`POST /v1/me/model-quota-purchases` 取购买链接（请求体带 `client_request_no`，同一个键重试复用同一张链接，换一次点击换新链接，不传键时服务端生成随机键），`GET /v1/me/model-quota-purchases/quota` 只查余额（[ADR-0074](../docs/adr/0074-购买入口按客户端请求号幂等.md)）。概览接口并行查商品与余额，商品能力在进程内缓存 60 秒；余额查不到时不回 503，而是照常返回商品与 `balance_unavailable=true`，客户端提示“暂时查不到余额”，见 [ADR-0073](../docs/adr/0073-余额副本的快照、刷新与放行原因.md)。支付宝的异步通知不再接收，`POST /v1/payments/alipay/notify` 已从契约删除；通知与查单处理器、Android 侧的 SDK 通道、订单表与钱包表都已删除，`internal/payment` 只保留签名、验签与网关调用。

`nowpay_charge` 保存积分核销流水，`id` 就是提交给即刻收的 `out_request_no`，结果未知时只能用它查询或重试；`nowpay_purchase` 保存购买入口请求，一行对应客户端的一次点击，按 `client_request_no` 幂等；`nowpay_balance` 保存积分余额的本地副本，额度预留按它放行。三张表的 DDL 见 [schema.sql](internal/store/pg/schema.sql)。核销还配了两个后台任务：每十分钟一次的全局补查把创建超过五分钟、仍未终结的流水排进核销队列（每次五十条，按上一次尝试时刻轮转，反复失败的流水试过就排到后面，删号之后失去归属的行不取，它们补查不到结果；同一笔流水补查满一百次仍然没有结论时落成 `abandoned`，不再重试，见 [ADR-0089](../docs/adr/0089-补查按尝试轮转并设上限.md)），每天一次的维护任务按 `ZHIXIN_TIMEZONE` 记录当天的实例用量与流水状态计数，按账号核对上一自然日的应核销、已申请和已确认积分，再按保留期分批删除过期的购买入口（三十天）、终态流水（`succeeded`、`failed`、`abandoned` 与 `waived`）与失去归属又没有结论的流水（一百八十天），参数与核对语句见[运维手册](运维手册.md#411-即刻收积分包的上线与回滚)。

额度预留先看当天免费额度，聊天、嵌入与云端 PDF 解析在共享免费额度之外共用余额副本折成的成本微元（[ADR-0069](../docs/adr/0069-积分余额的本地副本与预留放行.md)）。余额查询通过 `quota.query` 获取余额，核销或补查在终态响应带剩余积分时也能更新副本。核销返回 `NOW_PAY_QUOTA_INSUFFICIENT` 时安排一次余额查询，查询成功后才按实际余额更新副本。`quota.query` 的响应带 `as_of_time` 时用它做副本的快照时刻，没有时用查询发起的时刻；`SUCCEEDED` 与 `FAILED` 带剩余积分时，快照时刻取响应给出的时刻与这次确认时刻里较晚的一个，刚确认的这一笔不会被算成“快照之后才确认”，`PROCESSING` 的剩余积分不覆盖副本，因为还不知道它有没有扣住那笔预占（[ADR-0073](../docs/adr/0073-余额副本的快照、刷新与放行原因.md)）。副本超过一分钟没有同步或者还没有副本时，预留排一次异步查询，这一轮仍按现有副本判断；如果这一轮本来就放行不了，429 的原因写 `syncing`，客户端只提示稍后重试，不引导购买。请求路径上因此不调用即刻收；免费额度以内的请求不读副本，也不触发查询。服务端在同一份汇总中读取余额副本与核销流水，余额先扣除所有记账日的待确认核销与快照之后确认成功的核销。当天超出免费额度的已结算成本和在途预留，优先由当天已申请且未失败的积分覆盖，其余用量继续占用余额。账号页和管理后台显示余额中尚未占用的整积分，预留时按剩余的成本微元判断可用量，见 [ADR-0073](../docs/adr/0073-余额副本的快照、刷新与放行原因.md)。

核销在交付之后。聊天、嵌入或云端 PDF 解析结算提交之后，服务端按当天已结算成本微元算出应当由积分承担的成本微元（先减免费额度，超出部分才折成积分），按“一个积分等于 `ZHIXIN_MICRO_YUAN_PER_POINT` 微元”向上取整，再由 `ReservePoints` 在同一个事务、同一把当日核销锁里按可用积分收口并写一条 `pending` 流水。结算事务会先把这一天该收的成本微元写进 `llm_charge_pending`，这一步是申请核销的待办：提交与申请之间退出进程、或者申请那一步读失败时，每十分钟一次的补查按待办重新申请，跨日也能补，收齐之后删除（[ADR-0087](../docs/adr/0087-结算之后的核销申请待办.md)）。收口规则：先算当天还没有申请的差额（累计应扣减去当天已经申请的积分，含免扣），再按可用积分截断这个差额，已经申请过的积分不再从可用积分里减一次；可用的部分写一条 `pending` 流水，可用积分为零或者差额超过可用积分时，不够的部分写一条 `waived` 免扣记录，不发给即刻收、不占可用积分，用户之后充值也不会再为这段用量申请（[ADR-0104](../docs/adr/0104-积分规则统一与不追扣.md)）；副本行缺失、余额表未就绪或读取失败时不知道可用积分，保持整额申请，一次读取失败不会少记账（[ADR-0073](../docs/adr/0073-余额副本的快照、刷新与放行原因.md)）。流水排进核销队列，由独立的核销协程调用 `quota.verify`；余额刷新走另一条容量 64 的队列，超时 8 秒，队列满时丢弃并退回合并窗口，由下一次请求重新排一次查询，不占核销的时间预算。入队之前本地先去重，发送之前再在流水上认领一次：请求前的补查、十分钟一次的全局补查与写流水之后的入队都可能把同一笔流水排一次，同一时刻只允许一份、只允许一处发出去，认领不到的那一份直接丢弃，见 [ADR-0088](../docs/adr/0088-核销流水的本地认领.md)。`SUCCEEDED` 记成功；`FAILED` 与 `NOW_PAY_QUOTA_INSUFFICIENT` 记失败，下一次结算重新算差额；`PROCESSING`、超时与网关错误保持原状态，下一轮对话开工前用 `quota.refresh` 补查；补查超过尝试上限仍然没有结论的流水落成 `abandoned`，本地按已经申请处理，不再自动核销（[ADR-0089](../docs/adr/0089-补查按尝试轮转并设上限.md)）。核销不提供撤销与返还，交付失败时只能由下一次结算的差额或人工处理。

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

设置 `ZHIXIN_ADMIN_TOKEN`（至少 32 个字符，可以用 `openssl rand -base64 32` 生成）之后，浏览器打开 `<服务地址>/admin/`，输入这个令牌即可管理模型来源与路由，查看用量、留存、错误上报、账号与积分，查看并删除反馈，以及调整注册邮箱域名白名单等实例设置；没有设置时整个 `/admin` 返回 404。页面与脚本编进可执行文件，管理令牌只保存在浏览器标签页的 `sessionStorage` 里。页面上能做的事都对应 `/admin/v1/` 下的接口，契约写在 `openapi.yaml` 的 `admin` 标签下，用 `Authorization: Bearer <管理令牌>` 调用：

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
| `GET /admin/v1/key-usage?days=7` | 只读对账：返回区间内每把接入密钥的已结算与在途用量、缓存命中、尝试与失败次数、最近使用与撤销状态，对话与嵌入分开，访问令牌的调用记在 `key_id` 为空的一行；PDF 解析只能由访问令牌调用，不计入这个视图，在账号详情里核对 |
| `GET /admin/v1/retention?days=30` | 只读：返回区间内每天的匿名安装数与登录账号数，以及按首次出现日分组的 7 日与 28 日留存；`days` 允许 1 至 180，默认 30 |
| `GET /admin/v1/errors/issues?status=&limit=&cursor=` | 只读代理 GlitchTip：`status` 取 `all`、`unresolved`、`resolved`、`ignored`，默认 `unresolved`；`limit` 为 1 至 100，默认 25，`cursor` 为上一页的 `next_cursor`；返回问题摘要与下一页游标，未配置时返回 503 `errors_not_configured` |
| `PUT /admin/v1/errors/issues/{id}` | 仅接受 `status` 为 `resolved` 或 `unresolved`，返回更新后的问题摘要 |
| `GET /admin/v1/errors/issues/{id}` | 只读读取一个错误问题的类型、摘要、事件数、首次与最近时间、是否已解决或静默；不存在时返回 404 |
| `GET /admin/v1/errors/issues/{id}/events?limit=&cursor=` | 只读列出问题下的事件编号、时间、平台、类型与摘要，`limit` 为 1 至 100，默认 20；单页游标用响应里的 `next_cursor` |
| `GET /admin/v1/errors/issues/{id}/events/{event_id}` | 只读读取单事件的堆栈；只返回文件名、函数、模块、包、行列与 `inApp`，不含原始事件里的 `vars`、请求头或用户信息 |
| `GET /admin/v1/accounts?query=&limit=&offset=` | 按注册时间倒序分页列出账号，返回登录方式、免费积分覆盖值、生效值与实例默认值；`query` 匹配账号编号或邮箱片段 |
| `GET /admin/v1/accounts/{id}` | 读取一个账号的上述字段、今日已结算用量与积分视图：今日成本按聊天、嵌入与云端 PDF 解析分项（`chat_micro_yuan`、`embedding_micro_yuan`、`pdf_micro_yuan`），另有今天已核销的积分、可用积分、余额副本的快照时刻与最近五条流水 |
| `PUT /admin/v1/accounts/{id}/quota` | 整体替换这个账号的每日免费积分覆盖值；`daily_points` 省略或为 null 时回到实例默认值，额度与备注都为空时删除覆盖行 |
| `DELETE /admin/v1/accounts/{id}/quota` | 删除覆盖行，这个账号回到实例默认免费积分 |
| `POST /admin/v1/accounts/{id}/points/refresh` | 同步查询一次即刻收的积分余额并覆盖本地副本，返回刷新后的积分视图；实例没有开通收款时返回 409，即刻收不可用时返回 502 |
| `DELETE /admin/v1/accounts/{id}` | 注销账号；请求体必须带与路径一致的 `user_id`，清理与账号本人删号相同 |
| `GET /admin/v1/settings` | 读取可热更新的实例设置，当前返回 `register_email_domains`；空数组表示不限制注册邮箱后缀 |
| `PUT /admin/v1/settings` | 更新 `register_email_domains`，保存后立即生效并写入 `app_setting`；传入 `[]` 或 `["*"]` 表示不限制，清单最多 200 条，域名不合法返回 400 `invalid_request` |
| `GET /admin/v1/feedback?query=&limit=&offset=` | 按提交时间倒序分页列出反馈；`query` 匹配编号、正文、联系邮箱、版本与平台，列表不带诊断摘要，用 `has_diagnostics` 标明有没有 |
| `GET /admin/v1/feedback/{id}` | 读取一条反馈的正文、联系邮箱、版本、平台与诊断摘要；不存在时返回 404 |
| `DELETE /admin/v1/feedback/{id}` | 删除一条反馈，用于误提交或用户要求提前删除；保留期清理仍按每天一次执行 |

实例设置只有注册邮箱域名白名单一项：`ZHIXIN_REGISTER_EMAIL_DOMAINS` 是启动时的初始值，`PUT /admin/v1/settings` 保存之后写入 `app_setting` 并让 `auth` 服务在内存里立即换用新清单，无需重启，下一次发码与注册就按新清单判断；启动或重启时先读 `app_setting`，只有这里没有值或者存量值无法解析时才回退环境变量。改错之后可以用 `PUT` 提交正确的清单恢复，环境变量里的初始值不会被自动改写。这一项取舍见 [ADR-0122](../docs/adr/0122-移除系统语音识别、下线内存存储并动态化注册域名限制.md)。

来源的 key 用 `ZHIXIN_SECRET_KEY`（32 字节的 base64，`openssl rand -base64 32`）加密入库，附加数据是来源编号与完整地址，后台修改地址的任一部分时都必须重新填写 key。生产后台的来源必须使用公网 HTTPS，连接前解析域名并核对实际连接的地址。启用后台必须配置该密钥，重新启动时需要用当前密钥解密已保存的来源，轮换窗口内配置为 `ZHIXIN_SECRET_KEY_PREVIOUS` 的上一把密钥也可以读取旧密文；主密钥轮换按[运维手册](运维手册.md#418-主密钥轮换与密码摘要截止)的顺序进行，先用 `zhixin-api legacy-report` 查看 v1 与旧密文数量，再用 `zhixin-api reencrypt-provider-keys` 把所有来源密钥重写为当前密钥的 v2 密文，确认没有失败之后才删掉上一把密钥。服务在启动时读取模型目录，只要有一个已保存的来源密钥无法解密，或者没有任何一个启用的模型连到可用来源，服务就会退出。空库首次配置或更换加密密钥后，先按[运维手册](运维手册.md#3-配置)用 `zhixin-api configure-models` 从本机打开后台，录入模型和路由，或重新填写显示为 `key_error` 的来源密钥，再正常启动。服务运行期间，模型与来源的修改仍然在后台保存后立即生效。

“模型调度”页可以在模型名、备注、来源与来源侧模型名里搜索，按用途筛选，并只显示需要处理的模型：模型停用、没有可用路由，或者有冷却、试探、密钥异常、来源停用、来源缺失的路由。每条路由可以直接停用或启用，模型也可以不打开弹窗就整体停用；这两种改动按模型整体保存，与弹窗里保存调用同一个接口。列表按主用组与各备用组显示同组配置比例、当前健康权重占比及备用组的接手条件，并分别列出来源与路由的连续失败次数及冷却时间。点“复制”把这个模型的路由填进新增表单，填一个新的名称即可得到一套相同的路由。新增来源或模型时，编号或名称已经存在会被拒绝并提示去编辑，原有配置不会被覆盖；修改接口只更新已有条目，目标不存在时返回 404。

编辑路由时，在“路由组”下拉框选择主用组或已有备用组，也可以新建一个最后尝试的备用组。希望一条路由只在前组失败或不可用时接替请求，可以将其放在下一优先级。每条路由另有“工具”与“图片”两个复选框，对应 `supports_tools` 与 `supports_images`：关掉之后，带 `tools` 或图片的请求不会走这条路由；默认勾选，与加这项筛选之前的行为一致，管理员按实际调用核对之后再取消不支持的那一项。每条路由还可以配置输入、缓存命中输入与输出单价（单位为微元每百万 token，嵌入路由只填输入单价，聊天路由三项同时填写或同时留空）；已启用模型下的启用路由缺少单价时，保存模型返回 400 `invalid_request`，服务启动校验也会拒绝启动，运行时缺少单价的路由拒绝执行并返回 503 `unavailable`。同组配置比例按所有已启用路由计算，表示会话落到各条路由的比例，不再表示每次请求的抽签比例。首选预览同时使用表单配置和最近读取的来源及路由状态，按权重给出当前首选概率；实际落到哪一条还取决于讨论标识，所以后台把配置比例、首选预览与实测请求量分开显示，来源停用、密钥异常、冷却或试探在途时对应路由退出当前候选。也可以模拟单个来源、主用组来源或全部来源冷却，保存时提交表单中的路由配置。

保存之后路由立即生效；服务不周期重读模型路由，直接改库之后要在管理后台保存一次或重启服务。令牌校验失败按来源地址限流（`ZHIXIN_ADMIN_RATE`、`ZHIXIN_ADMIN_BURST`），超限期间这个地址的管理请求全部返回 429。后台没有操作审计，令牌等同于管理员本人，生产上应在 nginx 里把 `/admin` 限制在管理员的地址，或者只经 SSH 隧道访问，做法见[运维手册](运维手册.md#3-配置)。

嵌入模型的几条路由必须是同一个模型的不同部署，例如同一套百炼原生协议下的 `qwen3.7-text-embedding-flash`，服务端只核对协议与维度，向量空间是否一致由管理员保证。取舍与代价见 [ADR-0029](../docs/adr/0029-模型来源路由与嵌入代理.md)。

在“模型调度”页，“测试模型”按正常的候选次序执行，并列出每次实际尝试与失败原因。单条路由旁的“探测”可以在冷却期间提前试探，已有试探在途或者模型、路由、来源已停用时会跳过发送。两种测试都会更新相应的路由或来源健康状态，探测用量由来源侧计量，不计入账号额度，也不写路由用量日志。

“路由统计”页与 `GET /admin/v1/usage` 随 [ADR-0156](../docs/adr/0156-服务端瘦身、两扇门与开放门纯付费及隐私同版修订.md) 决定 2 的落地删除：每次路由尝试改由一条 `llm route usage` 结构化日志记录，内容与原来的表列一一对应，包括首次尝试与故障切换、成功、输出截断与取消、来源报告的 token 与缓存命中、按估算计入的部分以及按路由单价折算的成本微元，不再含账号与请求内容。管理员核对上游调用与成本时按 `ZHIXIN_TIMEZONE` 的自然日与来源、模型筛选日志，方法见[运维手册](运维手册.md#6-排障)；账号额度、实例预算与即刻收核销仍读 `llm_usage`，与日志同一套单价口径，计数定义见 [ADR-0034](../docs/adr/0034-模型路由用量汇总.md)。

“密钥用量”从 `llm_usage` 读取聊天与嵌入的已结算成本微元、在途预留、尝试次数与未成功次数，按独立的日期范围汇总，也可以用完整账号编号筛选，查看每天的趋势或结算明细。约合积分按 `ZHIXIN_MICRO_YUAN_PER_POINT` 折算两类请求合计的成本微元，实际核销按账号的免费额度和核销流水计算。云端 PDF 解析只能由访问令牌调用，密钥用量视图不汇总 `pdf` 行；PDF 当天的已结算成本微元在账号详情里单独显示，额度与核销与其他两类共用同一个账本，见[云端 PDF 解析](#云端-pdf-解析)。服务端在发起上游尝试前取消时退回预留，只有已经发起的尝试才进入统计，因此上游拒绝并按 0 结算的尝试仍可见。访问令牌调用单列一行，已清理的密钥仍保留用量，后台只显示账号编号。计费和统计定义见 [ADR-0070](../docs/adr/0070-额度预留与失败结算口径.md)、[ADR-0076](../docs/adr/0076-管理后台按密钥的对账视图.md)与 [ADR-0083](../docs/adr/0083-后台密钥视图记录失败的调用.md)。

“账号管理”页按邮箱或账号编号搜索账号，列表显示登录方式、验证状态、注册时间、生效的每日免费积分以及是否单独调整过。打开“账号详情”时可以核对各登录方式的验证状态和当天已结算用量，用量按聊天、嵌入与云端 PDF 解析分项显示；也可以进入按该账号筛选的历史用量。管理员可以修改账号的每日免费积分并写一条备注，留空表示回到实例默认值；“恢复默认”删除整行覆盖值。弹窗下半部分显示积分：今天已核销的积分、可用积分、余额副本的快照时刻与最近五条核销流水，“刷新余额”同步查询一次即刻收并更新副本。积分一节只读，真正的余额在支付宝一侧，后台不提供补分、扣分或退款，实例没有开通收款或账号还没有副本时分别说明，不把缺失的余额写成零。注销账号要再输入一次邮箱或账号编号，请求体里同时提交账号编号；删除会清掉登录方式、会话、接入密钥、积分余额副本、备份、同步行与设备名册、附件与对象存储字节，无法恢复，剩余积分也不能退款。页面显示完整邮箱，是因为管理员要靠它辨认和联系账号本人；密钥用量页以编号提供返回账号列表的入口。账号管理页读的是 `app_user`、`user_identity`、`llm_quota`、`llm_usage`、`nowpay_balance` 与 `nowpay_charge`，不新增表，搜索、额度调整与积分查看的取舍见 [ADR-0078](../docs/adr/0078-管理后台的账号注销与额度管理.md) 与 [ADR-0081](../docs/adr/0081-管理后台的积分查看.md)。

“反馈”页按编号、正文、联系邮箱、版本或平台搜索，列表显示提交时间、版本与平台、正文前三行与联系邮箱；打开一条反馈时读取全文与诊断摘要，删除按钮放在弹窗里，二次确认之后才提交。列表不返回诊断摘要，正文在列表里只显示前三行，是为了让一页二十条仍然便于浏览；诊断摘要至多 64 KiB，只在单条读取时返回。反馈不绑定账号，删除一条不通知提交人，保留期到期的行仍由每日清理删除。页面读的是 `feedback` 一张表，不新增表与列，取舍见 [ADR-0079](../docs/adr/0079-管理后台的反馈查看.md)。

“错误上报”页签在“运营管理”分组里，显示 GlitchTip 的问题列表、状态筛选、问题详情、事件列表与堆栈；列表按上游游标“加载更多”，空列表、读取失败与未配置各有状态说明。GlitchTip 地址与令牌由 `ZHIXIN_GLITCHTIP_URL` 与 `ZHIXIN_GLITCHTIP_TOKEN` 配置，只在 Go 服务端使用，浏览器只拿管理令牌；未配置时接口返回 503 `errors_not_configured`，页签显示“未配置”，其他后台页签仍读 PostgreSQL。上游异常、超时与无效响应分别映射为 502 `upstream_failed` 或 503 `unavailable`，响应不带令牌与上游正文。管理员可以在详情中标记已解决或重新打开问题，页面按当前筛选条件刷新列表，取舍见 [ADR-0161](../docs/adr/0161-管理后台的错误解决与重新打开.md)。

## 错误上报

客户端错误事件发到项目组自建的 GlitchTip 7.0.1，服务端入口仍是 `https://zhixin.chensiyuan.work/errors/`，使用 `BASE_PATH=/errors` 与单独 PostgreSQL 数据库；Go 服务不接收客户端错误事件，在管理后台代理查询问题和事件并更新问题状态，客户端仍通过 `SENTRY_DSN` 把事件发到 GlitchTip，初始化关闭自动会话跟踪，事件过滤与开关仍按 [ADR-0006](../docs/adr/0006-诊断报告的采集范围.md)。实例、令牌、告警、备份与旧实例回退步骤见[运维手册](运维手册.md#419-自建错误上报glitchtip)与 [ADR-0136](../docs/adr/0136-错误上报改用自建GlitchTip.md)。

## 更新检查

`GET /v1/app/releases` 公开返回发布清单，登录之前也能调用。清单是一份 JSON 文件，路径由 `ZHIXIN_RELEASE_FILE` 给出，顶层 `manifest` 是对整份清单的外层签名，`releases` 里每个平台一条记录；响应里的 `manifest` 与记录的可选 `key_id` 原样给出，旧客户端忽略新字段。启动时读入并按下面的顺序校验：先做形状检查，包括字段是否齐全、平台名是否只含小写字母、数字与连字符、版本名与最低版本名是否为 `x.y.z`（可以带 `-dev` 或 `+构建号` 后缀）、`build` 是否大于 0、地址是否为绝对的 https 地址、`sha256` 是否必填且为 64 位小写十六进制、`signature` 是否是 64 字节 Ed25519 签名 base64、`ml_dsa_signature` 是否为 3309 字节签名的 base64、平台是否重复；有记录而没有 `manifest` 的旧版单层清单返回 `ErrUnsignedManifest`。随后用 `manifest.key_id` 在 `ZHIXIN_RELEASE_TRUST_FILE` 指向的可信密钥文件里找到对应密钥，核对密钥的 `not_before`、`not_after` 与可选的 `revoked_at`，再验证 `manifest` 的两项签名；每条记录按自己的 `key_id` 选密钥，留空时逐把尝试当前有效的密钥，Ed25519 覆盖 `sha256` 的 64 个小写十六进制字符，ML-DSA-65 覆盖 v2 签名输入 `zhixin.release.v2.` 加十个字段各自按 UTF-8 编码后转标准 base64、用英文句点连接，两项都通过才算可信。外层签名输入是 `zhixin.release.v3.` 加 `key_id`、十进制 `sequence`、归一成 UTC 秒级 RFC3339 的 `valid_until`，随后是每条记录的 v2 签名输入再分别取标准 base64，各项用英文句点连接。签名通过之后检查 `valid_until` 是否早于当前时间，再与 `ZHIXIN_RELEASE_STATE_FILE` 记录的历史状态比较：`sequence` 小于已接受值、同一 `sequence` 但内容哈希不同、某个平台的 `build` 小于已记录值、同一 `build` 但 `sha256` 不同，都按回放处理；通过后把新的序号、内容哈希与各平台最高构建号原子写回状态文件（权限 0600）。缺少外层签名、已过有效期或疑似回放的清单只记警告并停止下发，更新检查返回空数组，登录与同步不受影响；签名不可信、形状错误、可信密钥文件或状态文件损坏则拒绝启动。配置了 `ZHIXIN_RELEASE_FILE` 时必须同时配置 `ZHIXIN_RELEASE_TRUST_FILE` 与 `ZHIXIN_RELEASE_STATE_FILE`，否则启动报配置错误；没有发布清单时三个都可以为空。可信密钥文件是 `{"keys":[{"id":…,"ed25519_public_key":…,"ml_dsa_public_key":…,"not_before":…,"not_after":…,"revoked_at":…}]}`，编号唯一、公钥长度正确、`not_before` 早于 `not_after`，`revoked_at` 非空且当前时间到达即撤销。哪个版本更新、是否低于最低版本仍由客户端判断，服务端不比较版本（ADR-0025）。发版流程用 `RELEASE_SIGNING_KEY_BASE64` 中的 Ed25519 私钥与 `RELEASE_MLDSA_SEED` 还原的 ML-DSA-65 私钥签名，`RELEASE_KEY_ID`、`RELEASE_SEQUENCE` 与 `RELEASE_VALID_UNTIL` 决定外层签名，工具还核对传入的记录签名与 Ed25519 私钥配对，并可选地用 `RELEASE_TRUST_FILE` 自检；发版步骤见[发布清单签名](../app/README.md#发布清单签名)。应用的更新检查入口见 [02 第 3.14 节](../docs/02-产品与交互.md#314-账号与云同步)。

```json
{
  "manifest": {
    "key_id": "release-2026-12",
    "sequence": 12,
    "valid_until": "2027-03-17T00:00:00Z",
    "signature": "…整份清单的 64 字节 Ed25519 签名 base64…",
    "ml_dsa_signature": "…整份清单的 3309 字节 ML-DSA-65 签名 base64…"
  },
  "releases": [
    {
      "platform": "android",
      "version": "0.5.0",
      "build": 6,
      "published_at": "2026-12-17",
      "url": "https://zhixin.chensiyuan.work/downloads/zhixin-0.5.0.apk",
      "sha256": "…64 位小写十六进制…",
      "signature": "…64 字节 Ed25519 签名的 base64…",
      "ml_dsa_signature": "…3309 字节 ML-DSA-65 签名的 base64…",
      "size": 74529199,
      "min_version": "0.5.0",
      "notes": "更新说明",
      "key_id": "release-2026-12"
    }
  ]
}
```

服务端只原样给出这些字段，不比较客户端版本，也不判断客户端是否低于建议的最低版本；客户端按平台取版本最高的一项，自己比较 `version` 与 `build`，低于 `min_version` 时用“建议尽快更新”的措辞提示，并说明云端同步与在线模型可能不可用，仍然提供“以后再说”，不阻断使用。发布新版本时先升级服务端，再把安装包放到清单里的地址，用发版流程产出的 `releases.json` 替换清单并重启服务；次版本与公测包还要在标签上建 GitHub Release，附件与下载站用同一个哈希（[03 第 3 节](../docs/03-团队分工与协作.md#3-交付节奏)）。清单、签名与安装包要在同一步更新，客户端核对清单里的哈希格式与记录签名，对不上时不提示更新。检查阶段不下载安装包，用户确认后由系统浏览器下载一次，系统安装器核对签名后覆盖安装。清单格式随后端一起演进，开发阶段不承诺兼容（[ADR-0001](../docs/adr/0001-开发阶段不向下兼容.md)），取舍见 [ADR-0025](../docs/adr/0025-应用内更新检查与反馈的接口口径.md) 与 [ADR-0127](../docs/adr/0127-发布清单双签名与密钥迁移.md)。

## 应用内反馈

`POST /v1/feedback` 公开接收一条反馈，登录与否都能提交，服务端不读 `Authorization`，也不把反馈绑定到账号。正文 `content` 必填，去掉两端空白后 1 至 4000 字；`contact` 可选，必须是普通邮箱地址，用于回复；`app_version`、`platform` 与 `diagnostics` 可选，上限分别是 64 字、32 字与 64 KiB。诊断摘要由客户端先在本地说明会提交哪些内容，再截取用户看过的片段，不自动上传整份诊断记录。提交按来源地址限流，参数见下表的 `ZHIXIN_FEEDBACK_*`；来源地址通过之后再消耗实例额度，参数见 `ZHIXIN_FEEDBACK_GLOBAL_*`。实例最多保留 10,000 条反馈，满时返回 429，按保留期清理后可继续接收。

反馈写入 PostgreSQL 的 `feedback` 表。公开接口只写不读；后台的“反馈”页与 `/admin/v1/feedback` 下的三个接口负责查看、读取单条与删除，读的是同一张表，也不把反馈绑定到账号，取舍见 [ADR-0079](../docs/adr/0079-管理后台的反馈查看.md)。保留期由 `ZHIXIN_FEEDBACK_KEEP_DAYS` 控制，默认 365 天，`feedback.PruneLoop` 在启动时清一次、之后每天清一次，平时不需要手工删除；后台不可用或要立刻清理时才执行下面的语句。

```sql
SELECT id, created_at, app_version, platform, contact, content, diagnostics
FROM feedback ORDER BY created_at DESC LIMIT 50;

DELETE FROM feedback WHERE created_at < now() - interval '365 days';
```

删除账号不影响已经提交的反馈，因为反馈本来就不属于账号；删除云端数据也不涉及这张表。正文与诊断摘要不写日志，与访问日志同一口径。

## 用户须知与隐私政策

`GET /legal/terms` 与 `GET /legal/privacy` 公开返回用户须知与隐私政策，不需要登录，也不进 `api/openapi.yaml` 的路由与鉴权中间件，直接挂在 `mux` 上，所以未知的 `/legal/*` 仍走兜底 404 的 problem+json。正文以 [docs/用户须知与隐私政策草稿.md](../docs/用户须知与隐私政策草稿.md) 为准；`internal/server` 的 `terms.md` 与 `privacy.md` 是 2026-12-21 定稿的第 8 版正文，内容与草稿一致、章节层级按应用内渲染保留（`## 一、`），随二进制发布，运行时不读文件、没有配置项，`legal_text_test.go` 核对更新日期、版本号与已移除概念的旧称。客户端 `kTermsVersion` 同版提升到 8，并随包内置同一份离线正文，联网时优先读取服务端版本、断网时回退随包正文（[ADR-0111](../docs/adr/0111-用户须知改由服务端提供.md)、[ADR-0154](../docs/adr/0154-1.0.0前进一步精简范围并保留zvec.md) 决定 6）。

响应按 `Accept` 协商：带 `text/markdown` 时返回 `text/markdown; charset=utf-8` 与 Markdown 原文，客户端在应用内自己渲染；其余请求（浏览器通常发 `*/*`）返回 `text/html; charset=utf-8`，是一个完整的页面，带 `lang="zh-CN"`、字符集与视口声明、内联样式，不引用外部资源与脚本。两种格式都用 `httpx.Cacheable` 声明 `Cache-Control: public, max-age=600`，并带 `Vary: Accept`，因为同一路径按 `Accept` 返回两种内容，共享缓存要分开存放；正文只随版本变化，十分钟的缓存省掉客户端每次启动的往返。Markdown 由 `internal/server` 的 `legal_text.go` 转成 HTML，默认全部转义，只把标题、段落、列表、表格、引用、水平线与行内的加粗、代码、`http` 或 `https` 链接换成标签，其余写法按段落文字输出，链接协议不在 `http` 与 `https` 内时只保留显示文字，不生成 `a`。

## 站点介绍页

`GET /` 返回知新的介绍页，`HEAD /` 只回响应头；只接管根路径本身（`GET /{$}`），`/index.html` 等子路径与其他方法仍走兜底 404 的 problem+json。页面是 `internal/server/site/index.html` 一个文件，样式、脚本与图标内联，经 `go:embed` 随二进制发布，带 `Cache-Control: public, max-age=600`。下载按钮默认指向 GitHub Releases，页面加载后读同源的 `/v1/app/releases`，有安卓包时改为直接下载。改页面后推到 `main` 即随服务端部署，`site_test.go` 核对状态码、缓存头、协议页链接与不引用外部资源（[ADR-0160](../docs/adr/0160-站点根路径由服务端提供介绍页.md)）。

## 留存统计

S4 与 S5 要求统计一周与四周留存（[03 第 4 节](../docs/03-团队分工与协作.md#4-成功标准)），采集口径见 [ADR-0019](../docs/adr/0019-留存统计用匿名上报.md)、[ADR-0138](../docs/adr/0138-匿名遥测恢复版本平台并统计功能使用.md) 与 [ADR-0139](../docs/adr/0139-全设备日活与统一功能入口口径.md)，[00 第 7 章](../docs/00-产品定义.md#7-边界)写明不含学习内容。服务端分四路记录，都不解析学习内容：

- 登录账号的活跃：鉴权中间件在每次访问令牌校验成功之后调用 `retention.Service.RecordUserActive`，按 `ZHIXIN_TIMEZONE` 的自然日记一行到 `user_active`，同一个账号同一天只在第一次写库；模型代理密钥的请求不计入，日活仍按本人打开应用计算（[ADR-0063](../docs/adr/0063-模型代理接入密钥.md)）。不需要客户端额外上报，也不需要客户端带日期。
- 未登录设备的活跃：`POST /v1/telemetry/active` 公开接收必填的 `install_id` 与可选的 `app_version`、`platform`、`features`。服务端自己决定日期，不使用客户端时钟；安装标识校验格式之后算 HMAC-SHA256，在同一个事务里写入匿名安装活跃 `install_active`（只含哈希、日期与创建时间）、全设备日活 `device_active`（哈希、日期与版本平台）与功能位，同一个标识同一天重复上报是幂等的，重复上报只补全缺失的版本与平台。版本限 1 至 64 字节的字母、数字与 `._+-`，平台限 `android`、`ios`、`fuchsia`、`linux`、`macos`、`windows`、`web`，`features` 限八项白名单并去重。只发 `install_id` 的旧请求仍返回 204；按来源地址限流，参数见配置表的 `ZHIXIN_TELEMETRY_*`，并受整个实例的全局写入上限 `ZHIXIN_TELEMETRY_GLOBAL_*` 约束；密钥来自 `ZHIXIN_TELEMETRY_SECRET`，配置了 `ZHIXIN_DATABASE_URL` 的实例必须填固定的随机值，为空时启动自检拒绝，否则重启后同一个安装会被当成新的。
- 登录设备的全设备日活：`POST /v1/telemetry/device` 接收与 `/active` 相同的请求体，校验、限流、响应头与幂等规则相同；它只写 `device_active` 与 `install_feature_active`，不写 `install_active` 或 `user_active`，也不保存账号或与账号关联。登录与未登录设备因此每天各最多上报一次活跃，版本平台分布与功能使用率都覆盖登录用户。
- 当天新增功能位：`POST /v1/telemetry/features` 公开接收必填的 `install_id` 与可选的 `features`（相同的白名单，最多 16 项并去重）。它只写 `install_feature_active`，不写任何活跃表，供设备在当天首次活跃上报成功之后、稍后进入新功能入口时补报尚未发送的增量；同一安装同一天同一功能由主键去重。登录账号的日活仍按鉴权请求由服务端写入 `user_active`，不改变口径。白名单为 `library`（学习库）、`search`（查找）、`ai_chat`（AI 对话）、`todo`（待办）、`materials`（材料）、`memory`（记忆）、`sync_backup`（同步备份）、`import_export`（导入导出），八项统一在进入功能入口时记录，不要求完成动作；服务端不保存次数、顺序、时长、内容或页面路径。三个遥测接口成功的 204 响应都带 `X-Zhixin-Day` 与 `X-Zhixin-Day-Remaining-Seconds`，给出本次写入采用的服务端自然日与到下一个自然日零点的剩余整秒数，供客户端判断当天是否已上报；旧客户端忽略响应头即可，旧服务端没有这两个头时新客户端回退到设备本地日期判断。

```json
{"install_id": "0f8fad5b-d9cb-469f-a165-70867728950e", "app_version": "0.5.0", "platform": "android", "features": ["library", "search"]}
```

匿名活跃、全设备日活与功能位按 180 天滚动删除，登录账号活跃按 400 天滚动删除：进程启动时清一次，之后每天清一次，`install_active`、`device_active`、`install_feature_active` 里早于 180 天的行与 `user_active` 里早于 400 天的行由 `retention.PruneLoop` 删掉，同时账号活跃在删号时也会随外键级联删除。这些表都不保存原始安装标识、IP、设备编号、学习内容或设备与账号的关联；`device_active` 只保存安装标识的 HMAC-SHA256、日期、版本与平台。后台的“留存”页读同一批数据：`GET /admin/v1/retention` 返回区间内每天的全设备日活、匿名安装数与登录账号数、按首次出现日分组的 7 日与 28 日留存（[ADR-0080](../docs/adr/0080-管理后台的留存视图.md)），以及版本与平台分布、全设备/匿名安装/登录账号的 7 天与 28 天去重活跃、所选区间的功能使用与固定 7 天/28 天窗口、逐日功能使用（[ADR-0138](../docs/adr/0138-匿名遥测恢复版本平台并统计功能使用.md)、[ADR-0139](../docs/adr/0139-全设备日活与统一功能入口口径.md)）。匿名安装的队列留存只统计首次出现日落在区间内的批次，首次当天不算回访；版本与平台分布取全设备日活中非空的值。功能使用率的分母是 `device_active` 的 `install_hash` 去重数，登录设备当天没有使用八项功能也由每日活跃上报计入分母；`/features` 只补功能位，不补活跃，因此不会把没有活跃记录的安装放进分母；`user_active` 不参与安装级分母。后台不可用或要逐行核对时仍可直接查库，语句与页面的判定一致：

```sql
-- 每日活跃：匿名安装数与登录账号数
SELECT day, count(*) AS active_installs FROM install_active GROUP BY day ORDER BY day;
SELECT day, count(*) AS active_users FROM user_active GROUP BY day ORDER BY day;
SELECT day, count(*) AS active_devices FROM device_active GROUP BY day ORDER BY day;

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

客户端的上报任务、安装标识的生成与保存、首次使用说明与设置页开关按 ADR-0019、ADR-0138 与 ADR-0139 接入：启动之后的空闲任务里尝试一次，登录与未登录设备每天各最多成功上报一次活跃，未登录设备发 `/v1/telemetry/active`，登录设备发 `/v1/telemetry/device`；当天稍后进入新功能入口时只把尚未发送的功能名称补发到 `/v1/telemetry/features`。版本取 `appVersion`，平台取 `defaultTargetPlatform` 的枚举，功能编号来自客户端常量 `telemetryFeatureIds`，八项功能都在进入入口时记录并由组件测试逐项覆盖。本机 `telemetry.json` 只存白名单枚举、日期与已发送集合；失败静默重试一次并写本机诊断，用户关闭统计或未看过首次说明时不记录、不上报。首次启动用一次说明讲清采集内容与用途，条款版本升到 5，旧同意用户重新确认；设置页“匿名使用统计”可以随时关闭，关闭后不再记录或上报。

## 配置

配置主要来自环境变量，运行时有三处例外：发布清单的内容从 `ZHIXIN_RELEASE_FILE` 指向的文件读取，可信发布密钥从 `ZHIXIN_RELEASE_TRUST_FILE` 读取，清单状态由 `ZHIXIN_RELEASE_STATE_FILE` 读写；注册邮箱域名白名单在 `app_setting` 里有值时优先使用后台保存的值，`ZHIXIN_REGISTER_EMAIL_DOMAINS` 只作初始默认值。仓库里不保存任何地址、口令与 key。取值为布尔的配置项只接受 `0` 与 `1`，写其他值（例如 `true`）时按配置错误处理并在启动时报错，不会静默关闭对应的开关。

| 变量 | 默认值 | 说明 |
|---|---|---|
| `ZHIXIN_ADDR` | `:8080` | 监听地址 |
| `ZHIXIN_DATABASE_URL` | 空 | 必填，服务、模型配置和迁移命令共用的 PostgreSQL 连接串 |
| `ZHIXIN_DB_MAX_CONNS` | `16` | PostgreSQL 连接池最大连接数 |
| `ZHIXIN_DB_MIN_CONNS` | `2` | PostgreSQL 连接池最小保持连接数，不得大于 `ZHIXIN_DB_MAX_CONNS` |
| `ZHIXIN_DB_MAX_CONN_LIFETIME` | `30m` | 单个数据库连接最长存活时间；设为 `0` 表示沿用驱动默认 |
| `ZHIXIN_DB_MAX_CONN_IDLE_TIME` | `5m` | 单个空闲数据库连接最长保留时间；设为 `0` 表示沿用驱动默认 |
| `ZHIXIN_DB_HEALTH_CHECK_PERIOD` | `30s` | 空闲连接后台探活周期；设为 `0` 表示沿用驱动默认 |
| `ZHIXIN_DB_STATEMENT_TIMEOUT` | `30s` | 连接运行期参数 `statement_timeout`，限制单条 SQL 最长执行时间；设为 `0` 表示不覆盖 |
| `ZHIXIN_DB_LOCK_TIMEOUT` | `10s` | 连接运行期参数 `lock_timeout`，限制单次等锁最长时间；设为 `0` 表示不覆盖 |
| `ZHIXIN_DB_IDLE_TX_TIMEOUT` | `60s` | 连接运行期参数 `idle_in_transaction_session_timeout`，限制事务内空闲最长时间；设为 `0` 表示不覆盖 |
| `ZHIXIN_METRICS_ADDR` | 空 | 内部监控监听地址（推荐仅绑定回环地址），暴露 `/metrics`（Prometheus 文本格式 0.0.4），含运行时、HTTP、连接池及模型代理（`zhixin_llm_first_output_seconds`、`zhixin_llm_attempts_total`、`zhixin_llm_cost_micro_yuan_total`、`zhixin_pdf_cache_pages_total`）、同步（`zhixin_sync_operations_total`、`zhixin_sync_rows_total`）、对象对账（`zhixin_reconcile_runs_total`、`zhixin_reconcile_handled_objects_total`、`zhixin_reconcile_last_success_timestamp_seconds`）与即刻收核销队列（`zhixin_nowpay_charge_queue_depth`、`zhixin_nowpay_charge_queue_capacity`、`zhixin_nowpay_refresh_queue_depth`、`zhixin_nowpay_refresh_queue_capacity`、`zhixin_nowpay_charge_in_flight`、`zhixin_nowpay_queue_dropped_total`、`zhixin_nowpay_points_charged_total`）指标 |
| `ZHIXIN_PPROF_ADDR` | 空 | 内部 `pprof` 监听地址，为空时不启用 |
| `ZHIXIN_BLOB_DIR` | `data/blobs` | 没配置对象存储时，备份与附件字节的落盘目录；只在设置了数据库时读取 |
| `ZHIXIN_S3_ENDPOINT` | 空 | S3 兼容存储的 `host[:port]`，不带协议；设置之后备份与附件都走对象存储 |
| `ZHIXIN_S3_BUCKET` | `zhixin` | 对象存储的 bucket，启动时不在就报错 |
| `ZHIXIN_S3_ACCESS_KEY` | 空 | 对象存储的 access key，设置了 endpoint 时必填 |
| `ZHIXIN_S3_SECRET_KEY` | 空 | 对象存储的 secret key，设置了 endpoint 时必填 |
| `ZHIXIN_S3_REGION` | 空 | 对象存储的 region，MinIO 一般留空 |
| `ZHIXIN_S3_USE_SSL` | `1` | 只有回环地址允许设为 `0` |
| `ZHIXIN_S3_REFERER` | 空 | 发往对象存储的每个请求都带这个 Referer；bucket 的防盗链白名单只放站点域名时填它 |
| `ZHIXIN_APPLY_SCHEMA` | `0` | 设为 `1` 时启动按 `schema.sql` 建表，用于空库 |
| `ZHIXIN_TIMEZONE` | `Asia/Shanghai` | 额度按这个时区的自然日计 |
| `ZHIXIN_ACCESS_TTL` | `1h` | 访问令牌有效期 |
| `ZHIXIN_REFRESH_TTL` | `720h` | 刷新令牌有效期，必须长于访问令牌 |
| `ZHIXIN_AUTH_RATE` | `0.2` | 发注册验证码、注册与登录按来源地址的令牌桶补充速率（个/秒），设 `0` 关闭 |
| `ZHIXIN_AUTH_BURST` | `10` | 发注册验证码、注册与登录的桶容量，三者共用一个桶 |
| `ZHIXIN_REGISTER_EMAIL_DOMAINS` | `bupt.cn` | 注册允许的邮箱域名的初始值，逗号分隔，按 `@` 之后的完整域名精确匹配；`*` 表示不限制。运行期间以 `app_setting` 里由 `PUT /admin/v1/settings` 保存的值为准，保存后热生效、无需重启；这里只在 `app_setting` 没有值或值非法时作为回退（[ADR-0085](../docs/adr/0085-内测注册限定学校邮箱.md)、[ADR-0122](../docs/adr/0122-移除系统语音识别、下线内存存储并动态化注册域名限制.md)） |
| `ZHIXIN_LOGIN_FAIL_RATE` | `0.017` | 登录失败按规范化登录方式的补充速率（个/秒），约每分钟一次；注册、登录与删号共用这个预算 |
| `ZHIXIN_LOGIN_FAIL_BURST` | `10` | 登录失败的桶容量，连续失败十次之后开始返回 429 |
| `ZHIXIN_ARGON2_MEMORY_BUDGET_MIB` | `256` | 密码哈希同时占用的内存预算（MiB），并发哈希数由它除以单次约 64 MiB 得出 |
| `ZHIXIN_MAX_SESSIONS_PER_USER` | `20` | 每个账号保留的会话数上限，新登录超过时删最旧的 |
| `ZHIXIN_RATE_LIMIT_KEYS` | `100000` | 每个进程内限流器保留的最大桶数，超出时清理空闲桶或淘汰最久未用的键 |
| `ZHIXIN_REFRESH_RATE` | `1` | 刷新令牌按账号与来源地址的补充速率，设 `0` 关闭 |
| `ZHIXIN_REFRESH_BURST` | `30` | 刷新令牌的桶容量 |
| `ZHIXIN_UPLOAD_RATE` | `0.5` | 备份、附件、同步推送、重基线与分块上传按账号的补充速率，设 `0` 关闭 |
| `ZHIXIN_UPLOAD_BURST` | `5` | 备份、附件、同步推送、重基线与分块上传的桶容量，这几类写请求共用一个桶 |
| `ZHIXIN_SMTP_ADDR` | 空 | 发信服务器，格式为 `host:port`，端口为数字。正常启动服务时必填 |
| `ZHIXIN_SMTP_FROM` | 空 | 发件人地址；设置了 `ZHIXIN_SMTP_ADDR` 时必填 |
| `ZHIXIN_SMTP_USERNAME` | 空 | SMTP 用户名，留空表示不鉴权 |
| `ZHIXIN_SMTP_PASSWORD` | 空 | SMTP 口令；有用户名时必填 |
| `ZHIXIN_SMTP_TLS` | `starttls` | `starttls`、`implicit`（465 端口）或 `none`（仅本机联调） |
| `ZHIXIN_SMTP_MAX_CONCURRENT` | `4` | 同时占用的 SMTP 连接数，超出的请求排队 |
| `ZHIXIN_SMTP_MAX_ATTEMPTS` | `3` | 一次发信对临时失败（连接错误、4xx）的总尝试次数 |
| `ZHIXIN_SMTP_MAX_RETRY_AFTER` | `30s` | 一次发信愿意等待服务商限速的上限；超过就直接放弃并把验证码作废 |
| `ZHIXIN_MAIL_GLOBAL_RATE` | `0.05` | 整个实例的发信补充速率（封/秒），设 `0` 关闭，见下文“发信总量” |
| `ZHIXIN_MAIL_GLOBAL_BURST` | `20` | 实例级发信桶的容量 |
| `ZHIXIN_MAIL_LOG` | `0` | 必须为 `0`，启用邮件日志会导致启动失败 |
| `ZHIXIN_CODE_SECRET` | 空 | 验证码 HMAC 的密钥，必填，重启后需保持一致 |
| `ZHIXIN_CODE_TTL` | `10m` | 验证码有效期 |
| `ZHIXIN_CODE_COOLDOWN` | `60s` | 同一账号两次发送验证码的最小间隔 |
| `ZHIXIN_CODE_RATE` | `0.02` | 确认登录方式、找回密码与重设密码按账号或地址的补充速率（个/秒），设 `0` 关闭；注册发码与登录发码两个公开入口不受这两项约束，见上文“登录方式验证与找回密码” |
| `ZHIXIN_CODE_BURST` | `1` | 确认登录方式、找回密码与重设密码的桶容量 |
| `ZHIXIN_FEEDBACK_RATE` | `0.02` | 应用内反馈按来源地址的补充速率（个/秒），设 `0` 关闭 |
| `ZHIXIN_FEEDBACK_BURST` | `3` | 应用内反馈的桶容量 |
| `ZHIXIN_FEEDBACK_GLOBAL_RATE` | `2` | 整个实例的反馈写入补充速率（个/秒），与按地址的桶同时生效 |
| `ZHIXIN_FEEDBACK_GLOBAL_BURST` | `30` | 全局反馈桶容量 |
| `ZHIXIN_FEEDBACK_KEEP_DAYS` | `365` | 反馈保留天数，更早的行由每日清理删除；设 `0` 关闭每日清理 |
| `ZHIXIN_TELEMETRY_SECRET` | 空 | 匿名安装标识的 HMAC 密钥，必填，重启后需保持一致 |
| `ZHIXIN_TELEMETRY_RATE` | `0.2` | 匿名活跃上报按来源地址的补充速率（个/秒），设 `0` 关闭 |
| `ZHIXIN_TELEMETRY_BURST` | `20` | 匿名活跃上报的桶容量；同一出口地址后面可能有多台设备，容量留得比反馈大 |
| `ZHIXIN_TELEMETRY_GLOBAL_RATE` | `5` | 整个实例的匿名上报写入补充速率（个/秒） |
| `ZHIXIN_TELEMETRY_GLOBAL_BURST` | `100` | 全局匿名上报桶容量 |
| `ZHIXIN_TRUSTED_PROXIES` | 空 | 逗号分隔的反向代理 IP 或 CIDR；只有直接对端落在其中时才取 `X-Forwarded-For` 的末项，为空表示只看直接对端，见[约定](#约定) |
| `ZHIXIN_RELEASE_FILE` | 空 | 发布清单文件路径；为空时更新检查返回空数组，配置后必须同时配置可信密钥文件与状态文件，见[更新检查](#更新检查) |
| `ZHIXIN_RELEASE_TRUST_FILE` | 空 | 可信发布密钥文件路径，提供 `manifest.key_id` 对应的 Ed25519 与 ML-DSA-65 公钥、有效期与撤销时间；有清单时必填，加载失败拒绝启动 |
| `ZHIXIN_RELEASE_STATE_FILE` | 空 | 发布清单状态文件路径，记录已接受的最大序号、内容哈希与每个平台的最高构建号；有清单时必填，通过验证的清单会原子写回，序号回退、内容变化或同构建号换哈希按回放停止下发 |
| `ZHIXIN_MAX_JSON_BYTES` | `1048576` | 普通 JSON 请求体上限；同步接口的请求体上限由 `syncsvc` 的常量单独决定（推送 16 MiB、单步重基线 32 MiB、分块上传 16 MiB），不跟随这个值 |
| `ZHIXIN_BODY_IDLE_TIMEOUT` | `60s` | 读取请求体时两次读到数据之间的最长等待，超时中断本次请求 |
| `ZHIXIN_BODY_TOTAL_TIMEOUT` | `30m` | 从请求进入读取中间件到请求体读完的最长时间，超时中断读取 |
| `ZHIXIN_MAX_BACKUP_BYTES` | `268435456` | 单份备份上限，与客户端历史的 256 MB 容量预算一致 |
| `ZHIXIN_MAX_ATTACHMENT_BYTES` | `33554432` | 单个附件的上限，客户端上传前按它预检 |
| `ZHIXIN_MAX_ACCOUNT_ATTACHMENT_BYTES` | `2147483648` | 一个账号全部附件的总量上限，超限上传返回 413 `storage_full` |
| `ZHIXIN_UPLOAD_TEMP_BUDGET_BYTES` | 较大的单次上传上限 × 4 | 实例内备份和附件共用的临时文件预算，每个请求按对应上传上限预留。配置值小于任一单次上传上限时服务拒绝启动，运行中预算不足时返回 503 `unavailable` |
| `ZHIXIN_ATTACHMENT_ORPHAN_GRACE` | `24h` | 未引用附件的回收宽限期：创建时间早于它、且没有被任何活跃 `sync_row` 引用的附件由每日扫描删除，宽限期让正在写入的同步行与刚上传的附件不被误删 |
| `ZHIXIN_SYNC_MAX_CONCURRENT` | `4` | 实例内同步拉取、推送、重基线与分块上传、提交共用的并发上限，名额用完时返回 503 `unavailable` |
| `ZHIXIN_SYNC_PULL_MAX_BYTES` | `4194304` | 一次拉取返回的字节预算，默认 4 MiB，按配置夹在单行 2 MiB 与 32 MiB 之间；达到预算就在该行截断并置 `has_more`，游标的下一条单独超出时返回 413 `payload_too_large` |
| `ZHIXIN_BACKUPS_KEPT` | `5` | 每个账号保留的备份份数 |
| `ZHIXIN_BACKUP_RECONCILE_INTERVAL` | `24h` | 备份与附件对象对账的周期：在库非空时列出 `backups/` 与 `attachments/` 下的对象，将超过一小时且无元数据行的遗留对象按每前缀最多 100 个且不超过 5% 的上限移入 `quarantine/`，并在满 7 天后清理；设 `0` 表示只在启动时对账一次 |
| `ZHIXIN_RECONCILE_ENABLED` | `1` | 对象存储对账总开关（涵盖备份与附件两个前缀，包含启动那一次）；设为 `0` 时完全关闭对账，不再启动对账任务 |
| `ZHIXIN_REGISTER_GLOBAL_RATE` | `0.05` | 注册的实例级上限（个/秒），与按来源地址的桶同时生效，换地址也不能把未验证账号灌满库 |
| `ZHIXIN_REGISTER_GLOBAL_BURST` | `10` | 注册实例级上限的桶容量 |
| `ZHIXIN_UNVERIFIED_KEEP_DAYS` | `7` | 没有任何已验证登录方式的账号保留天数，超过之后由每日清理删除，释放联系方式与账号行 |
| `ZHIXIN_LLM_DAILY_FREE_POINTS` | `40` | 聊天、嵌入与云端 PDF 解析共用的账号每日免费积分。账号未设置覆盖值时使用这个值，额度判定时乘积分面值折成成本微元；按账号调整的取值为 1 到 1,000,000 |
| `ZHIXIN_LLM_MAX_REQUEST_BYTES` | `8388608` | 代理请求体上限，图片以 base64 内联 |
| `ZHIXIN_LLM_MAX_INSTANCE_BYTES` | `536870912` | 整个实例同时在途的托管请求可占用的内存，按字节计；输出上限放大到 32768 token 之后从 256 MiB 提到 512 MiB（[ADR-0055](../docs/adr/0055-模型调用协议与上限统一.md)） |
| `ZHIXIN_LLM_EMBEDDING_MAX_INPUTS` | `256` | 一次嵌入请求最多的输入条数 |
| `ZHIXIN_LLM_MAX_ATTEMPTS` | `3` | 一次请求实际执行的路由尝试上限 |
| `ZHIXIN_LLM_HEADER_TIMEOUT` | `60s` | 嵌入等待来源响应头的时间，超时换下一个来源；流式聊天改看 `ZHIXIN_LLM_FIRST_OUTPUT_TIMEOUT`，后者为空时退回这个值 |
| `ZHIXIN_LLM_FIRST_OUTPUT_TIMEOUT` | `20s` | 一次流式聊天尝试等待首个有效输出的上限；候选有多条时再按本轮剩余预算平分，超时换下一条候选 |
| `ZHIXIN_LLM_ROUND_BUDGET_MAX` | `5m` | 客户端本轮剩余预算的上限，超过时按这个值截断；整段回答、空闲等待与首字等待都不超过它 |
| `ZHIXIN_ADMIN_TOKEN` | 空 | 管理后台的令牌，至少 32 个字符；为空时 `/admin` 一律 404 |
| `ZHIXIN_ADMIN_RATE` | `0.05` | 管理令牌校验失败按来源地址的补充速率（个/秒），设 `0` 关闭 |
| `ZHIXIN_ADMIN_BURST` | `5` | 管理令牌校验失败的桶容量 |
| `ZHIXIN_GLITCHTIP_URL` | 空 | 服务端访问 GlitchTip 的基地址，应包含路径前缀，例如 `http://127.0.0.1:8100/errors`；与下一项同时为空时错误页签显示未配置，只配一项或地址无效时拒绝启动 |
| `ZHIXIN_GLITCHTIP_TOKEN` | 空 | GlitchTip 专用 API 令牌（作用域 `event:read` 和 `event:write`）；只在服务端使用，不进仓库、日志或浏览器；轮换时更新服务器环境并重启服务 |
| `ZHIXIN_SECRET_KEY` | 空 | 加密来源 key 的 32 字节密钥（base64）；启用后台时必填，新密文只用这一把 |
| `ZHIXIN_SECRET_KEY_PREVIOUS` | 空 | 主密钥轮换期间上一把主密钥（32 字节 base64，格式同 `ZHIXIN_SECRET_KEY`）；只用于读取旧密文，新密文仍用 `ZHIXIN_SECRET_KEY` 写入，重加密完成后删除，删掉后旧密文无法解密 |
| `ZHIXIN_LEGACY_PASSWORD_DEADLINE` | 空 | 旧 Argon2id 参数摘要的最后升级期限（RFC3339，例如 `2027-01-01T00:00:00Z`）；为空表示不设截止；到期后旧摘要的密码登录返回 403 `password_upgrade_required`；格式不合法时拒绝启动 |
| `ZHIXIN_LLM_INSTANCE_DAILY_MICRO_YUAN` | `6400000` | 整个实例一天的成本微元总预算（约 6.4 元）；只累计应用门免费额度内的用量，超出部分由积分承担、不占这个预算，开放门的用量整额由购买积分承担、也不进这个预算，聊天、嵌入与云端 PDF 解析共用，用尽之后免费额度内的托管请求返回 429 |
| `ZHIXIN_LLM_REQUIRE_VERIFIED_CONTACT` | `1` | 设为 `1` 时没有任何已验证登录方式的账号不能使用托管额度，聊天、嵌入与云端 PDF 解析入口均返回 403 `contact_unverified` |
| `ZHIXIN_LLM_CONCURRENT_PER_USER` | `4` | 同一账号同时进行的托管请求上限，聊天、嵌入与云端 PDF 解析共用 |
| `ZHIXIN_LLM_OPEN_RATE` | `1` | 开放门按模型代理密钥的令牌桶补充速率（个/秒），设 `0` 关闭开放门的独立限流；应用门不受这个桶影响（[ADR-0156](../docs/adr/0156-服务端瘦身、两扇门与开放门纯付费及隐私同版修订.md) 决定 3） |
| `ZHIXIN_LLM_OPEN_BURST` | `10` | 开放门按模型代理密钥的令牌桶容量，用尽之后返回 429 `rate_limited` |
| `ZHIXIN_LLM_FOREGROUND_RESERVED` | `2` | 每个账号为聊天与检索查询保留的并发名额，后台批次只能用其余名额；后台至少保留一个，设 `0` 表示不为前台保留；具体比例按并发走查调整 |
| `ZHIXIN_LLM_BACKGROUND_INSTANCE_PERCENT` | `60` | 实例在途字节预算中后台批次最多占用的百分比，其余留给前台；`0` 与 `100` 表示不单独限制 |
| `ZHIXIN_LLM_MAX_RESPONSE_BYTES` | `33554432` | 一次响应的字节上限；非流式响应超过时按 `upstream_failed` 处理，流式响应超过时结束转发，已转出的内容照常交付，这次尝试不记来源故障 |
| `ZHIXIN_LLM_STREAM_IDLE_TIMEOUT` | `90s` | 流式响应两次收到数据之间的最长等待 |
| `ZHIXIN_LLM_STREAM_TOTAL_TIMEOUT` | `30m` | 一次流式聊天或嵌入请求的总时限；有本轮预算时取它与剩余预算中较小的一个 |
| `ZHIXIN_LLM_STREAM_DRAIN_TIMEOUT` | `15s` | 停机时等待长流自然结束的时长，须大于 0 且不超过 15 秒，以便在 20 秒内至少留出 5 秒写回和结算 |
| `ZHIXIN_LLM_STREAM_WRITE_TIMEOUT` | `15s` | 流式向客户端写出单条事件或心跳并刷新的最长等待；超时按客户端取消处理并归还并发名额 |
| `ZHIXIN_LLM_STREAM_HEARTBEAT_INTERVAL` | `10s` | 流式转发在完整事件之间没有字节可写时补发 `: keepalive\n\n` 注释心跳的间隔；设 `0` 关闭 |
| `ZHIXIN_PDF_PARSER_PROVIDER` | 空（自动推断） | `paddleocr` 使用 PaddleOCR 官方托管 API，`http` 使用 `ZHIXIN_PDF_PARSER_URL` 指向的自托管后端；为空时填了 URL 推断为 `http`，只填了 `ZHIXIN_PADDLEOCR_ACCESS_TOKEN` 推断为 `paddleocr`；两者同时填写会拒绝启动 |
| `ZHIXIN_PADDLEOCR_ACCESS_TOKEN` | 空 | `paddleocr` 模式的星河社区访问令牌，从 AI Studio 的 Access Token 页面取得；只写入服务器 `api.env`，不写入仓库或日志。为空且没有配置 `http` 后端时 `POST /v1/materials/pdf/parse` 返回 503 `unavailable` 且不扣积分 |
| `ZHIXIN_PDF_PARSER_URL` | 空 | `http` 模式的按页精细解析后端地址，必须是合法的 http 或 https 地址，生产数据库模式下要求 https；`paddleocr` 模式不能同时填写 |
| `ZHIXIN_PDF_PARSER_KEY` | 空 | `http` 模式调用解析后端时使用的 `Authorization: Bearer` 密钥；为空时请求不带鉴权头；`paddleocr` 模式不使用 |
| `ZHIXIN_PDF_PARSER_PAGE_MICRO_YUAN` | `2000` | 每页精细解析的预留与默认结算单价（微元），取值 0 到 1 亿；按默认面值 2000 折算为每页 1 分 |
| `ZHIXIN_PDF_PARSER_TIMEOUT` | `2m` | 一次云端 PDF 解析的总超时，取值 1 秒到 1 小时；超时返回 502 `upstream_failed` 并按失败结算 0；托管 API 是异步任务，生产建议按实际单次范围调到 5 分钟以上 |

## 部署与凭据

第一套实例跑在一台单机 Debian 13 上，不做容器化，原因与取舍见 [ADR-0009](../docs/adr/0009-API后端采用Go与分层框架.md) 第 7 条。`zhixin-api` 由 systemd 拉起，只监听回环地址，前面的 nginx 终止 TLS 并反向代理到它；数据库用发行版包安装的 PostgreSQL 17；备份与附件的字节放 S3 兼容的对象存储，第一套实例用阿里云 OSS，端点、地域、bucket 与密钥都写在服务器的环境变量里，不配置对象存储时回落到 `ZHIXIN_BLOB_DIR` 指向的本机目录，只用于本地开发。域名由管理员在 DNS 里指向这台机器，证书由 certbot 申请并自动续期。需要注入的环境变量就是上面配置表里的那些，仓库里不写口令与 key；资源清单、地址、接入方式与操作步骤见[运维手册](运维手册.md)。

加固轮次之后，启动时会自检生产配置：`ZHIXIN_MAIL_LOG` 必须为 `0`，`ZHIXIN_CODE_SECRET` 与 `ZHIXIN_TELEMETRY_SECRET` 必须固定，带认证的 SMTP 连接不允许 `none`，任何一项不满足都拒绝启动；第一套实例因此需要在 `api.env` 里补上两个固定密钥。带 key 的模型上游公网地址必须是 https，这条在后台保存来源时校验，不再随启动检查。按地址的限流要分清真实用户，`ZHIXIN_TRUSTED_PROXIES` 写 `127.0.0.1/32,::1/128`（nginx 只从回环地址连进来）；服务直接对外监听时保持为空。改了 `ZHIXIN_TRUSTED_PROXIES` 或其它配置之后重启服务生效，部署前按[运维手册](运维手册.md#4-加固后的运维动作)的核对清单逐项确认。

部署已经与仓库联动：`main` 收到 `server/**` 的推送后，[deploy-server.yml](../.github/workflows/deploy-server.yml) 先复用 [server-verify.yml](../.github/workflows/server-verify.yml) 跑与服务端 CI 相同的一组检查，通过之后交叉编译、上传，在可读取 `/etc/zhixin/api.env` 时于替换在线可执行文件前先执行 `./<新文件> migrate` 在 PostgreSQL 咨询锁下完成 `schema_migrations` 编号迁移与全结构核对（失败则立即中止并保留在线服务），随后再切换文件、重启并核对 `/readyz`，重启失败时自动换回上一份可执行文件，也可以从 Actions 手动运行；服务自身在启动监听前同样执行一次 `Migrate` 与结构核对作为第二道保障（空白未建库时会直接报错退出而不建表），账号、secrets、回滚与轮换步骤见[运维手册](运维手册.md#49-自动部署与回滚)，取舍见 [ADR-0032](../docs/adr/0032-main推送后自动部署服务端.md) 与 [ADR-0102](../docs/adr/0102-表结构变化改走升级路径.md)。环境变量 `api.env` 的变更仍在服务器上手工修改后重启；全新空库首次部署时按[运维手册](运维手册.md#3-配置)设置 `ZHIXIN_APPLY_SCHEMA=1` 执行 `ApplySchema` 完成建表、`server_install` 建库标记与基线迁移登记，随后将 `ZHIXIN_APPLY_SCHEMA` 改回 `0`；已有的 schema 34 线上库首次跑批 5 迁移时由迁移器自动登记 `0001_v34_baseline.sql` 再按顺序执行后续迁移，当前到 `0023_legacy_baseline.sql` 为止共 35 张表、24 条显式索引，执行 `0008` 时会删除旧同步表并为已有账号生成新的同步世代，执行 `0023` 会给升级前已有云端行的账号打上 `legacy_baseline` 标记，部署后按 `/readyz` 的 `schema_version=43`、`min_client_schema_version=43` 与 `sync_protocol_version=2` 核对，并确认 `SELECT count(*) FROM sync_account WHERE legacy_baseline` 的数量与待重建的账号数一致、随后随确认重建云端降到 0。注册邮箱域名以 `app_setting` 里的后台设置为准，`ZHIXIN_REGISTER_EMAIL_DOMAINS` 只是初始值；PDF 精细解析由 `ZHIXIN_PDF_PARSER_*` 配置，不配置时只有 `/v1/materials/pdf/parse` 返回 503，其余接口不受影响。清除云端数据期间的互斥、限流令牌桶与模型路由粘性表均保存在进程内存里，服务端当前按单实例部署，完整的横向扩容约束清单见[运维手册 §4.21](运维手册.md#421-单实例部署约束与横向扩容边界)。日常备份是 `pg_dump`，加上对象存储里 `backups/` 与 `attachments/` 两个前缀下的字节；删号与删除备份都会按前缀清理，所以两处要一起备。

离站备份也随仓库部署：[server/ops](ops/) 下的 `backup-db.sh`、`backup_crypt.py` 与两个单元由 [deploy-server.yml](../.github/workflows/deploy-server.yml) 在每次切换成功之后经 `install-ops.sh` 装到 `/opt/zhixin/ops` 与 `/etc/systemd/system/zhixin-backup.{service,timer}`，`zhixin-backup.timer` 每天 03:20 跑一次：`pg_dump -Fc`、按保留期限清理、AES-256-GCM 加密、认证回读与 `pg_restore -l` 核对之后上传对象存储的 `db-backups/`，上传失败以非零退出并让工作流标红。`verify-backup.sh --latest` 核对最近一份备份可读，`--full` 把它恢复到临时库并对照生产库核对表数量与配置表行数；旧 `.dump.enc` 由 `migrate-legacy-backup.sh` 用 openssl 解密、重加密并回读比对，默认保留旧文件，加 `--delete-old` 才删除。[server-verify.yml](../.github/workflows/server-verify.yml) 在真实 PostgreSQL 上执行同一套备份、加密、解密与恢复演练（`ops/ci-backup-restore.sh`），并核对上传失败、重入与旧格式迁移。安装、sudoers 一次性配置、恢复演练与失败告警见[运维手册 §4.3](运维手册.md#43-保留期限与清理)，取舍见 [ADR-0129](../docs/adr/0129-离站备份自动部署与恢复验证.md)。

服务器只有一位管理员（[04 第 5 节](../docs/04-长期路线图.md#5-决定) D7），不设第二位。数据库口令、对象存储密钥、TLS 证书与备份介质的存放位置，以及主机失联、数据库损坏、对象存储不可用三种情况下的恢复步骤，由管理员写在仓库之外的私有目录；仓库只保留需要哪些变量与恢复的先后顺序。公测准备阶段按[运维手册 §4.3](运维手册.md#43-保留期限与清理)做一次隔离恢复演练，用备份重建一台可用实例，演练日期与结果写进结题材料。

## 本地运行与检查

需要 Go 1.27.5，以 [go.mod](go.mod) 的 `go` 指令为准。

启动服务前，开发者需要准备一个本地 PostgreSQL 数据库，并按配置表设置 `ZHIXIN_DATABASE_URL`、`ZHIXIN_CODE_SECRET`、`ZHIXIN_TELEMETRY_SECRET`、`ZHIXIN_ADMIN_TOKEN` 和 `ZHIXIN_SECRET_KEY`。这些值应保存在仓库外，重启后继续使用原值。模型密钥写入时使用 v2，旧密文在重加密之前仍按 v1 读取，配置 `ZHIXIN_SECRET_KEY_PREVIOUS` 之后还能读取上一把密钥加密的密文，轮换与重加密步骤见[运维手册](运维手册.md#418-主密钥轮换与密码摘要截止)。旧密码摘要在密码登录成功时升级，配置 `ZHIXIN_LEGACY_PASSWORD_DEADLINE` 之后到期即拒绝密码登录，默认 256 MiB 预算允许四次并发计算，详见 [ADR-0127](../docs/adr/0127-发布清单双签名与密钥迁移.md)。只有首次连接空库时才设置 `ZHIXIN_APPLY_SCHEMA=1`，已有数据库按运维手册执行迁移。

```bash
cd server
ZHIXIN_APPLY_SCHEMA=1 go run ./cmd/zhixin-api configure-models
```

管理模式只监听回环地址。管理员在 `http://localhost:8080/admin/` 录入来源、模型、路由与单价，启用至少一条可用路由并完成自测后，停止管理模式。正常启动前还要配置 `ZHIXIN_SMTP_ADDR`、`ZHIXIN_SMTP_FROM` 和邮件服务所需的认证信息，并确认 `ZHIXIN_APPLY_SCHEMA` 为 `0`。

```bash
go run ./cmd/zhixin-api
# 在另一个终端检查服务。
curl localhost:8080/healthz
curl localhost:8080/v1/app/releases  # 没有配置发布清单时是空数组
curl -X POST localhost:8080/v1/feedback \
  -H 'Content-Type: application/json' \
  -d '{"content":"记录页按下一步没有反应","app_version":"0.2.0-dev+3","platform":"android"}'
curl -X POST localhost:8080/v1/telemetry/active \
  -H 'Content-Type: application/json' \
  -d '{"install_id":"0f8fad5b-d9cb-469f-a165-70867728950e"}'
```

备份与附件默认写到 `ZHIXIN_BLOB_DIR`。要连 MinIO 时设置 `ZHIXIN_S3_ENDPOINT`、`ZHIXIN_S3_BUCKET`、`ZHIXIN_S3_ACCESS_KEY` 与 `ZHIXIN_S3_SECRET_KEY`，bucket 要先建好，`/readyz` 会检查它是否存在。本地联调云端 PDF 解析时设置 `ZHIXIN_PDF_PARSER_URL` 指向按[云端 PDF 解析](#云端-pdf-解析)约定接收 PDF 原始字节、按 `X-Page-From` 与 `X-Page-To` 只处理请求页的自托管后端，需要鉴权时同时设置 `ZHIXIN_PDF_PARSER_KEY`；使用 PaddleOCR 官方托管 API 时改设 `ZHIXIN_PDF_PARSER_PROVIDER=paddleocr` 与 `ZHIXIN_PADDLEOCR_ACCESS_TOKEN`，此时不设置 URL 与 KEY。两种后端都不配置时只有解析接口返回 503、其余功能照常；注册邮箱域名可以在启动后通过 `PUT /admin/v1/settings` 热改，不需要重启。

2026 年 11 月 15 日用 PostgreSQL 17 与从 `RELEASE.2025-10-15T17-29-55Z` 构建的 MinIO 本地联调，服务端为 `9bf7474`。附件校验哈希，重复上传只保留一个对象，另一账号无法读取。约 18 MiB 的备份可上传并逐字节下载，保留两份时最旧对象会清理。删除备份和删除账号后直接列出 bucket，确认相应对象已清除。

提交前先设置指向可重建表的专用测试库的 `ZHIXIN_TEST_DATABASE_URL`，再执行与 CI 相同的检查，步骤见 [server-verify.yml](../.github/workflows/server-verify.yml)：`gofmt`、`go mod tidy -diff`、`go vet ./...`、重新生成 `sqlc` 与 `oapi-codegen` 后核对提交的生成代码没有差异，最后跑 `go test -race ./...`。

```bash
export ZHIXIN_TEST_DATABASE_URL='postgres://user:password@127.0.0.1:5432/zhixin_test?sslmode=disable'  # 指向专用测试库
gofmt -l .                 # 应当没有输出
go mod tidy -diff
go vet ./...
go tool sqlc generate
git diff --exit-code -- internal/store/db
go tool oapi-codegen -config api/cfg.yaml api/openapi.yaml
git diff --exit-code -- internal/api
go test -race ./...
```

CI 使用临时 PostgreSQL 17 容器。开发者运行全量测试前需要将 `ZHIXIN_TEST_DATABASE_URL` 设为独立测试库的 PostgreSQL URL，测试账号须有建表和创建 schema 的权限。业务测试在独立的 schema 中建表，用例结束后自动清理。`internal/store/pg` 的结构与迁移测试会删除并重建当前 schema 的业务表，测试连接严禁指向开发库或生产库。未设置测试连接时，依赖 PostgreSQL 的用例会跳过，单元测试通过不能说明业务集成测试通过。生成代码与源文件一起提交，本地漏了重新生成时编译与测试仍可能通过，推上去却会在生成核对上失败。

端到端测试在 [server_test.go](internal/server/server_test.go)，用 `httptest` 起完整的处理链，覆盖注册登录、令牌作废、没有配置发信时的登录方式验证行为、备份的哈希校验与保留份数、附件的上传下载与哈希校验、账号之间的隔离、附件大小上限与账号总量配额、删除账号时清理数据、`DELETE /v1/cloud` 的清除与清除期间的 409，以及模型代理的转发、key 替换、用量记录、未验证登录方式的 403、账号并发上限、额度拒绝与按账号调整，访问日志只记录路由、状态、字节数与耗时，查询串、请求头与请求体都不进日志（`TestAccessLogOmitsQueryHeadersAndBody`）；更新检查与反馈也在这里核对公开访问、清单内容与限流，匿名活跃上报核对公开访问与幂等。两台设备的同步走查在 [sync_walkthrough_test.go](internal/server/sync_walkthrough_test.go)，按[同步协议](#同步协议)的顺序走完基线推送、时间戳 LWW 冲突收敛、永久墓碑同步、附件哈希共享与云端重基线，`go test ./internal/server -run TestTwoDeviceSyncWalkthrough -v` 会打印每一步的结果；[batch5_test.go](internal/server/batch5_test.go) 覆盖未引用附件在宽限期后的回收与重基线的世代错配。Sync v2 的服务与处理器用例在 [service_test.go](internal/syncsvc/service_test.go)、[handler_test.go](internal/syncsvc/handler_test.go)、[attachments_test.go](internal/syncsvc/attachments_test.go) 与 [rebaseline_chunk_test.go](internal/syncsvc/rebaseline_chunk_test.go)，其中 `TestHandlerLegacyBaselineConflictUntilRebaseline` 覆盖迁移 0023 的账号在推送与拉取上拿到 409 `legacy_baseline`、确认重建之后恢复同步（需要 PostgreSQL 测试库），`TestSyncProblemLegacyBaselineMapping` 固化这个 409 的响应形状；PostgreSQL 侧的 LWW、游标分页、重基线、分块暂存与附件回收在 [store/pg](internal/store/pg/sync_contract_test.go) 的契约用例与 [rebaseline_test.go](internal/store/pg/sync_rebaseline_test.go)、[reclaim_test.go](internal/store/pg/reclaim_test.go)、[migrate_test.go](internal/store/pg/migrate_test.go)。云端 PDF 解析的计费与失败结算、`/admin/v1/settings` 的热更新在 [pdf_and_settings_test.go](internal/server/pdf_and_settings_test.go)，契约与版本护栏在 [openapi_contract_test.go](internal/server/openapi_contract_test.go) 与 [schema_version_test.go](internal/server/schema_version_test.go)。验证码与找回密码的流程在 [codes_test.go](internal/auth/codes_test.go) 用进程内发信实现覆盖，[feedback](internal/feedback/handler_test.go) 包覆盖反馈的字段边界、限流、全局写入上限、保留期清理与存储故障，[release](internal/release/release_test.go) 包覆盖清单的读取、强制 https 与 sha256、用真实 Ed25519 与 ML-DSA-65 密钥生成的签名验证、可信密钥有效期与撤销、外层签名输入、序号与构建号的回放判断、状态文件写回以及不合法输入，[signrelease](cmd/signrelease/main_test.go) 包覆盖发版工具的签名、配对核对、篡改拒绝与序号、有效期错误，[retention](internal/retention/service_test.go) 包覆盖安装标识校验、哈希与密钥、按天去重、全局写入上限与保留期清理，[report_test.go](internal/retention/report_test.go) 另核对后台留存视图的日期补零、队列分组与越界天数；PostgreSQL 存储用例覆盖验证码、登录方式与已验证时间、`feedback` 表、两张活跃表、额度覆盖行与附件索引的读写。[objectstore](internal/objectstore/objectstore_test.go) 与 [blobs](internal/blobs/blobs_test.go) 另有单元测试，覆盖本地目录与内存两种实现的对象读写、前缀清理与长度校验；S3 另按本节的本地联调记录验证。P2 加固的用例跟着改动分布在各自包里：路由用量日志在 [llmproxy](internal/llmproxy/usage_log_test.go)，清除云端数据在 [cloudpurge](internal/cloudpurge/cloudpurge_test.go)，遗留对象对账在 [blobs](internal/blobs/reconcile_test.go) 与 [objectstore](internal/objectstore/objectstore_test.go)，刷新事务与未验证账号保留期在 [auth](internal/auth/hardening_test.go) 与 [store/pg](internal/store/pg/refresh_atomic_test.go)；接入层的注册上限与启动清理在 [p2_hardening_test.go](internal/server/p2_hardening_test.go)。

模型路由测试覆盖来源优先级、权重与冷却、失败后换来源、嵌入拆批及合并和按用途计量。PostgreSQL 存储用例另覆盖来源、模型与路由的配置读写。

改动 `schema.sql`、查询或这张用例自己的删表清单时，要在有 PostgreSQL 的环境（CI 或服务器上的临时库）再跑一次 `go test ./internal/store/pg`，否则生成的表结构对不上只会在 CI 或线上暴露。2026-11-20 新增 `user_identity` 时就漏改过删表清单，本地全绿、CI 失败。
