package blobs

import (
	"context"
	"errors"
	"io"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/backup"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

func TestPurgeDirectAndFallbackSessionsAfterRestart(t *testing.T) {
	dir := t.TempDir()
	objects := objectstore.NewMemory()
	restore := func() *UploadManager {
		m, _ := smallUploads(t, 16)
		m.svc.SetObjectStore(objects)
		m.SetDirectUpload(recoverySigner{}, func(context.Context, string, int64) (int64, bool, error) {
			return 0, true, nil
		})
		if err := m.Restore(dir); err != nil {
			t.Fatal(err)
		}
		return m
	}
	m := restore()
	start := func(sha string, opts uploadOptions) UploadInfo {
		t.Helper()
		_, info, err := m.start(t.Context(), "u", sha, 4, 0, "", opts)
		if err != nil {
			t.Fatal(err)
		}
		return info
	}
	a := start(blobSHA([]byte("data")), uploadOptions{direct: true})
	b := start(blobSHA([]byte("file")), uploadOptions{direct: true})
	start(b.SHA256, uploadOptions{fallbackID: b.ID})
	m.shutdown()
	m = restore()
	if err := m.purgeUser("u", true); err != nil || len(m.sessions) != 2 {
		t.Fatalf("clearing backups affected attachments: %v", err)
	}
	m.removeFile = func(path string) error {
		if strings.HasSuffix(path, "direct-"+a.ID+".json") {
			return os.ErrPermission
		}
		return os.Remove(path)
	}
	if err := m.PurgeUser("u"); !errors.Is(err, ErrUploadBusy) {
		t.Fatalf("failed to revoke checkpoint: %v", err)
	}
	if _, err := m.Get("u", a.ID); !errors.Is(err, ErrUploadNotFound) {
		t.Fatalf("session available during cleanup: %v", err)
	}
	m.removeFile = os.Remove
	if err := m.PurgeUser("u"); err != nil || len(m.sessions) != 0 {
		t.Fatalf("retry cleanup: %v", err)
	}
	m.shutdown()
	if got := len(restore().sessions); got != 0 {
		t.Fatalf("restored %d cancelled uploads", got)
	}
}

func TestBackupPurgeRevokesCheckpointBeforeFileRetry(t *testing.T) {
	dir := t.TempDir()
	store := &retryBackupStore{objects: objectstore.NewMemory()}
	restore := func() *UploadManager {
		m, _ := smallUploads(t, 4)
		m.SetBackups(backup.NewService(store, store.objects, 16, 2, 43))
		if err := m.Restore(dir); err != nil {
			t.Fatal(err)
		}
		return m
	}
	m := restore()
	_, info, err := m.start(t.Context(), "u", blobSHA([]byte("data")), 4, 43, "", uploadOptions{})
	if err != nil {
		t.Fatal(err)
	}
	if _, _, err := sendPart(t, m, "u", info, "da", 2); err != nil {
		t.Fatal(err)
	}
	m.removeFile = func(string) error { return os.ErrPermission }
	if err := m.purgeUser("u", true); !errors.Is(err, ErrUploadBusy) || m.TempBudget().TryAcquire(3) {
		t.Fatalf("failed cleanup released reservation or reported success: %v", err)
	}
	m.shutdown()
	restarted := restore()
	if _, err := restarted.Get("u", info.ID); !errors.Is(err, ErrUploadNotFound) {
		t.Fatalf("cancelled upload restored: %v", err)
	}
	if !restarted.TempBudget().TryAcquire(4) {
		t.Fatal("stale file kept its reservation after restart")
	}
}

func TestCheckpointResume(t *testing.T) {
	dir := t.TempDir()
	m, _ := smallUploads(t, 16)
	if err := m.Restore(dir); err != nil {
		t.Fatal(err)
	}
	i := startSmall(t, m, "a", "abcdef")
	_, _, err := m.Append(t.Context(), httptest.NewRecorder(), "a", i.ID, 0, io.NopCloser(strings.NewReader("abc")), 3, blobSHA([]byte("bad")))
	if !errors.Is(err, ErrChunkHash) {
		t.Fatal(err)
	}
	if _, _, err = sendPart(t, m, "a", i, "abc", 3); err != nil {
		t.Fatal(err)
	}
	m.shutdown()
	n, _ := smallUploads(t, 16)
	if err = n.Restore(dir); err != nil {
		t.Fatal(err)
	}
	j := startSmall(t, n, "a", "abcdef")
	if i.ID != j.ID || j.Offset != 3 {
		t.Fatal(j)
	}
	if _, ok, err := sendPart(t, n, "a", j, "def", 3); !ok || err != nil {
		t.Fatal(ok, err)
	}
}

// 无法读取断点时，已恢复的文件也要关闭，修复目录后可以原地重试。
func TestRestoreRetriesAfterUnreadableCheckpoint(t *testing.T) {
	dir := t.TempDir()
	first, _ := smallUploads(t, 16)
	if err := first.Restore(dir); err != nil {
		t.Fatal(err)
	}
	info := startSmall(t, first, "a", "abcdef")
	if _, _, err := sendPart(t, first, "a", info, "abc", 3); err != nil {
		t.Fatal(err)
	}
	first.shutdown()
	path := filepath.Join(dir, "zhixin-upload-zz-last")
	if err := os.WriteFile(path, []byte("part"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(path+".json", 0700); err != nil {
		t.Fatal(err)
	}
	m, _ := smallUploads(t, 16)
	if err := m.Restore(dir); err == nil {
		t.Fatal("未报告断点读取失败")
	}
	if len(m.sessions) != 0 || m.dir != "" || !m.TempBudget().TryAcquire(16) {
		t.Fatal("恢复失败仍占用会话或预算")
	}
	m.TempBudget().Release(16)
	if data, err := os.ReadFile(path); err != nil || string(data) != "part" {
		t.Fatal("读取失败后丢失暂存内容", err)
	}
	if err := os.Remove(path + ".json"); err != nil {
		t.Fatal(err)
	}
	if err := m.Restore(dir); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("无断点的文件仍占用磁盘")
	}
	resumed := startSmall(t, m, "a", "abcdef")
	if resumed.ID != info.ID || resumed.Offset != 3 {
		t.Fatal("已确认的会话未恢复")
	}
	if _, ok, err := sendPart(t, m, "a", resumed, "def", 3); !ok || err != nil {
		t.Fatal(ok, err)
	}
}

func TestRestoreWithLowerTemporaryBudget(t *testing.T) {
	dir := t.TempDir()
	first, _ := smallUploads(t, 16)
	if err := first.Restore(dir); err != nil {
		t.Fatal(err)
	}
	add := func(owner, part string) UploadInfo {
		t.Helper()
		info := startSmall(t, first, owner, part+"xy")
		out, _, err := sendPart(t, first, owner, info, part, int64(len(part)))
		if err != nil {
			t.Fatal(err)
		}
		return out
	}
	a, b, c := add("a", "12345"), add("b", "234"), add("c", "3456")
	first.shutdown()
	m, _ := smallUploads(t, 6)
	if err := m.Restore(dir); err != nil {
		t.Fatal(err)
	}
	if len(m.sessions) != 3 || m.TempBudget().TryAcquire(1) {
		t.Fatal("重启后应保留全部已确认的分片，并暂停新预留")
	}
	if _, _, err := sendPart(t, m, "c", c, "xy", 2); !errors.Is(err, ErrUploadBusy) {
		t.Fatal(err)
	}
	if err := m.PurgeUser("a"); err != nil || m.TempBudget().TryAcquire(1) {
		t.Fatal("实际占用仍然超限", err)
	}
	if _, err := m.Get("a", a.ID); !errors.Is(err, ErrUploadNotFound) {
		t.Fatal("清理后仍可查询会话")
	}
	if err := m.PurgeUser("b"); err != nil || m.TempBudget().TryAcquire(3) {
		t.Fatal("应仅剩两个字节的空间", err)
	}
	if _, err := m.Get("b", b.ID); !errors.Is(err, ErrUploadNotFound) {
		t.Fatal("清理后仍可查询会话")
	}
	if _, ok, err := sendPart(t, m, "c", c, "xy", 2); !ok || err != nil {
		t.Fatal(ok, err)
	}
	if !m.TempBudget().TryAcquire(6) {
		t.Fatal("上传完成后应释放全部预算")
	}
	m.TempBudget().Release(6)
}

func TestFailedCheckpointRetainsConfirmedPrefix(t *testing.T) {
	for _, restart := range []bool{false, true} {
		name := "原会话"
		if restart {
			name = "重启后"
		}
		t.Run(name, func(t *testing.T) {
			dir := t.TempDir()
			m, _ := smallUploads(t, 6)
			if err := m.Restore(dir); err != nil {
				t.Fatal(err)
			}
			info := startSmall(t, m, "a", "abcdef")
			old, _, err := sendPart(t, m, "a", info, "abc", 3)
			if err != nil {
				t.Fatal(err)
			}
			path := m.sessions[info.ID].file.Name()
			if err := os.Mkdir(path+".json.new", 0700); err != nil {
				t.Fatal(err)
			}
			failed, ok, err := sendPart(t, m, "a", old, "def", 3)
			if err == nil || ok || failed.Offset != 3 || failed.ID != old.ID {
				t.Fatal("断点保存失败后未退回上次确认的位置")
			}
			if data, err := os.ReadFile(path); err != nil || string(data) != "abc" {
				t.Fatal("回退后的暂存文件内容不符", err)
			}
			if m.TempBudget().TryAcquire(4) {
				t.Fatal("已确认分片未占用预算")
			}
			if err := os.Remove(path + ".json.new"); err != nil {
				t.Fatal(err)
			}
			if restart {
				m.shutdown()
				m, _ = smallUploads(t, 6)
				if err := m.Restore(dir); err != nil {
					t.Fatal(err)
				}
			}
			if _, ok, err := sendPart(t, m, "a", old, "def", 3); !ok || err != nil {
				t.Fatal(ok, err)
			}
			if !m.TempBudget().TryAcquire(6) {
				t.Fatal("已完成上传未释放预算")
			}
			m.TempBudget().Release(6)
		})
	}
}

// 直传转为中转后，首片已使用预付流量。写入中断时保留剩余额度供续传。
func TestRestoreFallbackRecordsConsumedCredit(t *testing.T) {
	dir := t.TempDir()
	m, _ := smallUploads(t, 16)
	m.svc.SetObjectStore(objectstore.NewMemory())
	m.SetDirectUpload(recoverySigner{}, func(context.Context, string, int64) (int64, bool, error) { return 0, true, nil })
	if err := m.Restore(dir); err != nil {
		t.Fatal(err)
	}
	sha := blobSHA([]byte("data"))
	_, initial, err := m.start(t.Context(), "u", sha, 4, 0, "", uploadOptions{direct: true})
	if err != nil {
		t.Fatal(err)
	}
	_, info, err := m.start(t.Context(), "u", sha, 4, 0, "", uploadOptions{fallbackID: initial.ID})
	if err != nil {
		t.Fatal(err)
	}
	body := &recoveryBody{ReadCloser: io.NopCloser(strings.NewReader("da"))}
	_, _, err = m.Append(t.Context(), httptest.NewRecorder(), "u", info.ID, 0, body, 2, blobSHA([]byte("db")))
	if !errors.Is(err, ErrChunkHash) || body.paid != 2 {
		t.Fatal("分片校验结果或中转计量不符", err)
	}
	m.shutdown()
	restarted, _ := smallUploads(t, 16)
	if err := restarted.Restore(dir); err != nil {
		t.Fatal(err)
	}
	session := restarted.sessions[info.ID]
	if session == nil || session.prepaid != 2 || session.offset != 0 {
		t.Fatal("重启后没有保留实际剩余的中转额度")
	}
}

func TestRestoreOnlyVerifiedBytes(t *testing.T) {
	for _, tc := range []struct {
		name, content string
		valid         bool
	}{
		{"未确认的文件尾部", "abcdef", true},
		{"文件短于已确认的分片", "ab", false},
		{"文件内容与已确认的分片不符", "bad", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			m, _ := smallUploads(t, 16)
			if err := m.Restore(dir); err != nil {
				t.Fatal(err)
			}
			info := startSmall(t, m, "a", "abcdef")
			if _, _, err := sendPart(t, m, "a", info, "abc", 3); err != nil {
				t.Fatal(err)
			}
			path := m.sessions[info.ID].file.Name()
			m.shutdown()
			if err := os.WriteFile(path, []byte(tc.content), 0600); err != nil {
				t.Fatal(err)
			}
			n, _ := smallUploads(t, 16)
			if err := n.Restore(dir); err != nil {
				t.Fatal(err)
			}
			if !tc.valid {
				if len(n.sessions) != 0 {
					t.Fatal("恢复了错误的分片")
				}
				for _, name := range []string{path, path + ".json"} {
					if _, err := os.Stat(name); !os.IsNotExist(err) {
						t.Fatal("错误分片或记录未清理")
					}
				}
				return
			}
			if data, err := os.ReadFile(path); err != nil || string(data) != "abc" {
				t.Fatal("应仅保留已确认的内容", err)
			}
			if current, err := n.Get("a", info.ID); err != nil || current.Offset != 3 {
				t.Fatal("恢复位置不符", err)
			}
		})
	}
}
