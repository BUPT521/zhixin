package blobs_test

import (
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/store/pg"
	"github.com/BUPT521/zhixin/server/internal/testutil"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

type transferAPI struct {
	testutil.Base
	*blobs.Handler
}

func (a transferAPI) PostV1BlobsUploads(w http.ResponseWriter, r *http.Request) {
	a.StartUpload(w, r)
}

func (a transferAPI) PatchV1BlobsUploadsUploadId(w http.ResponseWriter, r *http.Request, id string, p api.PatchV1BlobsUploadsUploadIdParams) {
	a.PatchUpload(w, r, id, p)
}

func TestDirectUploadConfirmAndResume(t *testing.T) {
	f := pgtest.New(t, "u1", "u2")
	store := pg.NewBlobStore(f.DB)
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	svc := blobs.NewService(store, 128).SetAccountBytes(256)
	svc.SetObjectStore(f.Objects)
	mgr := blobs.NewUploadManager(store, svc, 1, log)
	t.Cleanup(mgr.CloseAll)
	h := blobs.NewHandler(store, svc, log)
	h.SetUploads(mgr)
	// 账号接口通过生成的路由处理，本机 HTTP 端点模拟对象存储的 PUT。
	oss := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		key := strings.TrimPrefix(r.URL.Path, "/zhixin/")
		if r.Method != "PUT" || r.Header.Get("Authorization") != "" || !strings.HasPrefix(key, objectstore.UploadStagingPrefix+"u1/") ||
			r.URL.Query().Get("X-Amz-SignedHeaders") != "content-length;host" || r.URL.Query().Get("X-Amz-Signature") == "" {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		if err := f.Objects.Put(r.Context(), key, r.Body, objectstore.Info{Size: r.ContentLength}); err != nil {
			t.Error(err)
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		w.WriteHeader(http.StatusOK)
	}))
	defer oss.Close()
	endpoint := strings.TrimPrefix(oss.URL, "http://")
	signer, err := objectstore.NewS3(objectstore.S3Config{
		Endpoint: endpoint, PublicEndpoint: endpoint, DirectUpload: true,
		Bucket: "zhixin", Region: "local", AccessKey: "test", SecretKey: "test",
	})
	if err != nil {
		t.Fatal(err)
	}
	var charged int64
	allowed := false
	mgr.SetDirectUpload(signer, func(_ context.Context, _ string, n int64) (int64, bool, error) {
		if !allowed {
			return 45, false, nil
		}
		charged += n
		return 0, true, nil
	})
	cl := testutil.NewClient(t, testutil.NewServer(transferAPI{Handler: h}, func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			user := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
			next.ServeHTTP(w, r.WithContext(auth.WithPrincipal(r.Context(), auth.Principal{UserID: user})))
		})
	}))
	const path = "/v1/blobs/uploads"
	for _, payload := range []string{"bad!", "data"} {
		sha := fmt.Sprintf("%x", sha256.Sum256([]byte("data")))
		in := map[string]any{"sha256": sha, "size": len(payload), "direct": true}
		var state api.BlobUploadState
		if !allowed {
			if status := cl.JSON("POST", path, "u1", in, &state); status != 429 || state.DirectUrl != nil {
				t.Fatalf("quota denial %d", status)
			}
			allowed = true
		}
		if status := cl.JSON("POST", path, "u1", in, &state); status != 201 || state.DirectUrl == nil || state.UploadId == nil {
			t.Fatalf("start %d", status)
		}
		req, err := http.NewRequestWithContext(t.Context(), "PUT", *state.DirectUrl, strings.NewReader(payload))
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
		if got, err := store.ExistsBatch(t.Context(), "u1", []string{sha}); err != nil || len(got) > 0 {
			t.Fatalf("visible before confirmation %v %v", got, err)
		}
		var resumed api.BlobUploadState
		if status := cl.JSON("POST", path, "u1", in, &resumed); status != 201 || resumed.Offset != resumed.Size || resumed.UploadId == nil || *resumed.UploadId != *state.UploadId || resumed.DirectUrl != nil {
			t.Fatalf("resume %d", status)
		}
		confirm := func(user string) int {
			r := cl.Do("PATCH", path+"/"+*state.UploadId, user, nil, map[string]string{"Upload-Offset": strconv.Itoa(len(payload)), "Content-Type": "application/offset+octet-stream"})
			defer r.Body.Close()
			return r.StatusCode
		}
		if status := confirm("u2"); status != 404 {
			t.Fatalf("wrong user %d", status)
		}
		want := http.StatusCreated
		if payload == "bad!" {
			want = http.StatusBadRequest
		}
		if status := confirm("u1"); status != want {
			t.Fatalf("commit %d want %d", status, want)
		}
		if left, err := f.Objects.List(t.Context(), objectstore.UploadStagingPrefix); err != nil || len(left) != 0 {
			t.Fatalf("staging %v %v", left, err)
		}
		if payload == "data" {
			var final api.BlobUploadState
			if status := cl.JSON("POST", path, "u1", in, &final); status != 200 || !final.Exists {
				t.Fatalf("lost receipt %d", status)
			}
			got, err := store.ExistsBatch(t.Context(), "u1", []string{sha})
			if err != nil || len(got) != 1 || got[0] != sha {
				t.Fatalf("committed %v %v", got, err)
			}
		}
	}
	if charged != 8 {
		t.Fatalf("charged %d", charged)
	}
}
