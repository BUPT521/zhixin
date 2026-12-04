-- 每个账号的同步状态与线性提交序列（internal/store/schema.sql 的 sync_state、
-- sync_commit、sync_commit_seen、sync_device 与 sync_ref）。
--
-- 推送时先锁住 sync_state 这一行再核对 base_seq，整个追加在一个事务里完成
-- （ADR-0015）。压缩删掉快照覆盖的旧提交时推进 trimmed_through，已经接收过的提交
-- 身份另外记在 sync_commit_seen 里（带当时的序号），因此删除提交不会让重放被重新
-- 接收，整批重放也能回出原序号（ADR-0043、ADR-0054）。
-- 参数一律用 sqlc.arg(名字)：同一个名字在一句里出现多次也只绑一次。

-- ---- 账号同步状态（head、保留下界与快照指针） ----

-- name: EnsureSyncState :exec
INSERT INTO sync_state (user_id, head)
VALUES (sqlc.arg(user_id), 0)
ON CONFLICT (user_id) DO NOTHING;

-- name: LockSyncState :one
SELECT head, trimmed_through, bytes_used, protocol_version, generation,
  snapshot_seq, snapshot_sha256, snapshot_digest, snapshot_created_at
FROM sync_state
WHERE user_id = sqlc.arg(user_id)
FOR UPDATE;

-- name: SyncState :one
SELECT head, trimmed_through, bytes_used, protocol_version, generation,
  snapshot_seq, snapshot_sha256, snapshot_digest, snapshot_created_at
FROM sync_state
WHERE user_id = sqlc.arg(user_id);

-- name: SyncIncomingBytes :one
SELECT coalesce(sum(pg_column_size(contents.data)), 0)::bigint
FROM unnest(sqlc.arg(changes)::jsonb[]) AS contents(data);

-- 去重只查去重表：每次追加都在同一个事务里写 sync_commit_seen，压缩删掉旧提交
-- 之后它仍然覆盖全部接收过的身份，并给出重复提交原来分配的序号（审查 V17）。
-- name: ExistingCommitSeqs :many
SELECT ids.uid::text, s.seq::bigint AS seq
FROM unnest(sqlc.arg(uids)::text[]) AS ids(uid)
JOIN sync_commit_seen s
  ON s.user_id = sqlc.arg(user_id) AND s.uid = ids.uid;

-- 插入去重记录时同时写这次分配的序号，压缩删掉提交之后重复推送仍回得到它。
-- name: InsertSyncCommitSeen :exec
INSERT INTO sync_commit_seen (user_id, uid, seq)
VALUES (sqlc.arg(user_id), sqlc.arg(uid), sqlc.arg(seq))
ON CONFLICT DO NOTHING;

-- 清空一个账号的提交序列；sync_state 由调用方在同一事务里 EnsureSyncState、
-- LockSyncState 之后用 ResetSyncState 重置为 0，与追加提交共用同一把锁。
-- name: DeleteSyncCommits :exec
DELETE FROM sync_commit
WHERE user_id = sqlc.arg(user_id);

-- name: DeleteSyncCommitSeen :exec
DELETE FROM sync_commit_seen
WHERE user_id = sqlc.arg(user_id);

-- name: DeleteSyncAssetRefs :exec
DELETE FROM sync_asset_ref
WHERE user_id = sqlc.arg(user_id);

-- state_digest 与 table_digests 都是可选摘要：客户端只在推送完成且本机没有待推送
-- 提交时带上，服务端原样保存、不解析，拉取时原样带回（改进方案 3.5、ADR-0054）。
-- kind 只表示提交做了什么，取值由契约的 CommitKind 约束（审查 S23、V18）。
-- 返回这一行占用的估算字节，供调用方在同一事务里增量累加 sync_state.bytes_used（Z13）。
-- name: InsertSyncCommit :one
INSERT INTO sync_commit (
  user_id, seq, uid, kind, device_id, schema_version,
  actor, action, created_at, changes, state_digest, table_digests
)
VALUES (
  sqlc.arg(user_id), sqlc.arg(seq), sqlc.arg(uid), sqlc.arg(kind),
  sqlc.arg(device_id), sqlc.arg(schema_version), sqlc.arg(actor),
  sqlc.arg(action), sqlc.arg(created_at), sqlc.arg(changes),
  sqlc.narg(state_digest), sqlc.narg(table_digests)
)
RETURNING (
  pg_column_size(changes)::bigint + octet_length(action)
  + octet_length(uid) + octet_length(device_id) + octet_length(kind) + 256
)::bigint;

-- name: SetSyncHeadAndBytes :exec
UPDATE sync_state
SET head = sqlc.arg(head),
    bytes_used = bytes_used + sqlc.arg(delta),
    protocol_version = sqlc.arg(protocol_version)
WHERE user_id = sqlc.arg(user_id);

-- name: CompactSyncState :exec
UPDATE sync_state
SET trimmed_through = sqlc.arg(trimmed_through),
    bytes_used = GREATEST(bytes_used - sqlc.arg(freed)::bigint, 0)
WHERE user_id = sqlc.arg(user_id);

-- 清空云端数据与删号：head、保留下界、字节计数、协议版本与快照指针一起回到初始状态，
-- 并把重置代次加一，让其余设备据此识别云端曾被重建。
-- name: ResetSyncState :exec
UPDATE sync_state
SET head = 0, trimmed_through = 0, bytes_used = 0, protocol_version = 0,
    generation = generation + 1,
    snapshot_seq = NULL, snapshot_sha256 = NULL, snapshot_digest = NULL,
    snapshot_created_at = NULL
WHERE user_id = sqlc.arg(user_id);

-- 登记用快照指针覆盖整组四个列；没有旧指针时这里就是第一次登记。
-- name: UpsertSyncSnapshot :exec
INSERT INTO sync_state (
  user_id, snapshot_seq, snapshot_sha256, snapshot_digest, snapshot_created_at
)
VALUES (
  sqlc.arg(user_id), sqlc.arg(snapshot_seq), sqlc.arg(snapshot_sha256),
  sqlc.arg(snapshot_digest), sqlc.arg(snapshot_created_at)
)
ON CONFLICT (user_id) DO UPDATE
SET snapshot_seq = EXCLUDED.snapshot_seq,
    snapshot_sha256 = EXCLUDED.snapshot_sha256,
    snapshot_digest = EXCLUDED.snapshot_digest,
    snapshot_created_at = EXCLUDED.snapshot_created_at;

-- 一页只按条数取，供仍调用 After 的测试与直接调用方使用。
-- name: CommitsAfter :many
SELECT seq, uid, kind, device_id, schema_version, actor, action,
  created_at, received_at, changes, state_digest, table_digests
FROM sync_commit
WHERE user_id = sqlc.arg(user_id) AND seq > sqlc.arg(after_seq)
ORDER BY seq
LIMIT sqlc.arg(page_limit);

-- 拉取分页在 SQL 层同时按条数与字节预算截取连续前缀（Z9）：用 pg_column_size
-- 加元数据长度累计求和，第一条（rn = 1）先保留给上层按最终 JSON 精确核对，
-- 其余行在累计超过预算（预留 4 KiB 余量避免把恰好等于预算的尾行误裁）时停止返回。
-- name: CommitsAfterBounded :many
WITH numbered AS (
  SELECT seq, uid, kind, device_id, schema_version, actor, action,
    created_at, received_at, changes, state_digest, table_digests,
    row_number() OVER (ORDER BY seq) AS rn,
    sum(
      pg_column_size(changes)::bigint
      + octet_length(action) + octet_length(uid) + octet_length(device_id)
      + octet_length(kind) + octet_length(created_at)
      + coalesce(octet_length(state_digest), 0)
      + coalesce(pg_column_size(table_digests)::bigint, 0)
      + 256
    ) OVER (ORDER BY seq)::bigint AS cum_bytes
  FROM sync_commit
  WHERE user_id = sqlc.arg(user_id) AND seq > sqlc.arg(after_seq)
  ORDER BY seq
  LIMIT sqlc.arg(page_limit)
)
SELECT seq, uid, kind, device_id, schema_version, actor, action,
  created_at, received_at, changes, state_digest, table_digests
FROM numbered
WHERE rn = 1 OR cum_bytes <= sqlc.arg(max_bytes)::bigint + 4096
ORDER BY seq;

-- name: SyncStorageBytes :one
SELECT coalesce(sum(pg_column_size(changes)::bigint + octet_length(action)
  + octet_length(uid) + octet_length(device_id) + octet_length(kind) + 256), 0)::bigint
FROM sync_commit
WHERE user_id = sqlc.arg(user_id);

-- 常规压缩的删除点：快照位置及之前、服务端收到时间早于保留期、且不越过活跃窗口内
-- 设备最小位置（floor_seq）的提交里最大的序号；没有可删的提交时返回 0，调用方据此
-- 不动保留下界（ADR-0043、ADR-0054）。floor_seq 不大于零表示窗口内没有设备，不设
-- 位置上限。
-- name: SyncCompactionPoint :one
SELECT coalesce(max(seq), 0)::bigint
FROM sync_commit
WHERE user_id = sqlc.arg(user_id)
  AND seq <= sqlc.arg(through_seq)
  AND (sqlc.arg(floor_seq)::bigint <= 0 OR seq <= sqlc.arg(floor_seq)::bigint)
  AND received_at < sqlc.arg(cutoff);

-- 预算压力下的压缩点：不按保留期与设备位置过滤，快照位置及之前的提交全部可删。
-- name: SyncCompactionLimit :one
SELECT coalesce(max(seq), 0)::bigint
FROM sync_commit
WHERE user_id = sqlc.arg(user_id)
  AND seq <= sqlc.arg(through_seq);

-- name: DeleteSyncCommitsThrough :one
WITH deleted AS (
  DELETE FROM sync_commit
  WHERE user_id = sqlc.arg(user_id)
    AND seq <= sqlc.arg(through_seq)
  RETURNING (
    pg_column_size(changes)::bigint + octet_length(action)
    + octet_length(uid) + octet_length(device_id) + octet_length(kind) + 256
  )::bigint AS row_bytes
)
SELECT COALESCE(SUM(row_bytes), 0)::bigint FROM deleted;

-- name: SyncBytesMismatches :many
SELECT st.user_id
FROM sync_state st
WHERE st.bytes_used <> COALESCE((
  SELECT sum(
    pg_column_size(c.changes)::bigint + octet_length(c.action)
    + octet_length(c.uid) + octet_length(c.device_id) + octet_length(c.kind) + 256
  )::bigint
  FROM sync_commit c
  WHERE c.user_id = st.user_id
), 0);

-- name: SetSyncBytesUsed :exec
UPDATE sync_state
SET bytes_used = sqlc.arg(bytes_used)
WHERE user_id = sqlc.arg(user_id);

-- Z14：清理已经超过保留下界（seq <= trimmed_through，即 seq < earliest_seq）且
-- 接收时间早于截止时刻的去重记录；未压缩提交的去重行始终保留。
-- name: PruneSyncCommitSeenBefore :execrows
DELETE FROM sync_commit_seen AS s
USING sync_state AS st
WHERE s.user_id = st.user_id
  AND s.seq <= st.trimmed_through
  AND s.seen_at < sqlc.arg(before);

-- ---- 旧快照与业务附件引用回收（ADR-0047、Z11） ----

-- 插入账号当前仍被引用的附件哈希（先删旧再按 unnest 批量写入）。
-- name: InsertSyncAssetRefs :exec
INSERT INTO sync_asset_ref (user_id, sha256)
SELECT sqlc.arg(user_id), h
FROM unnest(sqlc.arg(hashes)::text[]) AS h
ON CONFLICT (user_id, sha256) DO NOTHING;

-- 把不在引用集合且不是当前快照指针的已存附件标记 orphaned_at；已经标记过的保留最早时间。
-- name: MarkUnreferencedAttachmentsOrphaned :exec
UPDATE attachment a
SET orphaned_at = now()
WHERE a.user_id = sqlc.arg(user_id)
  AND a.orphaned_at IS NULL
  AND (sqlc.narg(snapshot_sha256)::text IS NULL OR a.sha256 <> sqlc.narg(snapshot_sha256)::text)
  AND NOT EXISTS (
    SELECT 1 FROM sync_asset_ref r
    WHERE r.user_id = a.user_id AND r.sha256 = a.sha256
  );

-- 清除仍在引用集合或当前快照指针上的 orphaned_at。
-- name: ClearReferencedAttachmentsOrphaned :exec
UPDATE attachment a
SET orphaned_at = NULL
WHERE a.user_id = sqlc.arg(user_id)
  AND a.orphaned_at IS NOT NULL
  AND (
    (sqlc.narg(snapshot_sha256)::text IS NOT NULL AND a.sha256 = sqlc.narg(snapshot_sha256)::text)
    OR EXISTS (
      SELECT 1 FROM sync_asset_ref r
      WHERE r.user_id = a.user_id AND r.sha256 = a.sha256
    )
  );

-- 旧指针让位时标记旧哈希那一行；这一行已经标记过时保留最早的 orphaned_at，宽限期
-- 因此从第一次让位算起。这一行不存在（字节或索引早就不在）时什么也不做。
-- name: MarkAttachmentOrphaned :exec
UPDATE attachment
SET orphaned_at = now()
WHERE user_id = sqlc.arg(user_id) AND sha256 = sqlc.arg(sha256) AND orphaned_at IS NULL;

-- 新指针重新使用一个待回收的哈希时清掉标记，避免回收一份重新投入使用的附件；
-- 顺利登记时连旧指针的标记也清掉，指针换回来之后两份附件都还在使用。
-- name: ClearAttachmentOrphaned :exec
UPDATE attachment
SET orphaned_at = NULL
WHERE user_id = sqlc.arg(user_id)
  AND (sha256 = ANY (sqlc.arg(current_sha256s)::text[]) OR sha256 = sqlc.arg(sha256));

-- 可回收的哈希：让位时间早于宽限期、不是当前快照指针且不在当前引用表；SQL 与代码双保险。
-- name: AttachmentsOrphanedBefore :many
SELECT a.sha256
FROM attachment a
WHERE a.user_id = sqlc.arg(user_id)
  AND a.orphaned_at IS NOT NULL
  AND a.orphaned_at < sqlc.arg(before)
  AND (sqlc.narg(current_sha256)::text IS NULL OR a.sha256 <> sqlc.narg(current_sha256)::text)
  AND NOT EXISTS (
    SELECT 1 FROM sync_asset_ref r
    WHERE r.user_id = a.user_id AND r.sha256 = a.sha256
  )
ORDER BY a.orphaned_at, a.sha256;

-- 定期任务按全局扫描到期未回收的附件，避免单设备不再登记快照时永不回收。
-- name: AllAttachmentsOrphanedBefore :many
SELECT a.user_id, a.sha256
FROM attachment a
LEFT JOIN sync_state st ON st.user_id = a.user_id
WHERE a.orphaned_at IS NOT NULL
  AND a.orphaned_at < sqlc.arg(before)
  AND (st.snapshot_sha256 IS NULL OR a.sha256 <> st.snapshot_sha256)
  AND NOT EXISTS (
    SELECT 1 FROM sync_asset_ref r
    WHERE r.user_id = a.user_id AND r.sha256 = a.sha256
  )
ORDER BY a.orphaned_at, a.user_id, a.sha256
LIMIT sqlc.arg(row_limit);

-- 回收前复核：这一行仍然待回收、不是当前快照指针、也没有被资产引用。回收事务
-- 先锁 sync_state 再锁这一行，登记、资产上报与附件预留因此不会与删除交错。
-- name: ReclaimableAttachment :one
SELECT a.sha256
FROM attachment a
JOIN sync_state s ON s.user_id = a.user_id
WHERE a.user_id = sqlc.arg(user_id)
  AND a.sha256 = sqlc.arg(sha256)
  AND a.orphaned_at IS NOT NULL
  AND (s.snapshot_sha256 IS NULL OR s.snapshot_sha256 <> a.sha256)
  AND NOT EXISTS (
    SELECT 1 FROM sync_asset_ref r
    WHERE r.user_id = a.user_id AND r.sha256 = a.sha256
  )
FOR UPDATE OF a;

-- 清空云端数据时清掉本账号全部附件的回收标记；附件索引与字节由附件存储另行清。
-- name: ClearAttachmentsOrphaned :exec
UPDATE attachment
SET orphaned_at = NULL
WHERE user_id = sqlc.arg(user_id);

-- ---- 设备名册（ADR-0048、ADR-0054） ----

-- 带设备标识的同步请求：快照能力整组替换，位置按 after 取较大值且不超过当前
-- head，别名保持用户设置的值，首次出现时间只在插入时写。最近出现时间只在能力或
-- 位置确实变化时前进：没有变化的一轮同步不再多写一行（ADR-0048）。
-- name: TouchSyncDevice :exec
INSERT INTO sync_device (user_id, device_id, snapshot_capable, synced_seq)
VALUES (
  sqlc.arg(user_id), sqlc.arg(device_id), sqlc.arg(snapshot_capable),
  least(sqlc.arg(synced_seq)::bigint, sqlc.arg(head)::bigint)
)
ON CONFLICT (user_id, device_id) DO UPDATE
SET snapshot_capable = EXCLUDED.snapshot_capable,
    synced_seq = least(greatest(sync_device.synced_seq, EXCLUDED.synced_seq), sqlc.arg(head)::bigint),
    last_seen = now()
WHERE sync_device.snapshot_capable IS DISTINCT FROM EXCLUDED.snapshot_capable
   OR least(greatest(sync_device.synced_seq, EXCLUDED.synced_seq), sqlc.arg(head)::bigint) > sync_device.synced_seq;

-- 没有设备标识的推送按提交里的设备标识补一行：已有行只更新最近出现时间，能力、
-- 位置与别名都不动，旧版本客户端因此也会出现在名册里。
-- name: EnsureSyncDevice :exec
INSERT INTO sync_device (user_id, device_id)
VALUES (sqlc.arg(user_id), sqlc.arg(device_id))
ON CONFLICT (user_id, device_id) DO UPDATE
SET last_seen = now();

-- name: SyncDevices :many
SELECT device_id, alias, snapshot_capable, synced_seq, first_seen, last_seen
FROM sync_device
WHERE user_id = sqlc.arg(user_id)
ORDER BY last_seen DESC, device_id
LIMIT sqlc.arg(row_limit);

-- 设备改名：只改本账号已有的行，没有这一行时调用方按 404 处理。
-- name: RenameSyncDevice :one
UPDATE sync_device
SET alias = sqlc.arg(alias)
WHERE user_id = sqlc.arg(user_id) AND device_id = sqlc.arg(device_id)
RETURNING device_id, alias, snapshot_capable, synced_seq, first_seen, last_seen;

-- 压缩门槛：最近 active_since 之后出现过的设备里，有没有任何一台没有声明 snapshot
-- 能力。名册为空或窗口内没有设备时返回 false，即可以压缩（ADR-0047）。
-- name: SyncActiveDeviceWithoutSnapshot :one
SELECT EXISTS (
    SELECT 1
    FROM sync_device
    WHERE user_id = sqlc.arg(user_id)
      AND last_seen >= sqlc.arg(active_since)
      AND NOT snapshot_capable
) AS found;

-- 常规压缩的设备位置门槛：活跃窗口内设备的最小 synced_seq；窗口内没有设备时返回
-- NULL，调用方据此不设上限（ADR-0054）。
-- name: SyncActiveMinSyncedSeq :one
SELECT min(synced_seq)::bigint AS floor_seq
FROM sync_device
WHERE user_id = sqlc.arg(user_id)
  AND last_seen >= sqlc.arg(active_since)
HAVING min(synced_seq) IS NOT NULL;

-- 清空云端数据时整表清掉。
-- name: DeleteSyncDevices :exec
DELETE FROM sync_device
WHERE user_id = sqlc.arg(user_id);

-- ---- 命名版本（ADR-0054） ----

-- name: SyncRefs :many
SELECT name, commit_uid, note, updated_at, source_updated_at, deleted_at
FROM sync_ref
WHERE user_id = sqlc.arg(user_id)
ORDER BY name;

-- 删除一个名字，返回写入之后那一行。删除是否生效按写入与删除共用的本机编辑时间
-- 判断：已存这一行的时间更晚时 WHERE 不成立、返回 0 行，调用方读回那一行（仍是
-- 有效名字）；已经是墓碑时同一时间或更晚的删除会覆盖墓碑时间，更早的删除保持原样。
-- 墓碑只留名字与删除时间：提交编号与备注一并清空，与客户端 revision_ref_tombstone
-- 只存名字与删除时间的口径一致（ADR-0054 决定第 4 条）。
-- name: DeleteSyncRef :one
INSERT INTO sync_ref (user_id, name, commit_uid, note, updated_at, source_updated_at, deleted_at)
VALUES (
  sqlc.arg(user_id), sqlc.arg(name), sqlc.arg(commit_uid), sqlc.arg(note),
  sqlc.arg(updated_at), sqlc.arg(source_updated_at), sqlc.arg(updated_at)
)
ON CONFLICT (user_id, name) DO UPDATE
SET commit_uid = EXCLUDED.commit_uid, note = EXCLUDED.note,
    deleted_at = EXCLUDED.deleted_at, updated_at = EXCLUDED.updated_at,
    source_updated_at = EXCLUDED.source_updated_at
WHERE sync_ref.source_updated_at <= EXCLUDED.source_updated_at
RETURNING name, commit_uid, note, updated_at, source_updated_at, deleted_at;

-- 写入一个命名版本并核对每账号的上限：新名字（原来没有或只在墓碑上）会新增一个
-- 未删除的名字，未删除的条数已经到上限时受影响行数为 0，调用方按 ErrRefLimit
-- 处理。调用方先锁定账号行，同一个账号的并发写入按顺序核对条数。返回写入之后
-- 那一行；没有写入时返回 0 行，调用方读回这一行判断是没复活还是到了上限。
-- 复活墓碑只看本机编辑时间：写入时间必须晚于墓碑记录的时间，比墓碑更早或相同时
-- 不复活（ADR-0054）。
-- name: PutSyncRefWithinLimit :one
INSERT INTO sync_ref (user_id, name, commit_uid, note, updated_at, source_updated_at, deleted_at)
SELECT sqlc.arg(user_id), sqlc.arg(name), sqlc.arg(commit_uid), sqlc.arg(note),
  sqlc.arg(updated_at), sqlc.arg(source_updated_at), NULL
WHERE sqlc.arg(max_alive)::bigint > (
  SELECT count(*) FROM sync_ref
  WHERE user_id = sqlc.arg(user_id) AND deleted_at IS NULL
)
OR EXISTS (
  SELECT 1 FROM sync_ref
  WHERE user_id = sqlc.arg(user_id) AND name = sqlc.arg(name) AND deleted_at IS NULL
)
ON CONFLICT (user_id, name) DO UPDATE
SET commit_uid = EXCLUDED.commit_uid,
    note = EXCLUDED.note,
    updated_at = EXCLUDED.updated_at,
    source_updated_at = EXCLUDED.source_updated_at,
    deleted_at = NULL
WHERE sync_ref.deleted_at IS NULL OR sync_ref.source_updated_at < EXCLUDED.source_updated_at
RETURNING name, commit_uid, note, updated_at, source_updated_at, deleted_at;

-- 写入没有生效时读回这一行：它存在说明名字是墓碑、这次写入没有复活它，或删除
-- 比已存的名字旧；不存在说明未删除的名字已经到上限。
-- name: SyncRef :one
SELECT name, commit_uid, note, updated_at, source_updated_at, deleted_at
FROM sync_ref
WHERE user_id = sqlc.arg(user_id) AND name = sqlc.arg(name);
-- 清空云端数据时整表清掉，墓碑一并清掉。
-- name: DeleteSyncRefs :exec
DELETE FROM sync_ref
WHERE user_id = sqlc.arg(user_id);

-- 清理超过窗口的命名版本墓碑（窗口取 ZHIXIN_SYNC_DEVICE_ACTIVE 的两倍），避免
-- 墓碑无限累积；窗口之内保留，旧设备上线后不会把已删名字写回来。
-- name: PruneSyncRefTombstonesBefore :execrows
DELETE FROM sync_ref
WHERE deleted_at IS NOT NULL
  AND deleted_at < sqlc.arg(before);
