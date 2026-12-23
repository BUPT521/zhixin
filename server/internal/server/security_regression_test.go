package server

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"errors"
	"io"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestReadinessSharesBoundedFailures(t *testing.T) {
	var calls atomic.Int32
	failure := errors.New("down")
	ready := cachedReadiness(t.Context(), func(ctx context.Context) error {
		calls.Add(1)
		if deadline, ok := ctx.Deadline(); !ok || time.Until(deadline) > 1500*time.Millisecond {
			t.Error("no short deadline")
		}
		return failure
	})
	var wg sync.WaitGroup
	for range 40 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if ready(t.Context()) != failure {
				t.Error("lost dependency failure")
			}
		}()
	}
	wg.Wait()
	if calls.Load() != 1 {
		t.Fatalf("checks: %d", calls.Load())
	}
}

func TestBackupRangeAndDeleteConfirmation(t *testing.T) {
	h := newHarness(t, nil)
	token := h.signUp("range@example.com")
	data := []byte("0123456789")
	resp := upload(h, token, data, ClientSchemaVersion)
	var meta struct{ ID string }
	if err := json.NewDecoder(resp.Body).Decode(&meta); err != nil || meta.ID == "" {
		t.Fatalf("upload: %d %v", resp.StatusCode, err)
	}
	path := "/v1/backups/" + meta.ID
	etag := "\"" + blobSHA(data) + "\""
	for _, tc := range []struct {
		span, tag string
		code      int
		cr, body  string
	}{
		{"bytes=2-5", etag, 206, "bytes 2-5/10", "2345"},
		{"bytes=6-", "", 206, "bytes 6-9/10", "6789"},
		{"bytes=11-", "", 416, "bytes */10", ""},
		{"bytes=2-", "\"old\"", 200, "", string(data)},
	} {
		r := h.do("GET", path, token, nil, map[string]string{"Range": tc.span, "If-Range": tc.tag, "Accept-Encoding": "gzip"})
		b, err := io.ReadAll(r.Body)
		if err != nil || r.StatusCode != tc.code || r.Header.Get("Content-Range") != tc.cr || r.Header.Get("Content-Encoding") != "" || tc.code != 416 && (string(b) != tc.body || r.Header.Get("ETag") != etag || r.Header.Get("Accept-Ranges") != "bytes") {
			t.Fatalf("%+v %d %v %s %v", tc, r.StatusCode, r.Header, b, err)
		}
	}
	for _, tc := range []struct {
		password string
		code     int
	}{{"wrong-password", 401}, {"password1", 204}} {
		if got := h.json("DELETE", path, token, map[string]string{"password": tc.password}, nil); got != tc.code {
			t.Fatalf("delete %d, want %d", got, tc.code)
		}
	}
}

func TestSelfDeletePurgesStagedUpload(t *testing.T) {
	dir := t.TempDir()
	for _, key := range []string{"TEMP", "TMP", "TMPDIR"} {
		t.Setenv(key, dir)
	}
	h := newHarness(t, nil)
	token := h.signUp("purge@example.com")
	var state map[string]any
	code := h.json("POST", "/v1/blobs/uploads", token, map[string]any{"sha256": blobSHA([]byte("abc")), "size": 3}, &state)
	if code != 201 {
		t.Fatalf("start %d: %v", code, state)
	}
	resp := h.do("PATCH", "/v1/blobs/uploads/"+state["upload_id"].(string), token, strings.NewReader("ab"), map[string]string{"Content-Type": "application/offset+octet-stream", "Upload-Offset": "0"})
	if resp.StatusCode != 204 {
		t.Fatalf("patch: %d", resp.StatusCode)
	}
	count := func() int {
		files, err := filepath.Glob(filepath.Join(dir, "zhixin-upload-*"))
		if err != nil {
			t.Fatal(err)
		}
		return len(files)
	}
	if count() != 1 {
		t.Fatal("missing staged file")
	}
	if got := h.json("DELETE", "/v1/me", token, map[string]string{"password": "password1"}, nil); got != 204 || count() != 0 {
		t.Fatalf("delete %d files %d", got, count())
	}
}

func TestServerGzipWithSecurityHeaders(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_BACKUPS_KEPT": "8"})
	token := h.signUp("compression@example.com")
	for i := range 7 {
		data := bytes.Repeat([]byte{byte(i)}, 20)
		resp := upload(h, token, data, ClientSchemaVersion)
		if resp.StatusCode != 201 {
			t.Fatalf("upload: %d", resp.StatusCode)
		}
	}
	resp := h.do("GET", "/v1/backups", token, nil, map[string]string{"Accept-Encoding": "gzip"})
	if resp.Header.Get("X-Content-Type-Options") != "nosniff" || resp.Header.Get("Cache-Control") != "no-store" || resp.Header.Get("Content-Encoding") != "gzip" {
		b, _ := io.ReadAll(resp.Body)
		t.Fatalf("headers %v len %d", resp.Header, len(b))
	}
	gz, err := gzip.NewReader(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	defer gz.Close()
	b, err := io.ReadAll(gz)
	if err != nil || !json.Valid(b) {
		t.Fatalf("gzip json %v", err)
	}
}

func TestReadinessDeadlineWithoutCooperativeDependency(t *testing.T) {
	service, cancel := context.WithTimeout(t.Context(), 50*time.Millisecond)
	defer cancel()
	finish := make(chan struct{})
	defer close(finish)
	ready := cachedReadiness(service, func(context.Context) error { <-finish; return nil })
	caller, stop := context.WithTimeout(t.Context(), time.Second)
	defer stop()
	if err := ready(caller); err != context.DeadlineExceeded || caller.Err() != nil {
		t.Fatalf("probe=%v caller=%v", err, caller.Err())
	}
}
