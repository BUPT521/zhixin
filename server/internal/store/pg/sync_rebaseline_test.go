package pg

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

func rawJSON(s string) json.RawMessage { return json.RawMessage(s) }

// TestRebaselineStagedCommitReplacesBaseline 走通开始、两块上传、提交的完整流程：
// 暂存顺序写入 sync_row 并从 1 重新编号，重复主键按单步重建的 LWW 规则去重，附件
// 引用由触发器刷新，提交后会话与暂存行清空，旧世代的推送继续被拒绝。
func TestRebaselineStagedCommitReplacesBaseline(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u-staged", PasswordHash: "h"}, "staged@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	base := time.Date(2026, 12, 20, 8, 0, 0, 0, time.UTC)
	sha := strings.Repeat("a", 64)

	initial, err := st.Push(ctx, "u-staged", 1, []syncsvc.RowInput{{
		TableName: api.Tag,
		RowID:     "old",
		UpdatedAt: base,
		Payload:   rawJSON(`{"id":"old","title":"旧基线"}`),
	}}, "dev-old")
	if err != nil || initial.Head != 1 || initial.Generation != 1 {
		t.Fatalf("initial push: %+v %v", initial, err)
	}

	session, err := st.RebaselineStart(ctx, "u-staged", syncsvc.State{Generation: 1, Head: 1}, base.Add(time.Hour))
	if err != nil {
		t.Fatalf("start: %v", err)
	}
	if session.SessionID == "" || session.Generation != 1 || session.Head != 1 || !session.ExpiresAt.Equal(base.Add(time.Hour)) {
		t.Fatalf("session: %+v", session)
	}

	deleted := base.Add(time.Minute)
	chunk1, err := st.RebaselineChunk(ctx, "u-staged", session.SessionID, []syncsvc.RowInput{
		{TableName: api.Message, RowID: "m1", UpdatedAt: base, Payload: rawJSON(`{"id":"m1","content":"旧"}`)},
		{TableName: api.Message, RowID: "m2", UpdatedAt: base, DeletedAt: &deleted},
	}, base.Add(time.Minute))
	if err != nil || chunk1.ReceivedRows != 2 || chunk1.ReceivedBytes <= 0 {
		t.Fatalf("chunk 1: %+v %v", chunk1, err)
	}

	chunk2, err := st.RebaselineChunk(ctx, "u-staged", session.SessionID, []syncsvc.RowInput{
		{TableName: api.Tag, RowID: "g1", UpdatedAt: base, Payload: rawJSON(`{"id":"g1","title":"新"}`)},
		{TableName: api.Message, RowID: "m1", UpdatedAt: base.Add(time.Second),
			Payload: rawJSON(`{"id":"m1","content":"新","image_hashes_json":"[\"` + sha + `\"]"}`)},
	}, base.Add(2*time.Minute))
	if err != nil || chunk2.ReceivedRows != 4 || chunk2.ReceivedBytes <= chunk1.ReceivedBytes {
		t.Fatalf("chunk 2: %+v %v", chunk2, err)
	}

	blobs := NewBlobStore(st)
	if _, err := blobs.Reserve(ctx, "u-staged", sha, 1, 0); err != nil {
		t.Fatal(err)
	}
	if _, err := st.RebaselineCommit(ctx, "u-staged", session.SessionID, "dev-new", base.Add(2*time.Minute)); !errors.Is(err, syncsvc.ErrAttachmentNotReady) {
		t.Fatalf("仅预留空间的图片不能用于重建：%v", err)
	}
	if err := blobs.Save(ctx, "u-staged", sha, 1, strings.NewReader("x")); err != nil {
		t.Fatal(err)
	}
	committed, err := st.RebaselineCommit(ctx, "u-staged", session.SessionID, "dev-new", base.Add(3*time.Minute))
	if err != nil || committed.Head != 3 || committed.Generation != 2 {
		t.Fatalf("commit: %+v %v", committed, err)
	}
	checkUsageCounter(t, st, "u-staged")
	if again, err := st.RebaselineCommit(ctx, "u-staged", session.SessionID, "dev-new", base.Add(4*time.Minute)); !errors.Is(err, syncsvc.ErrRebaselineSessionNotFound) {
		t.Fatalf("重复提交应返回会话不存在，得到 %+v %v", again, err)
	}

	if got, err := st.RebaselineChunk(ctx, "u-staged", session.SessionID, []syncsvc.RowInput{{
		TableName: api.Memory, RowID: "late", UpdatedAt: base, Payload: rawJSON(`{}`),
	}}, base.Add(4*time.Minute)); !errors.Is(err, syncsvc.ErrRebaselineSessionNotFound) {
		t.Fatalf("提交后的分块应返回会话不存在，得到 %+v %v", got, err)
	}

	rows, err := st.pool.Query(ctx, `
SELECT server_seq, table_name, row_id, payload::text, deleted_at IS NOT NULL
FROM sync_row WHERE user_id = $1 ORDER BY server_seq`, "u-staged")
	if err != nil {
		t.Fatalf("query rows: %v", err)
	}
	defer rows.Close()
	type written struct {
		seq     int64
		table   string
		id      string
		payload string
		deleted bool
	}
	var got []written
	for rows.Next() {
		var w written
		var payload *string
		if err := rows.Scan(&w.seq, &w.table, &w.id, &payload, &w.deleted); err != nil {
			t.Fatalf("scan row: %v", err)
		}
		if payload != nil {
			w.payload = *payload
		}
		got = append(got, w)
	}
	if err := rows.Err(); err != nil {
		t.Fatalf("rows: %v", err)
	}
	if len(got) != 3 {
		t.Fatalf("sync_row 应有 3 行，得到 %+v", got)
	}
	if got[0].seq != 1 || got[0].table != "message" || got[0].id != "m1" || got[0].deleted || !strings.Contains(got[0].payload, `"content": "新"`) {
		t.Fatalf("第一行应为去重后胜出的 message m1：%+v", got[0])
	}
	if got[1].seq != 2 || got[1].id != "m2" || !got[1].deleted || got[1].payload != "" {
		t.Fatalf("第二行应为墓碑 message m2：%+v", got[1])
	}
	if got[2].seq != 3 || got[2].table != "tag" || got[2].id != "g1" {
		t.Fatalf("第三行应为 tag g1：%+v", got[2])
	}

	var assetCount, sessionCount, stagingCount int64
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM sync_row_asset WHERE user_id = $1 AND row_id = 'm1' AND sha256 = $2`, "u-staged", sha).Scan(&assetCount); err != nil {
		t.Fatalf("count asset: %v", err)
	}
	if assetCount != 1 {
		t.Fatalf("提交后应按胜出行载荷刷新附件引用，得到 %d", assetCount)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM sync_row_asset WHERE user_id = $1 AND row_id = 'm2'`, "u-staged").Scan(&assetCount); err != nil {
		t.Fatalf("count tombstone asset: %v", err)
	}
	if assetCount != 0 {
		t.Fatalf("墓碑不应有附件引用，得到 %d", assetCount)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM sync_rebaseline_session WHERE user_id = $1`, "u-staged").Scan(&sessionCount); err != nil {
		t.Fatalf("count session: %v", err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM sync_rebaseline_staging WHERE user_id = $1`, "u-staged").Scan(&stagingCount); err != nil {
		t.Fatalf("count staging: %v", err)
	}
	if sessionCount != 0 || stagingCount != 0 {
		t.Fatalf("提交后会话与暂存行应清空，得到 session=%d staging=%d", sessionCount, stagingCount)
	}

	// 旧世代的推送返回 ErrGenerationMismatch，新世代可以继续推送。
	if _, err := st.Push(ctx, "u-staged", 1, []syncsvc.RowInput{{
		TableName: api.Memory, RowID: "old-gen", UpdatedAt: base.Add(time.Hour), Payload: rawJSON(`{}`),
	}}, "dev-old"); !errors.Is(err, syncsvc.ErrGenerationMismatch) {
		t.Fatalf("旧世代推送应返回 generation mismatch，得到 %v", err)
	}
	if pushed, err := st.Push(ctx, "u-staged", 2, []syncsvc.RowInput{{
		TableName: api.Memory, RowID: "after", UpdatedAt: base.Add(time.Hour), Payload: rawJSON(`{}`),
	}}, "dev-old"); err != nil || pushed.Head != 4 || pushed.Generation != 2 {
		t.Fatalf("新世代推送：%+v %v", pushed, err)
	}

	// 旧设备在重建之前已经完成拉取，登记位置时重建刚好提交。
	if err := st.TouchDevice(ctx, "u-staged", "dev-old", initial.Head, initial.Generation, syncsvc.ClientSchemaVersion); err != nil {
		t.Fatal(err)
	}
	devices, err := st.Devices(ctx, "u-staged", 10)
	if err != nil {
		t.Fatalf("devices: %v", err)
	}
	positions := map[string]int64{}
	for _, d := range devices {
		positions[d.DeviceID] = d.SyncedSeq
	}
	if positions["dev-new"] != 3 {
		t.Fatalf("发起提交的设备应记在新 head 3：%+v", positions)
	}
	if pos, exists := positions["dev-old"]; !exists || pos != 0 {
		t.Fatalf("其他设备应复位为 0：%+v", positions)
	}
	if err := st.TouchDevice(ctx, "u-staged", "dev-old", committed.Head, committed.Generation, syncsvc.ClientSchemaVersion); err != nil {
		t.Fatal(err)
	}
	device, err := st.RenameDevice(ctx, "u-staged", "dev-old", "平板")
	if err != nil || device.SyncedSeq != committed.Head || device.Alias != "平板" {
		t.Fatalf("新世代位置和别名应能更新：%+v %v", device, err)
	}
}

func TestRebaselineStartRejectsStaleState(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u-start", PasswordHash: "h"}, "start@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	if _, err := st.Push(ctx, "u-start", 1, []syncsvc.RowInput{{
		TableName: api.Memory, RowID: "m1", UpdatedAt: time.Now().UTC().Add(-time.Minute), Payload: rawJSON(`{}`),
	}}, "dev"); err != nil {
		t.Fatalf("push: %v", err)
	}
	for _, expected := range []syncsvc.State{{Generation: 2, Head: 1}, {Generation: 1, Head: 0}} {
		got, err := st.RebaselineStart(ctx, "u-start", expected, time.Now().UTC().Add(time.Hour))
		if !errors.Is(err, syncsvc.ErrGenerationMismatch) {
			t.Fatalf("不匹配的确认 %+v 应被拒绝，得到 %+v %v", expected, got, err)
		}
		if got.Generation != 1 || got.Head != 1 {
			t.Fatalf("拒绝时应带回当前世代与头游标：%+v", got)
		}
	}
	var sessions int64
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM sync_rebaseline_session WHERE user_id = $1`, "u-start").Scan(&sessions); err != nil {
		t.Fatalf("count sessions: %v", err)
	}
	if sessions != 0 {
		t.Fatalf("校验失败不应建立会话，得到 %d", sessions)
	}
}

func TestRebaselineChunkLimitsExpiryAndPrune(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u-limit", PasswordHash: "h"}, "limit@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	base := time.Date(2026, 12, 20, 8, 0, 0, 0, time.UTC)
	now := base.Add(10 * time.Minute)

	session, err := st.RebaselineStart(ctx, "u-limit", syncsvc.State{Generation: 1, Head: 0}, now.Add(time.Hour))
	if err != nil {
		t.Fatalf("start: %v", err)
	}
	if _, err := st.RebaselineChunk(ctx, "u-limit", session.SessionID, []syncsvc.RowInput{{
		TableName: api.Memory, RowID: "kept", UpdatedAt: base, Payload: rawJSON(`{}`),
	}}, now); err != nil {
		t.Fatalf("chunk: %v", err)
	}
	if _, err := st.pool.Exec(ctx,
		`UPDATE sync_rebaseline_session SET expires_at = $1 WHERE user_id = $2 AND session_id = $3`,
		now.Add(-time.Second), "u-limit", session.SessionID); err != nil {
		t.Fatalf("expire session: %v", err)
	}
	if _, err := st.RebaselineChunk(ctx, "u-limit", session.SessionID, []syncsvc.RowInput{{
		TableName: api.Memory, RowID: "late", UpdatedAt: base, Payload: rawJSON(`{}`),
	}}, now); !errors.Is(err, syncsvc.ErrRebaselineSessionExpired) {
		t.Fatalf("过期分块应返回会话过期，得到 %v", err)
	}
	if _, err := st.RebaselineCommit(ctx, "u-limit", session.SessionID, "dev", now); !errors.Is(err, syncsvc.ErrRebaselineSessionExpired) {
		t.Fatalf("过期提交应返回会话过期，得到 %v", err)
	}
	var staged int64
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM sync_rebaseline_staging WHERE user_id = $1`, "u-limit").Scan(&staged); err != nil {
		t.Fatalf("count staging: %v", err)
	}
	if staged != 1 {
		t.Fatalf("过期分块不应写入，暂存行应为 1，得到 %d", staged)
	}

	// 清理任务删除过期会话并级联删除暂存行。
	removed, err := st.DeleteExpiredRebaselineSessions(ctx, now)
	if err != nil || removed != 1 {
		t.Fatalf("清理过期会话：removed=%d err=%v", removed, err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM sync_rebaseline_staging WHERE user_id = $1`, "u-limit").Scan(&staged); err != nil {
		t.Fatalf("count staging after prune: %v", err)
	}
	if staged != 0 {
		t.Fatalf("清理后暂存行应级联删除，得到 %d", staged)
	}

	// 新会话累计 50000 行后再上传一行，累计超限返回 413 语义的错误且本块不写入。
	session, err = st.RebaselineStart(ctx, "u-limit", syncsvc.State{Generation: 1, Head: 0}, now.Add(time.Hour))
	if err != nil {
		t.Fatalf("start overflow session: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `
INSERT INTO sync_rebaseline_staging (
  user_id, session_id, position, table_name, row_id, updated_at, payload
)
SELECT $1, $2, g, 'memory', 'r' || g, $3, '{}'::jsonb
FROM generate_series(1, 50000) g`, "u-limit", session.SessionID, base); err != nil {
		t.Fatalf("seed staging: %v", err)
	}
	if _, err := st.RebaselineChunk(ctx, "u-limit", session.SessionID, []syncsvc.RowInput{{
		TableName: api.Memory, RowID: "over", UpdatedAt: base, Payload: rawJSON(`{}`),
	}}, now); !errors.Is(err, syncsvc.ErrRebaselineTooLarge) {
		t.Fatalf("累计超过 50000 行应返回总量超限，得到 %v", err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM sync_rebaseline_staging WHERE user_id = $1 AND session_id = $2`, "u-limit", session.SessionID).Scan(&staged); err != nil {
		t.Fatalf("count staging after overflow: %v", err)
	}
	if staged != 50000 {
		t.Fatalf("超限的块不应写入，暂存行应为 50000，得到 %d", staged)
	}

	// 累计字节超过 32 MiB 时同样回滚本块。
	session, err = st.RebaselineStart(ctx, "u-limit", syncsvc.State{Generation: 1, Head: 0}, now.Add(time.Hour))
	if err != nil {
		t.Fatalf("start large session: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `
INSERT INTO sync_rebaseline_staging (
  user_id, session_id, position, table_name, row_id, updated_at, payload
)
SELECT $1, $2, g, 'material_page', 'big' || g, $3,
       jsonb_build_object('content', repeat('x', 17 * 1024 * 1024))
FROM generate_series(1, 2) g`, "u-limit", session.SessionID, base); err != nil {
		t.Fatalf("seed large staging: %v", err)
	}
	if _, err := st.RebaselineChunk(ctx, "u-limit", session.SessionID, []syncsvc.RowInput{{
		TableName: api.Memory, RowID: "over-bytes", UpdatedAt: base, Payload: rawJSON(`{}`),
	}}, now); !errors.Is(err, syncsvc.ErrRebaselineTooLarge) {
		t.Fatalf("累计超过 32 MiB 应返回总量超限，得到 %v", err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM sync_rebaseline_staging WHERE user_id = $1 AND session_id = $2`, "u-limit", session.SessionID).Scan(&staged); err != nil {
		t.Fatalf("count staging after byte overflow: %v", err)
	}
	if staged != 2 {
		t.Fatalf("字节超限的块不应写入，暂存行应为 2，得到 %d", staged)
	}
}

func TestRebaselineCommitDetectsBaselineChange(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u-moved", PasswordHash: "h"}, "moved@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	now := time.Now().UTC().Add(-time.Minute)
	session, err := st.RebaselineStart(ctx, "u-moved", syncsvc.State{Generation: 1, Head: 0}, time.Now().UTC().Add(time.Hour))
	if err != nil {
		t.Fatalf("start: %v", err)
	}
	if _, err := st.RebaselineChunk(ctx, "u-moved", session.SessionID, []syncsvc.RowInput{{
		TableName: api.Memory, RowID: "m1", UpdatedAt: now, Payload: rawJSON(`{}`),
	}}, now); err != nil {
		t.Fatalf("chunk: %v", err)
	}
	if _, err := st.Push(ctx, "u-moved", 1, []syncsvc.RowInput{{
		TableName: api.Memory, RowID: "concurrent", UpdatedAt: now, Payload: rawJSON(`{}`),
	}}, "dev"); err != nil {
		t.Fatalf("concurrent push: %v", err)
	}
	if _, err := st.RebaselineCommit(ctx, "u-moved", session.SessionID, "dev", time.Now().UTC()); !errors.Is(err, syncsvc.ErrBaselineChanged) {
		t.Fatalf("头游标变化后提交应返回基线已变化，得到 %v", err)
	}
	var sessions int64
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM sync_rebaseline_session WHERE user_id = $1`, "u-moved").Scan(&sessions); err != nil {
		t.Fatalf("count sessions: %v", err)
	}
	if sessions != 1 {
		t.Fatalf("失败的提交不应删除会话，得到 %d", sessions)
	}
}

func TestResetDeletesRebaselineSessions(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u-reset", PasswordHash: "h"}, "reset@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	now := time.Now().UTC().Add(-time.Minute)
	session, err := st.RebaselineStart(ctx, "u-reset", syncsvc.State{Generation: 1, Head: 0}, time.Now().UTC().Add(time.Hour))
	if err != nil {
		t.Fatalf("start: %v", err)
	}
	if _, err := st.RebaselineChunk(ctx, "u-reset", session.SessionID, []syncsvc.RowInput{{
		TableName: api.Memory, RowID: "m1", UpdatedAt: now, Payload: rawJSON(`{}`),
	}}, now); err != nil {
		t.Fatalf("chunk: %v", err)
	}
	if err := st.Reset(ctx, "u-reset"); err != nil {
		t.Fatalf("reset: %v", err)
	}
	var sessions, staged int64
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM sync_rebaseline_session WHERE user_id = $1`, "u-reset").Scan(&sessions); err != nil {
		t.Fatalf("count sessions: %v", err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM sync_rebaseline_staging WHERE user_id = $1`, "u-reset").Scan(&staged); err != nil {
		t.Fatalf("count staging: %v", err)
	}
	if sessions != 0 || staged != 0 {
		t.Fatalf("清除云端数据应丢弃暂存会话，得到 sessions=%d staged=%d", sessions, staged)
	}
}
