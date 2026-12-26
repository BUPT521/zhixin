package pg

import (
	"errors"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

// TestSyncGuardsAndResetNewAccount 覆盖 sync.go 的参数校验、UUID 编解码边界、
// 不存在设备重命名与全新账号调用 Reset。
func TestSyncGuardsAndResetNewAccount(t *testing.T) {
	if _, err := pgUUID("not-a-uuid"); err == nil {
		t.Fatal("非法 UUID 字符串应报错")
	}
	if got := uuidText(pgtype.UUID{}); got != "" {
		t.Fatalf("无效 UUID 应格式化为空串，得到 %q", got)
	}

	st := newTestStore(t)
	ctx := t.Context()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "sync-guard@b.cn"); err != nil {
		t.Fatalf("create account: %v", err)
	}

	// 对尚未建立 sync_account 行的账号执行 Reset，应建行并将 generation 推进到 2。
	if err := st.Reset(ctx, "u1"); err != nil {
		t.Fatalf("Reset new account: %v", err)
	}
	state, err := st.State(ctx, "u1")
	if err != nil {
		t.Fatalf("State after Reset: %v", err)
	}
	if state.Head != 0 || state.Generation != 2 {
		t.Fatalf("Reset 后期望 head=0 generation=2，实际 %+v", state)
	}

	// 零值时间校验。
	if _, err := st.DeleteExpiredRebaselineSessions(ctx, time.Time{}); err == nil {
		t.Fatal("零值 now DeleteExpiredRebaselineSessions 应报错")
	}
	if _, err := st.UnreferencedAttachmentsBefore(ctx, time.Time{}, 10); err == nil {
		t.Fatal("零值 before UnreferencedAttachmentsBefore 应报错")
	}

	// 不存在的设备重命名返回 ErrDeviceNotFound。
	if _, err := st.RenameDevice(ctx, "u1", "missing-dev", "平板"); !errors.Is(err, syncsvc.ErrDeviceNotFound) {
		t.Fatalf("不存在的设备重命名应返回 ErrDeviceNotFound，得到 %v", err)
	}
	// 不存在的账号 TouchDevice 应因外键失败。
	if err := st.TouchDevice(ctx, "no-such-user", "dev1", 0, 0, 43); err == nil {
		t.Fatal("未知账号 TouchDevice 应报外键错误")
	}
}
