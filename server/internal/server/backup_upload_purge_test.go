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

// 同一份原件重新上传后仍有相同摘要，旧票据不能因此重新生效。
// 固定的文件元信息模拟清理前后都能按同一摘要找到原件。
func TestCloudPurgeRevokesOnlyOwnersDownloadTicket(t *testing.T) {
	h := newHarnessWithStores(t, map[string]string{
		"ZHIXIN_UPLOAD_SESSION_DIR": t.TempDir(),
		"ZHIXIN_S3_ENDPOINT":        "objects.example.test",
		"ZHIXIN_S3_PUBLIC_ENDPOINT": "objects.example.test",
		"ZHIXIN_S3_REGION":          "local",
		"ZHIXIN_S3_ACCESS_KEY":      "test",
		"ZHIXIN_S3_SECRET_KEY":      "test",
	}, func(st *Stores) {
		st.Blobs = partialDownloadStore{st.Blobs}
	})
	owner := h.signUp("owner@example.test")
	other := h.signUp("other@example.test")
	hash := strings.Repeat("a", 64)
	ticket := func(token, previous string) string {
		t.Helper()
		request := map[string]any{"hashes": []string{hash}, "tickets": map[string]string{hash: previous}}
		var result api.BlobDownloadsResult
		if code := h.json("POST", "/v1/blobs/downloads", token, request, &result); code != 200 || len(result.Items) != 1 || result.Items[0].Ticket == "" {
			t.Fatalf("missing ticket: status=%d items=%d", code, len(result.Items))
		}
		return result.Items[0].Ticket
	}
	first, second := ticket(owner, ""), ticket(other, "")
	if code := h.json("DELETE", "/v1/cloud", owner, map[string]string{"password": "wrong"}, nil); code != 401 || ticket(owner, first) != first {
		t.Fatalf("password rejection changed the ticket, status=%d", code)
	}
	if code := h.json("DELETE", "/v1/cloud", owner, map[string]string{"password": "password1"}, nil); code != 204 {
		t.Fatalf("clear cloud: %d", code)
	}
	if ticket(owner, first) == first || ticket(other, second) != second {
		t.Fatal("cloud purge must revoke only the owner's grants")
	}
}
