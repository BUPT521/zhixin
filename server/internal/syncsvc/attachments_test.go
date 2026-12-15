package syncsvc

import (
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
)

// TestReferencedHashesFromRowsCoversDeclaredColumns 守住 docs/01 第 1 章列出的
// 四列附件引用：material.source_file_hash、material_page.image_hash、
// question.image_hashes_json 与 message.image_hashes_json。题干图片曾经漏扫，
// 会被未引用附件回收当成孤儿删掉；这里把四列都作为正例，墓碑与声明之外的
// 表作为反例。
func TestReferencedHashesFromRowsCoversDeclaredColumns(t *testing.T) {
	now := time.Date(2026, 12, 16, 0, 0, 0, 0, time.UTC)
	shaSource := strings.Repeat("1", 64)
	shaPage := strings.Repeat("2", 64)
	shaQuestion := strings.Repeat("3", 64)
	shaMessage := strings.Repeat("4", 64)
	shaTombstone := strings.Repeat("5", 64)

	row := func(table api.SyncTable, payload string) Row {
		return Row{
			TableName: table,
			UpdatedAt: now,
			Payload:   []byte(payload),
		}
	}
	tombstone := row(api.Question, `{"image_hashes_json":"[\"`+shaTombstone+`\"]"}`)
	deleted := now
	tombstone.DeletedAt = &deleted

	rows := map[RowKey]Row{
		{"material", "m1"}: row(api.Material, `{"source_file_hash":"`+shaSource+`"}`),
		{"material_page", "p1"}: row(api.MaterialPage,
			`{"image_hash":"`+shaPage+`"}`),
		{"question", "q1"}: row(api.Question,
			`{"image_hashes_json":"[\"`+shaQuestion+`\"]"}`),
		{"message", "g1"}: row(api.Message,
			`{"image_hashes_json":"[\"`+shaMessage+`\"]"}`),
		{"question", "q2"}: tombstone,
		// attempt 在 1.0.0 结构里没有附件列；即使载荷里出现哈希形状文本，
		// 也不应计入引用。
		{"attempt", "a1"}: row(api.Attempt,
			`{"image_hashes_json":"[\"`+strings.Repeat("6", 64)+`\"]"}`),
	}

	refs := ReferencedHashesFromRows(rows)
	for _, sha := range []string{shaSource, shaPage, shaQuestion, shaMessage} {
		if !refs[sha] {
			t.Errorf("四列引用中的 %s 应计入引用", sha[:8])
		}
	}
	if refs[shaTombstone] {
		t.Error("墓碑行的旧载荷不应计入引用")
	}
	if refs[strings.Repeat("6", 64)] {
		t.Error("attempt 不在四列附件引用之内，不应计入引用")
	}
}
