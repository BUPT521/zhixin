package pg

import "testing"

// TestFindOutsideQuotes 核对索引定义解析里的定位辅助：只认字符串字面量之外的
// 匹配，字面量里出现的同样文本不算；找不到时返回 -1。
func TestFindOutsideQuotes(t *testing.T) {
	for _, tc := range []struct {
		name   string
		input  string
		needle string
		want   int
	}{
		{"直接命中", "(col) WHERE deleted_at IS NULL", " WHERE ", 5},
		{"字面量里的不算", "(col) WHERE note <> 'a WHERE b' AND x", " WHERE ", 5},
		{"只在字面量里出现", "(col) CHECK (note <> ' WHERE ') AND x", " WHERE ", -1},
		{"没有匹配", "(col, col2)", " WHERE ", -1},
		{"空串", "", " WHERE ", -1},
	} {
		if got := findOutsideQuotes(tc.input, tc.needle); got != tc.want {
			t.Errorf("%s：findOutsideQuotes(%q, %q) = %d，期望 %d", tc.name, tc.input, tc.needle, got, tc.want)
		}
	}
}

// TestParseIndexTail 核对索引定义尾巴的解析：普通索引只有列清单，部分索引带
// 谓词，字面量里的 WHERE 不当作谓词起点，列清单之后有无法解析的内容时报错。
func TestParseIndexTail(t *testing.T) {
	columns, where, err := parseIndexTail("(user_id, created_at DESC)")
	if err != nil || columns != "user_id, created_at desc" || where != "" {
		t.Fatalf("普通索引：columns=%q where=%q err=%v", columns, where, err)
	}
	columns, where, err = parseIndexTail("USING btree (user_id) WHERE deleted_at IS NULL")
	if err != nil || columns != "user_id" || where != "deleted_at is null" {
		t.Fatalf("部分索引：columns=%q where=%q err=%v", columns, where, err)
	}
	columns, where, err = parseIndexTail(`(lower(note)) WHERE note <> 'x WHERE y'`)
	if err != nil || columns != "lower note" || where != "note <> 'x where y'" {
		t.Fatalf("谓词里有字面量：columns=%q where=%q err=%v", columns, where, err)
	}
	if _, _, err := parseIndexTail("user_id"); err == nil {
		t.Fatal("没有列清单时应报错")
	}
	if _, _, err := parseIndexTail("(user_id"); err == nil {
		t.Fatal("括号不配对时应报错")
	}
	if _, _, err := parseIndexTail("(user_id) trailing"); err == nil {
		t.Fatal("列清单之后无法解析的内容应报错")
	}
}
