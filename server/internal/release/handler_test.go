package release

import (
	"encoding/json"
	"net/http"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/testutil"
)

// testAPI 只接本包的路由；其余路由没有覆盖，被调用时会 panic。
type testAPI struct {
	testutil.Base
	h *Handler
}

func (a testAPI) GetV1AppReleases(w http.ResponseWriter, r *http.Request) { a.h.Releases(w, r) }

func newClient(t *testing.T, doc *Document) *testutil.Client {
	t.Helper()
	return testutil.NewClient(t, testutil.NewServer(testAPI{h: NewHandler(doc)}))
}

func TestReleasesWithoutManifest(t *testing.T) {
	c := newClient(t, nil)
	resp := c.Do(http.MethodGet, "/v1/app/releases", "", nil, nil)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("没有清单时应返回 200，得到 %d", resp.StatusCode)
	}
	// 空数组而不是 null：客户端不需要为没有发布过的实例另写一个分支。
	if body := string(testutil.ReadBody(t, resp)); body != "{\"releases\":[]}\n" {
		t.Fatalf("空清单的响应体应为空数组，得到 %q", body)
	}
}

func TestReleasesReturnsManifestAndOptionalFieldsOnlyWhenPresent(t *testing.T) {
	key := newTestKey(t, "release-2026-12")
	first := sampleEntry()
	first.Size = 0
	first = key.signEntry(t, first)
	first.KeyID = key.id
	second := Entry{
		Platform: "android-tablet", Version: "0.1.0", Build: 1,
		URL: "https://example.test/b.apk", SHA256: testSHA('b'), Size: 10,
	}
	second = key.signEntry(t, second)
	doc := signManifest(t, key, Manifest{Sequence: 12, ValidUntil: time.Now().Add(24 * time.Hour).UTC().Format(time.RFC3339)}, []Entry{first, second})

	c := newClient(t, doc)
	resp := c.Do(http.MethodGet, "/v1/app/releases", "", nil, nil)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("得到 %d", resp.StatusCode)
	}
	var out struct {
		Manifest map[string]any   `json:"manifest"`
		Releases []map[string]any `json:"releases"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if out.Manifest == nil {
		t.Fatal("响应应带顶层 manifest")
	}
	if out.Manifest["key_id"] != key.id || out.Manifest["sequence"] != float64(12) ||
		out.Manifest["valid_until"] != doc.Manifest.ValidUntil ||
		out.Manifest["signature"] != doc.Manifest.Signature ||
		out.Manifest["ml_dsa_signature"] != doc.Manifest.MLDSASignature {
		t.Fatalf("manifest 字段不对：%v", out.Manifest)
	}
	if len(out.Releases) != 2 {
		t.Fatalf("应有 2 条，得到 %d", len(out.Releases))
	}
	firstJSON, secondJSON := out.Releases[0], out.Releases[1]
	if firstJSON["sha256"] != first.SHA256 {
		t.Fatalf("sha256 是必填字段：%v", firstJSON)
	}
	if _, ok := firstJSON["size"]; ok {
		t.Fatalf("没写大小时不应出现 size：%v", firstJSON)
	}
	if firstJSON["ml_dsa_signature"] != first.MLDSASignature || firstJSON["signature"] != first.Signature {
		t.Fatalf("响应必须带签名：%v", firstJSON)
	}
	if firstJSON["notes"] != "登录、云端备份与同步" || firstJSON["version"] != "0.2.0" || firstJSON["build"] != float64(2) {
		t.Fatalf("第一条内容不对：%v", firstJSON)
	}
	if firstJSON["key_id"] != key.id {
		t.Fatalf("写了 key_id 的记录应原样下发：%v", firstJSON)
	}
	if _, ok := secondJSON["key_id"]; ok {
		t.Fatalf("没写 key_id 的记录不应出现 key_id：%v", secondJSON)
	}
	if secondJSON["sha256"] != second.SHA256 || secondJSON["size"] != float64(10) || secondJSON["signature"] != second.Signature {
		t.Fatalf("第二条的可选字段不对：%v", secondJSON)
	}
}

func TestReleaseManifestExpiresWhileServing(t *testing.T) {
	doc := &Document{Manifest: &Manifest{ValidUntil: time.Now().Add(-time.Minute).UTC().Format(time.RFC3339)}}
	c := newClient(t, doc)
	resp := c.Do(http.MethodGet, "/v1/app/releases", "", nil, nil)
	if resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("expired manifest: %d", resp.StatusCode)
	}
}
