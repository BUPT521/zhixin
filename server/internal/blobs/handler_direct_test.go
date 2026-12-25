package blobs

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/testutil"
)

type directAPI struct {
	testutil.Base
	h *Handler
}

func (a directAPI) GetV1BlobsSha256(w http.ResponseWriter, r *http.Request, sha string, params api.GetV1BlobsSha256Params) {
	a.h.Get(w, r, sha, params.Direct != nil && *params.Direct)
}

type stubPresigner struct {
	url     string
	referer string
	ok      bool
	err     error
}

func (p *stubPresigner) PresignGet(context.Context, string, string) (string, string, bool, error) {
	return p.url, p.referer, p.ok, p.err
}

type directBlobStore struct {
	faultyBlobStore
	data []byte
}

func (s *directBlobStore) OpenRange(_ context.Context, _, _ string, start, end int64) (io.ReadCloser, int64, error) {
	return io.NopCloser(bytes.NewReader(s.data[start : end+1])), int64(len(s.data)), nil
}

func TestHandlerDirectDownloadRedirectAndQuota(t *testing.T) {
	data := []byte("hello-direct-oss")
	sha := blobSHA(data)
	missing := blobSHA([]byte("missing-direct"))
	store := &directBlobStore{
		data: data,
		faultyBlobStore: faultyBlobStore{
			statFn: func(_ context.Context, _, key string) (int64, error) {
				if key != sha {
					return 0, ErrNotFound
				}
				return int64(len(data)), nil
			},
			openFn: func(_ context.Context, _, key string) (io.ReadCloser, int64, error) {
				if key != sha {
					return nil, 0, ErrNotFound
				}
				return io.NopCloser(bytes.NewReader(data)), int64(len(data)), nil
			},
		},
	}
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	svc := NewService(store, 1<<20).SetAccountBytes(1 << 30)
	handler := NewHandler(store, svc, log)

	var reserved []int64
	allow := true
	var reserveErr error
	presigner := &stubPresigner{
		url:     "https://oss.example.com/signed?X-Amz-Signature=abc",
		referer: "https://zhixin.example.com",
		ok:      true,
	}
	handler.SetDirectDownload(presigner, func(_ context.Context, _ string, size int64) (int64, bool, error) {
		if reserveErr != nil {
			return 0, false, reserveErr
		}
		reserved = append(reserved, size)
		if !allow {
			return 120, false, nil
		}
		return 0, true, nil
	})
	c := testutil.NewClient(t, testutil.NewServer(
		directAPI{h: handler},
		func(next http.Handler) http.Handler {
			return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				next.ServeHTTP(w, r.WithContext(auth.WithPrincipal(r.Context(), auth.Principal{UserID: "u1"})))
			})
		},
	))

	// Missing object must return 404 without charging download quota.
	if resp := c.Do(http.MethodGet, "/v1/blobs/"+missing+"?direct=true", "", nil, nil); resp.StatusCode != http.StatusNotFound {
		t.Fatalf("missing direct: %d", resp.StatusCode)
	}
	if len(reserved) != 0 {
		t.Fatalf("missing object charged quota: %v", reserved)
	}

	// Direct download enabled returns 307 and charges full object size once.
	resp := c.Do(http.MethodGet, "/v1/blobs/"+sha+"?direct=true", "", nil, nil)
	body := testutil.ReadBody(t, resp)
	if resp.StatusCode != http.StatusTemporaryRedirect || len(body) != 0 {
		t.Fatalf("direct redirect: status=%d body=%q", resp.StatusCode, body)
	}
	if resp.Header.Get("Location") != presigner.url ||
		resp.Header.Get("X-Zhixin-Direct-Download") != "1" ||
		resp.Header.Get("X-Content-SHA256") != sha ||
		resp.Header.Get("X-Zhixin-Direct-Size") != "16" ||
		resp.Header.Get("X-Zhixin-Direct-Referer") != presigner.referer {
		t.Fatalf("unexpected headers: %+v", resp.Header)
	}
	if len(reserved) != 1 || reserved[0] != int64(len(data)) {
		t.Fatalf("reserved = %v, want [%d]", reserved, len(data))
	}

	// Range requests bypass redirect and stream 206 without calling direct reservation.
	resp = c.Do(http.MethodGet, "/v1/blobs/"+sha+"?direct=true", "", nil, map[string]string{"Range": "bytes=0-4"})
	if got := testutil.ReadBody(t, resp); resp.StatusCode != http.StatusPartialContent || string(got) != "hello" {
		t.Fatalf("range bypass: %d %q", resp.StatusCode, got)
	}
	if len(reserved) != 1 {
		t.Fatalf("range request charged direct quota: %v", reserved)
	}

	// Exhausted quota returns 429 with Retry-After and no Location header.
	allow = false
	resp = c.Do(http.MethodGet, "/v1/blobs/"+sha+"?direct=true", "", nil, nil)
	raw := testutil.ReadBody(t, resp)
	var problem struct {
		Extra map[string]any `json:"extra"`
	}
	_ = json.Unmarshal(raw, &problem)
	if resp.StatusCode != http.StatusTooManyRequests ||
		resp.Header.Get("Location") != "" ||
		resp.Header.Get("Retry-After") != "120" ||
		problem.Extra["reason"] != "transfer_daily_limit" ||
		problem.Extra["resource"] != "download" {
		t.Fatalf("quota denied: %d headers=%v body=%s", resp.StatusCode, resp.Header, raw)
	}

	// Accounting error returns 503 without returning a signed URL.
	allow = true
	reserveErr = errors.New("db down")
	resp = c.Do(http.MethodGet, "/v1/blobs/"+sha+"?direct=true", "", nil, nil)
	if resp.StatusCode != http.StatusServiceUnavailable || resp.Header.Get("Location") != "" {
		t.Fatalf("quota error: %d headers=%v", resp.StatusCode, resp.Header)
	}

	// When presigner is disabled (ok=false), server streams bytes directly without direct quota charge.
	reserveErr = nil
	presigner.ok = false
	reserved = nil
	resp = c.Do(http.MethodGet, "/v1/blobs/"+sha+"?direct=true", "", nil, nil)
	if got := testutil.ReadBody(t, resp); resp.StatusCode != http.StatusOK || !bytes.Equal(got, data) {
		t.Fatalf("fallback stream: %d %q", resp.StatusCode, got)
	}
	if len(reserved) != 0 {
		t.Fatalf("fallback stream charged direct quota: %v", reserved)
	}
}
