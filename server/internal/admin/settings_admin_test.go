package admin

import (
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"testing/synctest"

	"github.com/BUPT521/zhixin/server/internal/api"
)

// 在发出响应头时检查锁，避免用网络延迟或超时判断请求是否相互阻塞。
type settingsWriter struct {
	*httptest.ResponseRecorder
	mu *sync.Mutex
	t  *testing.T
}

func (w settingsWriter) WriteHeader(status int) {
	if !w.mu.TryLock() {
		w.t.Errorf("发送 %d 响应时仍占用设置锁", status)
	} else {
		w.mu.Unlock()
	}
	w.ResponseRecorder.WriteHeader(status)
}

// TestSettingsAdminGetPrefersStoredValue 覆盖读取设置：库里有可解析的行时以库为
// 准，没有或解析不了时退回运行时生效的清单，空清单回空数组。
func TestSettingsAdminGetPrefersStoredValue(t *testing.T) {
	cases := []struct {
		name    string
		store   SettingStore
		domains []string
		want    []string
	}{
		{"没有存储时取运行时清单", nil, []string{"a.example.test"}, []string{"a.example.test"}},
		{"运行时清单为空回空数组", nil, nil, []string{}},
		{"库里的清单优先", &stubSettingStore{raw: "b.example.test,@c.example.test", ok: true},
			[]string{"a.example.test"}, []string{"b.example.test", "c.example.test"}},
		{"库里不限制后缀", &stubSettingStore{raw: "*", ok: true},
			[]string{"a.example.test"}, []string{}},
		{"库里的值解析不了时退回运行时清单", &stubSettingStore{raw: "bad domain", ok: true},
			[]string{"a.example.test"}, []string{"a.example.test"}},
		{"库里没有这一行时取运行时清单", &stubSettingStore{ok: false},
			[]string{"a.example.test"}, []string{"a.example.test"}},
	}
	for _, tc := range cases {
		admin := NewSettingsAdmin(tc.store, &stubDomains{domains: tc.domains}, 1024, discardLog())
		rec := httptest.NewRecorder()
		admin.Get(settingsWriter{rec, &admin.mu, t}, httptest.NewRequest(http.MethodGet, "/admin/v1/settings", nil))
		if rec.Code != http.StatusOK {
			t.Fatalf("%s：应回 200，得到 %d %s", tc.name, rec.Code, rec.Body.String())
		}
		got := decodeBody[api.AdminSettings](t, rec)
		if len(got.RegisterEmailDomains) != len(tc.want) {
			t.Fatalf("%s：清单应为 %v，得到 %v", tc.name, tc.want, got.RegisterEmailDomains)
		}
		for i := range tc.want {
			if got.RegisterEmailDomains[i] != tc.want[i] {
				t.Fatalf("%s：清单应为 %v，得到 %v", tc.name, tc.want, got.RegisterEmailDomains)
			}
		}
	}
}

// TestSettingsAdminGetReportsStoreFailure 核对读取动态配置失败回 500 internal。
func TestSettingsAdminGetReportsStoreFailure(t *testing.T) {
	admin := NewSettingsAdmin(&stubSettingStore{getErr: errors.New("pg: boom")},
		&stubDomains{domains: []string{"a.example.test"}}, 1024, discardLog())
	rec := httptest.NewRecorder()
	admin.Get(settingsWriter{rec, &admin.mu, t}, httptest.NewRequest(http.MethodGet, "/admin/v1/settings", nil))
	if rec.Code != http.StatusInternalServerError || problemCodeOf(t, rec) != "internal" {
		t.Fatalf("应回 500 internal，得到 %d %s", rec.Code, rec.Body.String())
	}
}

// TestSettingsAdminPutValidatesDomains 覆盖保存设置的校验：字段缺失、域名不合法
// 与条数超上限都在写入之前拒绝。
func TestSettingsAdminPutValidatesDomains(t *testing.T) {
	tooMany := make([]string, 0, 201)
	for i := 0; i < 201; i++ {
		tooMany = append(tooMany, fmt.Sprintf("host%d.example.test", i))
	}
	cases := []struct {
		name string
		body string
	}{
		{"请求体不是 JSON", `broken`},
		{"字段缺失", `{}`},
		{"字段为 null", `{"register_email_domains":null}`},
		{"域名不合法", `{"register_email_domains":["bad domain"]}`},
		{"条数超上限", `{"register_email_domains":["` + strings.Join(tooMany, `","`) + `"]}`},
	}
	for _, tc := range cases {
		store := &stubSettingStore{}
		domains := &stubDomains{}
		admin := NewSettingsAdmin(store, domains, 1<<20, discardLog())
		rec := httptest.NewRecorder()
		admin.Put(rec, httptest.NewRequest(http.MethodPut, "/admin/v1/settings", strings.NewReader(tc.body)))
		if rec.Code != http.StatusBadRequest || problemCodeOf(t, rec) != "invalid_request" {
			t.Fatalf("%s：应回 400 invalid_request，得到 %d %s", tc.name, rec.Code, rec.Body.String())
		}
		if store.saved != "" || domains.calls != 0 {
			t.Fatalf("%s：校验失败时不应写库或热生效", tc.name)
		}
	}
}

// TestSettingsAdminPutSavesAndApplies 覆盖保存设置：域名去重且转小写、`*` 与
// 空数组都表示不限制，写库的编码与热生效的清单随之一致。
func TestSettingsAdminPutSavesAndApplies(t *testing.T) {
	cases := []struct {
		name    string
		body    string
		saved   string
		applied []string
	}{
		{"普通清单", `{"register_email_domains":["@A.example.test","b.example.test","a.example.test"]}`,
			"a.example.test,b.example.test", []string{"a.example.test", "b.example.test"}},
		{"星号表示不限制", `{"register_email_domains":["*"]}`, "*", []string{}},
		{"空数组表示不限制", `{"register_email_domains":[]}`, "*", []string{}},
	}
	for _, tc := range cases {
		store := &stubSettingStore{}
		domains := &stubDomains{}
		admin := NewSettingsAdmin(store, domains, 1<<20, discardLog())
		rec := httptest.NewRecorder()
		admin.Put(settingsWriter{rec, &admin.mu, t}, httptest.NewRequest(http.MethodPut, "/admin/v1/settings", strings.NewReader(tc.body)))
		if rec.Code != http.StatusOK {
			t.Fatalf("%s：应回 200，得到 %d %s", tc.name, rec.Code, rec.Body.String())
		}
		if store.saved != tc.saved {
			t.Fatalf("%s：写库编码应为 %q，得到 %q", tc.name, tc.saved, store.saved)
		}
		if domains.calls != 1 {
			t.Fatalf("%s：应热生效一次，得到 %d 次", tc.name, domains.calls)
		}
		if len(domains.domains) != len(tc.applied) {
			t.Fatalf("%s：热生效清单应为 %v，得到 %v", tc.name, tc.applied, domains.domains)
		}
		got := decodeBody[api.AdminSettings](t, rec)
		if len(got.RegisterEmailDomains) != len(tc.applied) {
			t.Fatalf("%s：响应清单应为 %v，得到 %v", tc.name, tc.applied, got.RegisterEmailDomains)
		}
	}
}

// TestSettingsAdminPutPersistsWithoutStore 核对没有配置存储时仍热生效，不写库也
// 不报错。
func TestSettingsAdminPutPersistsWithoutStore(t *testing.T) {
	domains := &stubDomains{}
	admin := NewSettingsAdmin(nil, domains, 1<<20, discardLog())
	rec := httptest.NewRecorder()
	admin.Put(rec, httptest.NewRequest(http.MethodPut, "/admin/v1/settings",
		strings.NewReader(`{"register_email_domains":["a.example.test"]}`)))
	if rec.Code != http.StatusOK {
		t.Fatalf("没有存储时应回 200，得到 %d %s", rec.Code, rec.Body.String())
	}
	if domains.calls != 1 || len(domains.domains) != 1 || domains.domains[0] != "a.example.test" {
		t.Fatalf("没有存储时也应热生效：%+v", domains)
	}
}

// TestSettingsAdminPutReportsStoreFailure 核对写库失败回 500，且不热生效。
func TestSettingsAdminPutReportsStoreFailure(t *testing.T) {
	domains := &stubDomains{}
	admin := NewSettingsAdmin(&stubSettingStore{setErr: errors.New("pg: boom")}, domains, 1<<20, discardLog())
	rec := httptest.NewRecorder()
	admin.Put(settingsWriter{rec, &admin.mu, t}, httptest.NewRequest(http.MethodPut, "/admin/v1/settings",
		strings.NewReader(`{"register_email_domains":["a.example.test"]}`)))
	if rec.Code != http.StatusInternalServerError || problemCodeOf(t, rec) != "internal" {
		t.Fatalf("应回 500 internal，得到 %d %s", rec.Code, rec.Body.String())
	}
	if domains.calls != 0 {
		t.Fatalf("写库失败时不应热生效，得到 %d 次", domains.calls)
	}
}

type delayedDomains struct {
	stubDomains
	ready chan struct{}
}

func (d *delayedDomains) SetRegisterEmailDomains(v []string) {
	if v[0] == "first.example" {
		<-d.ready
	}
	d.stubDomains.SetRegisterEmailDomains(v)
}
func TestSettingsSerializePersistenceAndApply(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		store := &stubSettingStore{}
		domains := &delayedDomains{ready: make(chan struct{})}
		a := NewSettingsAdmin(store, domains, 1024, discardLog())
		put := func(s string) {
			w := httptest.NewRecorder()
			a.Put(w, httptest.NewRequest("PUT", "/admin/v1/settings", strings.NewReader(fmt.Sprintf("{\"register_email_domains\":[%q]}", s))))
			if w.Code != 200 {
				t.Errorf("save: %d", w.Code)
			}
		}
		go put("first.example")
		synctest.Wait()
		if a.mu.TryLock() {
			a.mu.Unlock()
			t.Error("settings update lock released before apply")
		}
		close(domains.ready)
		go put("second.example")
		synctest.Wait()
		if store.saved != "second.example" || domains.RegisterEmailDomains()[0] != store.saved {
			t.Fatalf("stored %q, applied %v", store.saved, domains.RegisterEmailDomains())
		}
	})
}

func TestSettingsRejectStaleDomains(t *testing.T) {
	store, domains := &stubSettingStore{}, &stubDomains{}
	a := NewSettingsAdmin(store, domains, 1024, discardLog())
	get := func() string {
		rec := httptest.NewRecorder()
		a.Get(settingsWriter{rec, &a.mu, t}, httptest.NewRequest("GET", "/admin/v1/settings", nil))
		return rec.Header().Get("ETag")
	}
	put := func(tag string, body string, status int) string {
		t.Helper()
		rec := httptest.NewRecorder()
		req := httptest.NewRequest("PUT", "/admin/v1/settings", strings.NewReader(body))
		req.Header.Set("If-Match", tag)
		a.Put(settingsWriter{rec, &a.mu, t}, req)
		if rec.Code != status {
			t.Fatalf("save: %d, want %d", rec.Code, status)
		}
		return rec.Header().Get("ETag")
	}
	old := get()
	updated := put(old, `{"register_email_domains":["new.example"]}`, 200)
	if old == "" || old == updated || updated != get() {
		t.Fatal("注册域名版本未更新")
	}
	put(old, `{"register_email_domains":[]}`, 412)
	if store.saved != "new.example" || domains.calls != 1 {
		t.Fatal("旧页面覆盖了当前域名限制")
	}
	if put(updated, `{"register_email_domains":[]}`, 200) != old {
		t.Fatal("开放注册后的清单版本不符")
	}
}
