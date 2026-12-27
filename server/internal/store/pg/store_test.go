package pg

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/backup"
	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/feedback"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/retention"
	"github.com/BUPT521/zhixin/server/internal/store/db"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

// dropSchemaTables 是重建测试库之前要删掉的表，与 schema.sql 的表一一对应。
// 漏一张会让残留的旧表挡住下一次建表，testSchemaTables 在无数据库时也会核对。
const dropSchemaTables = `DROP TABLE IF EXISTS transfer_day, account_transfer_day, nowpay_balance, nowpay_charge, nowpay_purchase, llm_charge_pending, llm_settlement_failure, llm_instance_usage, llm_attempt, llm_spending_policy, llm_task, llm_tariff, llm_route_group, llm_health, llm_route, llm_model, llm_provider, pdf_page_cache, attachment, session_refresh_used, api_key, llm_quota, install_feature_active, device_active, install_active, user_active, feedback, llm_usage, backup, app_setting, sync_rebaseline_staging, sync_rebaseline_session, sync_device, sync_row_asset, sync_row, sync_account, auth_code, user_identity, session, app_user, server_install CASCADE`

// newTestStore 连一个真实的 PostgreSQL 并整份建表。
//
// CI 提供临时 PostgreSQL，开发机可设置 ZHIXIN_TEST_DATABASE_URL。
// 连接串必须指向专用测试库，因为用例会删除其中的业务表。
func newTestStore(t *testing.T) *Store {
	t.Helper()
	return newTestStoreWith(t, objectstore.NewMemory())
}

// newTestStoreWith 与 newTestStore 相同，只是允许用例换一种对象存储实现：
// 核对目录存储的键边界时要看到真实的路径归一化。
func newTestStoreWith(t *testing.T, objects objectstore.Store) *Store {
	t.Helper()
	dsn := strings.TrimSpace(os.Getenv("ZHIXIN_TEST_DATABASE_URL"))
	if dsn == "" {
		t.Skip("未设置 ZHIXIN_TEST_DATABASE_URL，跳过 PostgreSQL 用例")
	}
	ctx := context.Background()
	st, err := Open(ctx, dsn, Options{Objects: objects})
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	t.Cleanup(st.Close)
	// 在专用测试库按当前 schema.sql 重新建表。
	if _, err := st.pool.Exec(ctx, dropSchemaTables); err != nil {
		t.Fatalf("drop: %v", err)
	}
	if err := st.ApplySchema(ctx); err != nil {
		t.Fatalf("schema: %v", err)
	}
	return st
}

// TestDropListCoversSchema 核对删表清单与 schema.sql 的表一一对应（41 张）。清单
// 多一张是无害的，少一张会让重建后的库里留下旧表，下一次建表在 CI 上失败；这条
// 用例不需要数据库，改动 schema.sql 时立刻能发现两边漂移。
func TestDropListCoversSchema(t *testing.T) {
	schema, err := os.ReadFile("schema.sql")
	if err != nil {
		t.Fatalf("读 schema.sql: %v", err)
	}
	var want []string
	for _, line := range strings.Split(string(schema), "\n") {
		const prefix = "CREATE TABLE "
		if !strings.HasPrefix(line, prefix) {
			continue
		}
		name, _, _ := strings.Cut(strings.TrimPrefix(line, prefix), " ")
		want = append(want, strings.TrimSpace(name))
	}
	listed := strings.TrimSuffix(strings.TrimPrefix(dropSchemaTables, "DROP TABLE IF EXISTS "), " CASCADE")
	var got []string
	for _, name := range strings.Split(listed, ",") {
		got = append(got, strings.TrimSpace(name))
	}
	if len(want) != 41 {
		t.Fatalf("schema.sql 应有 41 张表，实际 %d: %v", len(want), want)
	}
	if len(got) != len(want) {
		t.Fatalf("删表清单 %d 张，schema.sql %d 张: %v", len(got), len(want), got)
	}
	inSchema := map[string]bool{}
	for _, name := range want {
		inSchema[name] = true
	}
	for _, name := range got {
		if !inSchema[name] {
			t.Fatalf("删表清单里的 %q 不在 schema.sql 里", name)
		}
		delete(inSchema, name)
	}
	for name := range inSchema {
		t.Fatalf("删表清单漏了 %q", name)
	}
}

func TestPostgresAuthAndSessions(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()

	u := auth.User{ID: "u1", PasswordHash: "hash"}
	if err := createAccount(ctx, st, u, "a@b.cn"); err != nil {
		t.Fatalf("create account: %v", err)
	}
	if err := createAccount(ctx, st, auth.User{ID: "u2", PasswordHash: "hash"}, "a@b.cn"); err != auth.ErrIdentifierTaken {
		t.Fatalf("重复登录方式应返回 ErrIdentifierTaken，得到 %v", err)
	}
	got, err := st.UserByIdentifier(ctx, auth.KindEmail, "a@b.cn")
	if err != nil || got.ID != u.ID {
		t.Fatalf("by identifier: %v %+v", err, got)
	}
	identities, err := st.Identities(ctx, u.ID)
	if err != nil || len(identities) != 1 || identities[0].Identifier != "a@b.cn" || !identities[0].VerifiedAt.IsZero() {
		t.Fatalf("identities: %v %+v", err, identities)
	}
	if _, err := st.UserByID(ctx, "missing"); err != auth.ErrNotFound {
		t.Fatalf("未知账号应返回 ErrNotFound，得到 %v", err)
	}

	sess := auth.Session{
		ID: "s1", UserID: u.ID, DeviceName: "phone",
		AccessHash: "ah", RefreshHash: "rh",
		AccessExpires:  time.Now().Add(time.Hour).UTC(),
		RefreshExpires: time.Now().Add(24 * time.Hour).UTC(),
	}
	if err := st.CreateSession(ctx, sess, 20, ""); err != nil {
		t.Fatalf("create session: %v", err)
	}
	byAccess, err := st.SessionByAccessHash(ctx, "ah")
	if err != nil || byAccess.ID != "s1" {
		t.Fatalf("by access: %v %+v", err, byAccess)
	}

	now := time.Now().UTC().Truncate(time.Microsecond)
	code := auth.Code{
		Purpose: auth.PurposeVerifyContact, Kind: auth.KindEmail, Identifier: "a@b.cn",
		UserID: u.ID, CodeHash: "hash-1",
		ExpiresAt: now.Add(10 * time.Minute), CreatedAt: now,
	}
	if err := st.PutCode(ctx, code); err != nil {
		t.Fatalf("put code: %v", err)
	}
	gotCode, err := st.Code(ctx, auth.PurposeVerifyContact, auth.KindEmail, "a@b.cn")
	if err != nil || gotCode.CodeHash != "hash-1" || gotCode.UserID != u.ID {
		t.Fatalf("get code: %v %+v", err, gotCode)
	}
	if n, err := st.IncrementCodeAttempts(ctx, auth.PurposeVerifyContact, auth.KindEmail, "a@b.cn", "hash-1"); err != nil || n != 1 {
		t.Fatalf("increment attempts: %v %d", err, n)
	}
	if err := st.SetIdentityVerified(ctx, u.ID, identities[0].ID, now); err != nil {
		t.Fatalf("set verified: %v", err)
	}
	verified, err := st.IdentityByIdentifier(ctx, identities[0].Kind, identities[0].Identifier)
	if err != nil || verified.VerifiedAt.IsZero() {
		t.Fatalf("verified identity: %v %+v", err, verified)
	}
	// “已验证”按登录方式算：确认之后按访问令牌查会话得到的 ContactVerified 为真。
	if byAccess, err := st.SessionByAccessHash(ctx, "ah"); err != nil || !byAccess.ContactVerified {
		t.Fatalf("会话上的 ContactVerified 应为真：%+v %v", byAccess, err)
	}
	if err := st.DeleteCode(ctx, auth.PurposeVerifyContact, auth.KindEmail, "a@b.cn", "hash-1"); err != nil {
		t.Fatalf("delete code: %v", err)
	}
	if _, err := st.Code(ctx, auth.PurposeVerifyContact, auth.KindEmail, "a@b.cn"); err != auth.ErrNotFound {
		t.Fatalf("code survived delete: %v", err)
	}
	if err := st.DeleteUserSessions(ctx, u.ID); err != nil {
		t.Fatalf("delete sessions: %v", err)
	}
	if _, err := st.SessionByAccessHash(ctx, "ah"); err != auth.ErrNotFound {
		t.Fatalf("session survived: %v", err)
	}
	// 删会话之后再建一条，供下面核对账号级联删除。
	sess2 := sess
	sess2.ID, sess2.AccessHash, sess2.RefreshHash = "s2", "ah2", "rh2"
	if err := st.CreateSession(ctx, sess2, 20, ""); err != nil {
		t.Fatalf("create second session: %v", err)
	}
	// 会话随账号行级联删除（schema.sql 的 ON DELETE CASCADE），服务层不再单独
	// 调一次删会话。
	if err := st.DeleteUser(ctx, u.ID); err != nil {
		t.Fatalf("delete user: %v", err)
	}
	if _, err := st.SessionByRefreshHash(ctx, "rh2"); err != auth.ErrNotFound {
		t.Fatalf("清掉账号之后应找不到会话，得到 %v", err)
	}
}

// TestPostgresSessionLimit 核对会话上限在事务里生效：超过上限时删最旧的一条，
// 记录条数与“删掉的是最早那条”都对得上。
func TestPostgresSessionLimit(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	u := auth.User{ID: "u1", PasswordHash: "h"}
	if err := createAccount(ctx, st, u, "sessions@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	now := time.Now().UTC()
	for i := 0; i < 3; i++ {
		sess := auth.Session{
			ID:             fmt.Sprintf("s%d", i),
			UserID:         u.ID,
			AccessHash:     fmt.Sprintf("ah%d", i),
			RefreshHash:    fmt.Sprintf("rh%d", i),
			AccessExpires:  now.Add(time.Hour),
			RefreshExpires: now.Add(24 * time.Hour),
		}
		if err := st.CreateSession(ctx, sess, 2, ""); err != nil {
			t.Fatalf("第 %d 条会话: %v", i+1, err)
		}
	}
	var count int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM session WHERE user_id = 'u1'`).Scan(&count); err != nil {
		t.Fatalf("count sessions: %v", err)
	}
	if count != 2 {
		t.Fatalf("上限 2 时应保留 2 条会话，得到 %d", count)
	}
	if _, err := st.SessionByAccessHash(ctx, "ah0"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("最早的一条应被删掉，得到 %v", err)
	}
	if _, err := st.SessionByAccessHash(ctx, "ah2"); err != nil {
		t.Fatalf("最新的会话应保留，得到 %v", err)
	}
}

// TestPostgresResetPassword 核对重设密码在一个事务里提交：摘要对不上时验证码
// 不被用掉、密码、登录方式与会话都不动；成功之后验证码消失、密码换掉、那种登录
// 方式标为已确认、会话清空，再用同一个验证码返回 ErrInvalidCode。
func TestPostgresResetPassword(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	now := time.Now().UTC().Truncate(time.Microsecond)
	u := auth.User{ID: "u1", PasswordHash: "old-hash"}
	if err := createAccount(ctx, st, u, "reset@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	identities, err := st.Identities(ctx, u.ID)
	if err != nil || len(identities) != 1 {
		t.Fatalf("identities: %v %+v", err, identities)
	}
	reset := auth.PasswordReset{
		UserID: u.ID, IdentityID: identities[0].ID,
		Purpose: auth.PurposeResetPassword, Kind: auth.KindEmail, Identifier: "reset@b.cn",
		ExpectedHash: "good", NewPasswordHash: "new-hash", Now: now,
	}
	sess := auth.Session{
		ID: "s1", UserID: u.ID,
		AccessHash: "ah1", RefreshHash: "rh1",
		AccessExpires:  now.Add(time.Hour),
		RefreshExpires: now.Add(24 * time.Hour),
	}
	if err := st.CreateSession(ctx, sess, 20, ""); err != nil {
		t.Fatalf("session: %v", err)
	}
	if err := st.CreateKey(ctx, auth.APIKey{
		ID: "k1", UserID: u.ID, Name: "脚本", Prefix: "zx_AbCdEfGh", CreatedAt: now,
	}, "kh1", 20); err != nil {
		t.Fatalf("key: %v", err)
	}
	if err := st.PutCode(ctx, auth.Code{
		Purpose: auth.PurposeResetPassword, Kind: auth.KindEmail, Identifier: "reset@b.cn",
		UserID: u.ID, CodeHash: "good",
		ExpiresAt: now.Add(10 * time.Minute), CreatedAt: now,
	}); err != nil {
		t.Fatalf("code: %v", err)
	}

	wrong := reset
	wrong.ExpectedHash = "wrong"
	if err := st.ResetPassword(ctx, wrong); !errors.Is(err, auth.ErrInvalidCode) {
		t.Fatalf("摘要对不上时应返回 ErrInvalidCode，得到 %v", err)
	}
	if got, err := st.UserByID(ctx, u.ID); err != nil || got.PasswordHash != "old-hash" {
		t.Fatalf("失败的原子操作不应改密码：%+v %v", got, err)
	}
	if _, err := st.SessionByAccessHash(ctx, "ah1"); err != nil {
		t.Fatalf("失败的原子操作不应删会话: %v", err)
	}
	if _, err := st.Code(ctx, auth.PurposeResetPassword, auth.KindEmail, "reset@b.cn"); err != nil {
		t.Fatalf("失败的原子操作不应吃掉验证码: %v", err)
	}
	if _, err := st.KeyByHash(ctx, "kh1"); err != nil {
		t.Fatalf("失败的原子操作不应撤销密钥: %v", err)
	}

	if err := st.ResetPassword(ctx, reset); err != nil {
		t.Fatalf("正确的摘要应当成功: %v", err)
	}
	if got, err := st.UserByID(ctx, u.ID); err != nil || got.PasswordHash != "new-hash" {
		t.Fatalf("密码应换成新哈希：%+v %v", got, err)
	}
	if got, err := st.IdentityByIdentifier(ctx, identities[0].Kind, identities[0].Identifier); err != nil || got.VerifiedAt.IsZero() {
		t.Fatalf("收到验证码的登录方式应标为已确认：%+v %v", got, err)
	}
	if _, err := st.SessionByAccessHash(ctx, "ah1"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("会话应被清空，得到 %v", err)
	}
	if _, err := st.Code(ctx, auth.PurposeResetPassword, auth.KindEmail, "reset@b.cn"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("验证码应被用掉，得到 %v", err)
	}
	if _, err := st.KeyByHash(ctx, "kh1"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("重设密码之后密钥应全部撤销，得到 %v", err)
	}
	keys, err := st.KeysByUser(ctx, u.ID)
	if err != nil || len(keys) != 1 || !keys[0].Revoked {
		t.Fatalf("撤销的密钥应保留在列表里：%+v %v", keys, err)
	}
	if err := st.ResetPassword(ctx, reset); !errors.Is(err, auth.ErrInvalidCode) {
		t.Fatalf("验证码重复使用应返回 ErrInvalidCode，得到 %v", err)
	}
}

// TestPostgresRefreshRotation 核对 CAS 轮换只有一个成功、旧令牌摘要能读回，
// 并且记录随会话删除级联消失。
func TestPostgresRefreshRotation(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	u := auth.User{ID: "u1", PasswordHash: "h"}
	if err := createAccount(ctx, st, u, "rotate@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	now := time.Now().UTC().Truncate(time.Microsecond)
	sess := auth.Session{
		ID: "s1", UserID: u.ID,
		AccessHash: "ah1", RefreshHash: "rh1",
		AccessExpires:  now.Add(time.Hour),
		RefreshExpires: now.Add(24 * time.Hour),
	}
	if err := st.CreateSession(ctx, sess, 20, ""); err != nil {
		t.Fatalf("session: %v", err)
	}

	used := auth.RefreshUsed{
		TokenHash: "rh1", SessionID: "s1", UserID: u.ID, RequestID: "req-1",
		RotatedAt: now, GraceUntil: now.Add(time.Minute),
	}
	if err := st.RotateSessionAndRecord(ctx, "s1", "rh1", "ah2", "rh2",
		now.Add(2*time.Hour), now.Add(48*time.Hour), used); err != nil {
		t.Fatalf("第一次轮换: %v", err)
	}
	// 用同一个旧摘要再轮换（并发输家）应当返回 ErrInvalidToken，会话与记录都不动。
	loser := used
	loser.RequestID = "req-2"
	if err := st.RotateSessionAndRecord(ctx, "s1", "rh1", "ah3", "rh3",
		now.Add(3*time.Hour), now.Add(72*time.Hour), loser); !errors.Is(err, auth.ErrInvalidToken) {
		t.Fatalf("旧摘要再轮换应返回 ErrInvalidToken，得到 %v", err)
	}
	if _, err := st.SessionByRefreshHash(ctx, "rh2"); err != nil {
		t.Fatalf("轮换后的刷新摘要应能查到: %v", err)
	}
	got, err := st.UsedRefresh(ctx, "rh1")
	if err != nil {
		t.Fatalf("读取旧令牌记录: %v", err)
	}
	if got.RequestID != "req-1" || got.SessionID != "s1" || got.ReplacedRefreshHash != "rh2" {
		t.Fatalf("旧令牌记录不符合预期: %+v", got)
	}
	if !got.GraceUntil.Equal(used.GraceUntil) {
		t.Fatalf("宽限截止时间应原样保存：%v vs %v", got.GraceUntil, used.GraceUntil)
	}

	// 宽限期内的重试：客户端提交的是更早的 rh1，会话当前是 rh2。rh1 的记录只
	// 更新“本次发出的令牌”，宽限截止时间与 request_id 保持第一次的值；rh2 也
	// 留下一条指向同一对新令牌的记录。
	updated := auth.RefreshUsed{
		TokenHash: "rh1", SessionID: "s1", UserID: u.ID, RequestID: "req-1",
		RotatedAt: now.Add(5 * time.Second), GraceUntil: now.Add(30 * time.Second),
	}
	if err := st.RotateSessionAndRecord(ctx, "s1", "rh2", "ah3", "rh3",
		now.Add(2*time.Hour), now.Add(48*time.Hour), updated); err != nil {
		t.Fatalf("重试轮换: %v", err)
	}
	afterUpdate, err := st.UsedRefresh(ctx, "rh1")
	if err != nil {
		t.Fatalf("更新后读取旧令牌记录: %v", err)
	}
	if afterUpdate.ReplacedRefreshHash != "rh3" {
		t.Fatalf("本次发出的令牌应更新，得到 %+v", afterUpdate)
	}
	if !afterUpdate.GraceUntil.Equal(used.GraceUntil) || afterUpdate.RequestID != "req-1" {
		t.Fatalf("宽限截止时间与 request_id 不应被重试改写，得到 %+v", afterUpdate)
	}
	if current, err := st.UsedRefresh(ctx, "rh2"); err != nil || current.ReplacedRefreshHash != "rh3" {
		t.Fatalf("这次消费的当前摘要也应留下指向新令牌的记录：%+v %v", current, err)
	}

	if err := st.DeleteSession(ctx, "s1"); err != nil {
		t.Fatalf("delete session: %v", err)
	}
	if _, err := st.UsedRefresh(ctx, "rh1"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("会话删除之后旧令牌记录应级联消失，得到 %v", err)
	}
}

// TestPostgresPruneExpired 核对过期会话与过期验证码会被清理，未过期的不动。
func TestPostgresPruneExpired(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	u := auth.User{ID: "u1", PasswordHash: "h"}
	if err := createAccount(ctx, st, u, "prune@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	now := time.Now().UTC()
	sess := auth.Session{
		ID: "s1", UserID: u.ID,
		AccessHash: "ah1", RefreshHash: "rh1",
		AccessExpires:  now.Add(time.Hour),
		RefreshExpires: now.Add(24 * time.Hour),
	}
	if err := st.CreateSession(ctx, sess, 20, ""); err != nil {
		t.Fatalf("session: %v", err)
	}
	// 把这条会话与两枚验证码分别改成过期与未过期，清理之后只留下未过期的。
	if _, err := st.pool.Exec(ctx, `UPDATE session SET refresh_expires = $1 WHERE id = 's1'`, now.Add(-time.Hour)); err != nil {
		t.Fatalf("expire session: %v", err)
	}
	for _, userID := range []string{u.ID, "u2"} {
		if userID == "u2" {
			if err := createAccount(ctx, st, auth.User{ID: "u2", PasswordHash: "h"}, "keep@b.cn"); err != nil {
				t.Fatalf("second user: %v", err)
			}
		}
		expires := now.Add(-time.Minute)
		if userID == "u2" {
			expires = now.Add(10 * time.Minute)
		}
		if err := st.PutCode(ctx, auth.Code{
			UserID: userID, Purpose: auth.PurposeResetPassword,
			Kind: auth.KindEmail, Identifier: userID + "@b.cn", CodeHash: "hash-" + userID,
			ExpiresAt: expires, CreatedAt: now.Add(-time.Hour),
		}); err != nil {
			t.Fatalf("code %s: %v", userID, err)
		}
	}

	if err := st.PruneExpired(ctx, now, now.Add(-time.Hour)); err != nil {
		t.Fatalf("prune: %v", err)
	}
	if _, err := st.SessionByAccessHash(ctx, "ah1"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("过期会话应被清理，得到 %v", err)
	}
	if _, err := st.Code(ctx, auth.PurposeResetPassword, auth.KindEmail, u.ID+"@b.cn"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("过期验证码应被清理，得到 %v", err)
	}
	if _, err := st.Code(ctx, auth.PurposeResetPassword, auth.KindEmail, "u2@b.cn"); err != nil {
		t.Fatalf("未过期验证码应保留，得到 %v", err)
	}
}

// TestPostgresDeleteUserAndObjects 检查删号之后对象字节由独立步骤清理。
func TestPostgresDeleteUserAndObjects(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "a@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	body := []byte("zip-b1")
	meta := backup.Meta{
		ID: "b1", SHA256: "sha-b1", Size: int64(len(body)), SchemaVersion: 43,
		DeviceName: "phone", CreatedAt: time.Now().UTC(),
	}
	if err := st.Put(ctx, "u1", meta, bytes.NewReader(body), 5); err != nil {
		t.Fatalf("put: %v", err)
	}

	// 账号行删除可以重试；对象字节由独立的清理步骤负责，两步之间不会互相
	// 依赖，因此任何一步失败都能从头再来。
	for i := 0; i < 2; i++ {
		if err := st.DeleteUser(ctx, "u1"); err != nil {
			t.Fatalf("第 %d 次删除账号失败: %v", i+1, err)
		}
	}
	if _, err := st.UserByID(ctx, "u1"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("账号应已删除，得到 %v", err)
	}
	if err := st.DeleteUserObjects(ctx, "u1"); err != nil {
		t.Fatalf("delete objects: %v", err)
	}
	if _, err := st.objects.Stat(ctx, objectstore.BackupKey("u1", "b1")); !errors.Is(err, objectstore.ErrNotFound) {
		t.Fatalf("备份字节应随账号清理，得到 %v", err)
	}
}

// TestPostgresClearAccountData 覆盖“保留账号、清空云端数据”的两个存储方法：
// 清空备份删掉元数据行与对象字节，清空序列把 head 归零；两者都只影响指定账号，
// 清空之后可以继续上传与推送，空账号重复清空也成功。
func TestPostgresClearAccountData(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	for _, id := range []string{"u1", "u2"} {
		if err := createAccount(ctx, st, auth.User{ID: id, PasswordHash: "h"}, id+"@b.cn"); err != nil {
			t.Fatalf("user %s: %v", id, err)
		}
	}
	put := func(userID, id, body string) {
		t.Helper()
		meta := backup.Meta{
			ID: id, SHA256: "sha-" + id, Size: int64(len(body)), SchemaVersion: 43,
			CreatedAt: time.Now().UTC(),
		}
		if err := st.Put(ctx, userID, meta, strings.NewReader(body), 5); err != nil {
			t.Fatalf("put %s/%s: %v", userID, id, err)
		}
	}
	put("u1", "b1", "zip-b1")
	put("u1", "b2", "zip-b2")
	put("u2", "b9", "zip-b9")

	if err := st.DeleteAll(ctx, "u1"); err != nil {
		t.Fatalf("delete all backups: %v", err)
	}
	if list, err := st.List(ctx, "u1"); err != nil || len(list) != 0 {
		t.Fatalf("backups after clear = %+v, %v", list, err)
	}
	for _, id := range []string{"b1", "b2"} {
		if _, err := st.objects.Stat(ctx, objectstore.BackupKey("u1", id)); !errors.Is(err, objectstore.ErrNotFound) {
			t.Fatalf("对象 %s 应随清空删除，得到 %v", id, err)
		}
	}
	if list, err := st.List(ctx, "u2"); err != nil || len(list) != 1 || list[0].ID != "b9" {
		t.Fatalf("另一个账号的备份应保留，得到 %+v, %v", list, err)
	}

	if r, err := st.Push(ctx, "u1", 1, []syncsvc.RowInput{
		{TableName: api.Memory, RowID: "m1", UpdatedAt: time.Now().UTC(), Payload: json.RawMessage(`{"content":"k1"}`)},
		{TableName: api.Memory, RowID: "m2", UpdatedAt: time.Now().UTC(), Payload: json.RawMessage(`{"content":"k2"}`)},
	}, "d1"); err != nil || r.Head != 2 {
		t.Fatalf("push u1: %+v, err %v", r, err)
	}
	if r, err := st.Push(ctx, "u2", 1, []syncsvc.RowInput{
		{TableName: api.Memory, RowID: "other", UpdatedAt: time.Now().UTC(), Payload: json.RawMessage(`{"content":"o"}`)},
	}, "d1"); err != nil || r.Head != 1 {
		t.Fatalf("push u2: %+v, err %v", r, err)
	}

	if err := st.Reset(ctx, "u1"); err != nil {
		t.Fatalf("reset: %v", err)
	}
	if state, err := st.State(ctx, "u1"); err != nil || state.Head != 0 || state.Generation != 2 {
		t.Fatalf("state after reset = %+v, %v", state, err)
	}
	if page, err := st.PullPage(ctx, "u1", 0, 2, 10, 0); err != nil || len(page.Rows) != 0 {
		t.Fatalf("rows after reset = %+v, %v", page, err)
	}
	if r, err := st.Push(ctx, "u1", 2, []syncsvc.RowInput{
		{TableName: api.Memory, RowID: "m3", UpdatedAt: time.Now().UTC(), Payload: json.RawMessage(`{"content":"k3"}`)},
	}, "d1"); err != nil || r.Head != 1 {
		t.Fatalf("push after reset: %+v, err %v", r, err)
	}
	if state, err := st.State(ctx, "u2"); err != nil || state.Head != 1 || state.Generation != 1 {
		t.Fatalf("另一个账号的状态应保留，得到 %+v, %v", state, err)
	}

	// 已经清空的账号重复清空也成功，失败重试不需要先判断有没有数据。
	if err := st.DeleteAll(ctx, "u1"); err != nil {
		t.Fatalf("second delete all: %v", err)
	}
	if err := st.Reset(ctx, "u1"); err != nil {
		t.Fatalf("second reset: %v", err)
	}
}

// seedBackup 建一个账号并写一份备份；用例只关心归属与对象键。
func seedBackup(t *testing.T, st *Store, userID, email, id string) {
	t.Helper()
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: userID, PasswordHash: "h"}, email); err != nil {
		t.Fatalf("user %s: %v", userID, err)
	}
	body := []byte("zip-" + id)
	meta := backup.Meta{
		ID: id, SHA256: "sha-" + id, Size: int64(len(body)), SchemaVersion: 43,
		CreatedAt: time.Now().UTC(),
	}
	if err := st.Put(ctx, userID, meta, bytes.NewReader(body), 5); err != nil {
		t.Fatalf("put %s/%s: %v", userID, id, err)
	}
}

// TestPostgresBackupDeleteScopesToAccount 守住删除的归属：拿另一个账号的 id 删除
// 停在 ErrNotFound，元数据与对象都不动；0 行时不会按 id 拼出的键去删对象。
func TestPostgresBackupDeleteScopesToAccount(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	seedBackup(t, st, "u1", "a@b.cn", "mine")
	seedBackup(t, st, "u2", "c@d.cn", "other")

	if err := st.Delete(ctx, "u1", "other"); !errors.Is(err, backup.ErrNotFound) {
		t.Fatalf("cross-account delete: want ErrNotFound, got %v", err)
	}
	if _, err := st.objects.Stat(ctx, objectstore.BackupKey("u2", "other")); err != nil {
		t.Fatalf("another account's object must stay: %v", err)
	}
	if list, err := st.List(ctx, "u2"); err != nil || len(list) != 1 {
		t.Fatalf("another account's metadata must stay: %+v, %v", list, err)
	}

	// 形状像 ../u2/other 的 id：删不到行，也就不会去碰 u2 的对象。
	if err := st.Delete(ctx, "u1", "../u2/other"); !errors.Is(err, backup.ErrNotFound) {
		t.Fatalf("path-shaped id: want ErrNotFound, got %v", err)
	}
	if _, err := st.objects.Stat(ctx, objectstore.BackupKey("u2", "other")); err != nil {
		t.Fatalf("path-shaped id touched another account: %v", err)
	}

	// 自己的能删一次，第二次停在 ErrNotFound。
	if err := st.Delete(ctx, "u1", "mine"); err != nil {
		t.Fatalf("delete own backup: %v", err)
	}
	if _, err := st.objects.Stat(ctx, objectstore.BackupKey("u1", "mine")); !errors.Is(err, objectstore.ErrNotFound) {
		t.Fatalf("own object should be deleted, got %v", err)
	}
	if err := st.Delete(ctx, "u1", "mine"); !errors.Is(err, backup.ErrNotFound) {
		t.Fatalf("second delete: want ErrNotFound, got %v", err)
	}
}

// TestPostgresBackupDeleteDoesNotEscapeDirStore 用目录存储核对 ../ 形状的 id：
// 目录实现会把 backups/u1/../u2/target.zip 归一成另一个账号的路径；服务层的
// id 校验之外，存储层“0 行不动对象”是第二道保险。
func TestPostgresBackupDeleteDoesNotEscapeDirStore(t *testing.T) {
	dir, err := objectstore.NewDir(t.TempDir())
	if err != nil {
		t.Fatalf("dir: %v", err)
	}
	st := newTestStoreWith(t, dir)
	ctx := context.Background()
	seedBackup(t, st, "u1", "a@b.cn", "mine")
	seedBackup(t, st, "u2", "c@d.cn", "target")

	if err := st.Delete(ctx, "u1", "../u2/target"); !errors.Is(err, backup.ErrNotFound) {
		t.Fatalf("want ErrNotFound, got %v", err)
	}
	if _, err := dir.Stat(ctx, objectstore.BackupKey("u2", "target")); err != nil {
		t.Fatalf("another account's object was deleted through a path-shaped id: %v", err)
	}
}

type pausedBackupCleanup struct {
	objectstore.Store
	started chan struct{}
	resume  chan struct{}
}

func (s pausedBackupCleanup) RemovePrefix(ctx context.Context, prefix string) error {
	close(s.started)
	select {
	case <-s.resume:
		return s.Store.RemovePrefix(ctx, prefix)
	case <-ctx.Done():
		return ctx.Err()
	}
}

func TestBackupClearExcludesConcurrentUpload(t *testing.T) {
	st := newTestStore(t)
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	seedBackup(t, st, "u1", "a@example.com", "original")
	paused := pausedBackupCleanup{st.objects, make(chan struct{}), make(chan struct{})}
	st.objects = paused
	done := make(chan error, 1)
	go func() { done <- st.DeleteAll(ctx, "u1") }()
	select {
	case <-paused.started:
	case err := <-done:
		t.Fatalf("未执行前缀清理，得到 %v", err)
	}
	meta := backup.Meta{ID: "next", SHA256: "sha-next", Size: 3, SchemaVersion: 43, CreatedAt: time.Now().UTC()}
	wait, stop := context.WithTimeout(ctx, 100*time.Millisecond)
	defer stop()
	err := st.Put(wait, "u1", meta, strings.NewReader("zip"), 5)
	close(paused.resume)
	if clearErr := <-done; clearErr != nil {
		t.Fatal(clearErr)
	}
	if !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("清理期间上传应等待或超时，得到 %v", err)
	}
	if err := st.Put(ctx, "u1", meta, strings.NewReader("zip"), 5); err != nil {
		t.Fatal(err)
	}
	if _, err := st.objects.Stat(ctx, objectstore.BackupKey("u1", meta.ID)); err != nil {
		t.Fatal(err)
	}
}

type interruptedBackupCleanup struct {
	objectstore.Store
	err error
}

func (s interruptedBackupCleanup) Remove(context.Context, string) error       { return s.err }
func (s interruptedBackupCleanup) RemovePrefix(context.Context, string) error { return s.err }

func TestBackupClearCanRetryAfterObjectFailure(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()
	seedBackup(t, st, "u1", "a@example.com", "original")
	objects := st.objects
	interrupted := errors.New("清理中断")
	st.objects = interruptedBackupCleanup{objects, interrupted}
	if err := st.DeleteAll(ctx, "u1"); !errors.Is(err, interrupted) {
		t.Fatalf("清理中断应返回错误，得到 %v", err)
	}
	if rows, err := st.List(ctx, "u1"); err != nil || len(rows) != 0 {
		t.Fatalf("对象清理中断后不应保留可能失效的下载条目，得到 %v, %v", rows, err)
	}
	st.objects = objects
	if err := st.DeleteAll(ctx, "u1"); err != nil {
		t.Fatal(err)
	}
	if _, err := objects.Stat(ctx, objectstore.BackupKey("u1", "original")); !errors.Is(err, objectstore.ErrNotFound) {
		t.Fatalf("重试应清除遗留对象，得到 %v", err)
	}
}

// TestPostgresDeleteAllClearsLeftoverObjects 守住清空备份的最后一步：元数据已经
// 不在、对象还留着的孤儿会被账号前缀清理删掉，另一个账号不受影响。
func TestPostgresDeleteAllClearsLeftoverObjects(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	seedBackup(t, st, "u1", "a@b.cn", "b1")
	seedBackup(t, st, "u2", "c@d.cn", "b2")

	orphan := objectstore.BackupKey("u1", "orphan")
	body := []byte("left-behind")
	if err := st.objects.Put(ctx, orphan, bytes.NewReader(body), objectstore.Info{Size: int64(len(body))}); err != nil {
		t.Fatalf("seed orphan: %v", err)
	}

	if err := st.DeleteAll(ctx, "u1"); err != nil {
		t.Fatalf("delete all: %v", err)
	}
	if _, err := st.objects.Stat(ctx, orphan); !errors.Is(err, objectstore.ErrNotFound) {
		t.Fatalf("leftover object should be removed, got %v", err)
	}
	if list, err := st.List(ctx, "u1"); err != nil || len(list) != 0 {
		t.Fatalf("metadata after clear = %+v, %v", list, err)
	}
	if _, err := st.objects.Stat(ctx, objectstore.BackupKey("u2", "b2")); err != nil {
		t.Fatalf("another account's object must stay: %v", err)
	}
}

// TestPostgresBlobQuota 覆盖附件索引的配额语义：重复内容不重复计数、超限带
// 已用量与上限、保存失败回滚但字节已存在时保留索引、账号间互不影响、回填幂等、
// 清账号与删账号都清掉索引与字节。
func TestPostgresBlobQuota(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	bs := NewBlobStore(st)
	for _, id := range []string{"u1", "u2"} {
		if err := createAccount(ctx, st, auth.User{ID: id, PasswordHash: "h"}, id+"@b.cn"); err != nil {
			t.Fatalf("user %s: %v", id, err)
		}
	}
	shaA := strings.Repeat("a", 64)
	shaB := strings.Repeat("b", 64)
	shaC := strings.Repeat("c", 64)

	if used, err := bs.Reserve(ctx, "u1", shaA, 4, 10); err != nil || used != 4 {
		t.Fatalf("first reserve: used %d, err %v", used, err)
	}
	if used, err := bs.Reserve(ctx, "u1", shaA, 4, 10); err != nil || used != 4 {
		t.Fatalf("duplicate reserve: used %d, err %v", used, err)
	}
	used, err := bs.Reserve(ctx, "u1", shaB, 7, 10)
	var full *blobs.StorageFullError
	if !errors.Is(err, blobs.ErrStorageFull) || !errors.As(err, &full) || used != 4 || full.Used != 4 || full.Limit != 10 {
		t.Fatalf("over limit: used %d, err %v", used, err)
	}

	// 保存之后字节可读；模拟一次失败重传触发 Release，字节还在时索引不动。
	body := []byte("four")
	if err := bs.Save(ctx, "u1", shaA, int64(len(body)), bytes.NewReader(body)); err != nil {
		t.Fatalf("save: %v", err)
	}
	if size, err := bs.Stat(ctx, "u1", shaA); err != nil || size != int64(len(body)) {
		t.Fatalf("stat = %d, %v", size, err)
	}
	rc, _, err := bs.Open(ctx, "u1", shaA)
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	got, _ := io.ReadAll(rc)
	_ = rc.Close()
	if !bytes.Equal(got, body) {
		t.Fatalf("open content = %q", got)
	}
	if err := bs.Release(ctx, "u1", shaA, int64(len(body))); err != nil {
		t.Fatalf("release: %v", err)
	}
	if used, err := bs.Used(ctx, "u1"); err != nil || used != 4 {
		t.Fatalf("release removed the index while bytes exist: used %d, %v", used, err)
	}

	// 批量存在查询：返回当前账号的既有子集，不返回缺失项与其他账号的项。
	found, err := bs.ExistsBatch(ctx, "u1", []string{shaA, shaB})
	if err != nil || len(found) != 1 || found[0] != shaA {
		t.Fatalf("exists batch u1 = %v, %v", found, err)
	}
	if empty, err := bs.ExistsBatch(ctx, "u1", nil); err != nil || len(empty) != 0 {
		t.Fatalf("exists batch empty = %v, %v", empty, err)
	}

	// 另一个账号的总量单独计算。
	if used, err := bs.Reserve(ctx, "u2", shaA, 4, 10); err != nil || used != 4 {
		t.Fatalf("other account reserve: used %d, err %v", used, err)
	}

	// 同一内容重复预留不重复计入总量。
	orphan := []byte("five!")
	if used, err := bs.Reserve(ctx, "u1", shaC, int64(len(orphan)), 0); err != nil || used != 4+int64(len(orphan)) {
		t.Fatalf("reserve another attachment: used %d, err %v", used, err)
	}
	if used, err := bs.Reserve(ctx, "u1", shaC, int64(len(orphan)), 0); err != nil || used != 4+int64(len(orphan)) {
		t.Fatalf("duplicate reserve: used %d, err %v", used, err)
	}

	// 清账号（保留账号行）删索引与字节。
	if err := bs.DeleteUser(ctx, "u1"); err != nil {
		t.Fatalf("delete attachments: %v", err)
	}
	if used, err := bs.Used(ctx, "u1"); err != nil || used != 0 {
		t.Fatalf("used after clear = %d, %v", used, err)
	}
	if _, err := bs.Stat(ctx, "u1", shaA); !errors.Is(err, blobs.ErrNotFound) {
		t.Fatalf("bytes after clear: %v", err)
	}

	// 删账号时 attachment 行按外键级联删除。
	if err := st.DeleteUser(ctx, "u2"); err != nil {
		t.Fatalf("delete account: %v", err)
	}
	var rows int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM attachment`).Scan(&rows); err != nil {
		t.Fatalf("count attachment: %v", err)
	}
	if rows != 0 {
		t.Fatalf("attachment rows should cascade with the account, got %d", rows)
	}
}

// TestPostgresBlobReserveIsSerialized 核对同一账号的并发预留：两个各 6 字节的
// 预留同时进入事务，账号行锁让它们排队，只有一个通过上限 10 的检查。
func TestPostgresBlobReserveIsSerialized(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	bs := NewBlobStore(st)
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "a@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}

	var wg sync.WaitGroup
	start := make(chan struct{})
	errs := make([]error, 2)
	shas := []string{strings.Repeat("a", 64), strings.Repeat("b", 64)}
	for i := range 2 {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			<-start
			_, errs[i] = bs.Reserve(ctx, "u1", shas[i], 6, 10)
		}(i)
	}
	close(start)
	wg.Wait()

	okCount := 0
	for _, err := range errs {
		var full *blobs.StorageFullError
		switch {
		case err == nil:
			okCount++
		case errors.As(err, &full):
		default:
			t.Fatalf("unexpected error: %v", err)
		}
	}
	if okCount != 1 {
		t.Fatalf("exactly one reservation must succeed, got %d (%v)", okCount, errs)
	}
	if used, err := bs.Used(ctx, "u1"); err != nil || used != 6 {
		t.Fatalf("used = %d, %v", used, err)
	}
}

func TestPostgresSyncV2SequenceLWWRebaselineAndOrphans(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "a@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}

	state, err := st.State(ctx, "u1")
	if err != nil || state.Head != 0 || state.Generation != 1 {
		t.Fatalf("空状态应为 head=0 generation=1，得到 %+v %v", state, err)
	}

	t1 := time.Date(2026, 12, 15, 10, 0, 0, 0, time.UTC)
	t2 := t1.Add(time.Minute)
	t0 := t1.Add(-time.Minute)

	res, err := st.Push(ctx, "u1", 1, []syncsvc.RowInput{
		{TableName: api.Memory, RowID: "m1", UpdatedAt: t1, Payload: json.RawMessage(`{"content":"v1"}`)},
		{TableName: api.Memory, RowID: "m2", UpdatedAt: t1, Payload: json.RawMessage(`{"content":"v1b"}`)},
	}, "d1")
	if err != nil || res.Head != 2 || res.Generation != 1 || len(res.Results) != 2 || !res.Results[0].Applied || res.Results[0].ServerSeq != 1 || res.Results[1].ServerSeq != 2 {
		t.Fatalf("首次推送失败: %+v %v", res, err)
	}

	// 旧时间戳与重复时间戳写入不覆盖且不推进 head；仅更新的时间戳胜出。
	res, err = st.Push(ctx, "u1", 1, []syncsvc.RowInput{
		{TableName: api.Memory, RowID: "m1", UpdatedAt: t0, Payload: json.RawMessage(`{"content":"stale"}`)},
		{TableName: api.Memory, RowID: "m1", UpdatedAt: t1, Payload: json.RawMessage(`{"content":"dup"}`)},
		{TableName: api.Memory, RowID: "m2", UpdatedAt: t2, DeletedAt: &t2, Payload: nil},
	}, "d2")
	if err != nil || res.Head != 3 || res.Results[0].Applied || res.Results[1].Applied || !res.Results[2].Applied || res.Results[2].ServerSeq != 3 {
		t.Fatalf("LWW 与轻量墓碑写入失败: %+v %v", res, err)
	}

	page, err := st.PullPage(ctx, "u1", 0, 1, 1, 4<<20)
	if err != nil || !page.HasMore || len(page.Rows) != 1 || page.Rows[0].RowID != "m1" {
		t.Fatalf("游标分页第一页异常: %+v %v", page, err)
	}
	page2, err := st.PullPage(ctx, "u1", page.Rows[0].ServerSeq, 1, 10, 4<<20)
	if err != nil || page2.HasMore || len(page2.Rows) != 1 || page2.Rows[0].DeletedAt == nil || page2.Rows[0].Payload != nil {
		t.Fatalf("游标分页第二页（轻量墓碑）异常: %+v %v", page2, err)
	}

	// generation 不一致返回 ErrGenerationMismatch。
	if _, err := st.Push(ctx, "u1", 0, []syncsvc.RowInput{
		{TableName: api.Memory, RowID: "m3", UpdatedAt: t2, Payload: json.RawMessage(`{}`)},
	}, "d1"); !errors.Is(err, syncsvc.ErrGenerationMismatch) {
		t.Fatalf("旧世代推送应被拒绝，得到 %v", err)
	}

	// 重基线清空旧行并递增 generation。
	rebased, err := st.Rebaseline(ctx, "u1", syncsvc.State{Generation: 1, Head: page.Head}, []syncsvc.RowInput{
		{TableName: api.Tag, RowID: "g1", UpdatedAt: t2, Payload: json.RawMessage(`{"title":"高数"}`)},
	}, "d1")
	if err != nil || rebased.Head != 1 || rebased.Generation != 2 {
		t.Fatalf("重基线异常: %+v %v", rebased, err)
	}
	fullPull, err := st.PullPage(ctx, "u1", 10, 1, 200, 4<<20)
	if err != nil || !fullPull.ResetRequired || fullPull.Generation != 2 || len(fullPull.Rows) != 1 || fullPull.Rows[0].RowID != "g1" {
		t.Fatalf("旧世代设备拉取应收到 reset_required 并重拉新基线: %+v %v", fullPull, err)
	}

	// 设备名册更新与改名。
	if err := st.TouchDevice(ctx, "u1", "d2", 1, fullPull.Generation, syncsvc.ClientSchemaVersion); err != nil {
		t.Fatalf("touch device: %v", err)
	}
	renamed, err := st.RenameDevice(ctx, "u1", "d1", "主力机")
	if err != nil || renamed.Alias != "主力机" {
		t.Fatalf("rename device: %+v %v", renamed, err)
	}
	if _, err := st.RenameDevice(ctx, "u1", "missing", "x"); !errors.Is(err, syncsvc.ErrDeviceNotFound) {
		t.Fatalf("未知设备应返回 ErrDeviceNotFound，得到 %v", err)
	}

	// 未引用附件清理按活跃 sync_row 判断。
	bs := NewBlobStore(st)
	shaLive := strings.Repeat("a", 64)
	shaDead := strings.Repeat("b", 64)
	for _, sha := range []string{shaLive, shaDead} {
		if _, err := bs.Reserve(ctx, "u1", sha, 1, 0); err != nil {
			t.Fatalf("reserve blob: %v", err)
		}
		if err := bs.Save(ctx, "u1", sha, 1, bytes.NewReader([]byte("x"))); err != nil {
			t.Fatalf("save blob: %v", err)
		}
	}
	if _, err := st.Push(ctx, "u1", 2, []syncsvc.RowInput{
		{TableName: api.Material, RowID: "mat1", UpdatedAt: t2.Add(time.Minute), Payload: json.RawMessage(`{"source_file_hash":"` + shaLive + `"}`)},
	}, "d1"); err != nil {
		t.Fatalf("push material ref: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `UPDATE attachment SET created_at = now() - interval '2 days' WHERE user_id = 'u1'`); err != nil {
		t.Fatalf("backdate attachments: %v", err)
	}
	orphans, err := st.UnreferencedAttachmentsBefore(ctx, time.Now().UTC().Add(-time.Hour), 10)
	if err != nil || len(orphans) != 1 || orphans[0].SHA256 != shaDead {
		t.Fatalf("应只列出未被引用的 shaDead: %+v %v", orphans, err)
	}
	if err := st.ReclaimUnreferencedAttachment(ctx, "u1", shaDead, time.Now().UTC().Add(-time.Hour)); err != nil {
		t.Fatalf("reclaim unreferenced: %v", err)
	}
	if _, err := st.objects.Stat(ctx, objectstore.AttachmentKey("u1", shaDead)); !errors.Is(err, objectstore.ErrNotFound) {
		t.Fatalf("回收之后对象应删除: %v", err)
	}
}

func TestPostgresBackups(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "a@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}

	for _, id := range []string{"b1", "b2", "b3"} {
		body := []byte("zip-" + id)
		meta := backup.Meta{
			ID: id, SHA256: "sha-" + id, Size: int64(len(body)), SchemaVersion: 43,
			DeviceName: "phone", CreatedAt: time.Now().UTC().Add(time.Duration(len(id)) * time.Second),
		}
		if err := st.Put(ctx, "u1", meta, bytes.NewReader(body), 2); err != nil {
			t.Fatalf("put %s: %v", id, err)
		}
	}
	list, err := st.List(ctx, "u1")
	if err != nil || len(list) != 2 {
		t.Fatalf("只保留两份，得到 %d %v", len(list), err)
	}
	meta, rc, err := st.Open(ctx, "u1", list[0].ID)
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	data, err := io.ReadAll(rc)
	_ = rc.Close()
	if err != nil || !strings.Contains(string(data), "zip-") {
		t.Fatalf("读回字节失败: %v %q", err, data)
	}
	if meta.Size != int64(len(data)) {
		t.Fatalf("元数据大小应与字节一致: %d vs %d", meta.Size, len(data))
	}
}

// TestPostgresFeedback 核对反馈落库的字段：正文、联系邮箱、版本、平台与诊断
// 摘要原样保存，时间不是零值。反馈不关联账号，因此删号用例不涉及这张表。
func TestPostgresFeedback(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	created := time.Now().UTC().Truncate(time.Microsecond)
	item := feedback.Item{
		ID: "f1", Content: "记录页没有反应", Contact: "a@b.cn",
		AppVersion: "0.2.0-dev+3", Platform: "android",
		Diagnostics: "2026-11-18 10:00 记录页", CreatedAt: created,
	}
	if err := st.CreateFeedback(ctx, item); err != nil {
		t.Fatalf("create feedback: %v", err)
	}

	var got feedback.Item
	err := st.pool.QueryRow(ctx, `SELECT id, content, contact, app_version, platform, diagnostics, created_at FROM feedback WHERE id = $1`, item.ID).
		Scan(&got.ID, &got.Content, &got.Contact, &got.AppVersion, &got.Platform, &got.Diagnostics, &got.CreatedAt)
	if err != nil {
		t.Fatalf("read feedback: %v", err)
	}
	if got.Content != item.Content || got.Contact != item.Contact ||
		got.AppVersion != item.AppVersion || got.Platform != item.Platform ||
		got.Diagnostics != item.Diagnostics {
		t.Fatalf("字段没有原样保存：%+v", got)
	}
	if !got.CreatedAt.Equal(created) {
		t.Fatalf("保存时间不对：%v vs %v", got.CreatedAt, created)
	}

	if err := st.CreateFeedback(ctx, feedback.Item{ID: "f2", Content: "x"}); err == nil {
		t.Fatal("零值时间应当报错，不能静默写成 0001-01-01")
	}
}

// TestPostgresFeedbackAdmin 核对后台反馈查询的 SQL 口径：按提交时间倒序、
// 关键字覆盖编号与其余五个字段、列表不带诊断摘要、读取单条带全文、删除按编号
// 生效。
func TestPostgresFeedbackAdmin(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	base := time.Date(2026, 11, 26, 9, 0, 0, 0, time.UTC)
	items := []feedback.Item{
		{ID: "a1", Content: "记录页点击没有反应", Contact: "first@example.test",
			AppVersion: "0.2.0-dev+3", Platform: "android", CreatedAt: base},
		{ID: "b2", Content: "希望增加日程导出", Contact: "second@example.test",
			AppVersion: "0.3.0", Platform: "ios", Diagnostics: "设置页截图",
			CreatedAt: base.Add(time.Hour)},
		{ID: "c3", Content: "Semantic search is slow", AppVersion: "0.3.0",
			Platform: "android", CreatedAt: base.Add(2 * time.Hour)},
	}
	for _, item := range items {
		if err := st.CreateFeedback(ctx, item); err != nil {
			t.Fatalf("seed %s: %v", item.ID, err)
		}
	}

	listed, total, err := st.ListFeedback(ctx, "", 10, 0)
	if err != nil {
		t.Fatalf("list: %v", err)
	}
	if total != 3 || len(listed) != 3 || listed[0].ID != "c3" || listed[1].ID != "b2" || listed[2].ID != "a1" {
		t.Fatalf("list: total=%d %+v", total, listed)
	}
	if !listed[1].HasDiagnostics || listed[0].HasDiagnostics {
		t.Fatalf("has_diagnostics: %+v", listed)
	}

	for _, tc := range []struct{ query, want string }{
		{"SEMANTIC", "c3"},
		{"second@", "b2"},
		{"0.2.0", "a1"},
		{"IOS", "b2"},
		{"no-such", ""},
	} {
		found, count, err := st.ListFeedback(ctx, tc.query, 10, 0)
		if err != nil {
			t.Fatalf("search %q: %v", tc.query, err)
		}
		if tc.want == "" {
			if count != 0 || len(found) != 0 {
				t.Fatalf("search %q should match nothing: total=%d %+v", tc.query, count, found)
			}
			continue
		}
		if count != 1 || len(found) != 1 || found[0].ID != tc.want {
			t.Fatalf("search %q: total=%d %+v", tc.query, count, found)
		}
	}

	page, total, err := st.ListFeedback(ctx, "", 1, 1)
	if err != nil || total != 3 || len(page) != 1 || page[0].ID != "b2" {
		t.Fatalf("page: total=%d %+v err=%v", total, page, err)
	}

	full, err := st.FeedbackByID(ctx, "b2")
	if err != nil || full.Diagnostics != "设置页截图" || full.Contact != "second@example.test" {
		t.Fatalf("by id: %+v err=%v", full, err)
	}
	if _, err := st.FeedbackByID(ctx, "absent"); !errors.Is(err, feedback.ErrNotFound) {
		t.Fatalf("missing feedback: %v", err)
	}
	if err := st.DeleteFeedback(ctx, "b2"); err != nil {
		t.Fatalf("delete: %v", err)
	}
	if err := st.DeleteFeedback(ctx, "b2"); !errors.Is(err, feedback.ErrNotFound) {
		t.Fatalf("delete twice: %v", err)
	}
	if _, total, err := st.ListFeedback(ctx, "", 10, 0); err != nil || total != 2 {
		t.Fatalf("after delete: total=%d err=%v", total, err)
	}
}

// TestPostgresRetention 核对匿名活跃、全设备日活与账号活跃按天幂等、全设备
// 日活覆盖只报活跃的登录设备、保留期之外的行会被清理，以及登录账号的活跃随
// 删号级联删除。
func TestPostgresRetention(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "active@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}

	for i := 0; i < 2; i++ {
		if err := st.MarkUserActive(ctx, "u1", "2026-11-18"); err != nil {
			t.Fatalf("mark user active %d: %v", i+1, err)
		}
		if err := st.RecordInstallActive(ctx, "hash-1", "2026-11-18", "1.0.0", "android", []string{"library"}); err != nil {
			t.Fatalf("mark install active %d: %v", i+1, err)
		}
	}
	if err := st.RecordInstallActive(ctx, "hash-old", "2026-01-01", "0.9.0", "ios", nil); err != nil {
		t.Fatalf("seed old install: %v", err)
	}
	// 同一个安装一周后再活跃一次，用来核对队列留存的日期比较。
	if err := st.RecordInstallActive(ctx, "hash-1", "2026-11-25", "1.1.0", "android", []string{"search"}); err != nil {
		t.Fatalf("seed returning install: %v", err)
	}
	// 登录设备只写全设备日活与功能位，当天没有使用八项功能时也进入设备分母。
	if err := st.RecordDeviceActive(ctx, "device-login", "2026-11-25", "1.1.0", "web", nil); err != nil {
		t.Fatalf("seed logged-in device: %v", err)
	}

	var users, installs, devices int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM user_active WHERE user_id = 'u1'`).Scan(&users); err != nil {
		t.Fatalf("count user_active: %v", err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM install_active`).Scan(&installs); err != nil {
		t.Fatalf("count install_active: %v", err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM device_active`).Scan(&devices); err != nil {
		t.Fatalf("count device_active: %v", err)
	}
	if users != 1 {
		t.Fatalf("同一账号同一天应只有一行，得到 %d", users)
	}
	if installs != 3 {
		t.Fatalf("两个安装标识三天应各留一行，重复上报不新增，得到 %d", installs)
	}
	if devices != 4 {
		t.Fatalf("三个匿名安装日与一个登录设备日应留四行全设备日活，得到 %d", devices)
	}

	// 读取侧与写入侧共用同一批数据：每日活跃按日汇总，队列留存只统计区间内
	// 第一次出现的安装。
	installDays, err := st.DailyInstallActive(ctx, "2026-11-01")
	if err != nil {
		t.Fatalf("daily install active: %v", err)
	}
	if len(installDays) != 2 || installDays[0].Day.Format(retention.DayLayout) != "2026-11-18" || installDays[0].Count != 1 ||
		installDays[1].Day.Format(retention.DayLayout) != "2026-11-25" || installDays[1].Count != 1 {
		t.Fatalf("每日匿名活跃不对：%+v", installDays)
	}
	userDays, err := st.DailyUserActive(ctx, "2026-11-01")
	if err != nil {
		t.Fatalf("daily user active: %v", err)
	}
	if len(userDays) != 1 || userDays[0].Day.Format(retention.DayLayout) != "2026-11-18" || userDays[0].Count != 1 {
		t.Fatalf("每日登录活跃不对：%+v", userDays)
	}
	deviceDays, err := st.DailyDeviceActive(ctx, "2026-11-01")
	if err != nil {
		t.Fatalf("daily device active: %v", err)
	}
	if len(deviceDays) != 2 || deviceDays[0].Day.Format(retention.DayLayout) != "2026-11-18" || deviceDays[0].Count != 1 ||
		deviceDays[1].Day.Format(retention.DayLayout) != "2026-11-25" || deviceDays[1].Count != 2 {
		t.Fatalf("每日全设备活跃不对：%+v", deviceDays)
	}
	if total, err := st.DistinctDeviceActiveSince(ctx, "2026-11-01"); err != nil || total != 2 {
		t.Fatalf("全设备去重活跃应为两个安装（匿名安装与只报活跃的登录设备），得到 total=%d err=%v", total, err)
	}
	versions, err := st.DeviceVersionSharesSince(ctx, "2026-11-01")
	if err != nil {
		t.Fatalf("device versions: %v", err)
	}
	if len(versions) != 2 {
		t.Fatalf("区间内全设备版本分布应含 1.0.0 与 1.1.0，不含区间外的 0.9.0：%+v", versions)
	}
	cohorts, err := st.InstallRetentionCohorts(ctx, "2026-11-01")
	if err != nil {
		t.Fatalf("install cohorts: %v", err)
	}
	if len(cohorts) != 1 {
		t.Fatalf("只有 11-18 这一批落在区间内：%+v", cohorts)
	}
	cohort := cohorts[0]
	if cohort.FirstDay.Format(retention.DayLayout) != "2026-11-18" || cohort.Installs != 1 || cohort.Returned7d != 1 || cohort.Returned28d != 1 {
		t.Fatalf("11-25 是第 7 天回访，一周与四周都应算：%+v", cohort)
	}

	if err := st.PruneInstallsBefore(ctx, "2026-05-22"); err != nil {
		t.Fatalf("prune: %v", err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM install_active`).Scan(&installs); err != nil {
		t.Fatalf("count after prune: %v", err)
	}
	if installs != 2 {
		t.Fatalf("保留期外的一行应被删除，留下 2 行，得到 %d", installs)
	}
	if err := st.PruneDeviceActiveBefore(ctx, "2026-05-22"); err != nil {
		t.Fatalf("prune device active: %v", err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM device_active`).Scan(&devices); err != nil {
		t.Fatalf("count device_active after prune: %v", err)
	}
	if devices != 3 {
		t.Fatalf("全设备日活保留期外的一行应被删除，留下 3 行，得到 %d", devices)
	}

	if err := st.DeleteUser(ctx, "u1"); err != nil {
		t.Fatalf("delete user: %v", err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM user_active`).Scan(&users); err != nil {
		t.Fatalf("count after delete: %v", err)
	}
	if users != 0 {
		t.Fatalf("删号之后活跃行应级联删除，剩下 %d", users)
	}
}

// TestPostgresQuotaOverride 核对按账号调整的额度读得到、没有行时用默认值，
// 删号时覆盖行随外键级联删除。
func TestPostgresQuotaOverride(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "quota@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	if _, ok, err := st.DailyLimit(ctx, "u1"); err != nil || ok {
		t.Fatalf("没有覆盖行时应回落到默认值：ok=%v err=%v", ok, err)
	}

	if _, err := st.pool.Exec(ctx, `INSERT INTO llm_quota (user_id, daily_points, note) VALUES ('u1', 5000, '内测')`); err != nil {
		t.Fatalf("insert override: %v", err)
	}
	limit, ok, err := st.DailyLimit(ctx, "u1")
	if err != nil || !ok || limit != 5000 {
		t.Fatalf("覆盖额度没有读到：limit=%d ok=%v err=%v", limit, ok, err)
	}

	if err := st.DeleteUser(ctx, "u1"); err != nil {
		t.Fatalf("delete user: %v", err)
	}
	var rows int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM llm_quota`).Scan(&rows); err != nil {
		t.Fatalf("count llm_quota: %v", err)
	}
	if rows != 0 {
		t.Fatalf("删号之后覆盖行应级联删除，剩下 %d", rows)
	}
}

// TestPgDateRequiresISODay 守住自然日只有一种写法：写错的日期必须报错，不能
// 悄悄落成零值让用量看上去像 0。
func TestPgDateRequiresISODay(t *testing.T) {
	for _, day := range []string{"", "2026-11-15T00:00:00Z", "15/11/2026", "2026-13-01"} {
		if _, err := pgDate(day); err == nil {
			t.Errorf("pgDate(%q) 应当报错", day)
		}
	}
	got, err := pgDate("2026-11-15")
	if err != nil {
		t.Fatalf("pgDate: %v", err)
	}
	if !got.Valid || got.Time.Format("2006-01-02") != "2026-11-15" {
		t.Fatalf("pgDate = %+v", got)
	}
}

// TestPgTimeRejectsZero 守住时间字段不留隐式兜底：零值说明调用方漏了赋值。
func TestPgTimeRejectsZero(t *testing.T) {
	if _, err := pgTime(time.Time{}); err == nil {
		t.Fatal("零值时间应当报错")
	}
	at := time.Date(2026, 11, 15, 9, 0, 0, 0, time.UTC)
	got, err := pgTime(at)
	if err != nil {
		t.Fatalf("pgTime: %v", err)
	}
	if !got.Valid || !got.Time.Equal(at) {
		t.Fatalf("pgTime = %+v", got)
	}
}

// TestPostgresCatalog 核对模型来源与路由的读写：路由整体替换并保持顺序，
// 指向不存在的来源时报 ErrUnknownProvider，来源被路由引用时不能删除，删除
// 模型时路由随外键级联删除。
func TestPostgresCatalog(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	now := time.Now().UTC().Truncate(time.Microsecond)

	if _, err := st.Provider(ctx, "sf"); !errors.Is(err, llmproxy.ErrNotFound) {
		t.Fatalf("不存在的来源应返回 ErrNotFound，得到 %v", err)
	}
	p := llmproxy.ProviderRecord{ID: "sf", Name: "硅基流动", BaseURL: "https://api.siliconflow.cn/v1", Protocol: llmproxy.ProviderProtocolDashScope, APIKeySealed: "v2:xxx", KeyHint: "abcd", Enabled: true, Note: "嵌入", UpdatedAt: now}
	if err := st.PutProvider(ctx, p, nil); err != nil {
		t.Fatalf("put provider: %v", err)
	}
	p.Name = "SiliconFlow"
	if err := st.PutProvider(ctx, p, &now); err != nil {
		t.Fatalf("update provider: %v", err)
	}
	got, err := st.Provider(ctx, "sf")
	if err != nil || got.Name != "SiliconFlow" || got.Protocol != llmproxy.ProviderProtocolDashScope || got.APIKeySealed != "v2:xxx" || got.KeyHint != "abcd" || !got.UpdatedAt.Equal(now.Add(time.Microsecond)) {
		t.Fatalf("provider round trip: %+v %v", got, err)
	}
	if err := st.PutProvider(ctx, llmproxy.ProviderRecord{ID: "ds", BaseURL: "https://api.deepseek.com/v1", Enabled: true, UpdatedAt: now}, nil); err != nil {
		t.Fatalf("put second provider: %v", err)
	}
	if got, err := st.Provider(ctx, "ds"); err != nil || got.Protocol != llmproxy.ProviderProtocolOpenAI {
		t.Fatalf("空协议应回读为 openai：%+v %v", got, err)
	}

	pIn, pCached, pOut := int64(500_000), int64(10_000), int64(2_000_000)
	m := llmproxy.ModelRecord{Name: "zhixin-embed", Kind: llmproxy.KindEmbedding, Enabled: true, Dimensions: 1024, UpdatedAt: now, Routes: []llmproxy.Route{
		{ProviderID: "sf", UpstreamModel: "BAAI/bge-m3", Priority: 0, Weight: 3, MaxBatch: 32, Enabled: true, InputPrice: &pIn},
		{ProviderID: "ds", UpstreamModel: "bge-m3", Priority: 1, Weight: 1, Enabled: false, InputPrice: &pIn, CachedInputPrice: &pCached, OutputPrice: &pOut},
	}}
	if err := st.PutModel(ctx, m, nil); err != nil {
		t.Fatalf("put model: %v", err)
	}
	bad := m
	bad.Routes = []llmproxy.Route{{ProviderID: "missing", UpstreamModel: "x", Weight: 1}}
	if err := st.PutModel(ctx, bad, &now); !errors.Is(err, llmproxy.ErrUnknownProvider) {
		t.Fatalf("指向不存在的来源应报 ErrUnknownProvider，得到 %v", err)
	}
	models, err := st.Models(ctx)
	if err != nil || len(models) != 1 {
		t.Fatalf("models: %v %+v", err, models)
	}
	got2 := models[0]
	if got2.Dimensions != 1024 || len(got2.Routes) != 2 || got2.Routes[0].ProviderID != "sf" || got2.Routes[0].MaxBatch != 32 ||
		got2.Routes[0].InputPrice == nil || *got2.Routes[0].InputPrice != pIn || got2.Routes[0].OutputPrice != nil ||
		got2.Routes[1].Enabled || got2.Routes[1].CachedInputPrice == nil || *got2.Routes[1].CachedInputPrice != pCached ||
		got2.Routes[1].OutputPrice == nil || *got2.Routes[1].OutputPrice != pOut {
		t.Fatalf("事务失败后应保留原来的路由并按顺序读回：%+v", got2)
	}

	if err := st.DeleteProvider(ctx, "sf", nil); !errors.Is(err, llmproxy.ErrProviderInUse) {
		t.Fatalf("被路由引用的来源不能删除，得到 %v", err)
	}
	m.Routes = m.Routes[1:]
	if err := st.PutModel(ctx, m, &now); err != nil {
		t.Fatalf("replace routes: %v", err)
	}
	if err := st.DeleteProvider(ctx, "sf", nil); err != nil {
		t.Fatalf("没有路由引用之后可以删除：%v", err)
	}
	if err := st.DeleteProvider(ctx, "sf", nil); !errors.Is(err, llmproxy.ErrNotFound) {
		t.Fatalf("重复删除应返回 ErrNotFound，得到 %v", err)
	}
	if err := st.DeleteModel(ctx, "zhixin-embed", nil); err != nil {
		t.Fatalf("delete model: %v", err)
	}
	var routes int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM llm_route`).Scan(&routes); err != nil || routes != 0 {
		t.Fatalf("删除模型后路由应级联删除：%d %v", routes, err)
	}
	if err := st.DeleteModel(ctx, "zhixin-embed", nil); !errors.Is(err, llmproxy.ErrNotFound) {
		t.Fatalf("重复删除应返回 ErrNotFound，得到 %v", err)
	}
}

// TestPostgresLockUserDoesNotBlockForeignKeyInsert 守住 Z14 第二项：LockUser 与
// LockUserPassword 使用 FOR NO KEY UPDATE 后，事务一锁住账号行期间，事务二向引用
// app_user 的子表（session）插入仍能获取 KEY SHARE，不会被锁阻塞。
func TestPostgresLockUserDoesNotBlockForeignKeyInsert(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "lock@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	tx1, err := st.pool.Begin(ctx)
	if err != nil {
		t.Fatalf("begin tx1: %v", err)
	}
	defer func() { _ = tx1.Rollback(ctx) }()
	if _, err := st.q.WithTx(tx1).LockUser(ctx, "u1"); err != nil {
		t.Fatalf("LockUser: %v", err)
	}

	tx2, err := st.pool.Begin(ctx)
	if err != nil {
		t.Fatalf("begin tx2: %v", err)
	}
	defer func() { _ = tx2.Rollback(ctx) }()
	if _, err := tx2.Exec(ctx, `SET LOCAL lock_timeout = '1s'`); err != nil {
		t.Fatalf("set lock_timeout: %v", err)
	}
	expires, err := pgTime(time.Now().Add(time.Hour))
	if err != nil {
		t.Fatalf("pgTime: %v", err)
	}
	if err := st.q.WithTx(tx2).CreateSession(ctx, db.CreateSessionParams{
		ID:             "s1",
		UserID:         "u1",
		DeviceName:     "phone",
		AccessHash:     "a1",
		RefreshHash:    "r1",
		AccessExpires:  expires,
		RefreshExpires: expires,
	}); err != nil {
		t.Fatalf("LockUser 不应阻塞子表外键插入: %v", err)
	}
	if err := tx2.Commit(ctx); err != nil {
		t.Fatalf("commit tx2: %v", err)
	}
}

// TestPostgresPruneUserActiveBefore 守住 Z14 第四项：user_active 按保留日期清理，
// 边界当天及之后的记录保留。
func TestPostgresPruneUserActiveBefore(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "userprune@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	for _, day := range []string{"2025-10-13", "2025-10-14", "2026-11-18"} {
		if err := st.MarkUserActive(ctx, "u1", day); err != nil {
			t.Fatalf("mark %s: %v", day, err)
		}
	}
	if err := st.PruneUsersBefore(ctx, "2025-10-14"); err != nil {
		t.Fatalf("prune users: %v", err)
	}
	var count int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM user_active WHERE user_id = $1`, "u1").Scan(&count); err != nil {
		t.Fatalf("count: %v", err)
	}
	if count != 2 {
		t.Fatalf("保留期外的一行应被删除，留下 2 行，得到 %d", count)
	}
}

func TestPostgresCatalogConcurrentWrites(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()
	at := time.Now().UTC().Truncate(time.Microsecond)
	// 两个管理员读到同一版本，每次只能有一个写入者成功。
	compete := func(write func(string) error) {
		t.Helper()
		start := make(chan struct{})
		results := make(chan error, 2)
		for _, name := range []string{"first", "second"} {
			go func() { <-start; results <- write(name) }()
		}
		close(start)
		a, b := <-results, <-results
		if a == nil && errors.Is(b, llmproxy.ErrCatalogConflict) || b == nil && errors.Is(a, llmproxy.ErrCatalogConflict) {
			return
		}
		t.Fatalf("want one write and one conflict, got %v / %v", a, b)
	}
	provider := func(name string, prev *time.Time) error {
		return st.PutProvider(ctx, llmproxy.ProviderRecord{ID: "source", Name: name, BaseURL: "https://example.test/v1", Enabled: true, UpdatedAt: at}, prev)
	}
	compete(func(name string) error { return provider(name, nil) })
	compete(func(name string) error { return provider(name, &at) })
	if err := st.DeleteProvider(ctx, "source", &at); !errors.Is(err, llmproxy.ErrCatalogConflict) {
		t.Fatalf("delete stale source: %v", err)
	}
	model := func(name string, prev *time.Time) error {
		return st.PutModel(ctx, llmproxy.ModelRecord{Name: "shared", Kind: llmproxy.KindChat, Enabled: true, Note: name, UpdatedAt: at, Routes: []llmproxy.Route{
			{ProviderID: "source", UpstreamModel: name, Weight: 1, Enabled: true},
		}}, prev)
	}
	compete(func(name string) error { return model(name, nil) })
	compete(func(name string) error { return model(name, &at) })
	if err := st.DeleteModel(ctx, "shared", &at); !errors.Is(err, llmproxy.ErrCatalogConflict) {
		t.Fatalf("delete stale model: %v", err)
	}
	items, err := st.Models(ctx)
	if err != nil || len(items) != 1 || len(items[0].Routes) != 1 || items[0].Note != items[0].Routes[0].UpstreamModel || !items[0].UpdatedAt.After(at) {
		t.Fatalf("model and routes must be committed together: %+v %v", items, err)
	}
	if err := st.DeleteModel(ctx, "shared", &items[0].UpdatedAt); err != nil {
		t.Fatal(err)
	}
	if err := model("stale", &items[0].UpdatedAt); !errors.Is(err, llmproxy.ErrCatalogConflict) {
		t.Fatalf("stale writer recreated deleted model: %v", err)
	}
}
