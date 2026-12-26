package server

import (
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
)

func TestDeleteAllBackupsCancelsOnlyOwnersBackupUploads(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_UPLOAD_SESSION_DIR": t.TempDir()})
	owner := h.signUp("owner@example.com")
	other := h.signUp("other@example.com")
	if resp := upload(h, owner, []byte("saved"), ClientSchemaVersion); resp.StatusCode != 201 {
		t.Fatal(resp.StatusCode)
	}
	patch := func(token, path, offset, part string, want int) {
		t.Helper()
		resp := h.do("PATCH", path, token, strings.NewReader(part), map[string]string{
			"Content-Type": "application/offset+octet-stream", "Upload-Offset": offset, "X-Chunk-SHA256": blobSHA([]byte(part)),
		})
		if resp.StatusCode != want {
			t.Fatalf("patch at offset %s: got %d, want %d", offset, resp.StatusCode, want)
		}
	}
	stage := func(token string, backup bool) string {
		t.Helper()
		in := map[string]any{"sha256": blobSHA([]byte("abcd")), "size": 4}
		if backup {
			in["backup_schema"] = ClientSchemaVersion
		}
		var state api.BlobUploadState
		if code := h.json("POST", "/v1/blobs/uploads", token, in, &state); code != 201 || state.UploadId == nil {
			t.Fatalf("start: %d %+v", code, state)
		}
		path := "/v1/blobs/uploads/" + *state.UploadId
		patch(token, path, "0", "ab", 204)
		return path
	}
	backup := stage(owner, true)
	attachment := stage(owner, false)
	otherBackup := stage(other, true)
	if code := h.json("DELETE", "/v1/backups", owner, map[string]string{"password": "wrong"}, nil); code != 401 {
		t.Fatalf("wrong password: %d", code)
	}
	var state api.BlobUploadState
	if code := h.json("GET", backup, owner, nil, &state); code != 200 || state.Offset != 2 {
		t.Fatalf("wrong password cancelled upload: %d %+v", code, state)
	}
	if code := h.json("DELETE", "/v1/backups", owner, map[string]string{"password": "password1"}, nil); code != 204 {
		t.Fatalf("clear: %d", code)
	}
	patch(owner, backup, "2", "cd", 404)
	patch(owner, attachment, "2", "cd", 201)
	patch(other, otherBackup, "2", "cd", 201)
	var list api.BackupList
	if code := h.json("GET", "/v1/backups", owner, nil, &list); code != 200 || len(list.Backups) != 0 {
		t.Fatalf("deleted backups returned: %d %+v", code, list)
	}
}
