package server

import (
	"bytes"
	"compress/gzip"
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

type recordedTransfers struct {
	up, down int64
	calls    int
	err      error
}

func (s *recordedTransfers) ReserveTransfer(_ context.Context, _ string, direction string, _ time.Time, n, limit, global int64) (bool, error) {
	s.calls++
	if s.err != nil {
		return false, s.err
	}
	used := &s.up
	if direction == "download" {
		used = &s.down
	}
	if n > min(limit, global)-*used {
		return false, nil
	}
	*used += n
	return true, nil
}

func (s *recordedTransfers) ReleaseTransfer(ctx context.Context, _ string, direction string, _ time.Time, n int64) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if direction == "download" {
		s.down -= n
	} else {
		s.up -= n
	}
	return nil
}

func testTransferConfig() transferConfig {
	return transferConfig{
		upload:     dailyTransferLimit{"upload", 8, 32},
		download:   dailyTransferLimit{"download", 8, 32},
		PerAccount: 1, PerIP: 2, Global: 3,
	}
}

func transferRequest(pattern, data string) *http.Request {
	method, path, _ := strings.Cut(pattern, " ")
	req := httptest.NewRequest(method, path, strings.NewReader(data))
	req.Pattern = pattern
	return req.WithContext(auth.WithPrincipal(req.Context(), auth.Principal{UserID: "one"}))
}

func transferIP(r *http.Request) string { return r.RemoteAddr }

func checkTransferDenied(t *testing.T, rr *httptest.ResponseRecorder, dir string) {
	t.Helper()
	retry, err := strconv.Atoi(rr.Header().Get("Retry-After"))
	if rr.Code != 429 || err != nil || retry < 1 || retry > 86400 ||
		!strings.Contains(rr.Body.String(), `"reason":"transfer_daily_limit"`) ||
		!strings.Contains(rr.Body.String(), `"resource":"`+dir+`"`) {
		t.Fatalf("expected daily %s limit, got %d: %v %s", dir, rr.Code, rr.Header(), rr.Body.String())
	}
}

func TestDirectAndRelayedTransfersShareDailyLimits(t *testing.T) {
	cfg := testTransferConfig()
	cfg.download.global = 5
	store := &recordedTransfers{}
	upload := cfg.upload.direct(store)
	download := cfg.download.direct(store)
	if retry, ok, err := upload(t.Context(), "one", 5); retry != 0 || !ok || err != nil {
		t.Fatalf("direct upload: retry=%d ok=%v err=%v", retry, ok, err)
	}

	// 一次查询同时使用上传和下载额度，响应与直签数据都计入同一日的账本。
	relay := transferLimits(store, cfg, transferIP)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		_, _ = io.WriteString(w, "ok")
	}))
	rr := httptest.NewRecorder()
	relay.ServeHTTP(rr, transferRequest("POST /v1/blobs/exists", "abc"))
	if rr.Code != 200 || store.up != 8 || store.down != 2 {
		t.Fatalf("relay returned %d, ledger=%+v", rr.Code, store)
	}
	if retry, ok, err := upload(t.Context(), "one", 1); retry < 1 || retry > 86400 || ok || err != nil {
		t.Fatalf("account limit: retry=%d ok=%v err=%v", retry, ok, err)
	}
	if retry, ok, err := download(t.Context(), "one", 4); retry < 1 || retry > 86400 || ok || err != nil {
		t.Fatalf("global limit: retry=%d ok=%v err=%v", retry, ok, err)
	}
	if retry, ok, err := download(t.Context(), "one", 3); retry != 0 || !ok || err != nil || store.down != 5 {
		t.Fatalf("direct download: retry=%d ok=%v err=%v ledger=%+v", retry, ok, err, store)
	}
	store.err = errors.New("ledger unavailable")
	if retry, ok, err := download(t.Context(), "one", 1); retry != 0 || ok || !errors.Is(err, store.err) {
		t.Fatalf("unavailable ledger: retry=%d ok=%v err=%v", retry, ok, err)
	}
}

func TestTransferUploadsShareBudgetAndRejectBeforeCommit(t *testing.T) {
	for _, unknown := range []bool{false, true} {
		store := &recordedTransfers{}
		var committed int
		handler := transferLimits(store, testTransferConfig(), transferIP)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if _, err := io.Copy(io.Discard, r.Body); err != nil {
				httpx.WriteProblem(w, r, 400, httpx.CodeInvalidRequest, "read failed")
				return
			}
			committed++
			httpx.WriteJSON(w, 201, "confirmation")
		}))
		for i, pattern := range []string{"POST /v1/backups", "PATCH /v1/blobs/uploads/{upload_id}", "POST /v2/sync/push", "PUT /v1/blobs/{sha256}"} {
			req := transferRequest(pattern, []string{"abc", "123", "45", "6"}[i])
			if unknown {
				req.ContentLength = -1
			}
			rr := httptest.NewRecorder()
			handler.ServeHTTP(rr, req)
			if i == 3 {
				checkTransferDenied(t, rr, "upload")
			} else if rr.Code != 201 {
				t.Fatal(pattern, rr.Code, rr.Body.String())
			}
		}
		if committed != 3 || store.up != 8 || store.down != 0 || (!unknown && store.calls != 4) {
			t.Fatalf("unknown=%v: commits=%d usage=%+v", unknown, committed, store)
		}
	}
}

func TestTransferUnknownLengthChecksEOFBeforeRenewal(t *testing.T) {
	for _, tt := range []struct {
		name          string
		remaining     string
		status, calls int
	}{
		{"exact window", "", 204, 1},
		{"more data", "x", 503, 2},
	} {
		t.Run(tt.name, func(t *testing.T) {
			store := &recordedTransfers{}
			handler := transferLimits(store, testTransferConfig(), transferIP)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				r.Body = http.MaxBytesReader(w, r.Body, 64)
				if _, err := io.ReadFull(r.Body, make([]byte, 8)); err != nil {
					t.Fatal(err)
				}
				store.err = errors.New("ledger unavailable after first window")
				n, err := io.Copy(io.Discard, r.Body)
				if n != 0 {
					t.Fatal("received unreserved bytes")
				}
				if err == nil {
					w.WriteHeader(http.StatusNoContent)
				}
			}))
			req := transferRequest("PATCH /v1/blobs/uploads/{upload_id}", "12345678"+tt.remaining)
			req.ContentLength = -1
			rr := httptest.NewRecorder()
			handler.ServeHTTP(rr, req)
			if rr.Code != tt.status || store.calls != tt.calls || store.up != 8 {
				t.Fatalf("status=%d calls=%d upload=%d", rr.Code, store.calls, store.up)
			}
		})
	}
}

func TestTransferUnknownLengthPreservesNextWindow(t *testing.T) {
	const window = 1 << 20
	payload := strings.Repeat("a", window) + "end"
	for _, limit := range []int64{2 * window, int64(len(payload))} {
		cfg := testTransferConfig()
		cfg.upload.account, cfg.upload.global = limit, limit
		store := &recordedTransfers{}
		handler := transferLimits(store, cfg, transferIP)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			body, err := io.ReadAll(r.Body)
			if err != nil || string(body) != payload {
				t.Fatalf("received %d bytes, err=%v", len(body), err)
			}
		}))
		req := transferRequest("POST /v1/backups", payload)
		req.ContentLength = -1
		handler.ServeHTTP(httptest.NewRecorder(), req)
		if store.up != int64(len(payload)) {
			t.Fatalf("upload=%d", store.up)
		}
	}
}

func TestTransferDownloadRangesSyncAndLookup(t *testing.T) {
	store := &recordedTransfers{}
	handler := transferLimits(store, testTransferConfig(), transferIP)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.Pattern {
		case "GET /v2/sync/pull":
			httpx.WriteJSON(w, 200, 42)
		case "POST /v1/blobs/exists":
			_, _ = io.Copy(io.Discard, r.Body)
			httpx.WriteJSON(w, 200, 1)
		default:
			w.Header().Set("Content-Length", "3")
			w.Header().Set("Content-Range", "bytes 3-5/8")
			w.Header().Set("ETag", "etag")
			w.WriteHeader(http.StatusPartialContent)
			_, _ = w.Write([]byte("a"))
			_, _ = w.Write([]byte("bc"))
		}
	}))
	for i, pattern := range []string{"GET /v1/blobs/{sha256}", "GET /v2/sync/pull", "POST /v1/blobs/exists", "GET /v1/backups/{id}"} {
		rr := httptest.NewRecorder()
		handler.ServeHTTP(rr, transferRequest(pattern, "q"))
		if i == 3 {
			checkTransferDenied(t, rr, "download")
			for _, k := range []string{"Content-Length", "Content-Range", "ETag"} {
				if rr.Header().Get(k) != "" {
					t.Fatalf("unexpected header %s", k)
				}
			}
		} else if rr.Code != []int{206, 200, 200}[i] || rr.Body.String() != []string{"abc", "42\n", "1\n"}[i] {
			t.Fatal(pattern, rr.Code, rr.Body.String())
		}
	}
	if store.up != 1 || store.down != 8 || store.calls != 5 {
		t.Fatalf("usage: %+v", store)
	}
}

func TestTransferLazyDownloadChecksBeforeReadingAndSkipsHead(t *testing.T) {
	store := &recordedTransfers{}
	src := strings.NewReader("abcdefgh")
	handler := transferLimits(store, testTransferConfig(), transferIP)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", "8")
		_, _ = io.Copy(w, struct{ io.Reader }{src})
	}))
	for _, method := range []string{"HEAD", "GET", "GET"} {
		req := transferRequest("GET /v1/backups/{id}", "")
		req.Method = method
		rr := httptest.NewRecorder()
		_, _ = src.Seek(0, io.SeekStart)
		alreadyFull := store.down == 8
		handler.ServeHTTP(rr, req)
		switch {
		case method == "HEAD":
			if rr.Code != 200 || src.Len() != 8 || store.calls != 0 {
				t.Fatal("HEAD read the object or consumed budget")
			}
		case alreadyFull:
			checkTransferDenied(t, rr, "download")
			if src.Len() != 8 {
				t.Fatal("quota denial read the object")
			}
		default:
			if rr.Code != 200 || rr.Body.String() != "abcdefgh" || store.down != 8 {
				t.Fatal("incorrect file transfer")
			}
		}
	}
}

type transferDisconnect struct {
	*httptest.ResponseRecorder
	cancel context.CancelFunc
}

func (d transferDisconnect) Write([]byte) (int, error) {
	d.cancel()
	return 2, io.ErrClosedPipe
}

func TestTransferDisconnectRefundsAndStoreFailureCloses(t *testing.T) {
	store := &recordedTransfers{}
	handler := transferLimits(store, testTransferConfig(), transferIP)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "GET" {
			w.Header().Set("Content-Length", "8")
			_, _ = w.Write([]byte("abcdefgh"))
			return
		}
		_, _ = io.ReadFull(r.Body, make([]byte, 3))
		w.WriteHeader(204)
	}))
	req := transferRequest("GET /v1/backups/{id}", "")
	ctx, cancel := context.WithCancel(req.Context())
	defer cancel()
	handler.ServeHTTP(transferDisconnect{httptest.NewRecorder(), cancel}, req.WithContext(ctx))
	handler.ServeHTTP(httptest.NewRecorder(), transferRequest("POST /v1/backups", "abcdefgh"))
	if store.down != 2 || store.up != 3 {
		t.Fatalf("usage: %+v", store)
	}
	store.err = errors.New("sensitive database error")
	for _, pattern := range []string{"GET /v1/backups/{id}", "POST /v1/backups"} {
		rr := httptest.NewRecorder()
		handler.ServeHTTP(rr, transferRequest(pattern, "abc"))
		if rr.Code != 503 || strings.Contains(rr.Body.String(), "sensitive") {
			t.Fatal(rr.Code, rr.Body.String())
		}
	}
}

func TestTransferConcurrencyAndRelease(t *testing.T) {
	var handler http.Handler
	send := func(user, ip, pattern string) *httptest.ResponseRecorder {
		req := transferRequest(pattern, "")
		req.RemoteAddr = ip
		rr := httptest.NewRecorder()
		handler.ServeHTTP(rr, req.WithContext(auth.WithPrincipal(req.Context(), auth.Principal{UserID: user})))
		return rr
	}
	handler = transferLimits(&recordedTransfers{}, testTransferConfig(), transferIP)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch auth.MustPrincipal(r.Context()).UserID {
		case "first":
			if rr := send("first", "ip2", "GET /v1/blobs/{sha256}"); rr.Code != 429 || rr.Header().Get("Retry-After") != "1" {
				t.Fatal("account", rr.Code)
			}
			if send("second", "ip", "GET /v2/sync/pull").Code != 204 {
				t.Fatal("second requester denied")
			}
		case "second":
			if send("third", "ip", "GET /v2/sync/state").Code != 429 ||
				send("third", "ip2", "GET /v2/sync/state").Code != 204 {
				t.Fatal("IP")
			}
		case "third":
			if send("fourth", "ip3", "GET /v2/sync/state").Code != 429 ||
				send("fourth", "ip3", "POST /v2/sync/push").Code != 204 {
				t.Fatal("global or direction")
			}
		}
		w.WriteHeader(204)
	}))
	for range 2 {
		if rr := send("first", "ip", "GET /v1/backups/{id}"); rr.Code != 204 {
			t.Fatal(rr.Code)
		}
	}
}

func TestGzipSyncUploadBudget(t *testing.T) {
	var b bytes.Buffer
	z := gzip.NewWriter(&b)
	raw := `{"text":"` + strings.Repeat("a", 8192) + `"}`
	if _, err := z.Write([]byte(raw)); err != nil {
		t.Fatal(err)
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	for _, pattern := range []string{"POST /v2/sync/push", "POST /v2/sync/rebaseline", "POST /v2/sync/rebaseline/{session_id}/chunk"} {
		for _, unknown := range []bool{false, true} {
			cfg := testTransferConfig()
			cfg.stats = newTransferStats()
			cfg.upload.account = int64(b.Len())
			cfg.upload.global = cfg.upload.account
			store := &recordedTransfers{}
			committed := 0
			h := transferLimits(store, cfg, transferIP)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				var data map[string]string
				if httpx.DecodeGzipJSON(w, r, 1<<20, &data) && len(data["text"]) == 8192 {
					committed++
					w.WriteHeader(204)
				}
			}))
			for i := 0; i < 2; i++ {
				req := transferRequest(pattern, b.String())
				if unknown {
					req.ContentLength = -1
				}
				req.Header.Set("Content-Encoding", "gzip")
				w := httptest.NewRecorder()
				h.ServeHTTP(w, req)
				if i == 0 && w.Code != 204 {
					t.Fatalf("first: %d %s", w.Code, w.Body.String())
				}
				if i == 1 {
					checkTransferDenied(t, w, "upload")
				}
				if store.up != int64(b.Len()) || committed != 1 {
					t.Fatalf("charged=%d, writes=%d", store.up, committed)
				}
			}
			if g := cfg.stats.requests["sync"]; g == nil || g.Bytes != int64(b.Len()) || g.Count != 2 || g.Failed != 1 {
				t.Fatalf("%s: sync stats %+v", pattern, g)
			}
		}
	}
}
