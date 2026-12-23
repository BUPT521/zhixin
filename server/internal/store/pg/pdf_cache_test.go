package pg

import (
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

func TestPDFPageCacheSharedWithoutOwnerOrExpiry(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()
	cache := NewBlobStore(st)
	sha := strings.Repeat("a", 64)
	if _, err := st.pool.Exec(ctx, `INSERT INTO app_user(id,password_hash) VALUES ('u','h')`); err != nil {
		t.Fatal(err)
	}
	if _, err := cache.Reserve(ctx, "u", sha, 20, 1000); err != nil {
		t.Fatal(err)
	}
	save := func(content string) error {
		return cache.SavePDFPages(ctx, sha, "profile1", []llmproxy.CachedPDFPage{{Number: 5, Content: content, Label: "标签", Image: []byte("scan")}})
	}
	if err := save("正文"); err != nil {
		t.Fatal(err)
	}
	// 重复写入同一 (sha256, profile, page_no) 保持 DO NOTHING，不覆盖已有结果。
	if err := save("新正文"); err != nil {
		t.Fatal(err)
	}
	check := func(profile string, want int) {
		t.Helper()
		pages, err := cache.ReadPDFPages(ctx, sha, profile, 1, 5)
		if err != nil || len(pages) != want {
			t.Fatalf("read %s: %+v %v", profile, pages, err)
		}
		if want == 1 && (pages[0].Number != 5 || pages[0].Content != "正文" || pages[0].Label != "标签" || string(pages[0].Image) != "scan") {
			t.Fatal(pages)
		}
	}
	check("profile1", 1)
	check("profile2", 0)
	// created_at 由数据库默认填入。
	var hasCreatedAt bool
	if err := st.pool.QueryRow(ctx, `SELECT created_at IS NOT NULL FROM pdf_page_cache WHERE sha256 = $1 AND profile = 'profile1' AND page_no = 5`, sha).Scan(&hasCreatedAt); err != nil || !hasCreatedAt {
		t.Fatalf("created_at should be set: %v %v", hasCreatedAt, err)
	}
	// 删除来源账号及其附件后，共享解析结果仍保留并可读取。
	if err := st.DeleteUser(ctx, "u"); err != nil {
		t.Fatal(err)
	}
	check("profile1", 1)
}
