package server

import (
	"bytes"
	"context"
	"net/http"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

// TestUnreferencedAttachmentsReclaimedAfterGrace 验证 Sync v2 未引用附件清理：
// 仍在活跃 sync_row 引用的附件保留（这里用题干图片 question.image_hashes_json）；
// 未被任何活跃行（或已被墓碑覆盖）引用的附件在
// 超过宽限期之后由定期回收删除并释放账号存储配额。
func TestUnreferencedAttachmentsReclaimedAfterGrace(t *testing.T) {
	h := newHarness(t, map[string]string{
		"ZHIXIN_MAX_ACCOUNT_ATTACHMENT_BYTES": "950",
	})
	token := h.signUp("z11-v2@b.cn")

	data1 := bytes.Repeat([]byte("a"), 600)
	dataSmall := bytes.Repeat([]byte("c"), 250)
	dataNew := bytes.Repeat([]byte("b"), 350) // 600+250+350 > 950; 释放 250 后 600+350 <= 950
	shaLive := blobSHA(data1)
	shaDead := blobSHA(dataSmall)
	shaNew := blobSHA(dataNew)

	for _, item := range []struct {
		sha  string
		body []byte
	}{
		{shaLive, data1},
		{shaDead, dataSmall},
	} {
		if resp := h.do(http.MethodPut, "/v1/blobs/"+item.sha, token, bytes.NewReader(item.body), nil); resp.StatusCode != http.StatusCreated {
			t.Fatalf("upload %s: %d", item.sha, resp.StatusCode)
		}
	}
	// 超限上传返回 413 storage_full。
	if resp := h.do(http.MethodPut, "/v1/blobs/"+shaNew, token, bytes.NewReader(dataNew), nil); resp.StatusCode != http.StatusRequestEntityTooLarge {
		t.Fatalf("超限上传应回 413，得到 %d", resp.StatusCode)
	}

	now := time.Now().UTC().Format(time.RFC3339Nano)
	var pushOut api.SyncPushResult
	if code := h.json(http.MethodPost, "/v2/sync/push", token, map[string]any{
		"generation": 1,
		"rows": []map[string]any{
			{
				"table_name": "question",
				"row_id":     "m1",
				"updated_at": now,
				"payload":    map[string]any{"id": "m1", "image_hashes_json": `["` + shaLive + `"]`},
			},
		},
	}, &pushOut); code != http.StatusOK || pushOut.Head != 1 {
		t.Fatalf("push material ref: %d %+v", code, pushOut)
	}

	// 后台清理保持生产宽限期，只有本次手动清理使用未来时间。
	reclaimAt := time.Now().UTC().Add(h.cfg.AttachmentOrphanGrace + time.Hour)
	syncSvc := syncsvc.NewService(h.stores.Sync, SyncProtocolVersion, ClientSchemaVersion, MinClientSchemaVersion).
		SetAttachmentGrace(h.cfg.AttachmentOrphanGrace).SetClock(func() time.Time { return reclaimAt })
	reclaimed, err := syncSvc.ReclaimExpiredOrphans(context.Background())
	if err != nil || reclaimed != 1 {
		t.Fatalf("reclaim unreferenced: err=%v reclaimed=%d", err, reclaimed)
	}
	if resp := h.do(http.MethodHead, "/v1/blobs/"+shaDead, token, nil, nil); resp.StatusCode != http.StatusNotFound {
		t.Fatalf("未引用附件应回收删除，得到 %d", resp.StatusCode)
	}
	if resp := h.do(http.MethodHead, "/v1/blobs/"+shaLive, token, nil, nil); resp.StatusCode != http.StatusOK {
		t.Fatalf("活跃行引用的附件不应删除，得到 %d", resp.StatusCode)
	}
	// 配额已释放，可以继续上传。
	if resp := h.do(http.MethodPut, "/v1/blobs/"+shaNew, token, bytes.NewReader(dataNew), nil); resp.StatusCode != http.StatusCreated {
		t.Fatalf("释放配额后应可继续上传，得到 %d", resp.StatusCode)
	}
}

// TestSyncV2RebaselineGenerationMismatch 核对整库恢复 rebaseline 递增世代与旧世代拦截。
func TestSyncV2RebaselineGenerationMismatch(t *testing.T) {
	h := newHarness(t, nil)
	token := h.signUp("rebaseline@b.cn")
	now := time.Now().UTC().Format(time.RFC3339Nano)

	var pushOut api.SyncPushResult
	if code := h.json(http.MethodPost, "/v2/sync/push", token, map[string]any{
		"generation": 1,
		"rows": []map[string]any{{
			"table_name": "memory",
			"row_id":     "m1",
			"updated_at": now,
			"payload":    map[string]any{"id": "m1", "content": "old"},
		}},
	}, &pushOut); code != http.StatusOK || pushOut.Generation != 1 {
		t.Fatalf("initial push: %d %+v", code, pushOut)
	}

	var rb api.SyncRebaselineResult
	if code := h.json(http.MethodPost, "/v2/sync/rebaseline", token, map[string]any{
		"expected_generation": 1, "expected_head": pushOut.Head,
		"rows": []map[string]any{{
			"table_name": "memory",
			"row_id":     "m2",
			"updated_at": now,
			"payload":    map[string]any{"id": "m2", "content": "restored"},
		}},
	}, &rb); code != http.StatusOK || rb.Generation != 2 || rb.Head != 1 {
		t.Fatalf("rebaseline: %d %+v", code, rb)
	}

	// 旧世代设备继续按 generation=1 推送会被拒绝并返回 409 generation_mismatch。
	var p problem
	if code := h.json(http.MethodPost, "/v2/sync/push", token, map[string]any{
		"generation": 1,
		"rows": []map[string]any{{
			"table_name": "memory",
			"row_id":     "m3",
			"updated_at": now,
			"payload":    map[string]any{"id": "m3", "content": "stale"},
		}},
	}, &p); code != http.StatusConflict || p.Extra["reason"] != "generation_mismatch" {
		t.Fatalf("stale generation push should fail 409, got %d %+v", code, p)
	}

	// 旧世代设备拉取触发 reset_required=true，从头获取恢复基线。
	var pull api.SyncPullPage
	if code := h.json(http.MethodGet, "/v2/sync/pull?after_seq=5&generation=1", token, nil, &pull); code != http.StatusOK ||
		!pull.ResetRequired || pull.Generation != 2 || len(pull.Rows) != 1 || pull.Rows[0].RowId != "m2" {
		t.Fatalf("stale generation pull: %d %+v", code, pull)
	}
}
