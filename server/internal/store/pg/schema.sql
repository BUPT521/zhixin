-- 知新 API 后端 · PostgreSQL 表结构（ADR-0009）
--
-- 新库一次执行本文件，服务启动时只核对现有结构。
-- 服务端不解析学习内容：同步行 payload 按客户端提交原样保存。Sync v2 一侧的表是
-- sync_account（每账号一行：head 与 generation）、sync_row（行级 LWW 结果与永久
-- 轻量墓碑）、sync_device（设备名册，登记别名、同步位置与设备上报的库结构版本）与
-- sync_rebaseline_session、sync_rebaseline_staging（两阶段分块重建的暂存会话与
-- 暂存行）；未引用附件的回收按胜出行载荷生成的 sync_row_asset 判断。

-- 实例建库标记（Z10）随建库写入，对象存储对账开始前核对这一行，
-- 避免刚建好的空库或错连的空库在有少量数据时误删共享存储桶里的对象。
CREATE TABLE server_install (
  id              INTEGER PRIMARY KEY CHECK (id = 1),
  install_id      TEXT NOT NULL,
  initialized_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

INSERT INTO server_install (id, install_id) VALUES (1, gen_random_uuid()::text);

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
-- 账号页按账号列出登录方式，鉴权时核对是否已有通过验证的登录方式。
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
  used_bytes  BIGINT NOT NULL DEFAULT 0 CHECK (used_bytes >= 0),
  generation  INTEGER NOT NULL DEFAULT 1,
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 账号同步业务行与永久轻量软删除墓碑（Sync v2）：同一主键只保留最新一行或墓碑，
-- 拉取按 (user_id, server_seq) 游标分页读取。胜出的活跃行替换整份载荷，墓碑的 payload 为 NULL。
-- 服务端将客户端的 UTC 毫秒时间戳解析为 TIMESTAMPTZ 后比较。
CREATE TABLE sync_row (
  user_id     TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  table_name  TEXT NOT NULL,
  row_id      TEXT NOT NULL,
  server_seq  BIGINT NOT NULL,
  updated_at  TIMESTAMPTZ NOT NULL,
  deleted_at  TIMESTAMPTZ,
  payload     JSONB,
  payload_bytes INTEGER GENERATED ALWAYS AS (COALESCE(octet_length(payload::text), 0)) STORED NOT NULL,
  CHECK (payload_bytes <= 2097152),
  PRIMARY KEY (user_id, table_name, row_id)
);
CREATE INDEX idx_sync_row_cursor ON sync_row (user_id, server_seq);
CREATE TABLE sync_row_asset (
  user_id TEXT NOT NULL,
  table_name TEXT NOT NULL,
  row_id TEXT NOT NULL,
  sha256 TEXT NOT NULL,
  PRIMARY KEY (user_id, table_name, row_id, sha256),
  FOREIGN KEY (user_id, table_name, row_id)
    REFERENCES sync_row(user_id, table_name, row_id) ON DELETE CASCADE
);
CREATE INDEX sync_row_asset_lookup_idx ON sync_row_asset (user_id, sha256);

-- 同步列可存 JSON 数组或 SQLite 序列化后的数组文本，只读取顶层附件列。
CREATE OR REPLACE FUNCTION sync_asset_hashes(body jsonb) RETURNS SETOF text
LANGUAGE plpgsql IMMUTABLE STRICT AS $$
DECLARE
  field record;
  items jsonb;
BEGIN
  IF jsonb_typeof(body) <> 'object' THEN RETURN; END IF;
  FOR field IN SELECT * FROM jsonb_each(body) LOOP
    IF right(field.key, 5) = '_hash' AND jsonb_typeof(field.value) = 'string' THEN
      items := jsonb_build_array(field.value);
    ELSIF right(field.key, 12) = '_hashes_json' THEN
      items := field.value;
      IF jsonb_typeof(items) = 'string' THEN
        BEGIN
          items := (items #>> '{}')::jsonb;
        EXCEPTION WHEN data_exception THEN
          CONTINUE;
        END;
      END IF;
    ELSE
      CONTINUE;
    END IF;
    IF jsonb_typeof(items) = 'array' THEN
      RETURN QUERY SELECT item #>> '{}'
        FROM jsonb_array_elements(items) AS a(item)
        WHERE jsonb_typeof(item) = 'string' AND (item #>> '{}') ~ '^[0-9a-f]{64}$';
    END IF;
  END LOOP;
END;
$$;

-- AFTER 读取胜出行的完整载荷并重建该行的附件引用。
CREATE OR REPLACE FUNCTION refresh_sync_row_assets() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    DELETE FROM sync_row_asset
      WHERE user_id = OLD.user_id AND table_name = OLD.table_name AND row_id = OLD.row_id;
  END IF;
  IF NEW.deleted_at IS NULL THEN
    INSERT INTO sync_row_asset (user_id, table_name, row_id, sha256)
      SELECT DISTINCT NEW.user_id, NEW.table_name, NEW.row_id, h
      FROM sync_asset_hashes(NEW.payload) AS hashes(h);
  END IF;
  RETURN NULL;
END;
$$;

CREATE TRIGGER sync_row_assets_after_write
AFTER INSERT OR UPDATE OF payload, deleted_at ON sync_row
FOR EACH ROW WHEN (NEW.table_name IN ('material', 'material_page', 'question', 'attempt', 'message'))
EXECUTE FUNCTION refresh_sync_row_assets();

-- 账号级设备名册（ADR-0048）：设备标识、用户设置的别名、已经应用到的服务端游标、
-- 设备上报的客户端库结构版本与首次、最近出现时间。
-- Sync v2 不再维护快照压缩门槛列。清空云端数据时整表清掉，删号按外键级联。
CREATE TABLE sync_device (
  user_id     TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  device_id   TEXT NOT NULL,
  alias       TEXT NOT NULL DEFAULT '',
  synced_seq  BIGINT NOT NULL DEFAULT 0,
  schema_version INTEGER NOT NULL CHECK (schema_version > 0),
  first_seen  TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_seen   TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, device_id)
);
-- 设备列表按最近出现时间倒序。
CREATE INDEX sync_device_by_user_seen ON sync_device(user_id, last_seen DESC);

-- 两阶段分块重建云端的暂存会话：一次重建一行，记录开始时确认的世代与头游标，提交时
-- 在账号锁内重新核对；expires_at 之后会话与暂存行由每日清理回收，未提交的重建不会
-- 改动云端基线。按 (user_id, session_id) 定位，按 (user_id, expires_at) 清理。
CREATE TABLE sync_rebaseline_session (
  user_id             TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  session_id          UUID NOT NULL,
  expected_generation BIGINT NOT NULL,
  expected_head       BIGINT NOT NULL,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at          TIMESTAMPTZ NOT NULL,
  PRIMARY KEY (user_id, session_id)
);
CREATE INDEX sync_rebaseline_session_expiry_idx ON sync_rebaseline_session (user_id, expires_at);

-- 分块上传的业务行按到达顺序暂存：position 从 1 递增，列与 sync_row 相同。提交时按
-- position 顺序写入 sync_row 并从 1 重新编号 server_seq；暂存行随会话删除级联清空。
CREATE TABLE sync_rebaseline_staging (
  user_id     TEXT NOT NULL,
  session_id  UUID NOT NULL,
  position    BIGINT NOT NULL,
  table_name  TEXT NOT NULL,
  row_id      TEXT NOT NULL,
  updated_at  TIMESTAMPTZ NOT NULL,
  deleted_at  TIMESTAMPTZ,
  payload     JSONB,
  PRIMARY KEY (user_id, session_id, position),
  FOREIGN KEY (user_id, session_id)
    REFERENCES sync_rebaseline_session(user_id, session_id) ON DELETE CASCADE
);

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

-- 账号账本保留既有列名，数值均为用户积分的整数子单位，采购成本只进 llm_attempt 和 llm_instance_usage。
-- api_key_id 为空表示应用请求，撤销密钥不删除历史账目。上游用量和尝试次数只用于统计。
CREATE TABLE llm_usage (
  user_id             TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  day                 DATE NOT NULL,                  -- ZHIXIN_TIMEZONE 下的自然日
  kind                TEXT NOT NULL DEFAULT 'chat' CHECK (kind IN ('chat', 'embedding', 'pdf')),
  api_key_id          TEXT NOT NULL DEFAULT '',
  cost_micro_yuan     BIGINT NOT NULL DEFAULT 0,      -- 已结算的积分子单位
  reserved_micro_yuan BIGINT NOT NULL DEFAULT 0,      -- 预留的积分子单位
  input_tokens        BIGINT NOT NULL DEFAULT 0,      -- 上游报告的输入量
  cached_tokens       BIGINT NOT NULL DEFAULT 0,      -- 其中命中缓存的部分
  attempts            BIGINT NOT NULL DEFAULT 0,      -- 尝试次数，含失败
  failures            BIGINT NOT NULL DEFAULT 0,      -- 其中失败、按 0 结算的次数
  PRIMARY KEY (user_id, day, kind, api_key_id)
);

-- 采购预算与账号额度相互独立，所有上游请求共用当日采购账。
CREATE TABLE llm_instance_usage (
  day                 DATE PRIMARY KEY,
  provider_micro_yuan BIGINT NOT NULL DEFAULT 0
);

-- 每个账号独立选择购买积分使用方式。默认需要逐次授权，后台不能动用购买积分。
CREATE TABLE llm_spending_policy (
  user_id            TEXT PRIMARY KEY REFERENCES app_user(id) ON DELETE CASCADE,
  mode               TEXT NOT NULL DEFAULT 'ask' CHECK (mode IN ('ask','never','auto')),
  daily_paid_limit   BIGINT NOT NULL DEFAULT 0 CHECK (daily_paid_limit >= 0),
  background_paid    BOOLEAN NOT NULL DEFAULT FALSE,
  foreground_reserve BIGINT NOT NULL DEFAULT 0 CHECK (foreground_reserve >= 0),
  key_limits         JSONB NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(key_limits) = 'object')
);

-- 请求摘要仅用于验证幂等，禁止写入原文、附件和凭据。删号后采购成本仍计入全站统计。
CREATE TABLE llm_attempt (
  attempt_id          TEXT PRIMARY KEY,
  user_id             TEXT REFERENCES app_user(id) ON DELETE SET NULL,
  api_key_id          TEXT NOT NULL DEFAULT '',
  day                 DATE NOT NULL,
  task_id             TEXT NOT NULL,
  step_id             TEXT NOT NULL,
  request_hash        TEXT NOT NULL,
  kind                TEXT NOT NULL CHECK (kind IN ('chat','embedding','pdf')),
  purpose             TEXT NOT NULL,
  model               TEXT NOT NULL,
  provider_id         TEXT NOT NULL,
  route               TEXT NOT NULL,
  priority            INTEGER NOT NULL,
  attempt_no          INTEGER NOT NULL,
  is_backup           BOOLEAN NOT NULL DEFAULT FALSE,
  route_weight        INTEGER NOT NULL DEFAULT 0 CHECK (route_weight BETWEEN 0 AND 1000),
  cache_saved_micro_yuan BIGINT NOT NULL DEFAULT 0 CHECK (cache_saved_micro_yuan >= 0),
  background          BOOLEAN NOT NULL,
  price_version       TEXT NOT NULL,
  procurement_version TEXT NOT NULL,
  reason              TEXT NOT NULL DEFAULT '',
  failure_scope       TEXT NOT NULL DEFAULT '',
  failure_reason      TEXT NOT NULL DEFAULT '',
  outcome             TEXT NOT NULL DEFAULT 'pending',
  cost_status         TEXT NOT NULL DEFAULT 'unknown',
  reserved_units      BIGINT NOT NULL CHECK (reserved_units >= 0),
  reserved_free       BIGINT NOT NULL DEFAULT 0 CHECK (reserved_free BETWEEN 0 AND reserved_units),
  billed_units        BIGINT NOT NULL DEFAULT 0 CHECK (billed_units >= 0),
  free_units          BIGINT NOT NULL DEFAULT 0 CHECK (free_units BETWEEN 0 AND billed_units),
  provider_reserved   BIGINT NOT NULL CHECK (provider_reserved >= 0),
  provider_actual     BIGINT NOT NULL DEFAULT 0 CHECK (provider_actual >= 0),
  input_tokens        BIGINT NOT NULL DEFAULT 0,
  cached_tokens       BIGINT NOT NULL DEFAULT 0,
  output_tokens       BIGINT NOT NULL DEFAULT 0,
  cached_reported     BOOLEAN NOT NULL DEFAULT FALSE,
  latency_ms          BIGINT NOT NULL DEFAULT 0,
  first_token_ms      BIGINT NOT NULL DEFAULT 0,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  settled_at          TIMESTAMPTZ
);
CREATE INDEX llm_attempt_task_idx ON llm_attempt (user_id, api_key_id, task_id, step_id);
CREATE INDEX llm_attempt_day_idx ON llm_attempt (day, user_id, created_at DESC);

-- 按请求编号记录在途预留及结算失败后待释放的额度，提交确认丢失时只允许原编号释放一次。
CREATE TABLE llm_settlement_failure (
  in_flight           BOOLEAN NOT NULL DEFAULT FALSE, -- 在途时不可补退，结算后按预留编号删除
  id                  TEXT PRIMARY KEY DEFAULT replace(gen_random_uuid()::text, '-', ''),
  user_id             TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  day                 DATE NOT NULL,                -- ZHIXIN_TIMEZONE 下的自然日
  kind                TEXT NOT NULL CHECK (kind IN ('chat', 'embedding', 'pdf')),
  api_key_id          TEXT NOT NULL DEFAULT '',
  reserved_micro_yuan BIGINT NOT NULL CHECK (reserved_micro_yuan >= 0),
  provider_actual BIGINT NOT NULL DEFAULT 0,
  cost_micro_yuan     BIGINT NOT NULL DEFAULT 0,    -- 这次没有记进已结算用量的积分子单位
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- 按账号及创建时间分别检索待补退记录。
CREATE INDEX llm_settlement_failure_user_idx ON llm_settlement_failure (user_id, created_at);
CREATE INDEX llm_settlement_failure_created_idx ON llm_settlement_failure (created_at);

-- 结算之后还没有申请核销的用量（ADR-0087）。结算把用量提交进 llm_usage，申请核销
-- 另起一步，进程在两步之间退出、或者申请那一步读失败时，这一段用量只有当天之后的
-- 结算按累计差额补；跨日之后没有结算再写这一天，用量就收不到了。结算事务里同时写
-- 下这一天该收的积分子单位，每十分钟一次的补查按它重新申请，收齐之后删除。
CREATE TABLE llm_charge_pending (
  user_id               TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  day                   DATE NOT NULL,              -- ZHIXIN_TIMEZONE 下的自然日
  chargeable_micro_yuan BIGINT NOT NULL CHECK (chargeable_micro_yuan > 0),
  created_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, day)
);
-- 补查按创建时间取最早的一批；行在收齐之后立即删除，正常时这张表接近空的。
CREATE INDEX llm_charge_pending_created_idx ON llm_charge_pending (created_at);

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
    ('library', 'search', 'ai_chat', 'todo', 'materials', 'memory', 'sync_backup', 'import_export')),
  PRIMARY KEY (install_hash, day, feature)
);

-- 按账号调整每日免费积分：没有行或者 daily_points 为空时用 ZHIXIN_LLM_DAILY_FREE_POINTS。
-- 额度按整积分配置，每 1 积分对应 10000 个整数单位（10000 基准输入 Token）。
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
-- 应用超出免费额度的部分与个人 API 用量之和逐日向上取整，每 10000 个单位合 1 积分。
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
  client_request_no TEXT NOT NULL CHECK (client_request_no <> ''),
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
  WHERE user_id IS NOT NULL;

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

-- 管理后台为账号手动增加的购买额度流水（本地赠送/调账池，独立于支付宝即刻收）。
-- 适用范围与购买积分同口径（应用门免费超额与开放门整额），结算时优先消耗本池，
-- 不足部分再向即刻收核销。request_id 在账号内唯一，防止重复提交多发额度。
-- 账号删除时级联清理。
CREATE TABLE point_grant (
  id         TEXT PRIMARY KEY,
  user_id    TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  request_id TEXT NOT NULL CHECK (request_id <> ''),
  points     BIGINT NOT NULL CHECK (points > 0 AND points <= 1000000),
  note       TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (user_id, request_id)
);
CREATE INDEX point_grant_by_user ON point_grant (user_id, created_at DESC, id DESC);

-- 每个账号每个记账日已由本地赠送额度池承担的整积分与免扣整积分。
-- points 计入累计消耗量，从 point_grant 合计中扣除；waived_points 只在未开通
-- 即刻收且可用赠送额度不足时记录超额免扣（不追扣，见 ADR-0104），不扣减
-- point_grant 余额，只计入当天已覆盖量，避免后续新增额度被旧超额抵扣。
CREATE TABLE point_grant_spend (
  user_id       TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  day           DATE NOT NULL,
  points        BIGINT NOT NULL DEFAULT 0 CHECK (points >= 0),
  waived_points BIGINT NOT NULL DEFAULT 0 CHECK (waived_points >= 0),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, day)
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
  ready        BOOLEAN NOT NULL DEFAULT false,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  probe_at     TIMESTAMPTZ,
  generation   BIGINT NOT NULL DEFAULT 1 CHECK (generation > 0),
  PRIMARY KEY (user_id, sha256)
);
CREATE INDEX attachment_probe_idx ON attachment (COALESCE(probe_at, created_at), user_id, sha256);
CREATE INDEX attachment_created_idx ON attachment (created_at, user_id, sha256);

CREATE TABLE pdf_page_cache (
  sha256       TEXT NOT NULL,
  profile      TEXT NOT NULL,
  page_no      INTEGER NOT NULL CHECK (page_no BETWEEN 1 AND 5000),
  payload      BYTEA NOT NULL,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (sha256, profile, page_no)
);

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
  limit_group    TEXT NOT NULL DEFAULT '',
  max_concurrent INTEGER NOT NULL DEFAULT 0 CHECK (max_concurrent BETWEEN 0 AND 10000),
  rpm            INTEGER NOT NULL DEFAULT 0 CHECK (rpm BETWEEN 0 AND 10000000),
  tpm            BIGINT NOT NULL DEFAULT 0 CHECK (tpm BETWEEN 0 AND '1000000000000'::bigint),
  enabled        BOOLEAN NOT NULL DEFAULT true,
  note           TEXT NOT NULL DEFAULT '',
  updated_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 对外模型：客户端请求里写的名字。dimensions 只用于嵌入模型。
CREATE TABLE llm_model (
  name        TEXT PRIMARY KEY,
  model_version TEXT NOT NULL DEFAULT '',
  kind        TEXT NOT NULL CHECK (kind IN ('chat', 'embedding')),
  enabled     BOOLEAN NOT NULL DEFAULT true,
  dimensions  INTEGER CHECK (dimensions BETWEEN 1 AND 8192),
  note        TEXT NOT NULL DEFAULT '',
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 同一个模型的每个优先级只有一份采购报价，单位为微元每百万 Token。
CREATE TABLE llm_route_group (
  model              TEXT NOT NULL REFERENCES llm_model(name) ON DELETE CASCADE,
  priority           INTEGER NOT NULL CHECK (priority BETWEEN 0 AND 100),
  cached_input_price BIGINT CHECK (cached_input_price >= 0),
  input_price        BIGINT CHECK (input_price >= 0),
  output_price       BIGINT CHECK (output_price >= 0),
  PRIMARY KEY (model, priority)
);

-- 路由：对外模型到某个来源上的模型名。priority 小的先试，同一优先级按 weight
-- 分流；max_batch 是嵌入一次发给来源的最多条数，0 表示不拆分。删除来源前要先
-- 删掉指向它的路由，所以外键不级联。
CREATE TABLE llm_route (
  model           TEXT NOT NULL,
  provider_id     TEXT NOT NULL REFERENCES llm_provider(id),
  upstream_model  TEXT NOT NULL,
  priority        INTEGER NOT NULL DEFAULT 0 CHECK (priority BETWEEN 0 AND 100),
  weight          INTEGER NOT NULL DEFAULT 1 CHECK (weight BETWEEN 1 AND 1000),
  max_batch       INTEGER NOT NULL DEFAULT 0 CHECK (max_batch BETWEEN 0 AND 2048),
  enabled         BOOLEAN NOT NULL DEFAULT true,
  -- 管理员核对实际调用后才启用对应能力。
  supports_tools  BOOLEAN NOT NULL DEFAULT false,
  supports_images BOOLEAN NOT NULL DEFAULT false,
  limit_group     TEXT NOT NULL DEFAULT '',
  max_concurrent  INTEGER NOT NULL DEFAULT 0 CHECK (max_concurrent BETWEEN 0 AND 10000),
  rpm             INTEGER NOT NULL DEFAULT 0 CHECK (rpm BETWEEN 0 AND 10000000),
  tpm             BIGINT NOT NULL DEFAULT 0 CHECK (tpm BETWEEN 0 AND '1000000000000'::bigint),
  context_window  INTEGER NOT NULL DEFAULT 0 CHECK (context_window BETWEEN 0 AND 100000000),
  position        INTEGER NOT NULL,              -- 管理后台里的排列顺序
  FOREIGN KEY (model, priority) REFERENCES llm_route_group(model, priority) ON DELETE CASCADE,
  PRIMARY KEY (model, provider_id, upstream_model)
);
CREATE INDEX llm_route_provider ON llm_route(provider_id);

-- ADR-0143，来源与路由分别记录冷却和试探租约。
CREATE TABLE llm_health (
  scope_key TEXT PRIMARY KEY,
  failures INTEGER NOT NULL DEFAULT 0,
  cooling_until TIMESTAMPTZ,
  probe_until TIMESTAMPTZ,
  recovered_at TIMESTAMPTZ,
  capacity TEXT NOT NULL DEFAULT '',
  generation BIGINT NOT NULL DEFAULT 0,
  last_error TEXT NOT NULL DEFAULT '',
  last_error_at TIMESTAMPTZ,
  last_success_at TIMESTAMPTZ
);

CREATE TABLE transfer_day (
  day DATE NOT NULL,
  direction TEXT NOT NULL CHECK (direction IN ('upload', 'download')),
  used_bytes BIGINT NOT NULL CHECK (used_bytes >= 0),
  PRIMARY KEY (day, direction)
);

CREATE TABLE account_transfer_day (
  day DATE NOT NULL,
  direction TEXT NOT NULL CHECK (direction IN ('upload', 'download')),
  user_id TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  used_bytes BIGINT NOT NULL CHECK (used_bytes >= 0),
  PRIMARY KEY (day, direction, user_id)
);

-- 用户价目按版本只追加，采购报价在路由组。1 积分 = 10,000 基准输入 Token（0.005 元/分）。
CREATE TABLE llm_tariff (
  version TEXT PRIMARY KEY,
  input_points BIGINT NOT NULL CHECK (input_points BETWEEN 1 AND 1000000),
  cached_input_points BIGINT NOT NULL DEFAULT 0 CHECK (cached_input_points BETWEEN 0 AND 1000000),
  output_points BIGINT NOT NULL CHECK (output_points BETWEEN 1 AND 1000000),
  peak_multiplier INTEGER NOT NULL DEFAULT 2 CHECK (peak_multiplier BETWEEN 1 AND 10),
  embedding_points BIGINT NOT NULL CHECK (embedding_points BETWEEN 1 AND 1000000),
  pdf_page_units BIGINT NOT NULL CHECK (pdf_page_units BETWEEN 1 AND 10000000),
  activated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
INSERT INTO llm_tariff(version,input_points,cached_input_points,output_points,peak_multiplier,embedding_points,pdf_page_units)
VALUES ('v1',100,2,400,2,25,50000);

CREATE TABLE llm_task (
  user_id TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  api_key_id TEXT NOT NULL,
  task_id TEXT NOT NULL,
  purpose TEXT NOT NULL,
  model TEXT NOT NULL,
  day DATE NOT NULL,
  is_peak BOOLEAN NOT NULL DEFAULT FALSE,
  price_version TEXT NOT NULL REFERENCES llm_tariff(version),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY(user_id,api_key_id,task_id)
);
