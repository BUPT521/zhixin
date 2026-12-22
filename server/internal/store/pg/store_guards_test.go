package pg

import (
	"bytes"
	"errors"
	"log/slog"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/backup"
	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

// TestOpenAndPoolOptionsGuards 覆盖 Open 缺对象存储/坏连接串拒绝，以及
// applyPoolOptions 的 MinConns 钳制与亚毫秒超时下限。
func TestOpenAndPoolOptionsGuards(t *testing.T) {
	ctx := t.Context()
	if _, err := Open(ctx, "postgresql://127.0.0.1:1/db", Options{}); err == nil {
		t.Fatal("缺少 Objects 时 Open 应报错")
	}
	if _, err := Open(ctx, "://bad-dsn", Options{Objects: objectstore.NewMemory()}); err == nil {
		t.Fatal("非法连接串 Open 应报错")
	}
	cfg, err := pgxpool.ParseConfig("postgresql://user@127.0.0.1:5432/db")
	if err != nil {
		t.Fatalf("ParseConfig: %v", err)
	}
	cfg.ConnConfig.RuntimeParams = nil
	applyPoolOptions(cfg, Options{
		MaxConns:          3,
		MinConns:          10,
		StatementTimeout:  500 * time.Microsecond,
		LockTimeout:       0,
		MaxConnLifetime:   time.Minute,
		MaxConnIdleTime:   time.Second,
		HealthCheckPeriod: 5 * time.Second,
	})
	if cfg.MinConns != 3 {
		t.Fatalf("MinConns 应被钳制到 MaxConns=3，实际 %d", cfg.MinConns)
	}
	if cfg.ConnConfig.RuntimeParams["statement_timeout"] != "1" {
		t.Fatalf("亚毫秒超时应向上取整为 1ms，实际 %q", cfg.ConnConfig.RuntimeParams["statement_timeout"])
	}
	if _, ok := cfg.ConnConfig.RuntimeParams["lock_timeout"]; ok {
		t.Fatal("0 超时不应写入 RuntimeParams")
	}
	var nilLogStore Store
	if nilLogStore.logger() != slog.Default() {
		t.Fatal("s.log 为 nil 时 logger() 应回退到 slog.Default()")
	}
	if got := mapObjectErr(objectstore.ErrNotFound); !errors.Is(got, blobs.ErrNotFound) {
		t.Fatalf("mapObjectErr(ErrNotFound) 应返回 blobs.ErrNotFound，得到 %v", got)
	}
	sentinel := errors.New("boom")
	if got := mapObjectErr(sentinel); !errors.Is(got, sentinel) {
		t.Fatalf("mapObjectErr 应原样返回未知错误，得到 %v", got)
	}
}

// TestStoreBackupBlobRetentionAndMigrateGuards 覆盖 store.go、backup.go、blob.go、
// retention.go 与 migrate.go 的时间参数保护、对象删除隔离与重复建表错误。
func TestStoreBackupBlobRetentionAndMigrateGuards(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()
	now := time.Now().UTC().Truncate(time.Microsecond)

	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "sg1@b.cn"); err != nil {
		t.Fatalf("create u1: %v", err)
	}
	if err := createAccount(ctx, st, auth.User{ID: "u2", PasswordHash: "h"}, "sg2@b.cn"); err != nil {
		t.Fatalf("create u2: %v", err)
	}

	// store.go: 零值时间校验与 UserByIdentifier 不存在分支。
	if _, err := st.UserByIdentifier(ctx, auth.KindEmail, "missing@b.cn"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("不存在的登录方式应返回 ErrNotFound，得到 %v", err)
	}
	if err := st.PruneExpired(ctx, time.Time{}, now); err == nil {
		t.Fatal("零值 now PruneExpired 应报错")
	}
	if err := st.PruneExpired(ctx, now, time.Time{}); err == nil {
		t.Fatal("零值 usedBefore PruneExpired 应报错")
	}
	if _, err := st.PruneUnverified(ctx, time.Time{}); err == nil {
		t.Fatal("零值 before PruneUnverified 应报错")
	}
	if err := st.ResetPassword(ctx, auth.PasswordReset{UserID: "u1"}); err == nil {
		t.Fatal("零值 Now ResetPassword 应报错")
	}
	if err := st.PutCode(ctx, auth.Code{Purpose: auth.PurposeResetPassword, Kind: auth.KindEmail, Identifier: "sg1@b.cn"}); err == nil {
		t.Fatal("零值 ExpiresAt PutCode 应报错")
	}

	// backup.go: FilterLiveKeys 全是非法键、DeleteAll 清理目标账号行与孤儿且不影响他人。
	if live, err := st.FilterLiveKeys(ctx, []string{"not-a-backup-key"}); err != nil || len(live) != 0 {
		t.Fatalf("非法键 FilterLiveKeys 应返回空集合，得到 %+v %v", live, err)
	}
	if err := st.Put(ctx, "u1", backup.Meta{ID: "b1", SHA256: strings.Repeat("a", 64), Size: 3, SchemaVersion: 43, CreatedAt: now}, bytes.NewReader([]byte("zip")), 3); err != nil {
		t.Fatalf("put b1: %v", err)
	}
	if err := st.Put(ctx, "u2", backup.Meta{ID: "b2", SHA256: strings.Repeat("b", 64), Size: 3, SchemaVersion: 43, CreatedAt: now}, bytes.NewReader([]byte("zip")), 3); err != nil {
		t.Fatalf("put b2: %v", err)
	}
	if err := st.DeleteAll(ctx, "u1"); err != nil {
		t.Fatalf("DeleteAll u1: %v", err)
	}
	if list, err := st.List(ctx, "u1"); err != nil || len(list) != 0 {
		t.Fatalf("u1 备份应全部清空: %+v %v", list, err)
	}
	if list, err := st.List(ctx, "u2"); err != nil || len(list) != 1 {
		t.Fatalf("u2 备份不应受影响: %+v %v", list, err)
	}

	// blob.go: DeleteUser 清附件但保留账号行，以及零值时间校验。
	bs := NewBlobStore(st)
	sha1 := strings.Repeat("1", 64)
	if _, err := bs.Reserve(ctx, "u1", sha1, 4, 1024); err != nil {
		t.Fatalf("reserve u1: %v", err)
	}
	if err := bs.Save(ctx, "u1", sha1, 4, bytes.NewReader([]byte("data"))); err != nil {
		t.Fatalf("save u1: %v", err)
	}
	if err := bs.DeleteUser(ctx, "u1"); err != nil {
		t.Fatalf("DeleteUser: %v", err)
	}
	if used, err := bs.Used(ctx, "u1"); err != nil || used != 0 {
		t.Fatalf("DeleteUser 后已用字节应为 0，得到 %d %v", used, err)
	}
	if _, err := st.UserByID(ctx, "u1"); err != nil {
		t.Fatalf("BlobStore.DeleteUser 不应删除账号行: %v", err)
	}
	if _, err := bs.StaleAttachmentRows(ctx, time.Time{}, 5); err == nil {
		t.Fatal("零值 before StaleAttachmentRows 应报错")
	}
	if _, err := bs.DropAttachmentRow(ctx, blobs.AttachmentRow{UserID: "u1", SHA256: sha1}); err == nil {
		t.Fatal("零值 ProbeAt DropAttachmentRow 应报错")
	}

	// retention.go: 非法日期与空功能位保护。
	if err := st.RecordInstallActive(ctx, "h1", "bad-day", "1.0", "android", nil); err == nil {
		t.Fatal("非法日期 RecordInstallActive 应报错")
	}
	if err := st.MarkInstallFeatures(ctx, "h1", "bad-day", nil); err != nil {
		t.Fatalf("空 features MarkInstallFeatures 应在解析日期前返回 nil，得到 %v", err)
	}
	if err := st.MarkInstallFeatures(ctx, "h1", "bad-day", []string{"chat"}); err == nil {
		t.Fatal("非法日期 MarkInstallFeatures 应报错")
	}
	if err := st.MarkUserActive(ctx, "u1", "bad-day"); err == nil {
		t.Fatal("非法日期 MarkUserActive 应报错")
	}

	// migrate.go: 已建表的库再次 ApplySchema 应报错；重复 Migrate 应幂等返回 0。
	if err := st.ApplySchema(ctx); err == nil || !strings.Contains(err.Error(), "建表失败") {
		t.Fatalf("重复 ApplySchema 应报错，得到 %v", err)
	}
	if ran, err := st.Migrate(ctx); err != nil || ran != 0 {
		t.Fatalf("已最新的库重复 Migrate 应返回 (0, nil)，得到 %d %v", ran, err)
	}
}
