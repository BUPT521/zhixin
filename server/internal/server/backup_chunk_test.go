package server

import (
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
)

func TestBackupChunks(t *testing.T) {
	h := newHarness(t, nil)
	token := h.signUp("chunks@example.com")
	var state api.BlobUploadState
	body := map[string]any{"sha256": blobSHA([]byte("abcd")), "size": 4, "backup_schema": ClientSchemaVersion}
	if code := h.json("POST", "/v1/blobs/uploads", token, body, &state); code != 201 || state.UploadId == nil {
		t.Fatal(code, state)
	}
	patch := func(offset, data, expected string, status int) {
		t.Helper()
		resp := h.do("PATCH", "/v1/blobs/uploads/"+*state.UploadId, token, strings.NewReader(data), map[string]string{
			"Content-Type": "application/offset+octet-stream", "Upload-Offset": offset, "X-Chunk-SHA256": blobSHA([]byte(expected)),
		})
		if resp.StatusCode != status {
			t.Fatalf("patch %s: got %d, want %d", offset, resp.StatusCode, status)
		}
	}
	patch("0", "ab", "ab", 204)
	patch("2", "cx", "cd", 400)
	var list struct{ Backups []struct{ ID, SHA256 string } }
	if code := h.json("GET", "/v1/backups", token, nil, &list); code != 200 || len(list.Backups) != 0 {
		t.Fatalf("failed chunk published backup: %d %+v", code, list)
	}
	var resumed api.BlobUploadState
	if code := h.json("POST", "/v1/blobs/uploads", token, body, &resumed); code != 201 || resumed.UploadId == nil ||
		*resumed.UploadId != *state.UploadId || resumed.Offset != 2 {
		t.Fatalf("resume from verified prefix: %d %+v", code, resumed)
	}
	patch("2", "cd", "cd", 201)
	var done api.BlobUploadState
	if code := h.json("POST", "/v1/blobs/uploads", token, body, &done); code != 200 || !done.Exists {
		t.Fatal(code, done)
	}
	if code := h.json("GET", "/v1/backups", token, nil, &list); code != 200 || len(list.Backups) != 1 || list.Backups[0].SHA256 != body["sha256"] {
		t.Fatal(code, list)
	}
	resp := h.do("GET", "/v1/backups/"+list.Backups[0].ID, token, nil, nil)
	if raw := testutilReadBody(t, resp); resp.StatusCode != 200 || string(raw) != "abcd" {
		t.Fatalf("restored bytes: %d %q", resp.StatusCode, raw)
	}
}
