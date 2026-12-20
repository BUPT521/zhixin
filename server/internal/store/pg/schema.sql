-- 知新 API 后端 · PostgreSQL 表结构（ADR-0009）
--
-- 新库直接按本文件建表并写入 schema_migrations 与 server_install 标记；已有库通过
-- internal/store/migrations/ 下的编号迁移脚本升级（ADR-0102、Z12）。
-- 服务端不解析学习内容：同步行 payload 按客户端提交原样保存。Sync v2 一侧的表是
-- sync_account（每账号一行：head 与 generation）、sync_row（行级 LWW 结果与永久
-- 轻量墓碑）与 sync_device（设备名册，只登记别名与同步位置）；未引用附件的回收
-- 按活跃 sync_row 的四类附件引用列判断，不单独建表（ADR-0120、ADR-0125）。

-- 服务端迁移记录（Z12、ADR-0102）：按编号记录已经执行过的 SQL 迁移文件。
CREATE TABLE schema_migrations (
  version     INTEGER PRIMARY KEY CHECK (version > 0),
  name        TEXT NOT NULL,
  applied_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 实例建库标记（Z10）：随建库或首次迁移写入一行；对象存储对账开始前核对这一行，
-- 避免刚建好的空库或错连的空库在有少量数据时误删共享存储桶里的对象。
CREATE TABLE server_install (
  id              INTEGER PRIMARY KEY CHECK (id = 1),
  install_id      TEXT NOT NULL,
  initialized_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 一个账号对应一个人的学习数据，登录凭据与联系方式分开放：密码留在这里，
-- 登录方式（现在是邮箱）各在 user_identity 占一行（ADR-0038）。
CREATE TABLE app_user (
  id             TEXT PRIMARY KEY,
  password_hash  TEXT NOT NULL,                 -- argon2id，PHC 格式
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 登录方式：一个账号可以挂多种联系方式，一种联系方式只能属于一个账号。
-- kind 现在只有 email 一种取值，CHECK 与代码识别的种类一致；以后接手机号或微信
-- 时再放宽 CHECK 并新增登录入口，表本身不必改（ADR-0057 的改表口径）。identifier
-- 是规范化之后的值（邮箱转小写），判重与登录都按 (kind, identifier) 定位账号。
-- verified_at 为空表示这种登录方式还没有用验证码确认。
CREATE TABLE user_identity (
  id           TEXT PRIMARY KEY,
  user_id      TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  kind         TEXT NOT NULL CHECK (kind IN ('email')),
  identifier   TEXT NOT NULL,
  verified_at  TIMESTAMPTZ,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (kind, identifier)
);
-- 账号页按账号列出登录方式，每日清理按“有没有已验证的登录方式”筛账号。
CREATE INDEX user_identity_by_user ON user_identity(user_id, created_at);

-- 验证码按登录方式保存，不挂在账号上：还没有账号的邮箱也能先发一枚。purpose 现在
-- 取 verify_contact、reset_password 与 login 三种，同一登录方式上各占一行，互不覆盖；
-- 每种用途、每种登录方式只保留最新一枚，只存 HMAC-SHA256（验证码只有六位，直接存
-- 哈希可以被穷举）。过期或输错次数达到上限时删除，重新发送时覆盖。kind 与
-- user_identity 一样现在只有 email 一种取值。
CREATE TABLE auth_code (
  purpose     TEXT NOT NULL CHECK (purpose IN ('verify_contact', 'reset_password', 'login')),
  kind        TEXT NOT NULL CHECK (kind IN ('email')),
  identifier  TEXT NOT NULL,
  user_id     TEXT REFERENCES app_user(id) ON DELETE CASCADE,
  code_hash   TEXT NOT NULL,
  expires_at  TIMESTAMPTZ NOT NULL,
  attempts    INTEGER NOT NULL DEFAULT 0,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (purpose, kind, identifier)
);
-- 删除账号时按 user_id 找到还没用掉的验证码；过期验证码的每日清理按 expires_at
-- 全表扫描，表在万行以下，不为它单建索引（审查 V4）。
CREATE INDEX auth_code_by_user ON auth_code(user_id);

-- 一台登录的设备一行；只存令牌的 SHA-256。
CREATE TABLE session (
  id               TEXT PRIMARY KEY,
  user_id          TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  device_name      TEXT NOT NULL DEFAULT '',
  access_hash      TEXT NOT NULL UNIQUE,
  refresh_hash     TEXT NOT NULL UNIQUE,
  access_expires   TIMESTAMPTZ NOT NULL,
  refresh_expires  TIMESTAMPTZ NOT NULL,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- 登录时锁住账号行、按创建时间倒序只保留最新的若干条，会话上限因此不受并发
-- 影响；user_id 上的这条复合索引同时承担按账号查会话的查询。
CREATE INDEX session_by_user ON session(user_id, created_at DESC);

-- 已经轮换掉的刷新令牌摘要。旧令牌再次出现时，服务层用它区分“同一客户端的
-- 重试”与“令牌被复制”：宽限期固定 60 秒，重试不延长。只存摘要，不存令牌本身；
-- 会话删掉时这些记录跟着删（ON DELETE CASCADE）。
CREATE TABLE session_refresh_used (
  token_hash            TEXT PRIMARY KEY,
  session_id            TEXT NOT NULL REFERENCES session(id) ON DELETE CASCADE,
  user_id               TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  request_id            TEXT NOT NULL DEFAULT '',
  rotated_at            TIMESTAMPTZ NOT NULL,
  grace_until           TIMESTAMPTZ NOT NULL,
  replaced_refresh_hash TEXT NOT NULL           -- 本次轮换发出的刷新令牌摘要
);
CREATE INDEX session_refresh_used_session ON session_refresh_used(session_id);

-- 模型代理的接入密钥：给用户自己的脚本或第三方工具调用 /v1/llm 下的模型接口，
-- 不参与登录，也不持有学习数据（ADR-0063）。与访问令牌共用 Authorization: Bearer
-- 头，靠 zx_ 前缀、长度与末尾校验码区分；只存整个密钥的 SHA-256，prefix 只留前几位
-- 供列表与撤销时辨认。没有有效期列：密钥不过期，只能由用户显式撤销，撤销写
-- revoked_at 并保留这一行，列表里仍能看到它，撤销超过 30 天的行由每日清理删除。
-- 账号删掉时随外键级联删除；重设密码与刷新令牌重放检测都会撤销这个账号的全部密钥。
CREATE TABLE api_key (
  id           TEXT PRIMARY KEY,
  user_id      TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  name         TEXT NOT NULL DEFAULT '',
  prefix       TEXT NOT NULL,
  key_hash     TEXT NOT NULL UNIQUE,
  revoked_at   TIMESTAMPTZ,
  last_used_at TIMESTAMPTZ,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- 账号页按账号列出密钥，最近的在前；撤销按 (id, user_id) 定位，主键已经够用。
CREATE INDEX api_key_by_user ON api_key(user_id, created_at DESC);

-- 每个账号的同步状态（Sync v2，ADR-0120、ADR-0125）：
-- head 为当前账号内全局单调递增的行游标上限；generation 为全库重基线世代编号，
-- 初值为 1，每次从整库备份恢复覆盖云端或清除重建时递增 1；updated_at 记录最后推进
-- 时刻。推送与重基线在同一事务中以 FOR UPDATE 锁住本行串行推进序号。
CREATE TABLE sync_account (
  user_id     TEXT PRIMARY KEY REFERENCES app_user(id) ON DELETE CASCADE,
  head        BIGINT NOT NULL DEFAULT 0,
  generation  INTEGER NOT NULL DEFAULT 1,
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 账号同步业务行与永久轻量软删除墓碑（Sync v2）：同一主键只保留最新一行或墓碑，
-- 拉取按 (user_id, server_seq) 游标分页读取。活跃行写入胜出时按 jsonb || 做顶层
-- 按键合并，同键以来行为准，其余键与未知键保留，结构只加不改；deleted_at 非空时
-- payload 整行置为 NULL，不保存业务正文也不与历史载荷合并。时间戳由客户端 UTC
-- 毫秒 ISO-8601 解析为 TIMESTAMPTZ 比较胜出。
CREATE TABLE sync_row (
  user_id     TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  table_name  TEXT NOT NULL,
  row_id      TEXT NOT NULL,
  server_seq  BIGINT NOT NULL,
  updated_at  TIMESTAMPTZ NOT NULL,
  deleted_at  TIMESTAMPTZ,
  payload     JSONB,
  PRIMARY KEY (user_id, table_name, row_id)
);
CREATE INDEX idx_sync_row_cursor ON sync_row (user_id, server_seq);

-- 账号级设备名册（ADR-0048）：设备标识、用户设置的别名、已经应用到的服务端游标
-- 与首次、最近出现时间。Sync v2 不再维护快照压缩门槛列。清空云端数据时整表清掉，
-- 删号按外键级联。
CREATE TABLE sync_device (
  user_id     TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  device_id   TEXT NOT NULL,
  alias       TEXT NOT NULL DEFAULT '',
  synced_seq  BIGINT NOT NULL DEFAULT 0,
  first_seen  TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_seen   TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, device_id)
);
-- 设备列表按最近出现时间倒序。
CREATE INDEX sync_device_by_user_seen ON sync_device(user_id, last_seen DESC);

-- 实例运行时配置项：保存无需重启即可生效的管理端设置（如注册邮箱域名白名单
-- register_email_domains）。未设置时由服务端回退到环境变量默认值。
CREATE TABLE app_setting (
  key         TEXT PRIMARY KEY,
  value       TEXT NOT NULL,
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 整库备份：字节在对象存储的 backups/<user_id>/<id>.zip。
CREATE TABLE backup (
  id              TEXT PRIMARY KEY,
  user_id         TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  sha256          TEXT NOT NULL,
  size            BIGINT NOT NULL,
  schema_version  INTEGER NOT NULL,
  device_name     TEXT NOT NULL DEFAULT '',
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX backup_user_created ON backup(user_id, created_at DESC);

-- 模型代理用量：不记请求与回答正文。聊天与嵌入分开计，各有各的每日额度
-- （ADR-0029）。api_key_id 记录这次调用用的是哪把模型代理密钥，用访问令牌调用
-- 时是空字符串；它不是外键，撤销或清理密钥行不会带走已经发生的用量（ADR-0063）。
--
-- tokens 是计费 token：聊天按缓存命中折算（未命中输入 1、命中输入 1/50、输出 4），
-- 额度判定与已购余额都按它扣；input_tokens 与 cached_tokens 是上游报告的原始
-- 输入量与其中命中缓存的部分，只用于统计命中率，不参与扣减。嵌入没有缓存语义，
-- 三个数一致累加。折算口径见 server/internal/llmproxy/billing.go。
--
-- attempts 是这一天这个账号用这把密钥发出的尝试次数，failures 是其中失败、按 0
-- 结算的次数。两者只为让后台看见失败的调用：失败按 ADR-0070 记 0，成本微元与
-- 在途预留都回到 0，只看成本的话一把一直在失败的密钥与没有用过的密钥分不出来。
-- 它们不参与额度判定、预留与核销（ADR-0083）。
CREATE TABLE llm_usage (
  user_id             TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  day                 DATE NOT NULL,                  -- ZHIXIN_TIMEZONE 下的自然日
  kind                TEXT NOT NULL DEFAULT 'chat' CHECK (kind IN ('chat', 'embedding', 'pdf')),
  api_key_id          TEXT NOT NULL DEFAULT '',
  cost_micro_yuan     BIGINT NOT NULL DEFAULT 0,      -- 已结算成本，单位微元（1 元 = 1000000 微元）
  reserved_micro_yuan BIGINT NOT NULL DEFAULT 0,      -- 在途预留成本，单位微元
  input_tokens        BIGINT NOT NULL DEFAULT 0,      -- 上游报告的输入量
  cached_tokens       BIGINT NOT NULL DEFAULT 0,      -- 其中命中缓存的部分
  attempts            BIGINT NOT NULL DEFAULT 0,      -- 尝试次数，含失败
  failures            BIGINT NOT NULL DEFAULT 0,      -- 其中失败、按 0 结算的次数
  PRIMARY KEY (user_id, day, kind, api_key_id)
);

-- 实例当天的模型用量：只有自然日与成本微元，不与账号关联，删号与清空云端
-- 数据都不会减少它。实例日预算据此判断，删号因此不会把已经发生的提供方费用重新
-- 变成可用额度（ADR-0036、ADR-0072）。
CREATE TABLE llm_instance_usage (
  day             DATE PRIMARY KEY,                     -- ZHIXIN_TIMEZONE 下的自然日
  cost_micro_yuan BIGINT NOT NULL DEFAULT 0
);

-- 结算失败、等待补退的预留（ADR-0086）。结算在事务里失败时写一行，之后补退预留与
-- 删除这一行在同一个事务里完成。reserved_micro_yuan 只有结算会减，结算失败之后如果没有
-- 这份记录，那笔预留再也没有人退，当天的额度就一直被白占，而 `GET /v1/llm/quota`
-- 只显示已结算用量，用户看到的是“没用多少却一直 429”。下一次请求按账号补退，全局
-- 补查按创建时间兜底；账号删除时随外键级联，账号不在了也不需要把这笔额度退给谁。
CREATE TABLE llm_settlement_failure (
  id                  TEXT PRIMARY KEY DEFAULT replace(gen_random_uuid()::text, '-', ''),
  user_id             TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  day                 DATE NOT NULL,                -- ZHIXIN_TIMEZONE 下的自然日
  kind                TEXT NOT NULL CHECK (kind IN ('chat', 'embedding', 'pdf')),
  api_key_id          TEXT NOT NULL DEFAULT '',
  reserved_micro_yuan BIGINT NOT NULL CHECK (reserved_micro_yuan > 0),
  cost_micro_yuan     BIGINT NOT NULL DEFAULT 0,    -- 这次没有记进已结算用量的成本微元
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- 行在补退成功时立即删除，这张表正常时是空的，两个索引都不留长期成本：
-- 下一次请求先按账号补退，再判断额度；全局补查按创建时间取最早的一批。
CREATE INDEX llm_settlement_failure_user_idx ON llm_settlement_failure (user_id, created_at);
CREATE INDEX llm_settlement_failure_created_idx ON llm_settlement_failure (created_at);

-- 结算之后还没有申请核销的用量（ADR-0087）。结算把用量提交进 llm_usage，申请核销
-- 另起一步，进程在两步之间退出、或者申请那一步读失败时，这一段用量只有当天之后的
-- 结算按累计差额补；跨日之后没有结算再写这一天，用量就收不到了。结算事务里同时写
-- 下这一天该收的成本微元，每十分钟一次的补查按它重新申请，收齐之后删除。
CREATE TABLE llm_charge_pending (
  user_id               TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  day                   DATE NOT NULL,              -- ZHIXIN_TIMEZONE 下的自然日
  chargeable_micro_yuan BIGINT NOT NULL CHECK (chargeable_micro_yuan > 0),
  created_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, day)
);
-- 补查按创建时间取最早的一批；行在收齐之后立即删除，正常时这张表接近空的。
CREATE INDEX llm_charge_pending_created_idx ON llm_charge_pending (created_at);

-- 每条模型路由的每日汇总，与账号额度各自记录。
--
-- input_tokens 与 cached_tokens 是合计；first_* 与 failover_* 是同一组数字按
-- “这次请求实际执行的第一条路由”与“此前的尝试失败后接手的路由”拆开的两栏。
-- *_reports 是上报条数：input_reports 记来源给了 input_tokens 的尝试数，
-- cached_reports 记其中也给了 cached_tokens 的尝试数。来源报了 0 与来源没有这个
-- 字段是两件事，前者算零命中，后者只增加两者的差额（上游缺报），因此命中率与
-- 上报覆盖率要分开算。
CREATE TABLE llm_route_usage (
  day               DATE NOT NULL,
  kind              TEXT NOT NULL CHECK (kind IN ('chat', 'embedding', 'pdf')),
  model             TEXT NOT NULL,
  provider_id       TEXT NOT NULL,
  upstream_model    TEXT NOT NULL,
  attempts          BIGINT NOT NULL,
  first_attempts    BIGINT NOT NULL,
  failover_attempts BIGINT NOT NULL,
  successes         BIGINT NOT NULL,
  truncated_attempts BIGINT NOT NULL,
  canceled_attempts BIGINT NOT NULL,
  tokens            BIGINT NOT NULL,
  estimated_tokens  BIGINT NOT NULL,
  input_tokens      BIGINT NOT NULL,
  cached_tokens     BIGINT NOT NULL,
  first_input_tokens      BIGINT NOT NULL,
  first_cached_tokens     BIGINT NOT NULL,
  failover_input_tokens   BIGINT NOT NULL,
  failover_cached_tokens  BIGINT NOT NULL,
  first_input_reports     BIGINT NOT NULL,
  first_cached_reports    BIGINT NOT NULL,
  failover_input_reports  BIGINT NOT NULL,
  failover_cached_reports BIGINT NOT NULL,
  -- 按路由单价计算的成本合计，单位微元（1 元 = 1000000 微元，ADR-0072）。路由尚未
  -- 配置单价或未产生结算时记 0。
  cost_micro_yuan         BIGINT NOT NULL DEFAULT 0 CHECK (cost_micro_yuan >= 0),
  PRIMARY KEY (day, kind, model, provider_id, upstream_model)
);

-- 应用内反馈：登录与否都可以提交，不关联账号，删号也不影响已经提交的反馈。
-- 正文与诊断摘要是用户主动写的，服务端不解析；读取由管理员直接查这张表，
-- 不另开列表接口（ADR-0025）。
CREATE TABLE feedback (
  id           TEXT PRIMARY KEY,
  content      TEXT NOT NULL,
  contact      TEXT NOT NULL DEFAULT '',
  app_version  TEXT NOT NULL DEFAULT '',
  platform     TEXT NOT NULL DEFAULT '',
  diagnostics  TEXT NOT NULL DEFAULT '',
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX feedback_created ON feedback(created_at DESC);

-- 登录账号的活跃：一行是一天，按服务端收到的请求日期记（ADR-0019）。保留期的
-- 每日清理按 day 全表扫描，表在万行以下，不为它单建索引（审查 V4）。
CREATE TABLE user_active (
  user_id  TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  day      DATE NOT NULL,                      -- ZHIXIN_TIMEZONE 下的自然日
  PRIMARY KEY (user_id, day)
);

-- 未登录设备的匿名活跃：只保存安装标识的 HMAC-SHA256 与日期，原始标识不落库；
-- 按 180 天滚动删除（ADR-0019、ADR-0139）。保留期的每日清理按 day 全表扫描，
-- 表在万行以下，不为它单建索引（审查 V4）。
CREATE TABLE install_active (
  install_hash  TEXT NOT NULL,
  day           DATE NOT NULL,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (install_hash, day)
);

-- 全设备日活（ADR-0139）：登录与未登录设备都写入，同一天一个安装哈希一行；
-- 只保存可选的版本与平台，不保存账号，也不与 user_active 关联；按 180 天滚动删除，
-- 每日清理按 day 全表扫描，不为它单建索引。
CREATE TABLE device_active (
  install_hash  TEXT NOT NULL,
  day           DATE NOT NULL,
  app_version   TEXT,
  platform      TEXT,
  PRIMARY KEY (install_hash, day)
);

-- 按天去重的功能使用位（ADR-0138）：同一个安装同一天同一功能一行，只说明
-- “今天用过”，不保存次数、顺序、内容或页面；安装标识同样只存 HMAC-SHA256。
-- 与 install_active 一起按 180 天滚动删除；每日清理按 day 全表扫描。
CREATE TABLE install_feature_active (
  install_hash  TEXT NOT NULL,
  day           DATE NOT NULL,
  feature       TEXT NOT NULL CHECK (feature IN
    ('records', 'search', 'ai_chat', 'review_plan', 'materials', 'memory', 'sync_backup', 'import_export')),
  PRIMARY KEY (install_hash, day, feature)
);

-- 按账号调整每日免费积分：没有行或者 daily_points 为空时用 ZHIXIN_LLM_DAILY_FREE_POINTS。
-- 单位是积分，额度判定时乘积分面值折成成本微元（docs/积分规则.md 第 2 条、ADR-0104）。
-- 管理后台的账号管理页读写这张表，下一次模型请求生效，不重启服务；后台不可用时
-- 仍可直接改库（ADR-0078）。
CREATE TABLE llm_quota (
  user_id          TEXT PRIMARY KEY REFERENCES app_user(id) ON DELETE CASCADE,
  daily_points     BIGINT CHECK (daily_points > 0 AND daily_points <= 1000000),
  note             TEXT NOT NULL DEFAULT '',
  updated_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 即刻收积分核销流水（ADR-0067）。id 同时是提交给即刻收的 out_request_no：结果
-- 未知时只能用原号查询或重试，换号会多扣一次，所以幂等号必须落在本地。points 按
-- 「1 积分 = 配置的成本微元」向上取整折算，只对超出免费额度的部分申请；
-- status 为 failed 的流水不再计入当天已申请量，下一次结算重新算差额。账号删除时
-- 解除关联而不删行，留作对账。终态行的 updated_at 视为确认时间，副本据此判断哪些
-- 核销还没有被余额快照反映（ADR-0073）。
--
-- claimed_at 是发送核销之前的本地认领时刻（ADR-0088）：同一笔流水可能被请求前的
-- 补查、十分钟一次的全局补查与写流水之后的入队各排一次，发送之前用
-- “status 仍是 pending 且认领已过期”的条件把同一时刻的发送收成一次。状态不因此
-- 改成 processing，因为请求可能根本没有发出去，标成 processing 之后只能按请求号
-- 查结果，查不到就一直停在那里。
--
-- attempts 与 last_attempt_at 是全局补查的尝试次数与上一次尝试时刻（ADR-0089）：
-- 补查按上一次尝试时刻轮转取数，反复失败的流水试过一次就排到后面，更晚的流水不会
-- 被最老的一批挤掉。attempts 超过上限的流水落成 abandoned，不再重试；它不记 failed，
-- 因为 failed 不计入当天已申请量，下一次结算会按差额重新申请，可能重复扣款。abandoned
-- 在本地按“已经申请”处理，保留期与 failed、succeeded 一样按更新时间清理。
--
-- waived 是免扣记录（ADR-0104）：结算之后应扣的积分超过可用积分时，可用的那部分照常
-- 核销，不够的部分写一行 waived，不发给即刻收、不占可用积分，只计入当天已申请量，
-- 之后充值也不会把它再扣一次（docs/积分规则.md 第 7 条）。
CREATE TABLE nowpay_charge (
  id              TEXT PRIMARY KEY,
  user_id         TEXT REFERENCES app_user(id) ON DELETE SET NULL,
  day             DATE NOT NULL,
  points          BIGINT NOT NULL CHECK (points > 0),
  cost_micro_yuan BIGINT NOT NULL CHECK (cost_micro_yuan > 0),
  status          TEXT NOT NULL DEFAULT 'pending'
                  CHECK (status IN ('pending', 'processing', 'succeeded', 'failed', 'abandoned', 'waived')),
  note            TEXT NOT NULL DEFAULT '',
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  claimed_at      TIMESTAMPTZ,
  attempts        INT NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  last_attempt_at TIMESTAMPTZ
);
CREATE INDEX nowpay_charge_user_day_idx ON nowpay_charge (user_id, day);
CREATE INDEX nowpay_charge_unsettled_idx
  ON nowpay_charge (user_id, created_at) WHERE status IN ('pending', 'processing');
-- 全局补查按上一次尝试时刻取还没有终结的流水，不按账号过滤，见运维手册的补查与
-- 保留期。从没尝试过的流水排在最前（NULLS FIRST），反复失败的一次就排到后面。
CREATE INDEX nowpay_charge_retry_idx
  ON nowpay_charge (last_attempt_at NULLS FIRST, created_at)
  WHERE status IN ('pending', 'processing');

-- 购买入口请求（ADR-0067、ADR-0074）。一行对应客户端的一次点击：client_request_no
-- 是客户端生成的幂等键，同一次点击的重试复用它，换一次点击换一个键。state 为
-- creating 时 purchase_url 为空，purchase.create 成功之后转 ready 并写真实有效期，
-- 失败或超时转 failed 并保留原 out_request_no 供重试；同一键重新生成入口时替换整行。
-- 账号删除时解除关联而不删行，留作对账。
CREATE TABLE nowpay_purchase (
  out_request_no    TEXT PRIMARY KEY,
  client_request_no TEXT NOT NULL DEFAULT '',
  user_id           TEXT REFERENCES app_user(id) ON DELETE SET NULL,
  sku_id            TEXT NOT NULL DEFAULT '',
  state             TEXT NOT NULL DEFAULT 'ready'
                    CHECK (state IN ('creating', 'ready', 'failed')),
  purchase_url      TEXT,
  expires_at        TIMESTAMPTZ NOT NULL,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX nowpay_purchase_user_created_idx
  ON nowpay_purchase (user_id, created_at DESC) WHERE user_id IS NOT NULL;
CREATE UNIQUE INDEX nowpay_purchase_client_request_idx
  ON nowpay_purchase (user_id, client_request_no)
  WHERE user_id IS NOT NULL AND client_request_no <> '';

-- 即刻收积分余额的本地副本（ADR-0069、ADR-0073）。额度预留按免费额度之外的这份
-- 余额放行，请求路径上因此不必调用即刻收：查询余额、购买页刷新与每次核销的结果都
-- 覆盖 remaining_points 与 synced_at。synced_at 是这份余额对应的快照时刻，不是写入
-- 时刻；晚到的旧快照不会覆盖新副本。它是缓存而不是账本，账号删除时一并删除；真正
-- 的余额在支付宝一侧，这里只用于判断能不能放行。
CREATE TABLE nowpay_balance (
  user_id          TEXT PRIMARY KEY REFERENCES app_user(id) ON DELETE CASCADE,
  remaining_points BIGINT NOT NULL CHECK (remaining_points >= 0),
  synced_at        TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 附件索引：字节在对象存储的 attachments/<user_id>/<sha256>，这张表只记“这个
-- 账号有这份内容、占多少字节”。账号总量配额按它求和；同一账号相同内容只有一行，
-- 重复上传因此不重复计入。主键的前缀 (user_id) 已能支持按账号求和，不再为回填与
-- 排查单建 created_at 索引（审查 V6）。
--
-- 附件按当前活跃 sync_row 的四类附件引用列判定是否仍被使用；创建时间早于宽限期
-- 且没有任何活跃行引用的行由定期回收删除：先删对象字节，再删索引行。未删除的行
-- 计入账号附件配额，删除索引行即释放配额（ADR-0120、ADR-0125）。
CREATE TABLE attachment (
  user_id      TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  sha256       TEXT NOT NULL,
  size         BIGINT NOT NULL CHECK (size >= 0),
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  probe_at     TIMESTAMPTZ,
  PRIMARY KEY (user_id, sha256)
);
CREATE INDEX attachment_probe_idx ON attachment (COALESCE(probe_at, created_at), user_id, sha256);

CREATE TABLE pdf_page_cache (
  sha256       TEXT NOT NULL,
  profile      TEXT NOT NULL,
  page_no      INTEGER NOT NULL CHECK (page_no BETWEEN 1 AND 5000),
  owner_id     TEXT NOT NULL,
  payload      BYTEA NOT NULL,
  expires_at   TIMESTAMPTZ NOT NULL,
  PRIMARY KEY (sha256, profile, page_no),
  FOREIGN KEY (owner_id, sha256) REFERENCES attachment(user_id, sha256) ON DELETE CASCADE
);
CREATE INDEX pdf_page_cache_expiry ON pdf_page_cache (expires_at);
CREATE INDEX pdf_page_cache_owner ON pdf_page_cache (owner_id, sha256);

-- 模型来源：一个基础地址、接口协议与一把 key，由管理后台维护（ADR-0029、
-- ADR-0035、ADR-0133）。protocol 为 dashscope 时走百炼原生文本向量接口，只用于
-- 嵌入模型；默认的 openai 走 OpenAI 兼容接口。key 只存 AES-256-GCM 密文，密钥是
-- 环境变量 ZHIXIN_SECRET_KEY，不在库里；key_hint 是末四位，列表不用解密。
CREATE TABLE llm_provider (
  id             TEXT PRIMARY KEY CHECK (id ~ '^[a-z0-9][a-z0-9_-]{0,31}$'),
  name           TEXT NOT NULL DEFAULT '',
  base_url       TEXT NOT NULL,
  protocol       TEXT NOT NULL DEFAULT 'openai' CHECK (protocol IN ('openai', 'dashscope')),
  api_key_sealed TEXT NOT NULL DEFAULT '',
  key_hint       TEXT NOT NULL DEFAULT '',
  enabled        BOOLEAN NOT NULL DEFAULT true,
  note           TEXT NOT NULL DEFAULT '',
  updated_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 对外模型：客户端请求里写的名字。dimensions 只用于嵌入模型。
CREATE TABLE llm_model (
  name        TEXT PRIMARY KEY,
  kind        TEXT NOT NULL CHECK (kind IN ('chat', 'embedding')),
  enabled     BOOLEAN NOT NULL DEFAULT true,
  dimensions  INTEGER CHECK (dimensions BETWEEN 1 AND 8192),
  note        TEXT NOT NULL DEFAULT '',
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 路由：对外模型到某个来源上的模型名。priority 小的先试，同一优先级按 weight
-- 分流；max_batch 是嵌入一次发给来源的最多条数，0 表示不拆分。删除来源前要先
-- 删掉指向它的路由，所以外键不级联。
CREATE TABLE llm_route (
  model           TEXT NOT NULL REFERENCES llm_model(name) ON DELETE CASCADE,
  provider_id     TEXT NOT NULL REFERENCES llm_provider(id),
  upstream_model  TEXT NOT NULL,
  priority        INTEGER NOT NULL DEFAULT 0 CHECK (priority BETWEEN 0 AND 100),
  weight          INTEGER NOT NULL DEFAULT 1 CHECK (weight BETWEEN 1 AND 1000),
  max_batch       INTEGER NOT NULL DEFAULT 0 CHECK (max_batch BETWEEN 0 AND 2048),
  enabled         BOOLEAN NOT NULL DEFAULT true,
  -- 能力标记：管理员按实际调用核对过才保留为 true，请求带图片或工具声明时只走
  -- 具备对应能力的候选。默认按支持处理，与加筛选之前的行为一致。
  supports_tools  BOOLEAN NOT NULL DEFAULT true,
  supports_images BOOLEAN NOT NULL DEFAULT true,
  -- 路由单价，单位微元每百万 token（1 元 = 1000000 微元，ADR-0072）。聊天路由填
  -- input_price、cached_input_price 与 output_price；嵌入路由只填 input_price。
  -- 第一步允许为空以兼容存量迁移与后台填写，第二步起切换为启动强制校验。
  cached_input_price BIGINT CHECK (cached_input_price >= 0),
  input_price        BIGINT CHECK (input_price >= 0),
  output_price       BIGINT CHECK (output_price >= 0),
  position        INTEGER NOT NULL,              -- 管理后台里的排列顺序
  PRIMARY KEY (model, provider_id, upstream_model)
);
CREATE INDEX llm_route_provider ON llm_route(provider_id);

-- 共享嵌入池：一段文本在同一个对外模型下只存一份元数据，原文与向量各存一个
-- 对象，键是 chunks/<文本哈希> 与 embeddings/<对外模型>/<哈希前两位>/<文本哈希>
-- （ADR-0030 决定第 3 条）。检索索引由客户端维护，服务端只承担“模型与文本到
-- 向量”这一层；池是派生数据，可以从业务库与嵌入服务重建，不进入数据包与整库
-- 备份，字节不进关系库（8 GiB 压在系统盘上会占掉两成，还会被每日 pg_dump
-- 复制十四天，见该 ADR 的替代方案）。
--
-- 主键是模型与文本哈希，不含账号：同一个模型与同一段文本算出的向量与谁先算
-- 无关，公共教材因此只付一次嵌入费用。dim 是向量的分量数，向量本体是对象存储
-- 里的 FP16；bytes 是这一条对应的原文与向量两个对象的字节合计，实例级上限按
-- 它求和（见 ZHIXIN_LLM_EMBEDDING_CACHE_BYTES）。写入重复时 ON CONFLICT DO
-- NOTHING，已经算过的向量保持原值；命中时同一条语句更新 last_used_at，上限按
-- 它淘汰最久未用的条目。
CREATE TABLE embedding_vector (
  model         TEXT NOT NULL,                     -- 对外模型名
  text_hash     TEXT NOT NULL CHECK (text_hash ~ '^[0-9a-f]{64}$'),
  dim           INTEGER NOT NULL CHECK (dim BETWEEN 1 AND 8192),
  bytes         BIGINT NOT NULL CHECK (bytes >= 0), -- 原文对象与向量对象的字节合计
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_used_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (model, text_hash)
);
-- 实例级上限淘汰按 last_used_at 取最久未用的条目，不按账号过滤。
CREATE INDEX embedding_vector_by_used ON embedding_vector(last_used_at);

-- 账号与池里条目的链接：哪个账号存过哪一段文本。主键按账号、模型与文本哈希，
-- 删号时随外键级联；查找按池返回、不查这张表，它只服务于删除与回收：先删链接，
-- 再删没有任何链接的元数据行与两类对象，只被一个账号用过的片段因此同时回收，
-- 被别的账号用过的那一行保留（ADR-0030 决定第 3 条）。
CREATE TABLE embedding_cache_link (
  user_id     TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  model       TEXT NOT NULL,
  text_hash   TEXT NOT NULL CHECK (text_hash ~ '^[0-9a-f]{64}$'),
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, model, text_hash)
);
-- 清除一个账号的数据之后回收只被它用过的条目，按 (model, text_hash) 查链接。
CREATE INDEX embedding_cache_link_by_vector ON embedding_cache_link(model, text_hash);

-- 嵌入池的清除代次：清空云端数据时加一，之前发出的嵌入请求即使之后才写回来，
-- 也因为代次对不上而被丢弃（ADR-0037）。比较的对象是链接：元数据可以与别的
-- 账号共用，代次只决定这次请求能不能写链接。账号删除时随外键级联。
CREATE TABLE embedding_cache_generation (
  user_id     TEXT PRIMARY KEY REFERENCES app_user(id) ON DELETE CASCADE,
  generation  BIGINT NOT NULL DEFAULT 0
);

-- 嵌入池按自然日与对外模型汇总的查找命中与写入计数（ADR-0030 实施方案第 5 节
-- 第 8 条）。它和路由用量同一个出口：后台能看出命中比例，重建慢时能分辨是没
-- 命中还是对象存储慢。只记录数字，不含账号、文本与哈希；与实例用量一样不与账号
-- 关联，删号与清空云端数据都不减少它。
CREATE TABLE embedding_cache_usage (
  day     DATE NOT NULL,                          -- ZHIXIN_TIMEZONE 下的自然日
  model   TEXT NOT NULL,                          -- 对外模型名
  hits    BIGINT NOT NULL DEFAULT 0,
  writes  BIGINT NOT NULL DEFAULT 0,
  PRIMARY KEY (day, model)
);

-- ADR-0143，来源与路由分别记录冷却和试探租约。
CREATE TABLE llm_health (
  scope_key TEXT PRIMARY KEY,
  failures INTEGER NOT NULL DEFAULT 0,
  cooling_until TIMESTAMPTZ,
  probe_until TIMESTAMPTZ,
  generation BIGINT NOT NULL DEFAULT 0,
  last_error TEXT NOT NULL DEFAULT '',
  last_error_at TIMESTAMPTZ,
  last_success_at TIMESTAMPTZ
);
