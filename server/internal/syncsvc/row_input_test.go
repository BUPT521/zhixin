package syncsvc

import (
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
)

func rawPayload(s string) *json.RawMessage {
	raw := json.RawMessage(s)
	return &raw
}

// TestValidateRowInputAcceptsPartialAndUnknownPayloadKeys 固化服务端载荷校验口径：
// 服务端不按各表列集合校验载荷键，只要求非墓碑行带一个 JSON 对象。因此旧客户端
// 只带老列、新客户端多带新列、未来版本新增未知键都能通过，未知键原样保留，供更新
// 版本的客户端读取（ADR-0154 决定 5 的服务端部分）。
func TestValidateRowInputAcceptsPartialAndUnknownPayloadKeys(t *testing.T) {
	now := time.Date(2026, 12, 20, 8, 0, 0, 0, time.UTC)
	cases := []struct {
		name    string
		payload string
	}{
		{"旧客户端的完整老列", `{"id":"g1","created_at":"2026-12-20T08:00:00.000Z","updated_at":"2026-12-20T08:00:00.000Z","title":"线代"}`},
		{"新客户端多带新列", `{"id":"g1","created_at":"2026-12-20T08:00:00.000Z","updated_at":"2026-12-20T08:00:00.000Z","title":"线代","tags":"[\"特征值\"]","origin_link":null}`},
		{"未来版本未知键", `{"id":"g1","scene":"homework","future_column":{"nested":true,"list":[1,2]}}`},
		{"只带主键的少列载荷", `{"id":"g1"}`},
		{"空对象", `{}`},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := ValidateRowInput(api.SyncRowInput{
				TableName: api.LearningGoal,
				RowId:     "g1",
				UpdatedAt: now,
				Payload:   rawPayload(tc.payload),
			})
			if err != nil {
				t.Fatalf("载荷应通过校验：%v", err)
			}
			// 未知键不能被丢弃、重排或改写，否则新客户端写入的列会在服务端消失。
			if string(got.Payload) != tc.payload {
				t.Fatalf("载荷应原样保留，得到 %s", got.Payload)
			}
		})
	}

	t.Run("首尾空白只裁掉不重排", func(t *testing.T) {
		got, err := ValidateRowInput(api.SyncRowInput{
			TableName: api.LearningGoal,
			RowId:     "g1",
			UpdatedAt: now,
			Payload:   rawPayload("  {\"id\":\"g1\", \"title\":\"线代\"}  "),
		})
		if err != nil || string(got.Payload) != `{"id":"g1", "title":"线代"}` {
			t.Fatalf("裁剪空白后应保留对象内部字节：%q %v", got.Payload, err)
		}
	})
}

// TestValidateRowInputAcceptsOnlyCurrentSyncTables 核对 SyncTable 收窄到 schema 42 的
// 9 张同步业务表之后，这 9 张表名（按拓扑依赖序）全部通过校验；服务端只认这一份表名
// 清单，DDL 与业务行载荷不参与校验（ADR-0154、ADR-0155）。
func TestValidateRowInputAcceptsOnlyCurrentSyncTables(t *testing.T) {
	now := time.Date(2026, 12, 20, 8, 0, 0, 0, time.UTC)
	tables := []api.SyncTable{
		api.LearningGoal, api.Material, api.MaterialPage, api.Question,
		api.Attempt, api.Conversation, api.Message, api.PlanItem, api.Memory,
	}
	for _, table := range tables {
		t.Run(string(table), func(t *testing.T) {
			if _, err := ValidateRowInput(api.SyncRowInput{
				TableName: table,
				RowId:     "r1",
				UpdatedAt: now,
				Payload:   rawPayload(`{"id":"r1"}`),
			}); err != nil {
				t.Fatalf("现行同步表 %q 应通过校验：%v", table, err)
			}
		})
	}
}

// TestValidateRowInputRejectsDroppedTables 核对 schema 42 删除的三张表名不再被接受：
// 客户端只有 9 张同步表，旧客户端仍推送 knowledge_tag、question_tag 或 study_log 的
// 整行时按未知表名返回 400 invalid_request，逼它随同版升级，而不是把已删除的表写进
// 云端（ADR-0001 开发阶段不向下兼容、ADR-0154 决定 6）。
func TestValidateRowInputRejectsDroppedTables(t *testing.T) {
	now := time.Date(2026, 12, 20, 8, 0, 0, 0, time.UTC)
	for _, table := range []api.SyncTable{"knowledge_tag", "question_tag", "study_log"} {
		t.Run(string(table), func(t *testing.T) {
			_, err := ValidateRowInput(api.SyncRowInput{
				TableName: table,
				RowId:     "r1",
				UpdatedAt: now,
				Payload:   rawPayload(`{"id":"r1"}`),
			})
			if !errors.Is(err, ErrInvalid) {
				t.Fatalf("已删除的表名 %q 应返回 ErrInvalid，得到 %v", table, err)
			}
		})
	}
}

// TestValidateRowInputRejectsMissingRequiredFields 核对必需字段缺失一律拒绝：
// 表名、主键与更新时间是传输层必需列，非墓碑行还必须有 JSON 对象载荷；校验只
// 盯这些必需项，拒绝原因不指向任何业务列。
func TestValidateRowInputRejectsMissingRequiredFields(t *testing.T) {
	now := time.Date(2026, 12, 20, 8, 0, 0, 0, time.UTC)
	valid := func() api.SyncRowInput {
		return api.SyncRowInput{
			TableName: api.LearningGoal,
			RowId:     "g1",
			UpdatedAt: now,
			Payload:   rawPayload(`{"id":"g1"}`),
		}
	}
	cases := []struct {
		name  string
		build func() api.SyncRowInput
	}{
		{"未知表名", func() api.SyncRowInput {
			in := valid()
			in.TableName = api.SyncTable("dropped_table")
			return in
		}},
		{"空主键", func() api.SyncRowInput {
			in := valid()
			in.RowId = "   "
			return in
		}},
		{"超长主键", func() api.SyncRowInput {
			in := valid()
			in.RowId = strings.Repeat("a", maxRowIDBytes+1)
			return in
		}},
		{"缺少更新时间", func() api.SyncRowInput {
			in := valid()
			in.UpdatedAt = time.Time{}
			return in
		}},
		{"活跃行缺少载荷", func() api.SyncRowInput {
			in := valid()
			in.Payload = nil
			return in
		}},
		{"载荷不是对象", func() api.SyncRowInput {
			in := valid()
			in.Payload = rawPayload(`["id"]`)
			return in
		}},
		{"载荷为标量", func() api.SyncRowInput {
			in := valid()
			in.Payload = rawPayload(`"id"`)
			return in
		}},
		{"载荷非法 JSON", func() api.SyncRowInput {
			in := valid()
			in.Payload = rawPayload(`{"id":`)
			return in
		}},
		{"载荷为空字节", func() api.SyncRowInput {
			in := valid()
			in.Payload = rawPayload("   ")
			return in
		}},
		{"墓碑时间为零", func() api.SyncRowInput {
			in := valid()
			zero := time.Time{}
			in.DeletedAt = &zero
			return in
		}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := ValidateRowInput(tc.build()); !errors.Is(err, ErrInvalid) {
				t.Fatalf("缺少必需字段应返回 ErrInvalid，得到 %v", err)
			}
		})
	}

	t.Run("单行载荷超上限", func(t *testing.T) {
		in := valid()
		in.Payload = rawPayload(`{"x":"` + strings.Repeat("a", MaxRowBytes) + `"}`)
		if _, err := ValidateRowInput(in); !errors.Is(err, ErrPushTooLarge) {
			t.Fatalf("超上限应返回 ErrPushTooLarge，得到 %v", err)
		}
	})
}

// TestValidateRowInputTombstoneDropsPayload 核对墓碑语义优先：带删除标记的行
// 整行按墓碑处理，即使请求里还带着载荷也直接丢弃，不做列校验也不与历史载荷合并。
func TestValidateRowInputTombstoneDropsPayload(t *testing.T) {
	now := time.Date(2026, 12, 20, 8, 0, 0, 0, time.UTC)
	deleted := now.Add(time.Minute)
	// 墓碑请求带上旧正文与未知键，都应被丢弃而不是合并进墓碑。
	got, err := ValidateRowInput(api.SyncRowInput{
		TableName: api.LearningGoal,
		RowId:     "g1",
		UpdatedAt: deleted,
		DeletedAt: &deleted,
		Payload:   rawPayload(`{"id":"g1","title":"墓碑前的正文","future_column":1}`),
	})
	if err != nil {
		t.Fatalf("墓碑行应通过校验：%v", err)
	}
	if got.Payload != nil {
		t.Fatalf("墓碑行的载荷应被丢弃，得到 %s", got.Payload)
	}
	if got.DeletedAt == nil || !got.DeletedAt.Equal(deleted) {
		t.Fatalf("墓碑时间应保留：%v", got.DeletedAt)
	}
}

// TestValidateRowInputNormalizesTimestamps 核对时间戳统一转成 UTC 并截断到微秒，
// 与 PostgreSQL TIMESTAMPTZ 精度对齐；LWW 比较依赖这个规范化结果。
func TestValidateRowInputNormalizesTimestamps(t *testing.T) {
	zone := time.FixedZone("UTC+8", 8*60*60)
	at := time.Date(2026, 12, 20, 16, 0, 0, 123456789, zone)
	got, err := ValidateRowInput(api.SyncRowInput{
		TableName: api.LearningGoal,
		RowId:     "g1",
		UpdatedAt: at,
		Payload:   rawPayload(`{}`),
	})
	if err != nil {
		t.Fatalf("校验失败：%v", err)
	}
	want := time.Date(2026, 12, 20, 8, 0, 0, 123456000, time.UTC)
	if !got.UpdatedAt.Equal(want) || got.UpdatedAt.Location() != time.UTC {
		t.Fatalf("更新时间应转 UTC 截断到微秒，得到 %v", got.UpdatedAt)
	}
}

func TestValidateRowInputRejectsNullBytesAndEscapes(t *testing.T) {
	now := time.Date(2026, 12, 20, 8, 0, 0, 0, time.UTC)
	if _, err := ValidateRowInput(api.SyncRowInput{
		TableName: api.LearningGoal, RowId: "g\x001", UpdatedAt: now, Payload: rawPayload(`{}`),
	}); !errors.Is(err, ErrInvalid) {
		t.Fatalf("含 NUL 的 row_id 应被拒绝，得到 %v", err)
	}
	if _, err := ValidateRowInput(api.SyncRowInput{
		TableName: api.LearningGoal, RowId: "g1", UpdatedAt: now, Payload: rawPayload(`{"t":"a\u0000b"}`),
	}); !errors.Is(err, ErrInvalid) {
		t.Fatalf("含未转义 \\u0000 的载荷应被拒绝，得到 %v", err)
	}
	if _, err := ValidateRowInput(api.SyncRowInput{
		TableName: api.LearningGoal, RowId: "g1", UpdatedAt: now, Payload: rawPayload(`{"t":"a\\u0000b"}`),
	}); err != nil {
		t.Fatalf("字面量 \\\\u0000 应通过校验，得到 %v", err)
	}
	badDev := "dev\x001"
	if _, ok := ValidateDeviceID(&badDev); ok {
		t.Fatal("含 NUL 的 device_id 应被拒绝")
	}
	if _, ok := ValidateAlias("my\x00phone"); ok {
		t.Fatal("含 NUL 的 alias 应被拒绝")
	}
}
