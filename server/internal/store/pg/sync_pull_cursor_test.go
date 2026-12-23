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

// TestPullPageCursorAndGeneration 核对拉取游标与世代的边界：没有同步状态的账号
// 返回空页；客户端世代比服务端新时返回 ErrGenerationMismatch；游标之后的页按
// limit 分页并给出 HasMore，拉到头之后是空页；旧世代客户端要求重置时从头拉。
func TestPullPageCursorAndGeneration(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "pull@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}

	// 还没有任何同步状态的账号：世代按 1 算，空页而不是错误。
	if state, err := st.State(ctx, "u1"); err != nil || state.Head != 0 || state.Generation != 1 {
		t.Fatalf("空账号状态应为 head=0 generation=1：%+v %v", state, err)
	}
	page, err := st.PullPage(ctx, "u1", 0, 0, 10, 0)
	if err != nil || page.Head != 0 || page.Generation != 1 || len(page.Rows) != 0 || page.HasMore || page.ResetRequired {
		t.Fatalf("空账号应返回空页：%+v %v", page, err)
	}
	// 客户端世代比服务端新：拒绝并带出服务端的头与世代。
	if page, err = st.PullPage(ctx, "u1", 0, 2, 10, 0); !errors.Is(err, syncsvc.ErrGenerationMismatch) {
		t.Fatalf("未来的世代应返回 ErrGenerationMismatch：%+v %v", page, err)
	} else if page.Head != 0 || page.Generation != 1 {
		t.Fatalf("拒绝时应带出服务端状态：%+v", page)
	}

	base := time.Date(2026, 12, 15, 8, 0, 0, 0, time.UTC)
	rows := []syncsvc.RowInput{
		{TableName: api.Tag, RowID: "t1", UpdatedAt: base, Payload: json.RawMessage(`{"id":"t1"}`)},
		{TableName: api.Memory, RowID: "m1", UpdatedAt: base.Add(time.Second), Payload: json.RawMessage(`{"id":"m1"}`)},
		{TableName: api.Tag, RowID: "t2", UpdatedAt: base.Add(2 * time.Second), Payload: json.RawMessage(`{"id":"t2"}`)},
	}
	if pushed, err := st.Push(ctx, "u1", 1, rows, "dev-1"); err != nil || pushed.Head != 3 {
		t.Fatalf("推送三行：%+v %v", pushed, err)
	}

	page, err = st.PullPage(ctx, "u1", 0, 1, 2, 0)
	if err != nil || page.Head != 3 || page.Generation != 1 || page.ResetRequired || !page.HasMore {
		t.Fatalf("第一页：%+v %v", page, err)
	}
	if len(page.Rows) != 2 {
		t.Fatalf("第一页应有两行：%+v", page.Rows)
	}
	if page.Rows[0].RowID != "t1" || page.Rows[0].ServerSeq != 1 || page.Rows[0].TableName != api.Tag {
		t.Fatalf("第一行应是 t1 的序号 1：%+v", page.Rows[0])
	}
	if page.Rows[1].RowID != "m1" || page.Rows[1].ServerSeq != 2 || string(page.Rows[1].Payload) == "" {
		t.Fatalf("第二行应是 m1 的序号 2 并带载荷：%+v", page.Rows[1])
	}

	// 从第二行之后接着拉：只剩一行，HasMore 为 false。
	page, err = st.PullPage(ctx, "u1", 2, 1, 2, 0)
	if err != nil || len(page.Rows) != 1 || page.Rows[0].RowID != "t2" || page.Rows[0].ServerSeq != 3 || page.HasMore {
		t.Fatalf("第二页：%+v %v", page, err)
	}
	// 拉过头：空页，不报错。
	if page, err = st.PullPage(ctx, "u1", 3, 1, 2, 0); err != nil || len(page.Rows) != 0 || page.HasMore || page.Head != 3 {
		t.Fatalf("游标到头之后应是空页：%+v %v", page, err)
	}
	// limit 为 0 时确认不到任何一行，但告知还有更多，调用方不会把空页当成拉到末尾。
	if page, err = st.PullPage(ctx, "u1", 0, 1, 0, 0); err != nil || len(page.Rows) != 0 || !page.HasMore {
		t.Fatalf("limit 为 0 的空页：%+v %v", page, err)
	}
}

// TestPullPageByteBudget 核对按字节预算分页：超出预算的首行需要明确报错，提升预算后分页并置
// HasMore，续页从上一行之后接着给，最后一行之后 HasMore 为 false。
func TestPullPageByteBudget(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "bytes@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	base := time.Date(2026, 12, 15, 8, 0, 0, 0, time.UTC)
	payload := json.RawMessage(`{"v":"` + strings.Repeat("x", 3000) + `"}`)
	rows := make([]syncsvc.RowInput, 0, 3)
	for i, id := range []string{"big1", "big2", "big3"} {
		rows = append(rows, syncsvc.RowInput{
			TableName: api.Memory, RowID: id, UpdatedAt: base.Add(time.Duration(i) * time.Second), Payload: payload,
		})
	}
	if pushed, err := st.Push(ctx, "u1", 1, rows, ""); err != nil || pushed.Head != 3 {
		t.Fatalf("推送大行：%+v %v", pushed, err)
	}

	if page, err := st.PullPage(ctx, "u1", 0, 1, 10, 1000); !errors.Is(err, syncsvc.ErrPullTooLarge) || len(page.Rows) != 0 {
		t.Fatalf("over-budget first row: %d, %v", len(page.Rows), err)
	}
	after := int64(0)
	for want := 1; want <= 3; want++ {
		page, err := st.PullPage(ctx, "u1", after, 1, 10, 3500)
		if err != nil || len(page.Rows) != 1 {
			t.Fatalf("第 %d 页应只给一行：%+v %v", want, page, err)
		}
		if page.HasMore != (want < 3) {
			t.Fatalf("第 %d 页 HasMore 应为 %v：%+v", want, want < 3, page)
		}
		if page.Rows[0].ServerSeq != int64(want) || page.Rows[0].RowID != []string{"big1", "big2", "big3"}[want-1] {
			t.Fatalf("第 %d 页的行不对：%+v", want, page.Rows[0])
		}
		after = page.Rows[0].ServerSeq
	}
	// 预算足够时一次取回全部。
	if page, err := st.PullPage(ctx, "u1", 0, 1, 10, 0); err != nil || len(page.Rows) != 3 || page.HasMore {
		t.Fatalf("不设预算应一次取回三行：%d %v", len(page.Rows), err)
	}
}

// TestPullPageAfterReset 核对重基线之后的拉取：Reset 推进世代并清空行与设备名册，
// 旧世代客户端带着旧游标来拉时得到 ResetRequired 并从第一行重新开始；旧世代推送
// 仍按世代不一致拒绝；标成旧基线的账号读写都返回 ErrLegacyBaseline。
func TestPullPageAfterReset(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "reset@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	base := time.Date(2026, 12, 15, 8, 0, 0, 0, time.UTC)
	if _, err := st.Push(ctx, "u1", 1, []syncsvc.RowInput{
		{TableName: api.Tag, RowID: "old", UpdatedAt: base, Payload: json.RawMessage(`{"id":"old"}`)},
	}, "dev-1"); err != nil {
		t.Fatalf("推送旧行：%v", err)
	}
	if err := st.Reset(ctx, "u1"); err != nil {
		t.Fatalf("reset: %v", err)
	}
	if state, err := st.State(ctx, "u1"); err != nil || state.Head != 0 || state.Generation != 2 {
		t.Fatalf("重置之后应为 head=0 generation=2：%+v %v", state, err)
	}
	if devices, err := st.Devices(ctx, "u1", 10); err != nil || len(devices) != 0 {
		t.Fatalf("重置之后设备名册应清空：%+v %v", devices, err)
	}
	if _, err := st.Push(ctx, "u1", 1, []syncsvc.RowInput{
		{TableName: api.Tag, RowID: "stale", UpdatedAt: base, Payload: json.RawMessage(`{}`)},
	}, ""); !errors.Is(err, syncsvc.ErrGenerationMismatch) {
		t.Fatalf("旧世代推送应被拒绝：%v", err)
	}
	if _, err := st.Push(ctx, "u1", 2, []syncsvc.RowInput{
		{TableName: api.Tag, RowID: "n1", UpdatedAt: base.Add(time.Minute), Payload: json.RawMessage(`{"id":"n1"}`)},
		{TableName: api.Tag, RowID: "n2", UpdatedAt: base.Add(2 * time.Minute), Payload: json.RawMessage(`{"id":"n2"}`)},
	}, "dev-2"); err != nil {
		t.Fatalf("新世代推送：%v", err)
	}

	// 旧世代客户端带着旧游标：要求重置，并从第一行重新给。
	page, err := st.PullPage(ctx, "u1", 1, 1, 10, 0)
	if err != nil || !page.ResetRequired || page.Head != 2 || page.Generation != 2 {
		t.Fatalf("旧世代应要求重置：%+v %v", page, err)
	}
	if len(page.Rows) != 2 || page.Rows[0].RowID != "n1" {
		t.Fatalf("重置后应从头给两行：%+v", page.Rows)
	}
	// 当前世代客户端按自己的游标正常拉取，不要求重置。
	page, err = st.PullPage(ctx, "u1", 2, 2, 10, 0)
	if err != nil || page.ResetRequired || len(page.Rows) != 0 {
		t.Fatalf("当前世代不应重置：%+v %v", page, err)
	}
	// 比服务端新的世代仍然拒绝。
	if _, err := st.PullPage(ctx, "u1", 0, 3, 10, 0); !errors.Is(err, syncsvc.ErrGenerationMismatch) {
		t.Fatalf("更新的世代应被拒绝：%v", err)
	}

	// 标成旧基线的账号：拉取与推送都要求先完成基线迁移。
	if _, err := st.pool.Exec(ctx, `UPDATE sync_account SET legacy_baseline = true WHERE user_id = 'u1'`); err != nil {
		t.Fatalf("mark legacy: %v", err)
	}
	if _, err := st.PullPage(ctx, "u1", 0, 2, 10, 0); !errors.Is(err, syncsvc.ErrLegacyBaseline) {
		t.Fatalf("旧基线账号拉取应返回 ErrLegacyBaseline：%v", err)
	}
	if _, err := st.Push(ctx, "u1", 2, nil, ""); !errors.Is(err, syncsvc.ErrLegacyBaseline) {
		t.Fatalf("旧基线账号推送应返回 ErrLegacyBaseline：%v", err)
	}
}
