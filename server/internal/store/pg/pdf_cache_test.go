package pg

import (
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

func TestPDFPageCacheExpiryAndOwnership(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()
	cache := NewBlobStore(st)
	sha := strings.Repeat("a", 64)
	if _, err := st.pool.Exec(ctx, `INSERT INTO app_user(id,password_hash) VALUES ('u','h')`); err != nil {
		t.Fatal(err)
	}
	save := func() error {
		return cache.SavePDFPages(ctx, "u", sha, "profile1", []llmproxy.CachedPDFPage{{Number: 5, Content: "正文", Label: "标签", Image: []byte("scan")}})
	}
	if err := save(); err == nil {
		t.Fatal("missing attachment accepted")
	}
	if _, err := cache.Reserve(ctx, "u", sha, 20, 1000); err != nil {
		t.Fatal(err)
	}
	if err := save(); err != nil {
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
	if _, err := st.pool.Exec(ctx, `UPDATE pdf_page_cache SET expires_at=now()-interval '1 second'`); err != nil {
		t.Fatal(err)
	}
	check("profile1", 0)
	if err := save(); err != nil {
		t.Fatal(err)
	}
	check("profile1", 1)
	if _, err := st.pool.Exec(ctx, `UPDATE pdf_page_cache SET expires_at=now()-interval '1 second'`); err != nil {
		t.Fatal(err)
	}
	if err := cache.PrunePDFPages(ctx); err != nil {
		t.Fatal(err)
	}
	var n int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM pdf_page_cache`).Scan(&n); err != nil || n != 0 {
		t.Fatalf("prune: %d %v", n, err)
	}
	if err := save(); err != nil {
		t.Fatal(err)
	}
	if err := st.DeleteUser(ctx, "u"); err != nil {
		t.Fatal(err)
	}
	check("profile1", 0)
}
