package server

import (
	"strings"
	"testing"
)

func TestBackupChunks(t *testing.T) {
	h := newHarness(t, nil)
	token := h.signUp("chunks@example.com")
	var state map[string]any
	body := map[string]any{"sha256": blobSHA([]byte("abcd")), "size": 4, "backup_schema": ClientSchemaVersion}
	if code := h.json("POST", "/v1/blobs/uploads", token, body, &state); code != 201 {
		t.Fatal(code, state)
	}
	for _, c := range []struct {
		offset, data string
		status       int
	}{{"0", "ab", 204}, {"2", "cd", 201}} {
		resp := h.do("PATCH", "/v1/blobs/uploads/"+state["upload_id"].(string), token, strings.NewReader(c.data), map[string]string{"Content-Type": "application/offset+octet-stream", "Upload-Offset": c.offset, "X-Chunk-SHA256": blobSHA([]byte(c.data))})
		if resp.StatusCode != c.status {
			t.Fatal(resp.StatusCode)
		}
	}
	if code := h.json("POST", "/v1/blobs/uploads", token, body, &state); code != 200 || state["exists"] != true {
		t.Fatal(code, state)
	}
	var list struct{ Backups []struct{ SHA256 string } }
	if code := h.json("GET", "/v1/backups", token, nil, &list); code != 200 || len(list.Backups) != 1 || list.Backups[0].SHA256 != body["sha256"] {
		t.Fatal(code, list)
	}
}
