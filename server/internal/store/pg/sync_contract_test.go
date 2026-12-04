package pg

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/store/db"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

// TestPostgresAppendReturnsSeqs 守住逐条序号与重复提交的原序号：新提交按顺序拿到
// head 之后的序号，重复提交回 sync_commit_seen 里记下的序号，整批重放不写入
// （ADR-0054）。
func TestPostgresAppendReturnsSeqs(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "seqs@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	mk := func(id string) syncsvc.Commit {
		after := json.RawMessage(`{}`)
		return syncsvc.Commit{
			Uid: id, Kind: "write", DeviceId: "d1", SchemaVersion: 27,
			Actor: "user", Action: "写入", CreatedAt: "2026-11-15 10:00:00",
			Changes: []syncsvc.Change{{Table: "memory", RowKey: "1", Op: "insert", After: &after}},
		}
	}
	first, err := st.Append(ctx, "u1", 0, []syncsvc.Commit{mk("a"), mk("b"), mk("c")}, syncsvc.CompactPolicy{}, syncsvc.DeviceRoster{})
	if err != nil || first.Head != 3 || len(first.Seqs) != 3 ||
		first.Seqs[0] != 1 || first.Seqs[1] != 2 || first.Seqs[2] != 3 {
		t.Fatalf("新提交的逐条序号: %+v %v", first, err)
	}
	// 第二批里混一条重复的提交。
	second, err := st.Append(ctx, "u1", 3, []syncsvc.Commit{mk("b"), mk("d")}, syncsvc.CompactPolicy{}, syncsvc.DeviceRoster{})
	if err != nil || second.Head != 4 || len(second.Seqs) != 2 || second.Seqs[0] != 2 || second.Seqs[1] != 4 {
		t.Fatalf("重复提交应回原序号: %+v %v", second, err)
	}
	// 整批重放：head 不变，逐条序号都是原来的。
	replay, err := st.Append(ctx, "u1", 3, []syncsvc.Commit{mk("a"), mk("b"), mk("c")}, syncsvc.CompactPolicy{}, syncsvc.DeviceRoster{})
	if err != nil || replay.Head != 4 || len(replay.Seqs) != 3 || replay.Seqs[0] != 1 || replay.Seqs[2] != 3 {
		t.Fatalf("整批重放: %+v %v", replay, err)
	}
	commits, err := st.After(ctx, "u1", 0, 10)
	if err != nil || len(commits) != 4 {
		t.Fatalf("重放不应追加提交: %d %v", len(commits), err)
	}
	// 压缩删掉旧提交之后仍然回得出原序号。
	if _, err := st.RegisterSnapshot(ctx, "u1", syncsvc.Snapshot{
		Seq: 4, SHA256: strings.Repeat("a", 64), Digest: strings.Repeat("b", 64),
	}, syncsvc.CompactPolicy{Keep: time.Nanosecond, Enabled: true}); err != nil {
		t.Fatalf("登记快照: %v", err)
	}
	afterCompact, err := st.Append(ctx, "u1", 4, []syncsvc.Commit{mk("a")}, syncsvc.CompactPolicy{}, syncsvc.DeviceRoster{})
	if err != nil || afterCompact.Head != 4 || afterCompact.Seqs[0] != 1 {
		t.Fatalf("压缩之后重放应回原序号: %+v %v", afterCompact, err)
	}
}

// TestPostgresTableDigestsRoundTrip 守住分表摘要的落库与读回：带摘要的提交原样
// 保存并原样返回，没有带的提交读回时保持为空（ADR-0054）。
func TestPostgresTableDigestsRoundTrip(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "tables@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	after := json.RawMessage(`{}`)
	tables := map[string]string{
		"plan_item": strings.Repeat("1", 64),
		"memory":    strings.Repeat("2", 64),
	}
	commits := []syncsvc.Commit{
		{
			Uid: "a", Kind: "write", DeviceId: "d1", SchemaVersion: 27, Actor: "user", Action: "写入",
			CreatedAt: "2026-11-15 10:00:00",
			Changes:   []syncsvc.Change{{Table: "memory", RowKey: "1", Op: "insert", After: &after}},
		},
		{
			Uid: "b", Kind: "maintenance", DeviceId: "d1", SchemaVersion: 27, Actor: "user", Action: "写入",
			CreatedAt:    "2026-11-15 10:00:00",
			Changes:      []syncsvc.Change{{Table: "memory", RowKey: "2", Op: "insert", After: &after}},
			TableDigests: &tables,
		},
	}
	if _, err := st.Append(ctx, "u1", 0, commits, syncsvc.CompactPolicy{}, syncsvc.DeviceRoster{}); err != nil {
		t.Fatalf("append: %v", err)
	}
	pulled, err := st.After(ctx, "u1", 0, 10)
	if err != nil || len(pulled) != 2 {
		t.Fatalf("pull: %d %v", len(pulled), err)
	}
	// 提交类型照原样落库与读回（审查 V18）。
	if pulled[0].Kind != "write" || pulled[1].Kind != "maintenance" {
		t.Fatalf("拉取返回的 kind 不对: %q %q", pulled[0].Kind, pulled[1].Kind)
	}
	if pulled[0].TableDigests != nil {
		t.Fatalf("没有分表摘要的提交读回时应为空: %+v", *pulled[0].TableDigests)
	}
	got := pulled[1].TableDigests
	if got == nil || (*got)["plan_item"] != tables["plan_item"] || (*got)["memory"] != tables["memory"] || len(*got) != 2 {
		t.Fatalf("分表摘要应原样读回: %+v", got)
	}
}

// TestPostgresDevicePosition 守住设备位置的落库：拉取按 position 取较大值、不超过
// head，推送之后有新提交时推进到 head、整批重放只按 base 推进（ADR-0054）。
func TestPostgresDevicePosition(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "pos@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	after := json.RawMessage(`{}`)
	mk := func(id string) syncsvc.Commit {
		return syncsvc.Commit{
			Uid: id, Kind: "write", DeviceId: "d1", SchemaVersion: 27, Actor: "user", Action: "写入",
			CreatedAt: "2026-11-15 10:00:00",
			Changes:   []syncsvc.Change{{Table: "memory", RowKey: "1", Op: "insert", After: &after}},
		}
	}
	if _, err := st.Append(ctx, "u1", 0, []syncsvc.Commit{mk("a"), mk("b"), mk("c")}, syncsvc.CompactPolicy{}, syncsvc.DeviceRoster{}); err != nil {
		t.Fatalf("append: %v", err)
	}
	// head 是 3，位置写 10 也要减到 3。
	if err := st.TouchDevice(ctx, "u1", "d1", true, 10); err != nil {
		t.Fatalf("记录设备: %v", err)
	}
	devices, err := st.Devices(ctx, "u1", 50)
	if err != nil || len(devices) != 1 || devices[0].SyncedSeq != 3 || !devices[0].SnapshotCapable {
		t.Fatalf("位置不应超过 head: %+v %v", devices, err)
	}
	// 拉取按 position 取较大值：写 1 不会让位置倒退。
	if err := st.TouchDevice(ctx, "u1", "d1", true, 1); err != nil {
		t.Fatalf("记录设备: %v", err)
	}
	if devices, err = st.Devices(ctx, "u1", 50); err != nil || devices[0].SyncedSeq != 3 {
		t.Fatalf("位置不应倒退: %+v %v", devices, err)
	}
	// 整批重放：只按 base 取较大值，不跳到 head。
	claim := &syncsvc.DeviceClaim{DeviceID: "d1", SnapshotCapable: true}
	if _, err := st.Append(ctx, "u1", 1, []syncsvc.Commit{mk("a"), mk("b"), mk("c")},
		syncsvc.CompactPolicy{}, syncsvc.DeviceRoster{Touch: claim}); err != nil {
		t.Fatalf("重放: %v", err)
	}
	if devices, err = st.Devices(ctx, "u1", 50); err != nil || devices[0].SyncedSeq != 3 {
		t.Fatalf("整批重放不应改变位置: %+v %v", devices, err)
	}
	// 有新提交时随 Append 一起推进到当前 head。
	if _, err := st.Append(ctx, "u1", 3, []syncsvc.Commit{mk("d")},
		syncsvc.CompactPolicy{}, syncsvc.DeviceRoster{Touch: claim}); err != nil {
		t.Fatalf("append: %v", err)
	}
	if devices, err = st.Devices(ctx, "u1", 50); err != nil || devices[0].SyncedSeq != 4 {
		t.Fatalf("有新提交时应推进到 head: %+v %v", devices, err)
	}
	// 常规压缩的位置门槛取活跃设备的最小位置。
	floor, ok, err := st.ActiveMinSyncedSeq(ctx, "u1", time.Now().UTC().Add(-time.Hour))
	if err != nil || !ok || floor != 4 {
		t.Fatalf("活跃设备的最小位置: %d %v %v", floor, ok, err)
	}
	if _, ok, err = st.ActiveMinSyncedSeq(ctx, "u1", time.Now().UTC().Add(time.Hour)); err != nil || ok {
		t.Fatalf("窗口内没有设备时不应有上限: %v %v", ok, err)
	}
}

// TestPostgresRefs 守住命名版本的落库：写入、覆盖、墓碑、比删除时间更早的写入不
// 复活、上限与清空云端数据时整表清掉（ADR-0054）。
func TestPostgresRefs(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "refs@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	now := time.Now().UTC().Truncate(time.Microsecond)
	ref, err := st.PutRef(ctx, "u1", syncsvc.Ref{Name: "第三章", CommitUID: "uid-1", Note: "备注", UpdatedAt: now})
	if err != nil || ref.CommitUID != "uid-1" || !ref.DeletedAt.IsZero() {
		t.Fatalf("写入: %+v %v", ref, err)
	}
	// 后写覆盖先写。
	ref, err = st.PutRef(ctx, "u1", syncsvc.Ref{Name: "第三章", CommitUID: "uid-2", UpdatedAt: now.Add(time.Minute)})
	if err != nil || ref.CommitUID != "uid-2" {
		t.Fatalf("覆盖: %+v %v", ref, err)
	}
	refs, err := st.Refs(ctx, "u1")
	if err != nil || len(refs) != 1 || refs[0].CommitUID != "uid-2" || refs[0].Note != "" {
		t.Fatalf("覆盖之后: %+v %v", refs, err)
	}
	// 删除留墓碑，返回写进去的那一行。
	ref, err = st.PutRef(ctx, "u1", syncsvc.Ref{Name: "第三章", UpdatedAt: now.Add(2 * time.Minute), DeletedAt: now.Add(2 * time.Minute)})
	if err != nil || ref.DeletedAt.IsZero() {
		t.Fatalf("删除: %+v %v", ref, err)
	}
	refs, err = st.Refs(ctx, "u1")
	if err != nil || len(refs) != 1 || refs[0].DeletedAt.IsZero() || refs[0].CommitUID != "" || refs[0].Note != "" {
		t.Fatalf("墓碑只留名字与删除时间: %+v %v", refs, err)
	}
	deletedAt := refs[0].DeletedAt
	// 比删除时间更早的写入不复活，返回原来的墓碑。
	ref, err = st.PutRef(ctx, "u1", syncsvc.Ref{Name: "第三章", CommitUID: "uid-late", UpdatedAt: deletedAt.Add(-time.Minute)})
	if err != nil || ref.DeletedAt.IsZero() || ref.CommitUID != "" {
		t.Fatalf("迟到的写入不应复活: %+v %v", ref, err)
	}
	if refs, err = st.Refs(ctx, "u1"); err != nil || refs[0].DeletedAt.IsZero() {
		t.Fatalf("迟到的写入不应改变墓碑: %+v %v", refs, err)
	}
	ref, err = st.PutRef(ctx, "u1", syncsvc.Ref{
		Name: "第三章", CommitUID: "uid-late-offline", UpdatedAt: deletedAt.Add(time.Minute),
		SourceUpdatedAt: deletedAt.Add(-time.Minute),
	})
	if err != nil || ref.DeletedAt.IsZero() {
		t.Fatalf("晚到的离线旧编辑不应复活: %+v %v", ref, err)
	}
	// 删除之后的写入复活，墓碑清空。
	ref, err = st.PutRef(ctx, "u1", syncsvc.Ref{Name: "第三章", CommitUID: "uid-revived", UpdatedAt: deletedAt.Add(time.Minute)})
	if err != nil || !ref.DeletedAt.IsZero() || ref.CommitUID != "uid-revived" {
		t.Fatalf("删除之后的写入应复活: %+v %v", ref, err)
	}
	refs, err = st.Refs(ctx, "u1")
	if err != nil || len(refs) != 1 || !refs[0].DeletedAt.IsZero() || refs[0].CommitUID != "uid-revived" {
		t.Fatalf("复活之后: %+v %v", refs, err)
	}
	// 上限：填满 200 个未删除的名字之后再写新的名字会被拒绝。
	for i := 0; ; i++ {
		_, err = st.PutRef(ctx, "u1", syncsvc.Ref{
			Name: "版本-" + intText(i), CommitUID: "uid-fill",
			UpdatedAt: now.Add(time.Duration(i+10) * time.Millisecond),
		})
		if errors.Is(err, syncsvc.ErrRefLimit) {
			break
		}
		if err != nil {
			t.Fatalf("填充第 %d 个名字: %v", i, err)
		}
		if i > 300 {
			t.Fatal("没有在 300 次之内碰到上限")
		}
	}
	ref, err = st.PutRef(ctx, "u1", syncsvc.Ref{
		Name: "第三章", CommitUID: "uid-existing", UpdatedAt: deletedAt.Add(2 * time.Minute),
	})
	if err != nil || ref.CommitUID != "uid-existing" {
		t.Fatalf("达到上限仍可更新已有名字: %+v %v", ref, err)
	}
	// 清空云端数据把整表清掉，墓碑一并清掉。
	if err := st.Reset(ctx, "u1"); err != nil {
		t.Fatalf("reset: %v", err)
	}
	if refs, err = st.Refs(ctx, "u1"); err != nil || len(refs) != 0 {
		t.Fatalf("清空之后命名版本应为空: %+v %v", refs, err)
	}
}

// TestPostgresRefDeleteUsesSourceTime 守住删除与写入共用的本机编辑时间：旧设备晚到
// 的删除比已存名字更早时不能删掉较新的名字；晚于它时删除生效。
func TestPostgresRefDeleteUsesSourceTime(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "refs-source@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	now := time.Now().UTC().Truncate(time.Microsecond)
	writeSource := now.Add(-time.Hour)
	if _, err := st.PutRef(ctx, "u1", syncsvc.Ref{
		Name: "第四章", CommitUID: "uid-1", UpdatedAt: now, SourceUpdatedAt: writeSource,
	}); err != nil {
		t.Fatalf("write: %v", err)
	}
	oldDelete := writeSource.Add(-time.Hour)
	kept, err := st.PutRef(ctx, "u1", syncsvc.Ref{
		Name: "第四章", UpdatedAt: now.Add(time.Minute), SourceUpdatedAt: oldDelete, DeletedAt: now.Add(time.Minute),
	})
	if err != nil || !kept.DeletedAt.IsZero() {
		t.Fatalf("旧删除不应删掉较新的名字: %+v %v", kept, err)
	}
	newerDelete := writeSource.Add(time.Hour)
	gone, err := st.PutRef(ctx, "u1", syncsvc.Ref{
		Name: "第四章", UpdatedAt: now.Add(2 * time.Minute), SourceUpdatedAt: newerDelete, DeletedAt: now.Add(2 * time.Minute),
	})
	if err != nil || gone.DeletedAt.IsZero() {
		t.Fatalf("晚于写入的删除应留下墓碑: %+v %v", gone, err)
	}
}

// intText 把整数写成十进制文本。
func intText(value int) string {
	if value == 0 {
		return "0"
	}
	var digits []byte
	for value > 0 {
		digits = append([]byte{byte('0' + value%10)}, digits...)
		value /= 10
	}
	return string(digits)
}

// TestPostgresResetClearsDevicePositions 守住清空云端数据的范围：设备名册（含位置）
// 与附件的回收标记一并清掉，附件的索引行仍由附件存储另行清（ADR-0047、ADR-0054）。
func TestPostgresResetClearsDevicePositions(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "resetpos@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	bs := NewBlobStore(st)
	sha := strings.Repeat("a", 64)
	body := []byte("snapshot bytes")
	if err := bs.Save(ctx, "u1", sha, int64(len(body)), strings.NewReader(string(body))); err != nil {
		t.Fatalf("写入附件字节: %v", err)
	}
	if _, err := bs.Reserve(ctx, "u1", sha, int64(len(body)), 0); err != nil {
		t.Fatalf("写入附件索引: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `UPDATE attachment SET orphaned_at = now() WHERE user_id = $1`, "u1"); err != nil {
		t.Fatalf("写回收标记: %v", err)
	}
	if err := st.TouchDevice(ctx, "u1", "d1", true, 5); err != nil {
		t.Fatalf("记录设备: %v", err)
	}
	if err := st.Reset(ctx, "u1"); err != nil {
		t.Fatalf("reset: %v", err)
	}
	if devices, err := st.Devices(ctx, "u1", 50); err != nil || len(devices) != 0 {
		t.Fatalf("清空之后名册应为空: %+v %v", devices, err)
	}
	orphans, err := st.OrphanedAttachmentsBefore(ctx, "u1", time.Now().UTC().Add(24*time.Hour))
	if err != nil || len(orphans) != 0 {
		t.Fatalf("清空之后不应再有回收标记: %v %v", orphans, err)
	}
	// 附件索引行的清理由附件存储负责，Reset 不动它。
	var rows int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM attachment WHERE user_id = $1`, "u1").Scan(&rows); err != nil {
		t.Fatalf("清点附件索引行: %v", err)
	}
	if rows != 1 {
		t.Fatalf("Reset 不应删除附件索引行，剩 %d 行", rows)
	}
}

// TestPostgresPruneTombstonesBefore 守住 Z14 第四项：超过清理截止时间的命名版本墓碑
// 被删除，截止时间之后的墓碑与未删除命名版本保留。
func TestPostgresPruneTombstonesBefore(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "tombprune@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	now := time.Now().UTC().Truncate(time.Microsecond)
	if _, err := st.PutRef(ctx, "u1", syncsvc.Ref{Name: "alive", CommitUID: "c1", UpdatedAt: now.Add(-100 * time.Hour)}); err != nil {
		t.Fatalf("seed alive: %v", err)
	}
	if _, err := st.PutRef(ctx, "u1", syncsvc.Ref{Name: "old-tomb", UpdatedAt: now.Add(-72 * time.Hour), DeletedAt: now.Add(-72 * time.Hour)}); err != nil {
		t.Fatalf("seed old tomb: %v", err)
	}
	if _, err := st.PutRef(ctx, "u1", syncsvc.Ref{Name: "recent-tomb", UpdatedAt: now.Add(-12 * time.Hour), DeletedAt: now.Add(-12 * time.Hour)}); err != nil {
		t.Fatalf("seed recent tomb: %v", err)
	}

	removed, err := st.PruneTombstonesBefore(ctx, now.Add(-48*time.Hour))
	if err != nil {
		t.Fatalf("prune tombstones: %v", err)
	}
	if removed != 1 {
		t.Fatalf("应删掉 1 条过期墓碑，得到 %d", removed)
	}
	refs, err := st.Refs(ctx, "u1")
	if err != nil || len(refs) != 2 {
		t.Fatalf("应保留未删除项与窗口内墓碑: %+v %v", refs, err)
	}
}

// TestDecodeBoundedCommitsSkipsOutOfBudgetRows 守住 Z9：当页预算只够前两条大提交时，
// 超出预算的后续行不会进入 json.Unmarshal（用计数包装 json.Unmarshal 验证）。
func TestDecodeBoundedCommitsSkipsOutOfBudgetRows(t *testing.T) {
	payload := []byte(fmt.Sprintf(`[{"table":"memory","row_key":"1","op":"insert","after":{"content":%q}}]`, strings.Repeat("x", 1200*1024)))
	mkRow := func(seq int64) db.CommitsAfterBoundedRow {
		return db.CommitsAfterBoundedRow{
			Seq:           seq,
			Uid:           fmt.Sprintf("uid-%d", seq),
			Kind:          "write",
			DeviceID:      "d1",
			SchemaVersion: 34,
			Actor:         "user",
			Action:        "write",
			CreatedAt:     "2026-12-01 12:00:00",
			Changes:       payload,
		}
	}
	rows := []db.CommitsAfterBoundedRow{mkRow(1), mkRow(2), mkRow(3), mkRow(4)}

	calls := 0
	countingUnmarshal := func(data []byte, v any) error {
		calls++
		return json.Unmarshal(data, v)
	}
	// 预算设为 3 MiB：每条 1.2 MiB，前 2 条合计约 2.4 MiB <= 3 MiB，第 3 条起超预算不解码。
	commits, err := decodeBoundedCommits(rows, 3<<20, countingUnmarshal)
	if err != nil {
		t.Fatalf("decodeBoundedCommits: %v", err)
	}
	if len(commits) != 2 {
		t.Fatalf("应只返回预算内的 2 条，得到 %d", len(commits))
	}
	if calls != 2 {
		t.Fatalf("json.Unmarshal 只应调用 2 次（不解码超预算行），实际调用 %d 次", calls)
	}
}

// TestPostgresPullPageSnapshotIsolation 守住 Z5 服务端：PullPage 在 REPEATABLE READ
// 事务内同时读取状态与提交，与并发压缩（把保留下界推到 51）或 Reset 交叉执行时，
// 绝不会返回“旧的 earliest_seq=1 搭配 seq=51 提交”的跳号结果。
func TestPostgresPullPageSnapshotIsolation(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "pulliso@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	after := json.RawMessage(`{}`)
	commits := make([]syncsvc.Commit, 0, 60)
	for i := 1; i <= 60; i++ {
		commits = append(commits, syncsvc.Commit{
			Uid: fmt.Sprintf("u-%d", i), Kind: "write", DeviceId: "d1", SchemaVersion: 34,
			Actor: "user", Action: "写入", CreatedAt: "2026-12-01 10:00:00",
			Changes: []syncsvc.Change{{Table: "memory", RowKey: fmt.Sprintf("%d", i), Op: "insert", After: &after}},
		})
	}
	if _, err := st.Append(ctx, "u1", 0, commits, syncsvc.CompactPolicy{}, syncsvc.DeviceRoster{}); err != nil {
		t.Fatalf("append: %v", err)
	}

	stop := make(chan struct{})
	var wg sync.WaitGroup
	errCh := make(chan error, 1)
	wg.Add(1)
	go func() {
		defer wg.Done()
		for {
			select {
			case <-stop:
				return
			default:
			}
			state, got, err := st.PullPage(ctx, "u1", 0, 200, syncsvc.DefaultPullBytes)
			if err != nil {
				select {
				case errCh <- err:
				default:
				}
				return
			}
			if state.EarliestSeq == 1 && len(got) > 0 && *got[0].Seq != 1 {
				select {
				case errCh <- fmt.Errorf("出现跨快照跳号：earliest_seq=%d 但第一条 seq=%d", state.EarliestSeq, *got[0].Seq):
				default:
				}
				return
			}
		}
	}()

	if _, err := st.RegisterSnapshot(ctx, "u1", syncsvc.Snapshot{
		Seq: 50, SHA256: strings.Repeat("a", 64), Digest: strings.Repeat("b", 64),
	}, syncsvc.CompactPolicy{Keep: time.Nanosecond, Enabled: true}); err != nil {
		close(stop)
		wg.Wait()
		t.Fatalf("compact: %v", err)
	}
	close(stop)
	wg.Wait()
	select {
	case err := <-errCh:
		t.Fatal(err)
	default:
	}

	state, got, err := st.PullPage(ctx, "u1", 0, 200, syncsvc.DefaultPullBytes)
	if err != nil {
		t.Fatalf("pull after compact: %v", err)
	}
	if state.EarliestSeq != 51 || len(got) != 0 {
		t.Fatalf("压缩后 after=0 应只回 earliest_seq=51 且不返回提交，得到 state=%+v len=%d", state, len(got))
	}
}

// TestPostgresSyncBytesUsedAndReconcile 验证 Z13：`Append`、`RegisterSnapshot` 压缩、
// `Reset` 按增量维护 `sync_state.bytes_used`，且 `ReconcileSyncBytes` 能识别并修正偏差。
func TestPostgresSyncBytesUsedAndReconcile(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "bytes@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	after := json.RawMessage(`{"text":"hello"}`)
	mk := func(uid string) syncsvc.Commit {
		return syncsvc.Commit{
			Uid: uid, Kind: "write", DeviceId: "d1", SchemaVersion: 35,
			Actor: "user", Action: "写入", CreatedAt: "2026-12-01 10:00:00",
			Changes: []syncsvc.Change{{Table: "memory", RowKey: uid, Op: "insert", After: &after}},
		}
	}
	if _, err := st.Append(ctx, "u1", 0, []syncsvc.Commit{mk("b1"), mk("b2"), mk("b3")}, syncsvc.CompactPolicy{}, syncsvc.DeviceRoster{}); err != nil {
		t.Fatalf("append: %v", err)
	}
	wantSum, err := st.q.SyncStorageBytes(ctx, "u1")
	if err != nil || wantSum <= 0 {
		t.Fatalf("SyncStorageBytes: %d %v", wantSum, err)
	}
	var gotUsed int64
	if err := st.pool.QueryRow(ctx, `SELECT bytes_used FROM sync_state WHERE user_id = 'u1'`).Scan(&gotUsed); err != nil {
		t.Fatalf("scan bytes_used: %v", err)
	}
	if gotUsed != wantSum {
		t.Fatalf("追加后 bytes_used=%d 应等于全表汇总 %d", gotUsed, wantSum)
	}

	// 登记快照压缩前两条，bytes_used 应随 DELETE RETURNING 同步下降。
	if _, err := st.RegisterSnapshot(ctx, "u1", syncsvc.Snapshot{
		Seq: 2, SHA256: strings.Repeat("a", 64), Digest: strings.Repeat("b", 64),
	}, syncsvc.CompactPolicy{Keep: time.Nanosecond, Enabled: true}); err != nil {
		t.Fatalf("compact: %v", err)
	}
	wantAfterCompact, err := st.q.SyncStorageBytes(ctx, "u1")
	if err != nil {
		t.Fatalf("SyncStorageBytes after compact: %v", err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT bytes_used FROM sync_state WHERE user_id = 'u1'`).Scan(&gotUsed); err != nil {
		t.Fatalf("scan bytes_used after compact: %v", err)
	}
	if gotUsed != wantAfterCompact {
		t.Fatalf("压缩后 bytes_used=%d 应等于剩余汇总 %d", gotUsed, wantAfterCompact)
	}

	// 人为注入偏差并验证定期对账能发现与修正。
	if _, err := st.pool.Exec(ctx, `UPDATE sync_state SET bytes_used = bytes_used + 999 WHERE user_id = 'u1'`); err != nil {
		t.Fatalf("tamper bytes_used: %v", err)
	}
	fixed, err := st.ReconcileSyncBytes(ctx)
	if err != nil || fixed != 1 {
		t.Fatalf("ReconcileSyncBytes 应修复 1 个账号，得到 fixed=%d err=%v", fixed, err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT bytes_used FROM sync_state WHERE user_id = 'u1'`).Scan(&gotUsed); err != nil {
		t.Fatalf("scan bytes_used after reconcile: %v", err)
	}
	if gotUsed != wantAfterCompact {
		t.Fatalf("对账后 bytes_used=%d 应回到 %d", gotUsed, wantAfterCompact)
	}

	// Reset 应清零 bytes_used 并推进 generation。
	if err := st.Reset(ctx, "u1"); err != nil {
		t.Fatalf("reset: %v", err)
	}
	var gen int64
	if err := st.pool.QueryRow(ctx, `SELECT bytes_used, generation FROM sync_state WHERE user_id = 'u1'`).Scan(&gotUsed, &gen); err != nil {
		t.Fatalf("scan after reset: %v", err)
	}
	if gotUsed != 0 || gen != 1 {
		t.Fatalf("Reset 后 bytes_used=%d generation=%d", gotUsed, gen)
	}
}

// TestPostgresPruneSeenCommitsAndAssetRefs 验证 Z14 的 sync_commit_seen 按保留下界与 30 天
// 裁剪，以及 Z11 的引用集合整组替换、孤儿标记与跨账号回收。
func TestPostgresPruneSeenCommitsAndAssetRefs(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "prune@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	after := json.RawMessage(`{}`)
	mk := func(uid string) syncsvc.Commit {
		return syncsvc.Commit{
			Uid: uid, Kind: "write", DeviceId: "d1", SchemaVersion: 35,
			Actor: "user", Action: "写入", CreatedAt: "2026-12-01 10:00:00",
			Changes: []syncsvc.Change{{Table: "memory", RowKey: uid, Op: "insert", After: &after}},
		}
	}
	if _, err := st.Append(ctx, "u1", 0, []syncsvc.Commit{mk("s1"), mk("s2"), mk("s3")}, syncsvc.CompactPolicy{}, syncsvc.DeviceRoster{}); err != nil {
		t.Fatalf("append: %v", err)
	}
	// 将 s1、s3 标旧为 40 天前；压缩只删到 seq 2（保留下界到 3），因此仅 s1 会被清理，
	// 未被压缩的旧行 s3 与近期行 s2 都必须保留。
	oldAt := time.Now().UTC().Add(-40 * 24 * time.Hour)
	if _, err := st.pool.Exec(ctx, `UPDATE sync_commit_seen SET seen_at = $1 WHERE user_id = 'u1' AND uid IN ('s1', 's3')`, oldAt); err != nil {
		t.Fatalf("age seen_at: %v", err)
	}
	if _, err := st.RegisterSnapshot(ctx, "u1", syncsvc.Snapshot{
		Seq: 2, SHA256: strings.Repeat("a", 64), Digest: strings.Repeat("b", 64),
	}, syncsvc.CompactPolicy{Keep: time.Nanosecond, Enabled: true}); err != nil {
		t.Fatalf("compact: %v", err)
	}
	pruned, err := st.PruneSeenCommitsBefore(ctx, time.Now().UTC().Add(-30*24*time.Hour))
	if err != nil || pruned != 1 {
		t.Fatalf("应仅删除 1 行已压缩且超 30 天的去重记录，实际 pruned=%d err=%v", pruned, err)
	}
	var remaining []string
	rows, err := st.pool.Query(ctx, `SELECT uid FROM sync_commit_seen WHERE user_id = 'u1' ORDER BY seq`)
	if err != nil {
		t.Fatalf("query remaining seen: %v", err)
	}
	defer rows.Close()
	for rows.Next() {
		var u string
		_ = rows.Scan(&u)
		remaining = append(remaining, u)
	}
	if len(remaining) != 2 || remaining[0] != "s2" || remaining[1] != "s3" {
		t.Fatalf("保留集合应为 [s2 s3]，实际 %v", remaining)
	}

	// Z11：上传两份附件并仅引用 sha1，sha2 应被标记 orphaned_at 且在宽限期后进待回收清单。
	bs := NewBlobStore(st)
	sha1 := strings.Repeat("1", 64)
	sha2 := strings.Repeat("2", 64)
	for _, s := range []string{sha1, sha2} {
		if err := bs.Save(ctx, "u1", s, 4, strings.NewReader("data")); err != nil {
			t.Fatalf("save %s: %v", s, err)
		}
		if _, err := bs.Reserve(ctx, "u1", s, 4, 0); err != nil {
			t.Fatalf("reserve %s: %v", s, err)
		}
	}
	if _, err := st.SyncAssets(ctx, "u1", 3, []string{sha1}); err != nil {
		t.Fatalf("SyncAssets: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `UPDATE attachment SET orphaned_at = now() - interval '2 days' WHERE user_id = 'u1' AND sha256 = $1`, sha2); err != nil {
		t.Fatalf("age orphan: %v", err)
	}
	list, err := st.OrphanedAttachmentsAllBefore(ctx, time.Now().UTC().Add(-24*time.Hour), 100)
	if err != nil || len(list) != 1 || list[0].SHA256 != sha2 {
		t.Fatalf("跨账号到期回收列表应仅含 sha2，得到 %+v err=%v", list, err)
	}
}
