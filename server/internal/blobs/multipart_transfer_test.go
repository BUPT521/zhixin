package blobs_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/store/pg"
	"github.com/BUPT521/zhixin/server/internal/testutil"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

func TestMultipartRestartOutOfOrder(t *testing.T) {
	f := pgtest.New(t, "u1", "u2")
	store := pg.NewBlobStore(f.DB)
	log := slog.Default()
	svc := blobs.NewService(store, 32<<20).SetAccountBytes(64 << 20)
	svc.SetObjectStore(f.Objects)
	dir := t.TempDir()
	var mu sync.Mutex
	parts := map[int][]byte{}
	oss := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		key := strings.TrimPrefix(r.URL.Path, "/zhixin/")
		if !strings.HasPrefix(key, objectstore.UploadStagingPrefix+"u1/") || !strings.HasSuffix(key, ".part") {
			t.Errorf("key %s", key)
			w.WriteHeader(403)
			return
		}
		q := r.URL.Query()
		if q.Has("uploads") && r.Method == "POST" {
			fmt.Fprintf(w, "<InitiateMultipartUploadResult><Bucket>zhixin</Bucket><Key>%s</Key><UploadId>test-id</UploadId></InitiateMultipartUploadResult>", key)
			return
		}
		if q.Get("uploadId") != "test-id" {
			t.Errorf("wrong id %s", r.URL)
			w.WriteHeader(400)
			return
		}
		switch r.Method {
		case "GET":
			fmt.Fprintf(w, "<ListPartsResult><Key>%s</Key><UploadId>test-id</UploadId><IsTruncated>false</IsTruncated>", key)
			for i, raw := range parts {
				fmt.Fprintf(w, "<Part><PartNumber>%d</PartNumber><Size>%d</Size><ETag>etag-%d</ETag></Part>", i, len(raw), i)
			}
			fmt.Fprint(w, "</ListPartsResult>")
		case "PUT":
			if q.Get("X-Amz-SignedHeaders") != "content-length;host" || q.Get("X-Amz-Signature") == "" || r.Header.Get("Authorization") != "" {
				t.Error("invalid signature headers")
				w.WriteHeader(403)
				return
			}
			i, _ := strconv.Atoi(q.Get("partNumber"))
			data, err := io.ReadAll(r.Body)
			if err != nil || int64(len(data)) != r.ContentLength || i < 1 || i > 3 {
				t.Error("invalid part")
				w.WriteHeader(400)
				return
			}
			parts[i] = data
		case "POST":
			data, _ := io.ReadAll(r.Body)
			if !strings.Contains(string(data), "etag-3") || len(parts) != 3 {
				t.Errorf("invalid completion %s", data)
				w.WriteHeader(400)
				return
			}
			raw := bytes.Join([][]byte{parts[1], parts[2], parts[3]}, nil)
			if err := f.Objects.Put(r.Context(), key, bytes.NewReader(raw), objectstore.Info{Size: int64(len(raw))}); err != nil {
				t.Error(err)
				w.WriteHeader(400)
				return
			}
			fmt.Fprintf(w, "<CompleteMultipartUploadResult><Bucket>zhixin</Bucket><Location>http://test/</Location><Key>%s</Key><ETag>final</ETag></CompleteMultipartUploadResult>", key)
		case "DELETE":
			w.WriteHeader(204)
		default:
			t.Errorf("unexpected %s", r.Method)
			w.WriteHeader(400)
		}
	}))
	t.Cleanup(oss.Close)
	endpoint := strings.TrimPrefix(oss.URL, "http://")
	signer, err := objectstore.NewS3(objectstore.S3Config{Endpoint: endpoint, PublicEndpoint: endpoint, DirectUpload: true, Bucket: "zhixin", Region: "local", AccessKey: "test", SecretKey: "test"})
	if err != nil {
		t.Fatal(err)
	}
	var charged int64
	makeClient := func() *testutil.Client {
		mgr := blobs.NewUploadManager(store, svc, 1, log)
		t.Cleanup(mgr.CloseAll)
		mgr.SetDirectUpload(signer, func(_ context.Context, _ string, n int64) (int64, bool, error) { charged += n; return 0, true, nil })
		if err := mgr.Restore(dir); err != nil {
			t.Fatal(err)
		}
		h := blobs.NewHandler(store, svc, log)
		h.SetUploads(mgr)
		return testutil.NewClient(t, testutil.NewServer(transferAPI{Handler: h}, func(next http.Handler) http.Handler {
			return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				user := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
				next.ServeHTTP(w, r.WithContext(auth.WithPrincipal(r.Context(), auth.Principal{UserID: user})))
			})
		}))
	}
	const path = "/v1/blobs/uploads"
	const chunk = 5 << 20
	payload := bytes.Repeat([]byte("abc"), (2*chunk+2)/3)
	sha := fmt.Sprintf("%x", sha256.Sum256(payload))
	input := map[string]any{"sha256": sha, "size": len(payload), "multipart": true, "direct": true, "part_size": 2 << 20}
	cl := makeClient()
	start := func() api.BlobUploadState {
		var state api.BlobUploadState
		if status := cl.JSON("POST", path, "u1", input, &state); status != 201 || state.UploadId == nil || state.Parts == nil || state.ChunkSize != chunk {
			t.Fatalf("start %d %+v", status, state)
		}
		return state
	}
	send := func(part api.BlobUploadPart) {
		req, err := http.NewRequestWithContext(t.Context(), "PUT", part.Url, bytes.NewReader(payload[part.Offset:part.Offset+part.Size]))
		if err != nil {
			t.Fatal(err)
		}
		resp, err := oss.Client().Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != 200 {
			t.Fatalf("put %d", resp.StatusCode)
		}
	}
	state := start()
	if len(*state.Parts) != 3 {
		t.Fatal("parts missing")
	}
	for _, part := range *state.Parts {
		if part.Number < 3 && part.Size != chunk {
			t.Fatalf("分片 %d 长度为 %d，无法按 S3 规则合并", part.Number, part.Size)
		}
	}
	send((*state.Parts)[1])
	// 链路恢复后客户端可以提高建议值，已签发的分片布局仍应保留。
	input["part_size"] = 8 << 20
	cl = makeClient()
	resumed := start()
	if *resumed.UploadId != *state.UploadId || resumed.Offset != chunk || len(*resumed.Parts) != 2 || (*resumed.Parts)[1].Number != 3 {
		t.Fatalf("resume %+v", resumed)
	}
	for _, part := range *resumed.Parts {
		send(part)
	}
	final := start()
	if len(*final.Parts) != 0 || final.Offset != int64(len(payload)) || charged != final.Offset {
		t.Fatalf("completed %+v charged %d", final, charged)
	}
	for _, user := range []string{"u2", "u1"} {
		r := cl.Do("PATCH", path+"/"+*state.UploadId, user, nil, map[string]string{"Upload-Offset": strconv.Itoa(len(payload)), "Content-Type": "application/offset+octet-stream"})
		r.Body.Close()
		if user == "u2" && r.StatusCode != 404 || user == "u1" && r.StatusCode != 201 {
			t.Fatalf("confirmation %s %d", user, r.StatusCode)
		}
	}
	if got, err := store.ExistsBatch(t.Context(), "u1", []string{sha}); err != nil || len(got) != 1 {
		t.Fatalf("commit %v %v", got, err)
	}
}
