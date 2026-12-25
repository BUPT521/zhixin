package server

import (
	"encoding/json"
	"golang.org/x/sync/semaphore"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

func TestInstanceCapacityIsSharedAndReleased(t *testing.T) {
	for _, tc := range []struct {
		name          string
		middleware    api.MiddlewareFunc
		first, second string
	}{
		{"backup and attachment", temporaryUploadBudget(semaphore.NewWeighted(8), 6, 3), "POST /v1/backups", "PUT /v1/blobs/{sha256}"},
		{"sync pull and push", syncConcurrency(1), "GET /v2/sync/pull", "POST /v2/sync/push"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var handler http.Handler
			send := func(pattern string) *httptest.ResponseRecorder {
				method, path, _ := strings.Cut(pattern, " ")
				req := httptest.NewRequest(method, path, nil)
				req.Pattern = pattern
				rec := httptest.NewRecorder()
				handler.ServeHTTP(rec, req)
				return rec
			}
			handler = tc.middleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Pattern == tc.first {
					// The first request still holds capacity when the second arrives.
					rejected := send(tc.second)
					var problem api.Problem
					err := json.Unmarshal(rejected.Body.Bytes(), &problem)
					if rejected.Code != http.StatusServiceUnavailable || rejected.Header().Get("Retry-After") != "" ||
						err != nil || problem.Code != httpx.CodeUnavailable {
						t.Fatalf("capacity rejection = %d %v %s", rejected.Code, rejected.Header(), rejected.Body.String())
					}
				}
				w.WriteHeader(http.StatusNoContent)
			}))
			for _, pattern := range []string{tc.first, tc.second} {
				if rec := send(pattern); rec.Code != http.StatusNoContent {
					t.Fatalf("%s = %d, want 204", pattern, rec.Code)
				}
			}
		})
	}
}

func TestPatchAndRebaselineHaveIndependentLimits(t *testing.T) {
	low := func(burst int) *httpx.Limiter { return newLimiter(0.0001, burst, 100) }
	middleware := uploadLimitsByOperation(uploadLimiters{
		regular:  low(1),
		syncPush: low(2),
		blobs:    low(2),
		chunks:   low(64),
	})
	serve := newCloudOperationsServer(middleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(204) })))
	if code := serve("POST", "/v1/blobs/uploads", "u", true); code != 204 {
		t.Fatal(code)
	}
	for i := range 64 {
		if code := serve("PATCH", "/v1/blobs/uploads/{upload_id}", "u", true); code != 204 {
			t.Fatalf("chunk %d: %d", i, code)
		}
	}
	if code := serve("PATCH", "/v1/blobs/uploads/{upload_id}", "u", true); code != 429 {
		t.Fatal(code)
	}
	if code := serve("PATCH", "/v1/blobs/uploads/{upload_id}", "other", true); code != 204 {
		t.Fatal(code)
	}
	if code := serve("POST", "/v2/sync/rebaseline/start", "u", true); code != 204 {
		t.Fatal(code)
	}
	if code := serve("POST", "/v2/sync/rebaseline/{session_id}/commit", "u", true); code != 429 {
		t.Fatal(code)
	}
}

func TestUploadLimitBucketsAreSplitAndIndependent(t *testing.T) {
	low := func(burst int) *httpx.Limiter { return newLimiter(0.0001, burst, 100) }
	middleware := uploadLimitsByOperation(uploadLimiters{
		regular:  low(4),
		syncPush: low(2),
		blobs:    low(2),
		chunks:   low(1),
	})
	serve := newCloudOperationsServer(middleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(204) })))

	// 同步推送与分块重建数据块共用 syncPush 桶，不影响其余桶。
	if code := serve("POST", "/v2/sync/push", "u", true); code != 204 {
		t.Fatalf("sync push = %d, want 204", code)
	}
	if code := serve("POST", "/v2/sync/rebaseline/{session_id}/chunk", "u", true); code != 204 {
		t.Fatalf("rebaseline chunk = %d, want 204", code)
	}
	if code := serve("POST", "/v2/sync/push", "u", true); code != 429 {
		t.Fatalf("exhausted sync push = %d, want 429", code)
	}

	// 附件单次上传与创建分片会话共用 blobs 桶，不受 syncPush 耗尽影响。
	if code := serve("PUT", "/v1/blobs/{sha256}", "u", true); code != 204 {
		t.Fatalf("blob put = %d, want 204", code)
	}
	if code := serve("POST", "/v1/blobs/uploads", "u", true); code != 204 {
		t.Fatalf("blob upload start = %d, want 204", code)
	}
	if code := serve("PUT", "/v1/blobs/{sha256}", "u", true); code != 429 {
		t.Fatalf("exhausted blob put = %d, want 429", code)
	}

	// 附件分片 PATCH 使用独立 chunks 桶。
	if code := serve("PATCH", "/v1/blobs/uploads/{upload_id}", "u", true); code != 204 {
		t.Fatalf("blob patch = %d, want 204", code)
	}
	if code := serve("PATCH", "/v1/blobs/uploads/{upload_id}", "u", true); code != 429 {
		t.Fatalf("exhausted blob patch = %d, want 429", code)
	}

	// 备份上传、单步重基线及分块重建创建与提交共用保守的 regular 桶。
	for _, path := range []string{
		"/v1/backups",
		"/v2/sync/rebaseline",
		"/v2/sync/rebaseline/start",
		"/v2/sync/rebaseline/{session_id}/commit",
	} {
		if code := serve("POST", path, "u", true); code != 204 {
			t.Fatalf("regular %s = %d, want 204", path, code)
		}
	}
	if code := serve("POST", "/v1/backups", "u", true); code != 429 {
		t.Fatalf("exhausted regular backup = %d, want 429", code)
	}
	if code := serve("POST", "/v2/sync/push", "other", true); code != 204 {
		t.Fatalf("other account sync push = %d, want 204", code)
	}
}
