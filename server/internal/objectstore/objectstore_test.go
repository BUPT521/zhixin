package objectstore

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"os"
	"strings"
	"testing"
	"time"
)

func TestS3PresignUploadRestrictsLengthAndKey(t *testing.T) {
	s, err := NewS3(S3Config{
		Endpoint: "127.0.0.1:1", PublicEndpoint: "127.0.0.1:2", Bucket: "zhixin",
		Region: "local", AccessKey: "test", SecretKey: "test", DirectUpload: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{"attachments/u/hash", UploadStagingPrefix + "u/id.check"} {
		if _, _, err := s.PresignUpload(t.Context(), key, 10); err == nil {
			t.Fatal("signed non-staging key")
		}
	}
	key := UploadStagingPrefix + "u/id.part"
	signed, _, err := s.PresignUpload(t.Context(), key, 10)
	if err != nil {
		t.Fatal(err)
	}
	u, err := url.Parse(signed)
	if err != nil || u.Query().Get("X-Amz-SignedHeaders") != "content-length;host" || u.Query().Get("X-Amz-Expires") != "300" {
		t.Fatalf("unexpected signed headers or lifetime: %v", err)
	}
}

// 三种实现共用一组行为断言：写入后能取回、大小声明不符时拒绝、删除后不存在、
// 按前缀清理只删自己账号的对象。
func testStore(t *testing.T, newStore func(t *testing.T) Store) {
	t.Helper()
	ctx := context.Background()
	s := newStore(t)

	body := []byte("backup-bytes")
	if err := s.Put(ctx, "backups/u1/b1.zip", bytes.NewReader(body), Info{Size: int64(len(body))}); err != nil {
		t.Fatalf("Put: %v", err)
	}
	info, err := s.Stat(ctx, "backups/u1/b1.zip")
	if err != nil || info.Size != int64(len(body)) {
		t.Fatalf("Stat: %+v %v", info, err)
	}
	rc, info, err := s.Open(ctx, "backups/u1/b1.zip")
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	got, _ := io.ReadAll(rc)
	_ = rc.Close()
	if !bytes.Equal(got, body) || info.Size != int64(len(body)) {
		t.Fatalf("Open body %q size %d", got, info.Size)
	}

	if err := s.Put(ctx, "backups/u1/b2.zip", bytes.NewReader(body), Info{Size: 1}); err == nil {
		t.Fatal("Put with a wrong size must fail")
	}
	if _, err := s.Stat(ctx, "backups/u1/b2.zip"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("partial object must not be visible, got %v", err)
	}

	if err := s.Put(ctx, "attachments/u1/aa", bytes.NewReader(body), Info{Size: int64(len(body))}); err != nil {
		t.Fatalf("Put attachment: %v", err)
	}
	if err := s.Put(ctx, "attachments/u2/bb", bytes.NewReader(body), Info{Size: int64(len(body))}); err != nil {
		t.Fatalf("Put other attachment: %v", err)
	}
	// 列目录：前缀下的键与写入时间都能读到，备份对账靠写入时间判断宽限期；
	// 不存在的前缀返回空切片。
	objects, err := s.List(ctx, "attachments/")
	if err != nil || len(objects) != 2 {
		t.Fatalf("List(attachments/) = %+v, %v", objects, err)
	}
	for _, obj := range objects {
		if obj.ModTime.IsZero() {
			t.Fatalf("List 返回的对象应带写入时间: %+v", obj)
		}
	}
	objects, err = s.List(ctx, "attachments/u1/")
	if err != nil || len(objects) != 1 || objects[0].Key != "attachments/u1/aa" || objects[0].ModTime.IsZero() {
		t.Fatalf("List(attachments/u1/) = %+v, %v", objects, err)
	}
	if objects, err = s.List(ctx, "missing/"); err != nil || len(objects) != 0 {
		t.Fatalf("List(missing/) = %+v, %v", objects, err)
	}
	if _, err := s.List(ctx, ""); err == nil {
		t.Fatal("List with an empty prefix must be rejected")
	}
	// 分页列举：按上次最后一个键继续，每页不超过给定条数，键严格大于 after。
	page, err := s.ListPage(ctx, "attachments/", "", 1)
	if err != nil || len(page) != 1 || page[0].Key != "attachments/u1/aa" || page[0].ModTime.IsZero() {
		t.Fatalf("ListPage 第一页 = %+v, %v", page, err)
	}
	page, err = s.ListPage(ctx, "attachments/", page[0].Key, 1)
	if err != nil || len(page) != 1 || page[0].Key != "attachments/u2/bb" {
		t.Fatalf("ListPage 第二页 = %+v, %v", page, err)
	}
	if page, err = s.ListPage(ctx, "attachments/", page[0].Key, 1); err != nil || len(page) != 0 {
		t.Fatalf("ListPage 末页之后 = %+v, %v", page, err)
	}
	if _, err := s.ListPage(ctx, "", "", 1); err == nil {
		t.Fatal("ListPage with an empty prefix must be rejected")
	}

	if err := s.RemovePrefix(ctx, "attachments/u1/"); err != nil {
		t.Fatalf("RemovePrefix: %v", err)
	}
	if _, err := s.Stat(ctx, "attachments/u1/aa"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("u1 attachment should be gone, got %v", err)
	}
	if _, err := s.Stat(ctx, "attachments/u2/bb"); err != nil {
		t.Fatalf("u2 attachment should stay: %v", err)
	}

	if err := s.Copy(ctx, "attachments/u2/bb", QuarantineKey("2026-12-01", "attachments/u2/bb")); err != nil {
		t.Fatalf("Copy: %v", err)
	}
	qInfo, err := s.Stat(ctx, QuarantineKey("2026-12-01", "attachments/u2/bb"))
	if err != nil || qInfo.Size != int64(len(body)) {
		t.Fatalf("copied quarantine object: %+v %v", qInfo, err)
	}
	if !errors.Is(s.Copy(ctx, "attachments/u2/missing", QuarantineKey("2026-12-01", "x")), ErrNotFound) {
		t.Fatal("Copy of a missing source must return ErrNotFound")
	}

	if err := s.Remove(ctx, "attachments/u2/bb"); err != nil {
		t.Fatalf("Remove: %v", err)
	}
	if err := s.Remove(ctx, "attachments/u2/bb"); err != nil {
		t.Fatalf("Remove of a missing object must be a no-op: %v", err)
	}
	if err := s.Ping(ctx); err != nil {
		t.Fatalf("Ping: %v", err)
	}
}

// TestQuarantineOrphansPaged 核对分页版的对账：按页列出、只保留候选键，比例在
// 上限内正常移入隔离区，超限时一个都不动。
func TestQuarantineOrphansPaged(t *testing.T) {
	ctx := context.Background()
	now := time.Now().UTC()
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	orphans := map[string]bool{"attachments/orphan-1": true, "attachments/orphan-2": true}

	store := NewMemory()
	for i := 0; i < 100; i++ {
		key := fmt.Sprintf("attachments/obj-%03d", i)
		if err := store.PutAt(ctx, key, bytes.NewReader([]byte("x")), Info{Size: 1}, now.Add(-2*time.Hour)); err != nil {
			t.Fatalf("put %s: %v", key, err)
		}
	}
	for key := range orphans {
		if err := store.PutAt(ctx, key, bytes.NewReader([]byte("x")), Info{Size: 1}, now.Add(-2*time.Hour)); err != nil {
			t.Fatalf("put %s: %v", key, err)
		}
	}
	live := func(key string) bool { return !orphans[key] && strings.HasPrefix(key, "attachments/obj-") }
	moved, err := QuarantineOrphansPaged(ctx, store, "attachments/", live, now.Add(-time.Hour), now, log, 7)
	if err != nil || moved != 2 {
		t.Fatalf("应移动两个孤儿对象: %d %v", moved, err)
	}
	for key := range orphans {
		if _, err := store.Stat(ctx, key); !errors.Is(err, ErrNotFound) {
			t.Fatalf("%s 应已移走: %v", key, err)
		}
	}

	// 比例超过 5% 时只写日志，一个都不移动。
	small := NewMemory()
	for i := 0; i < 10; i++ {
		key := fmt.Sprintf("attachments/obj-%03d", i)
		if err := small.PutAt(ctx, key, bytes.NewReader([]byte("x")), Info{Size: 1}, now.Add(-2*time.Hour)); err != nil {
			t.Fatalf("put %s: %v", key, err)
		}
	}
	for key := range orphans {
		if err := small.PutAt(ctx, key, bytes.NewReader([]byte("x")), Info{Size: 1}, now.Add(-2*time.Hour)); err != nil {
			t.Fatalf("put %s: %v", key, err)
		}
	}
	moved, err = QuarantineOrphansPaged(ctx, small, "attachments/", live, now.Add(-time.Hour), now, log, 4)
	if err != nil || moved != 0 {
		t.Fatalf("超过比例上限不应移动: %d %v", moved, err)
	}
	for key := range orphans {
		if _, err := small.Stat(ctx, key); err != nil {
			t.Fatalf("%s 不应被移动: %v", key, err)
		}
	}
}

// TestObjectPrefixesAndKeysShareOneDefinition 核对键规则只有一处：前缀常量、
// 账号前缀与完整键逐层拼出来，后台对账扫描的前缀因此与写入方一致。
func TestObjectPrefixesAndKeysShareOneDefinition(t *testing.T) {
	if got, want := BackupPrefix("u1"), BackupObjectPrefix+"u1/"; got != want {
		t.Fatalf("BackupPrefix = %q，want %q", got, want)
	}
	if got, want := BackupKey("u1", "b1"), BackupPrefix("u1")+"b1.zip"; got != want {
		t.Fatalf("BackupKey = %q，want %q", got, want)
	}
	if got, want := AttachmentPrefix("u1"), AttachmentObjectPrefix+"u1/"; got != want {
		t.Fatalf("AttachmentPrefix = %q，want %q", got, want)
	}
	if got, want := AttachmentKey("u1", "aa"), AttachmentPrefix("u1")+"aa"; got != want {
		t.Fatalf("AttachmentKey = %q，want %q", got, want)
	}
	if !strings.HasPrefix(BackupKey("u1", "b1"), BackupObjectPrefix) || !strings.HasPrefix(AttachmentKey("u1", "aa"), AttachmentObjectPrefix) {
		t.Fatal("完整键必须落在对账扫描的前缀下")
	}
}

func TestMemory(t *testing.T) {
	testStore(t, func(*testing.T) Store { return NewMemory() })
}

// TestMemoryListReportsModTime 核对内存实现记录的写入时间：PutAt 原样保存调用方
// 给的时间，供备份用例构造“早先写入”的遗留对象；Put 记的是当前时间。
func TestMemoryListReportsModTime(t *testing.T) {
	ctx := context.Background()
	m := NewMemory()
	body := []byte("zip")
	at := time.Date(2026, 11, 20, 9, 30, 0, 0, time.UTC)
	if err := m.PutAt(ctx, "backups/u1/b1.zip", bytes.NewReader(body), Info{Size: int64(len(body))}, at); err != nil {
		t.Fatalf("PutAt: %v", err)
	}
	objects, err := m.List(ctx, "backups/")
	if err != nil || len(objects) != 1 || !objects[0].ModTime.Equal(at) {
		t.Fatalf("List 应原样返回 PutAt 的时间: %+v, %v", objects, err)
	}

	before := time.Now().Add(-time.Minute)
	if err := m.Put(ctx, "backups/u1/b2.zip", bytes.NewReader(body), Info{Size: int64(len(body))}); err != nil {
		t.Fatalf("Put: %v", err)
	}
	objects, err = m.List(ctx, "backups/")
	if err != nil || len(objects) != 2 {
		t.Fatalf("List = %+v, %v", objects, err)
	}
	if got := objects[1].ModTime; got.Before(before) || got.After(time.Now().Add(time.Minute)) {
		t.Fatalf("Put 应记下当前时间: %v", got)
	}
}

func TestDir(t *testing.T) {
	testStore(t, func(t *testing.T) Store {
		d, err := NewDir(t.TempDir())
		if err != nil {
			t.Fatal(err)
		}
		return d
	})
}

func TestDirRejectsTraversal(t *testing.T) {
	d, err := NewDir(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if _, err := d.Stat(context.Background(), "../escape"); err == nil {
		t.Fatal("a key outside the root must be rejected")
	}
	if _, err := d.Stat(context.Background(), ""); err == nil {
		t.Fatal("an empty key must be rejected")
	}
}

func TestDirListIgnoresPartFilesAndTopLevelPrefix(t *testing.T) {
	root := t.TempDir()
	d, err := NewDir(root)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	if err := d.Put(ctx, "attachments/u1/live", bytes.NewReader([]byte("ok")), Info{Size: 2}); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(root+"/attachments/u1/.part-stale", []byte("partial"), 0o600); err != nil {
		t.Fatal(err)
	}
	objs, err := d.List(ctx, "attachments/")
	if err != nil || len(objs) != 1 || objs[0].Key != "attachments/u1/live" {
		t.Fatalf("List 应跳过 .part-* 临时文件: %+v, %v", objs, err)
	}
}

func TestQuarantineOrphansPagedLogsExactCount(t *testing.T) {
	ctx := context.Background()
	now := time.Now().UTC()
	var buf bytes.Buffer
	log := slog.New(slog.NewJSONHandler(&buf, nil))
	store := NewMemory()
	const orphanTotal = ReconcileMaxObjects + 25
	for i := 0; i < orphanTotal; i++ {
		key := fmt.Sprintf("attachments/orphan-%03d", i)
		if err := store.PutAt(ctx, key, bytes.NewReader([]byte("x")), Info{Size: 1}, now.Add(-2*time.Hour)); err != nil {
			t.Fatal(err)
		}
	}
	moved, err := QuarantineOrphansPaged(ctx, store, "attachments/", func(string) bool { return false }, now.Add(-time.Hour), now, log, 50)
	if err != nil || moved != 0 {
		t.Fatalf("超限不应移动: moved=%d err=%v", moved, err)
	}
	want := fmt.Sprintf(`"orphans":%d`, orphanTotal)
	if !strings.Contains(buf.String(), want) {
		t.Fatalf("日志应准确记录孤儿总数 %s，实际: %s", want, buf.String())
	}
}

func TestNewDirRequiresRoot(t *testing.T) {
	if _, err := NewDir("  "); err == nil {
		t.Fatal("an empty root must be rejected")
	}
}

// TestS3ListFillsModTime 需要真实的 S3 兼容存储：设置 ZHIXIN_TEST_S3_ENDPOINT
// 等环境变量时执行，本机没有 bucket 时跳过。列目录返回的写入时间取自
// ListObjectsV2 的 LastModified，应当落在这次写入前后的区间里。
func TestS3ListFillsModTime(t *testing.T) {
	endpoint := strings.TrimSpace(os.Getenv("ZHIXIN_TEST_S3_ENDPOINT"))
	if endpoint == "" {
		t.Skip("未设置 ZHIXIN_TEST_S3_ENDPOINT，跳过 S3 用例")
	}
	s, err := NewS3(S3Config{
		Endpoint:  endpoint,
		Bucket:    os.Getenv("ZHIXIN_TEST_S3_BUCKET"),
		AccessKey: os.Getenv("ZHIXIN_TEST_S3_ACCESS_KEY"),
		SecretKey: os.Getenv("ZHIXIN_TEST_S3_SECRET_KEY"),
		Region:    os.Getenv("ZHIXIN_TEST_S3_REGION"),
		UseSSL:    os.Getenv("ZHIXIN_TEST_S3_USE_SSL") == "1",
	})
	if err != nil {
		t.Fatalf("NewS3: %v", err)
	}
	ctx := context.Background()
	prefix := fmt.Sprintf("backups/test-%d/", time.Now().UnixNano())
	key := prefix + "object.zip"
	body := []byte("s3-mod-time")
	before := time.Now().UTC().Add(-time.Minute)
	if err := s.Put(ctx, key, bytes.NewReader(body), Info{Size: int64(len(body))}); err != nil {
		t.Fatalf("Put: %v", err)
	}
	t.Cleanup(func() { _ = s.Remove(context.Background(), key) })

	objects, err := s.List(ctx, prefix)
	if err != nil || len(objects) != 1 {
		t.Fatalf("List(%q) = %+v, %v", prefix, objects, err)
	}
	after := time.Now().UTC().Add(time.Minute)
	if got := objects[0].ModTime; got.IsZero() || got.Before(before) || got.After(after) {
		t.Fatalf("List 返回的写入时间不对: %v，应在 %v 与 %v 之间", got, before, after)
	}
}

func TestS3RejectsIncompleteOptions(t *testing.T) {
	if _, err := NewS3(S3Config{Endpoint: "minio:9000", Bucket: "zhixin"}); err == nil {
		t.Fatal("missing credentials must be rejected")
	}
	if _, err := NewS3(S3Config{
		Endpoint:       "127.0.0.1:1",
		PublicEndpoint: "oss-cn-beijing.aliyuncs.com",
		PublicUseSSL:   true,
		Bucket:         "zhixin",
		AccessKey:      "ak",
		SecretKey:      "sk",
	}); err == nil {
		t.Fatal("public endpoint without explicit region must be rejected")
	}
}

func TestS3PresignGetIsLocalAndUsesPublicEndpoint(t *testing.T) {
	plain, err := NewS3(S3Config{
		Endpoint:  "127.0.0.1:1",
		Bucket:    "zhixin",
		AccessKey: "ak",
		SecretKey: "sk",
		Region:    "cn-beijing",
		UseSSL:    false,
	})
	if err != nil {
		t.Fatalf("NewS3 plain: %v", err)
	}
	if _, _, ok, err := plain.PresignGet(context.Background(), "attachments/u/h", "application/octet-stream"); err != nil || ok {
		t.Fatalf("plain PresignGet = ok:%v err:%v, want false/nil", ok, err)
	}

	s, err := NewS3(S3Config{
		Endpoint:       "oss-cn-beijing-internal.aliyuncs.com",
		PublicEndpoint: "oss-cn-beijing.aliyuncs.com",
		PublicUseSSL:   true,
		PresignTTL:     3 * time.Minute,
		Bucket:         "zhixin-bucket",
		AccessKey:      "ak",
		SecretKey:      "sk",
		Region:         "cn-beijing",
		UseSSL:         true,
		Referer:        "https://zhixin.example.com",
	})
	if err != nil {
		t.Fatalf("NewS3 public: %v", err)
	}
	got, referer, ok, err := s.PresignGet(context.Background(), "attachments/u1/abc", "application/octet-stream")
	if err != nil || !ok {
		t.Fatalf("PresignGet = ok:%v err:%v", ok, err)
	}
	if referer != "https://zhixin.example.com" {
		t.Fatalf("referer = %q", referer)
	}
	if !strings.HasPrefix(got, "https://") || !strings.Contains(got, "oss-cn-beijing.aliyuncs.com") || strings.Contains(got, "-internal") {
		t.Fatalf("unexpected presigned url: %s", got)
	}
	if !strings.Contains(got, "X-Amz-Signature=") || !strings.Contains(got, "response-content-type=application%2Foctet-stream") {
		t.Fatalf("missing signature or content-type param: %s", got)
	}
}

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(req *http.Request) (*http.Response, error) { return f(req) }

// TestRefererTransportAddsHeader 守住“发往对象存储的请求统一带 Referer”：
// 配置之后每个请求都补上，已有 Referer 不覆盖，传进来的请求本体不改。
func TestRefererTransportAddsHeader(t *testing.T) {
	var seen []string
	base := roundTripFunc(func(req *http.Request) (*http.Response, error) {
		seen = append(seen, req.Header.Get("Referer"))
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(""))}, nil
	})

	send := func(tr refererTransport, referer string) *http.Request {
		t.Helper()
		req, err := http.NewRequest(http.MethodGet, "https://zhixin.oss-cn-beijing.aliyuncs.com/backups/u1/b1.zip", nil)
		if err != nil {
			t.Fatal(err)
		}
		if referer != "" {
			req.Header.Set("Referer", referer)
		}
		resp, err := tr.RoundTrip(req)
		if err != nil {
			t.Fatal(err)
		}
		_ = resp.Body.Close()
		return req
	}

	const site = "https://zhixin.chensiyuan.work"
	tr := refererTransport{base: base, referer: site}

	if req := send(tr, ""); req.Header.Get("Referer") != "" {
		t.Fatalf("原请求被改动: %q", req.Header.Get("Referer"))
	}
	if len(seen) != 1 || seen[0] != site {
		t.Fatalf("Referer = %q，期望 %q", seen, site)
	}

	seen = nil
	send(tr, "https://other.example/page")
	if len(seen) != 1 || seen[0] != "https://other.example/page" {
		t.Fatalf("已有 Referer 不应被覆盖: %q", seen)
	}

	seen = nil
	send(refererTransport{base: base}, "")
	if len(seen) != 1 || seen[0] != "" {
		t.Fatalf("没有配置时不应添加 Referer: %q", seen)
	}
}
