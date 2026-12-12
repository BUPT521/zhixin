package pg

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/store/db"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

// State 返回最后一个已分配的序号、保留下界、协议版本、重置代次与当前快照指针。
//
// 没有同步状态行的账号按空日志处理：head 为 0，保留下界为 1（没有删除过提交），
// 快照为空；快照缺失不算错误，读取时按没有登记处理（ADR-0043）。
func (s *Store) State(ctx context.Context, userID string) (syncsvc.State, error) {
	return stateFromQuery(ctx, s.q, userID)
}

func stateFromQuery(ctx context.Context, q *db.Queries, userID string) (syncsvc.State, error) {
	state := syncsvc.State{EarliestSeq: 1}
	row, err := q.SyncState(ctx, userID)
	switch {
	case err == nil:
		state.Head = row.Head
		state.EarliestSeq = row.TrimmedThrough + 1
		state.ProtocolVersion = int(row.ProtocolVersion)
		state.Generation = row.Generation
		if snap, ok := snapshotFromRow(row.SnapshotSeq, row.SnapshotSha256, row.SnapshotDigest, row.SnapshotCreatedAt); ok {
			state.Snapshot = &snap
		}
	case !errors.Is(err, pgx.ErrNoRows):
		return state, err
	}
	return state, nil
}

// snapshotFromRow 把同步状态行里的四个可空列组成快照指针；四列同时为空表示没有
// 登记过快照。
func snapshotFromRow(seq pgtype.Int8, sha, digest pgtype.Text, createdAt pgtype.Timestamptz) (syncsvc.Snapshot, bool) {
	if !seq.Valid || !sha.Valid || !digest.Valid || !createdAt.Valid {
		return syncsvc.Snapshot{}, false
	}
	return syncsvc.Snapshot{
		Seq:       seq.Int64,
		SHA256:    sha.String,
		Digest:    digest.String,
		CreatedAt: createdAt.Time,
	}, true
}

// Append 在一个事务里锁住 sync_state、核对 base 后追加提交，并在同一个事务里
// 更新设备名册。
//
// 已经出现过的 uid 不再写入，响应里回它在 sync_commit_seen 记下的序号；整批都是
// 重放时直接返回当前 head，因为客户端没有收到上一次的响应（与内存实现一致）。
// 去重只查 sync_commit_seen，sync_commit 不再为 uid 单独建唯一约束（审查 V17）。
// 追加会让账号超过序列预算时，策略允许删除就先删掉快照位置及之前的全部提交再判断，
// 仍然超出才返回 ErrStorageFull（ADR-0043、ADR-0047、ADR-0054）。名册更新与提交
// 同生共死：推送被拒时设备位置不会先走一步（ADR-0048、ADR-0054）。
func (s *Store) Append(ctx context.Context, userID string, base int64, commits []syncsvc.Commit, policy syncsvc.CompactPolicy, roster syncsvc.DeviceRoster) (syncsvc.AppendResult, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return syncsvc.AppendResult{}, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	if err := q.EnsureSyncState(ctx, userID); err != nil {
		return syncsvc.AppendResult{}, err
	}
	locked, err := q.LockSyncState(ctx, userID)
	if err != nil {
		return syncsvc.AppendResult{}, err
	}
	head, trimmed := locked.Head, locked.TrimmedThrough
	replayed := syncsvc.AppendResult{Head: head}

	uids := make([]string, 0, len(commits))
	for _, c := range commits {
		uids = append(uids, c.Uid)
	}
	rows, err := q.ExistingCommitSeqs(ctx, db.ExistingCommitSeqsParams{UserID: userID, Uids: uids})
	if err != nil {
		return replayed, err
	}
	seen := make(map[string]int64, len(rows))
	for _, row := range rows {
		seen[row.IdsUid] = row.Seq
	}
	plan, err := syncsvc.PlanAppend(head, base, commits, seen)
	if err != nil {
		return replayed, err
	}
	if plan.AllDuplicates() {
		if err := applyDeviceRoster(ctx, q, userID, roster, base, head, false); err != nil {
			return replayed, err
		}
		if err := tx.Commit(ctx); err != nil {
			return replayed, err
		}
		replayed.Seqs = plan.Seqs
		return replayed, nil
	}
	fresh := plan.Fresh
	if head > 0 && locked.ProtocolVersion > 0 && len(fresh) > 0 && int(locked.ProtocolVersion) != fresh[0].SchemaVersion {
		return replayed, syncsvc.ErrSchemaRebaselineRequired
	}

	// 这次推送带的能力声明先写进名册，再在同一事务里按名册解析压缩策略：
	// 旧客户端在这一次请求里推进自己且声明不支持快照时，预算压缩不能删掉它
	// 还要拉取的提交。Ensure 的新行没有能力声明，仍放在提交写入之后补。
	if roster.Touch != nil {
		touchPosition := base
		if len(fresh) > 0 {
			touchPosition = max(touchPosition, plan.NewHead)
		}
		if err := q.TouchSyncDevice(ctx, db.TouchSyncDeviceParams{
			UserID:          userID,
			DeviceID:        roster.Touch.DeviceID,
			SnapshotCapable: roster.Touch.SnapshotCapable,
			SyncedSeq:       touchPosition,
			Head:            plan.NewHead,
		}); err != nil {
			return replayed, err
		}
	}
	// 预算压力下的压缩不看设备位置，只要开关打开且没有活跃的不支持快照的设备。
	allowDelete, _, err := resolveCompactPolicy(ctx, q, userID, policy)
	if err != nil {
		return replayed, err
	}

	incoming := make([][]byte, len(fresh))
	var metadataBytes int64
	for i, c := range fresh {
		changes, err := json.Marshal(c.Changes)
		if err != nil {
			return replayed, err
		}
		incoming[i] = changes
		metadataBytes += int64(len(c.Action) + len(c.Uid) + len(c.DeviceId) + len(c.Kind) + 256)
	}
	used := locked.BytesUsed
	added, err := q.SyncIncomingBytes(ctx, incoming)
	if err != nil {
		return replayed, err
	}
	if used+added+metadataBytes > syncsvc.MaxAccountBytes {
		if !allowDelete {
			return replayed, syncsvc.ErrStorageFull
		}
		through, freed, err := compactThroughSnapshot(ctx, q, userID, trimmed)
		if err != nil {
			return replayed, err
		}
		if through > trimmed {
			trimmed = through
			used = max(used-freed, 0)
		}
		if used+added+metadataBytes > syncsvc.MaxAccountBytes {
			return replayed, syncsvc.ErrStorageFull
		}
	}
	var deltaBytes int64
	for i, c := range fresh {
		seq := plan.FreshSeqs[i]
		rowBytes, err := q.InsertSyncCommit(ctx, db.InsertSyncCommitParams{
			UserID:        userID,
			Seq:           seq,
			Uid:           c.Uid,
			Kind:          string(c.Kind),
			DeviceID:      c.DeviceId,
			SchemaVersion: int32(c.SchemaVersion),
			Actor:         string(c.Actor),
			Action:        c.Action,
			CreatedAt:     c.CreatedAt,
			Changes:       incoming[i],
			StateDigest:   optionalText(c.StateDigest),
			TableDigests:  tableDigestsJSON(c.TableDigests),
		})
		if err != nil {
			return replayed, err
		}
		deltaBytes += rowBytes
		// 提交身份与这次分配的序号单独记一份：压缩删掉旧提交之后仍然按它去重，
		// 整批重放也能回出原序号（ADR-0043、ADR-0054）。
		if err := q.InsertSyncCommitSeen(ctx, db.InsertSyncCommitSeenParams{
			UserID: userID,
			Uid:    c.Uid,
			Seq:    seq,
		}); err != nil {
			return replayed, err
		}
	}
	protocolVersion := int32(fresh[0].SchemaVersion)
	if err := q.SetSyncHeadAndBytes(ctx, db.SetSyncHeadAndBytesParams{
		UserID:          userID,
		Head:            plan.NewHead,
		Delta:           deltaBytes,
		ProtocolVersion: protocolVersion,
	}); err != nil {
		return replayed, err
	}
	// Touch 已经在解析策略之前写过，这里只补 Ensure 的新行。
	if err := applyDeviceRoster(ctx, q, userID, syncsvc.DeviceRoster{Ensure: roster.Ensure},
		base, plan.NewHead, true); err != nil {
		return replayed, err
	}
	if err := tx.Commit(ctx); err != nil {
		return replayed, err
	}
	return syncsvc.AppendResult{Head: plan.NewHead, Seqs: plan.Seqs}, nil
}

// resolveCompactPolicy 在 Append 或 RegisterSnapshot 的事务里、锁住 sync_state
// 之后解析策略：活跃设备里有不支持快照的就不许删，允许删时位置门槛取活跃设备
// 的最小 synced_seq。名册写与这里的读在同一个账号锁下，删除决定不会与并发的
// 设备更新各看一份状态。
func resolveCompactPolicy(ctx context.Context, q *db.Queries, userID string, policy syncsvc.CompactPolicy) (allowDelete bool, floor int64, err error) {
	if !policy.Enabled {
		return false, 0, nil
	}
	now := policy.Now
	if now.IsZero() {
		now = time.Now().UTC()
	}
	since, err := pgTime(now.Add(-policy.DeviceActive))
	if err != nil {
		return false, 0, err
	}
	blocked, err := q.SyncActiveDeviceWithoutSnapshot(ctx, db.SyncActiveDeviceWithoutSnapshotParams{
		UserID:      userID,
		ActiveSince: since,
	})
	if err != nil {
		return false, 0, err
	}
	if blocked {
		return false, 0, nil
	}
	minSeq, err := q.SyncActiveMinSyncedSeq(ctx, db.SyncActiveMinSyncedSeqParams{
		UserID:      userID,
		ActiveSince: since,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return true, 0, nil
	}
	if err != nil {
		return false, 0, err
	}
	return true, minSeq, nil
}

// applyDeviceRoster 在 Append 的事务里写设备名册：请求带设备标识时把这一台的
// 位置推进到 base（有新提交时取新 head），否则按提交里出现的设备标识补行。
func applyDeviceRoster(ctx context.Context, q *db.Queries, userID string, roster syncsvc.DeviceRoster, base, head int64, fresh bool) error {
	if roster.Touch != nil {
		position := base
		if fresh {
			position = max(position, head)
		}
		return q.TouchSyncDevice(ctx, db.TouchSyncDeviceParams{
			UserID:          userID,
			DeviceID:        roster.Touch.DeviceID,
			SnapshotCapable: roster.Touch.SnapshotCapable,
			SyncedSeq:       position,
			Head:            head,
		})
	}
	for _, deviceID := range roster.Ensure {
		if err := q.EnsureSyncDevice(ctx, db.EnsureSyncDeviceParams{UserID: userID, DeviceID: deviceID}); err != nil {
			return err
		}
	}
	return nil
}

// optionalText 把可空的文本摘要写成 NULL 或者值。
func optionalText(value *string) pgtype.Text {
	if value == nil {
		return pgtype.Text{}
	}
	return pgtype.Text{String: *value, Valid: true}
}

// tableDigestsJSON 把可空的分表摘要编码成 JSONB；没有带的提交存 NULL，响应里也就
// 不会出现这个键（ADR-0054）。
func tableDigestsJSON(value *map[string]string) []byte {
	if value == nil {
		return nil
	}
	b, err := json.Marshal(*value)
	if err != nil {
		// 值来自契约里的 map[string]string，编码不会失败；真出错时按没有带来处理，
		// 不让一条摘要挡下整批提交。
		return nil
	}
	return b
}

// compactThroughSnapshot 是预算压力下的压缩：有快照就删掉快照位置及之前的全部
// 提交，不按保留期与设备位置过滤，返回删除到的序号与释放的估算字节；没有快照或
// 没有可删的提交时返回当前保留下界与 0。调用方已经锁住 sync_state（ADR-0043、Z13）。
func compactThroughSnapshot(ctx context.Context, q *db.Queries, userID string, trimmed int64) (int64, int64, error) {
	state, err := q.SyncState(ctx, userID)
	if errors.Is(err, pgx.ErrNoRows) {
		return trimmed, 0, nil
	}
	if err != nil {
		return trimmed, 0, err
	}
	if _, ok := snapshotFromRow(state.SnapshotSeq, state.SnapshotSha256, state.SnapshotDigest, state.SnapshotCreatedAt); !ok {
		return trimmed, 0, nil
	}
	through, err := q.SyncCompactionLimit(ctx, db.SyncCompactionLimitParams{
		UserID:     userID,
		ThroughSeq: state.SnapshotSeq.Int64,
	})
	if err != nil {
		return trimmed, 0, err
	}
	if through <= trimmed {
		return trimmed, 0, nil
	}
	freed, err := q.DeleteSyncCommitsThrough(ctx, db.DeleteSyncCommitsThroughParams{
		UserID:     userID,
		ThroughSeq: through,
	})
	if err != nil {
		return trimmed, 0, err
	}
	if err := q.CompactSyncState(ctx, db.CompactSyncStateParams{
		UserID:         userID,
		TrimmedThrough: through,
		Freed:          freed,
	}); err != nil {
		return trimmed, 0, err
	}
	return through, freed, nil
}

// RegisterSnapshot 在一个事务里锁住 sync_state，核对位置之后保存快照指针，把让位
// 的旧哈希标记成待回收，并在策略允许时按保留期与设备位置删掉快照覆盖的旧提交。
// 位置比已经保存的旧时返回 ErrSnapshotStale，位置超出 head 时返回 ErrInvalid
// （ADR-0043、ADR-0047、ADR-0054）。
func (s *Store) RegisterSnapshot(ctx context.Context, userID string, snap syncsvc.Snapshot, policy syncsvc.CompactPolicy) (syncsvc.State, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return syncsvc.State{}, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	if err := q.EnsureSyncState(ctx, userID); err != nil {
		return syncsvc.State{}, err
	}
	locked, err := q.LockSyncState(ctx, userID)
	if err != nil {
		return syncsvc.State{}, err
	}
	// 名册在锁住账号状态之后读：设备更新与压缩都不能夹在策略判断与删除之间。
	allowDelete, deviceFloor, err := resolveCompactPolicy(ctx, q, userID, policy)
	if err != nil {
		return syncsvc.State{}, err
	}
	out := syncsvc.State{
		Head:            locked.Head,
		EarliestSeq:     locked.TrimmedThrough + 1,
		ProtocolVersion: int(locked.ProtocolVersion),
		Generation:      locked.Generation,
	}
	current, hasSnapshot := snapshotFromRow(locked.SnapshotSeq, locked.SnapshotSha256, locked.SnapshotDigest, locked.SnapshotCreatedAt)
	if hasSnapshot {
		cur := current
		out.Snapshot = &cur
	}
	// 先判位置是否落在 1..head，再判是否比已存指针旧：两个存储按同一顺序检查，
	// seq=0 这类既越界又可能被看成“旧位置”的输入因此都回 ErrInvalid。
	if snap.Seq < 1 || snap.Seq > out.Head {
		return out, syncsvc.ErrInvalid
	}
	if hasSnapshot && snap.Seq < current.Seq {
		return out, syncsvc.ErrSnapshotStale
	}
	if snap.CreatedAt.IsZero() {
		snap.CreatedAt = time.Now().UTC()
	}
	// 新指针重新使用一个待回收的哈希时清掉它的标记；旧指针重新在使用时同样清掉，
	// 指针换回来之后两份附件都还在使用（ADR-0047 第 1 条）。
	currentPointers := make([]string, 0, 1)
	if hasSnapshot {
		currentPointers = append(currentPointers, current.SHA256)
	}
	if err := q.ClearAttachmentOrphaned(ctx, db.ClearAttachmentOrphanedParams{
		UserID:         userID,
		Sha256:         snap.SHA256,
		CurrentSha256s: currentPointers,
	}); err != nil {
		return syncsvc.State{}, err
	}
	// 旧指针让位时把旧哈希那一行标记成待回收，同一哈希重复让位保留最早的时间。
	if hasSnapshot && current.SHA256 != "" && current.SHA256 != snap.SHA256 {
		if err := q.MarkAttachmentOrphaned(ctx, db.MarkAttachmentOrphanedParams{
			UserID: userID,
			Sha256: current.SHA256,
		}); err != nil {
			return syncsvc.State{}, err
		}
	}
	if err := q.UpsertSyncSnapshot(ctx, db.UpsertSyncSnapshotParams{
		UserID:            userID,
		SnapshotSeq:       pgtype.Int8{Int64: snap.Seq, Valid: true},
		SnapshotSha256:    pgtype.Text{String: snap.SHA256, Valid: true},
		SnapshotDigest:    pgtype.Text{String: snap.Digest, Valid: true},
		SnapshotCreatedAt: pgtype.Timestamptz{Time: snap.CreatedAt, Valid: true},
	}); err != nil {
		return syncsvc.State{}, err
	}
	// 引用集合只按“当前位置”的投影整组替换：登记位置落后于 head 时，清单来自那份
	// 旧投影，另一台设备在那之后推的附件不在清单里，照单替换会把它们标成待回收，
	// 而引用它们的提交仍在序列里。与 SyncAssets 的 seq == head 口径一致，落后的
	// 清单只忽略，指针照常登记（ADR-0047、Z11）。
	if snap.AssetHashes != nil && snap.Seq == out.Head {
		if err := replaceSyncAssetRefs(ctx, q, userID, snap.AssetHashes, pgtype.Text{String: snap.SHA256, Valid: true}, locked.TrimmedThrough > 0); err != nil {
			return syncsvc.State{}, err
		}
	}
	// 常规压缩按保留期与设备位置：快照位置及之前、早于保留窗口、且不越过
	// policy.DeviceFloor 的提交删除，让落后不多的设备继续增量拉取。策略不允许删除
	// 时只写指针（ADR-0047 第 3 条、ADR-0054 第 3 条）。
	trimmed := out.EarliestSeq - 1
	if allowDelete && policy.Keep > 0 {
		now := policy.Now
		if now.IsZero() {
			now = time.Now().UTC()
		}
		cutoff := now.Add(-policy.Keep)
		through, err := q.SyncCompactionPoint(ctx, db.SyncCompactionPointParams{
			UserID:     userID,
			ThroughSeq: snap.Seq,
			FloorSeq:   deviceFloor,
			Cutoff:     pgtype.Timestamptz{Time: cutoff, Valid: true},
		})
		if err != nil {
			return syncsvc.State{}, err
		}
		if through > trimmed {
			freed, err := q.DeleteSyncCommitsThrough(ctx, db.DeleteSyncCommitsThroughParams{
				UserID:     userID,
				ThroughSeq: through,
			})
			if err != nil {
				return syncsvc.State{}, err
			}
			if err := q.CompactSyncState(ctx, db.CompactSyncStateParams{
				UserID:         userID,
				TrimmedThrough: through,
				Freed:          freed,
			}); err != nil {
				return syncsvc.State{}, err
			}
			trimmed = through
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return syncsvc.State{}, err
	}
	stored := snap
	stored.AssetHashes = nil
	return syncsvc.State{
		Head:            out.Head,
		EarliestSeq:     trimmed + 1,
		ProtocolVersion: out.ProtocolVersion,
		Generation:      out.Generation,
		Snapshot:        &stored,
	}, nil
}

// replaceSyncAssetRefs 整组替换引用集合，清除仍在集合中的附件的回收标记；reclaim
// 为真时再把不在集合里的附件标记成待回收。日志从第 1 条起保留（保留下界为 1）时
// 不能标：新设备会回放全部提交，只被更早提交引用的附件仍然要能下载（Z11）。
func replaceSyncAssetRefs(ctx context.Context, q *db.Queries, userID string, hashes []string, snapSHA pgtype.Text, reclaim bool) error {
	if err := q.DeleteSyncAssetRefs(ctx, userID); err != nil {
		return err
	}
	if len(hashes) > 0 {
		if err := q.InsertSyncAssetRefs(ctx, db.InsertSyncAssetRefsParams{
			UserID: userID,
			Hashes: hashes,
		}); err != nil {
			return err
		}
	}
	if err := q.ClearReferencedAttachmentsOrphaned(ctx, db.ClearReferencedAttachmentsOrphanedParams{
		UserID:         userID,
		SnapshotSha256: snapSHA,
	}); err != nil {
		return err
	}
	if !reclaim {
		return nil
	}
	return q.MarkUnreferencedAttachmentsOrphaned(ctx, db.MarkUnreferencedAttachmentsOrphanedParams{
		UserID:         userID,
		SnapshotSha256: snapSHA,
	})
}

// SyncAssets 在 seq 等于当前 head 时整组替换账号的附件引用集合并维护 attachment.orphaned_at：
// 保留下界大于 1（日志已经压缩）时把不在集合里的附件标成待回收，否则只替换集合与清除
// 标记（Z11）。
func (s *Store) SyncAssets(ctx context.Context, userID string, seq int64, hashes []string) (syncsvc.State, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return syncsvc.State{}, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	if err := q.EnsureSyncState(ctx, userID); err != nil {
		return syncsvc.State{}, err
	}
	locked, err := q.LockSyncState(ctx, userID)
	if err != nil {
		return syncsvc.State{}, err
	}
	out := syncsvc.State{
		Head:            locked.Head,
		EarliestSeq:     locked.TrimmedThrough + 1,
		ProtocolVersion: int(locked.ProtocolVersion),
		Generation:      locked.Generation,
	}
	var snapSHA pgtype.Text
	if snap, ok := snapshotFromRow(locked.SnapshotSeq, locked.SnapshotSha256, locked.SnapshotDigest, locked.SnapshotCreatedAt); ok {
		cur := snap
		out.Snapshot = &cur
		snapSHA = pgtype.Text{String: snap.SHA256, Valid: true}
	}
	if seq < 0 || seq > out.Head {
		return out, syncsvc.ErrInvalid
	}
	if seq != out.Head {
		return out, syncsvc.ErrHeadMoved
	}
	if err := replaceSyncAssetRefs(ctx, q, userID, hashes, snapSHA, locked.TrimmedThrough > 0); err != nil {
		return syncsvc.State{}, err
	}
	if err := tx.Commit(ctx); err != nil {
		return syncsvc.State{}, err
	}
	return out, nil
}

// Reset 在一个事务里清空账号的提交序列、去重记录、快照指针、保留下界、设备名册与
// 命名版本，清掉本账号附件的回收标记，并把 head 重置为 0。
//
// 与 Append 走同一套顺序：先 EnsureSyncState 保证状态行存在，再 LockSyncState 锁住
// 它，删完之后用 ResetSyncState 写回 0。这样并发的推送要么在锁前完成、要么在重置
// 之后从 0 重新开始，不会把旧序号接着用下去。
func (s *Store) Reset(ctx context.Context, userID string) error {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	if err := q.EnsureSyncState(ctx, userID); err != nil {
		return err
	}
	if _, err := q.LockSyncState(ctx, userID); err != nil {
		return err
	}
	if err := q.DeleteSyncCommits(ctx, userID); err != nil {
		return err
	}
	if err := q.DeleteSyncCommitSeen(ctx, userID); err != nil {
		return err
	}
	if err := q.DeleteSyncDevices(ctx, userID); err != nil {
		return err
	}
	if err := q.DeleteSyncRefs(ctx, userID); err != nil {
		return err
	}
	if err := q.DeleteSyncAssetRefs(ctx, userID); err != nil {
		return err
	}
	// 附件与附件索引由附件存储另行清；这里只清掉待回收标记。
	if err := q.ClearAttachmentsOrphaned(ctx, userID); err != nil {
		return err
	}
	if err := q.ResetSyncState(ctx, userID); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// OrphanedAttachmentsAllBefore 跨账号列出过宽限期的待回收附件，排除当前快照指针与
// 仍在 sync_asset_ref 里的哈希（Z11）。
func (s *Store) OrphanedAttachmentsAllBefore(ctx context.Context, before time.Time, limit int) ([]syncsvc.OrphanedAttachment, error) {
	at, err := pgTime(before)
	if err != nil {
		return nil, err
	}
	rows, err := s.q.AllAttachmentsOrphanedBefore(ctx, db.AllAttachmentsOrphanedBeforeParams{
		Before:   at,
		RowLimit: int32(limit),
	})
	if err != nil {
		return nil, err
	}
	out := make([]syncsvc.OrphanedAttachment, 0, len(rows))
	for _, row := range rows {
		out = append(out, syncsvc.OrphanedAttachment{UserID: row.UserID, SHA256: row.Sha256})
	}
	return out, nil
}

// PruneSeenCommitsBefore 删除已经超过保留下界（seq <= trimmed_through）且接收时间
// 早于 before 的去重记录（Z14）。
func (s *Store) PruneSeenCommitsBefore(ctx context.Context, before time.Time) (int64, error) {
	cutoff, err := pgTime(before)
	if err != nil {
		return 0, err
	}
	return s.q.PruneSyncCommitSeenBefore(ctx, cutoff)
}

// ReconcileSyncBytes 核对 sync_state.bytes_used 与实际 sync_commit 行汇总是否一致，
// 对有偏差的账号加锁重算并记录告警（Z13）。
func (s *Store) ReconcileSyncBytes(ctx context.Context) (int, error) {
	mismatches, err := s.q.SyncBytesMismatches(ctx)
	if err != nil {
		return 0, err
	}
	fixed := 0
	for _, userID := range mismatches {
		tx, err := s.pool.Begin(ctx)
		if err != nil {
			return fixed, err
		}
		q := s.q.WithTx(tx)
		locked, err := q.LockSyncState(ctx, userID)
		if err != nil {
			_ = tx.Rollback(ctx)
			if errors.Is(err, pgx.ErrNoRows) {
				continue
			}
			return fixed, err
		}
		actual, err := q.SyncStorageBytes(ctx, userID)
		if err != nil {
			_ = tx.Rollback(ctx)
			return fixed, err
		}
		if actual != locked.BytesUsed {
			if err := q.SetSyncBytesUsed(ctx, db.SetSyncBytesUsedParams{
				UserID:    userID,
				BytesUsed: actual,
			}); err != nil {
				_ = tx.Rollback(ctx)
				return fixed, err
			}
			s.logger().Warn("reconciled sync_state bytes_used mismatch",
				slog.String("user_id", userID),
				slog.Int64("recorded", locked.BytesUsed),
				slog.Int64("actual", actual),
			)
			fixed++
		}
		if err := tx.Commit(ctx); err != nil {
			return fixed, err
		}
	}
	return fixed, nil
}

// ---- 旧快照附件回收与设备名册（ADR-0047、ADR-0048、ADR-0054） ----

// OrphanedAttachmentsBefore 列出让位时间早于 before 的哈希，排除当前快照指针。
func (s *Store) OrphanedAttachmentsBefore(ctx context.Context, userID string, before time.Time) ([]string, error) {
	at, err := pgTime(before)
	if err != nil {
		return nil, err
	}
	state, err := s.q.SyncState(ctx, userID)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return nil, err
	}
	current := pgtype.Text{}
	if snap, ok := snapshotFromRow(state.SnapshotSeq, state.SnapshotSha256, state.SnapshotDigest, state.SnapshotCreatedAt); ok {
		current = pgtype.Text{String: snap.SHA256, Valid: true}
	}
	return s.q.AttachmentsOrphanedBefore(ctx, db.AttachmentsOrphanedBeforeParams{
		UserID:        userID,
		Before:        at,
		CurrentSha256: current,
	})
}

// ReclaimOrphan 回收一份旧快照附件：先删对象存储里的字节（不存在按已删除处理），
// 再删附件索引行。任一步失败都保留索引行，下一轮登记再试（ADR-0047）。
// ReclaimOrphan 在锁住账号状态之后复核这一行仍然待回收、不是当前快照指针、也没有
// 被资产引用，再删字节与索引行。调用方读到待回收列表之后，并发登记快照或上报
// 资产引用都可能让这个哈希重新投入使用，删除之前必须在同一个临界区里再看一次；
// 附件预留的索引写入会等在行锁之后，字节写入又发生在预留提交之后，因此不会出现
// 一次上传的字节被这一次回收删掉。
func (s *Store) ReclaimOrphan(ctx context.Context, userID, sha string) error {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)
	if err := q.EnsureSyncState(ctx, userID); err != nil {
		return err
	}
	if _, err := q.LockSyncState(ctx, userID); err != nil {
		return err
	}
	_, err = q.ReclaimableAttachment(ctx, db.ReclaimableAttachmentParams{UserID: userID, Sha256: sha})
	if errors.Is(err, pgx.ErrNoRows) {
		return tx.Commit(ctx) // 已经重新投入使用或标记已清，什么都不删
	}
	if err != nil {
		return err
	}
	if err := s.objects.Remove(ctx, objectstore.AttachmentKey(userID, sha)); err != nil {
		return err
	}
	if _, err := q.DeleteAttachment(ctx, db.DeleteAttachmentParams{UserID: userID, Sha256: sha}); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// TouchDevice 更新名册：最近出现时间写服务端当前时间，快照能力整组替换，位置按
// position 取较大值且不超过当前 head，别名不动。它先锁 sync_state 再写名册，与
// Append、RegisterSnapshot 的加锁顺序一致：压缩策略在事务里读名册时，设备更新
// 不会夹在两个动作之间。
func (s *Store) TouchDevice(ctx context.Context, userID, deviceID string, snapshotCapable bool, position int64) error {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)
	if err := q.EnsureSyncState(ctx, userID); err != nil {
		return err
	}
	locked, err := q.LockSyncState(ctx, userID)
	if err != nil {
		return err
	}
	if err := q.TouchSyncDevice(ctx, db.TouchSyncDeviceParams{
		UserID:          userID,
		DeviceID:        deviceID,
		SnapshotCapable: snapshotCapable,
		SyncedSeq:       position,
		Head:            locked.Head,
	}); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// Devices 按最近出现时间倒序列出名册，最多 limit 条。
func (s *Store) Devices(ctx context.Context, userID string, limit int) ([]syncsvc.Device, error) {
	rows, err := s.q.SyncDevices(ctx, db.SyncDevicesParams{UserID: userID, RowLimit: int32(limit)})
	if err != nil {
		return nil, err
	}
	out := make([]syncsvc.Device, 0, len(rows))
	for _, row := range rows {
		out = append(out, deviceFromRow(row.DeviceID, row.Alias, row.SnapshotCapable, row.SyncedSeq, row.LastSeen.Time))
	}
	return out, nil
}

// RenameDevice 改本账号已有设备的别名，未知设备返回 ErrDeviceNotFound。
func (s *Store) RenameDevice(ctx context.Context, userID, deviceID, alias string) (syncsvc.Device, error) {
	row, err := s.q.RenameSyncDevice(ctx, db.RenameSyncDeviceParams{
		UserID:   userID,
		DeviceID: deviceID,
		Alias:    alias,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return syncsvc.Device{}, syncsvc.ErrDeviceNotFound
	}
	if err != nil {
		return syncsvc.Device{}, err
	}
	return deviceFromRow(row.DeviceID, row.Alias, row.SnapshotCapable, row.SyncedSeq, row.LastSeen.Time), nil
}

// ActiveDeviceWithoutSnapshot 报告最近 since 之后出现过的设备里有没有任何一台
// 不支持快照；名册为空或窗口内没有设备时返回 false。压缩策略在事务内由
// resolveCompactPolicy 使用同一对查询，这里保留给用例核对名册变化。
func (s *Store) ActiveDeviceWithoutSnapshot(ctx context.Context, userID string, since time.Time) (bool, error) {
	at, err := pgTime(since)
	if err != nil {
		return false, err
	}
	return s.q.SyncActiveDeviceWithoutSnapshot(ctx, db.SyncActiveDeviceWithoutSnapshotParams{
		UserID:      userID,
		ActiveSince: at,
	})
}

// ActiveMinSyncedSeq 返回最近 since 之后出现过的设备的最小位置；窗口内没有设备时
// ok 为 false，压缩因此不设上限。
func (s *Store) ActiveMinSyncedSeq(ctx context.Context, userID string, since time.Time) (int64, bool, error) {
	at, err := pgTime(since)
	if err != nil {
		return 0, false, err
	}
	floor, err := s.q.SyncActiveMinSyncedSeq(ctx, db.SyncActiveMinSyncedSeqParams{
		UserID:      userID,
		ActiveSince: at,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return 0, false, nil
	}
	if err != nil {
		return 0, false, err
	}
	return floor, true, nil
}

// deviceFromRow 把库里的一行设备转成 syncsvc 的类型。
func deviceFromRow(deviceID, alias string, snapshotCapable bool, syncedSeq int64, lastSeen time.Time) syncsvc.Device {
	return syncsvc.Device{
		DeviceID:        deviceID,
		Alias:           alias,
		SnapshotCapable: snapshotCapable,
		SyncedSeq:       syncedSeq,
		LastSeen:        lastSeen,
	}
}

// ---- 命名版本（ADR-0054） ----

// Refs 按名字列出全部命名版本，包括墓碑。
func (s *Store) Refs(ctx context.Context, userID string) ([]syncsvc.Ref, error) {
	rows, err := s.q.SyncRefs(ctx, userID)
	if err != nil {
		return nil, err
	}
	out := make([]syncsvc.Ref, 0, len(rows))
	for _, row := range rows {
		out = append(out, refFromRow(row.Name, row.CommitUid, row.Note,
			row.UpdatedAt.Time, row.SourceUpdatedAt.Time, row.DeletedAt))
	}
	return out, nil
}

// PutRef 写入或删除一个命名版本，返回写入之后存储里的那一行。写入时间不晚于已存
// 删除时间时不复活，返回原来的墓碑；新增一个未删除的名字会超过上限
// （syncsvc.MaxRefsPerAccount）时返回 syncsvc.ErrRefLimit。
func (s *Store) PutRef(ctx context.Context, userID string, ref syncsvc.Ref) (syncsvc.Ref, error) {
	updated, err := pgTime(ref.UpdatedAt)
	if err != nil {
		return syncsvc.Ref{}, err
	}
	sourceTime, err := pgTime(ref.SourceTime())
	if err != nil {
		return syncsvc.Ref{}, err
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return syncsvc.Ref{}, err
	}
	defer tx.Rollback(ctx)
	q := s.q.WithTx(tx)
	if _, err := q.LockUser(ctx, userID); err != nil {
		return syncsvc.Ref{}, err
	}
	if ref.DeletedAt.IsZero() {
		row, err := q.PutSyncRefWithinLimit(ctx, db.PutSyncRefWithinLimitParams{
			UserID:          userID,
			Name:            ref.Name,
			CommitUid:       ref.CommitUID,
			Note:            ref.Note,
			UpdatedAt:       updated,
			SourceUpdatedAt: sourceTime,
			MaxAlive:        syncsvc.MaxRefsPerAccount,
		})
		if errors.Is(err, pgx.ErrNoRows) {
			// 0 行有两种原因：名字已经是墓碑且这次写入不晚于墓碑时间（不复活），或者
			// 未删除的名字已经到上限。前者这一行存在，后者不存在。
			state, err := q.SyncRef(ctx, db.SyncRefParams{UserID: userID, Name: ref.Name})
			if errors.Is(err, pgx.ErrNoRows) {
				return syncsvc.Ref{}, syncsvc.ErrRefLimit
			}
			if err != nil {
				return syncsvc.Ref{}, err
			}
			if state.DeletedAt.Valid && !ref.SourceTime().After(state.SourceUpdatedAt.Time) {
				return refFromRow(state.Name, state.CommitUid, state.Note,
					state.UpdatedAt.Time, state.SourceUpdatedAt.Time, state.DeletedAt), nil
			}
			return syncsvc.Ref{}, syncsvc.ErrRefLimit
		}
		if err != nil {
			return syncsvc.Ref{}, err
		}
		if err := tx.Commit(ctx); err != nil {
			return syncsvc.Ref{}, err
		}
		return refFromRow(row.Name, row.CommitUid, row.Note,
			row.UpdatedAt.Time, row.SourceUpdatedAt.Time, row.DeletedAt), nil
	}
	row, err := q.DeleteSyncRef(ctx, db.DeleteSyncRefParams{
		UserID:          userID,
		Name:            ref.Name,
		CommitUid:       ref.CommitUID,
		Note:            ref.Note,
		UpdatedAt:       updated,
		SourceUpdatedAt: sourceTime,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		// 没有写入：已存的名字比这次删除新（保留为有效名字），或者已存墓碑的时间
		// 比这次删除晚。两种情况都把那一行原样读回来。
		state, err := q.SyncRef(ctx, db.SyncRefParams{UserID: userID, Name: ref.Name})
		if err != nil {
			return syncsvc.Ref{}, err
		}
		return refFromRow(state.Name, state.CommitUid, state.Note,
			state.UpdatedAt.Time, state.SourceUpdatedAt.Time, state.DeletedAt), nil
	}
	if err != nil {
		return syncsvc.Ref{}, err
	}
	if err := tx.Commit(ctx); err != nil {
		return syncsvc.Ref{}, err
	}
	return refFromRow(row.Name, row.CommitUid, row.Note,
		row.UpdatedAt.Time, row.SourceUpdatedAt.Time, row.DeletedAt), nil
}

// refFromRow 把库里的一行命名版本转成 syncsvc 的类型；deleted_at 为空表示名字仍然
// 有效。source_updated_at 是本机编辑时间，写入与墓碑用同一个基准比较。
func refFromRow(name, commitUID, note string, updatedAt, sourceUpdatedAt time.Time, deletedAt pgtype.Timestamptz) syncsvc.Ref {
	ref := syncsvc.Ref{
		Name:            name,
		CommitUID:       commitUID,
		Note:            note,
		UpdatedAt:       updatedAt,
		SourceUpdatedAt: sourceUpdatedAt,
	}
	if deletedAt.Valid {
		ref.DeletedAt = deletedAt.Time
	}
	return ref
}

// After 返回 seq 大于 after 的提交，按顺序最多 limit 条。
func (s *Store) After(ctx context.Context, userID string, after int64, limit int) ([]syncsvc.Commit, error) {
	rows, err := s.q.CommitsAfter(ctx, db.CommitsAfterParams{
		UserID:    userID,
		AfterSeq:  after,
		PageLimit: int32(limit),
	})
	if err != nil {
		return nil, err
	}
	out := make([]syncsvc.Commit, 0, len(rows))
	for _, row := range rows {
		commit, err := decodeCommitRow(db.CommitsAfterBoundedRow(row), json.Unmarshal)
		if err != nil {
			return nil, err
		}
		out = append(out, commit)
	}
	return out, nil
}

// pullDecodeMargin 给未压缩 JSONB 文本长度留出余量，避免 PostgreSQL 的键间空格
// 让恰好等于 maxBytes 的尾行在解码前被提前截断；最终精确大小由 trimPullBytes 守住。
const pullDecodeMargin = 4096

// PullPage 在同一个 REPEATABLE READ 只读事务里读出同步状态与字节预算内的提交页（Z5、Z9）：
// 状态与提交看同一个快照，并发压缩或清空不会夹在两次读取之间；超出页预算的行不进
// json.Unmarshal，节省内存与解码耗时。
func (s *Store) PullPage(ctx context.Context, userID string, after int64, limit int, maxBytes int64) (syncsvc.State, []syncsvc.Commit, error) {
	tx, err := s.pool.BeginTx(ctx, pgx.TxOptions{
		IsoLevel:   pgx.RepeatableRead,
		AccessMode: pgx.ReadOnly,
	})
	if err != nil {
		return syncsvc.State{}, nil, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	state, err := stateFromQuery(ctx, q, userID)
	if err != nil {
		return syncsvc.State{}, nil, err
	}
	if after+1 < state.EarliestSeq {
		if err := tx.Commit(ctx); err != nil {
			return syncsvc.State{}, nil, err
		}
		return state, nil, nil
	}
	rows, err := q.CommitsAfterBounded(ctx, db.CommitsAfterBoundedParams{
		UserID:    userID,
		AfterSeq:  after,
		PageLimit: int32(limit),
		MaxBytes:  maxBytes,
	})
	if err != nil {
		return syncsvc.State{}, nil, err
	}
	commits, err := decodeBoundedCommits(rows, maxBytes, json.Unmarshal)
	if err != nil {
		return syncsvc.State{}, nil, err
	}
	if err := tx.Commit(ctx); err != nil {
		return syncsvc.State{}, nil, err
	}
	return state, commits, nil
}

func decodeBoundedCommits(rows []db.CommitsAfterBoundedRow, maxBytes int64, unmarshal func([]byte, any) error) ([]syncsvc.Commit, error) {
	out := make([]syncsvc.Commit, 0, len(rows))
	var cum int64
	for i, row := range rows {
		est := estimatedCommitBytes(row)
		if maxBytes > 0 && i > 0 && cum+est > maxBytes+pullDecodeMargin {
			break
		}
		commit, err := decodeCommitRow(row, unmarshal)
		if err != nil {
			return nil, err
		}
		out = append(out, commit)
		cum += est
	}
	return out, nil
}

func estimatedCommitBytes(row db.CommitsAfterBoundedRow) int64 {
	est := int64(len(row.Changes) + len(row.Action) + len(row.Uid) + len(row.DeviceID) +
		len(row.Kind) + len(row.CreatedAt) + len(row.TableDigests) + 128)
	if row.StateDigest.Valid {
		est += int64(len(row.StateDigest.String))
	}
	return est
}

func decodeCommitRow(row db.CommitsAfterBoundedRow, unmarshal func([]byte, any) error) (syncsvc.Commit, error) {
	var changes []syncsvc.Change
	if len(row.Changes) > 0 {
		if err := unmarshal(row.Changes, &changes); err != nil {
			return syncsvc.Commit{}, err
		}
	}
	seq := row.Seq
	received := row.ReceivedAt.Time
	// 可选摘要原样带回；没有的提交保持为空，客户端据此跳过比较。
	var digest *string
	if row.StateDigest.Valid {
		value := row.StateDigest.String
		digest = &value
	}
	var tableDigests *map[string]string
	if len(row.TableDigests) > 0 {
		var value map[string]string
		if err := unmarshal(row.TableDigests, &value); err != nil {
			return syncsvc.Commit{}, err
		}
		tableDigests = &value
	}
	return syncsvc.Commit{
		Seq:           &seq,
		Uid:           row.Uid,
		Kind:          api.CommitKind(row.Kind),
		DeviceId:      row.DeviceID,
		SchemaVersion: int(row.SchemaVersion),
		Actor:         api.CommitActor(row.Actor),
		Action:        row.Action,
		CreatedAt:     row.CreatedAt,
		ReceivedAt:    &received,
		Changes:       changes,
		StateDigest:   digest,
		TableDigests:  tableDigests,
	}, nil
}
