package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

// TestSyncAssetsReclaimsOrphansAndFreesQuota 端到端核对 Z11：
// PUT /v1/sync/assets 按客户端引用集合把不在集合里的业务附件标成待回收，过了宽限期
// 后删除对象字节与索引行并释放配额，后续上传原本会超限的新附件可以成功。
func TestSyncAssetsReclaimsOrphansAndFreesQuota(t *testing.T) {
	h := newHarness(t, map[string]string{
		"ZHIXIN_MAX_ACCOUNT_ATTACHMENT_BYTES": "900",
		"ZHIXIN_SYNC_SNAPSHOT_GRACE":          "1ns",
	})
	token := h.signUp("z11-quota@b.cn")

	data1 := bytes.Repeat([]byte("a"), 600)
	data2 := bytes.Repeat([]byte("b"), 400) // 600+400 > 900 -> 超过上限；先试存 600 + 250 = 850
	dataSmall := bytes.Repeat([]byte("c"), 250)
	sha1 := blobSHA(data1)
	shaSmall := blobSHA(dataSmall)
	sha3 := blobSHA(data2)

	for _, item := range []struct {
		sha  string
		body []byte
	}{
		{sha1, data1},
		{shaSmall, dataSmall},
	} {
		if resp := h.do(http.MethodPut, "/v1/blobs/"+item.sha, token, bytes.NewReader(item.body), nil); resp.StatusCode != http.StatusCreated {
			t.Fatalf("upload %s: %d", item.sha, resp.StatusCode)
		}
	}
	// 850 + 400 > 900 -> 返回 413 storage_full。
	if resp := h.do(http.MethodPut, "/v1/blobs/"+sha3, token, bytes.NewReader(data2), nil); resp.StatusCode != http.StatusRequestEntityTooLarge {
		t.Fatalf("超限上传应回 413，得到 %d", resp.StatusCode)
	}

	// 推一条提交后只申报 sha1 仍在引用（模拟用户删除了对应 shaSmall 的材料并同步）。
	after := map[string]any{"name": "mat1"}
	if code := h.json(http.MethodPost, "/v1/sync/commits", token, map[string]any{
		"base_seq": 0,
		"commits": []map[string]any{{
			"uid": "z11-u1", "device_id": "d1", "schema_version": SyncProtocolVersion,
			"kind": "write", "actor": "user", "action": "add", "created_at": "2026-12-01 10:00:00",
			"changes": []map[string]any{{"table": "material", "row_key": "m1", "op": "insert", "after": after}},
		}},
	}, nil); code != http.StatusOK {
		t.Fatalf("push commit: %d", code)
	}

	// 上报清单仅保留 sha1：因为宽限期设成 1ns，shaSmall 先标记再等极短时间后下一次
	// SyncAssets / ReclaimExpiredOrphans 即删除它并释放 250 字节配额。
	var headOut api.SyncHead
	if code := h.json(http.MethodPut, "/v1/sync/assets", token, map[string]any{
		"seq":    1,
		"hashes": []string{sha1},
	}, &headOut); code != http.StatusOK || headOut.Head != 1 {
		t.Fatalf("PUT /v1/sync/assets: %d %+v", code, headOut)
	}
	time.Sleep(5 * time.Millisecond)
	if code := h.json(http.MethodPut, "/v1/sync/assets", token, map[string]any{
		"seq":    1,
		"hashes": []string{sha1},
	}, &headOut); code != http.StatusOK {
		t.Fatalf("second PUT /v1/sync/assets: %d", code)
	}

	// 未引用的旧附件应已删除，仍在引用的 sha1 保留，新上传 sha3（400B，600+400>900? Wait:
	// 测试下限 600 -> 再上传 300B 合计 900B）应在释放后落库成功。
	if resp := h.do(http.MethodHead, "/v1/blobs/"+shaSmall, token, nil, nil); resp.StatusCode != http.StatusNotFound {
		t.Fatalf("已回收的未引用附件应返回 404，得到 %d", resp.StatusCode)
	}
	if resp := h.do(http.MethodHead, "/v1/blobs/"+sha1, token, nil, nil); resp.StatusCode != http.StatusOK {
		t.Fatalf("仍在引用的附件不应删除，得到 %d", resp.StatusCode)
	}
	dataFit := bytes.Repeat([]byte("d"), 300) // 600 + 300 == 900（若 250 未释放则 850+300=1150>900）
	if resp := h.do(http.MethodPut, "/v1/blobs/"+blobSHA(dataFit), token, bytes.NewReader(dataFit), nil); resp.StatusCode != http.StatusCreated {
		t.Fatalf("释放配额后新上传应成功，得到 %d", resp.StatusCode)
	}

	// seq 不匹配应返回 409。
	if code := h.json(http.MethodPut, "/v1/sync/assets", token, map[string]any{
		"seq":    0,
		"hashes": []string{sha1},
	}, nil); code != http.StatusConflict {
		t.Fatalf("过时 seq 应返回 409，得到 %d", code)
	}
}

// TestCrossProtocolCloudRebaselineAndGeneration 核对 Z1 跨协议升级后的云端重基线：
// 云端存在旧协议提交时，直接推新协议返回 409 schema_rebaseline，重置重建后 log_schema_version
// 对齐当前协议、generation 加一。
func TestCrossProtocolCloudRebaselineAndGeneration(t *testing.T) {
	ctx := context.Background()
	h := newHarness(t, nil)
	token := h.signUp("cross-proto@b.cn")
	var me struct {
		UserID string `json:"user_id"`
	}
	if code := h.json(http.MethodGet, "/v1/me", token, nil, &me); code != http.StatusOK {
		t.Fatalf("GET /v1/me: %d", code)
	}

	// 模拟升级前以旧同步协议写入的一条云端提交。
	oldAfter := json.RawMessage(`{}`)
	if _, err := h.stores.Sync.Append(ctx, me.UserID, 0, []syncsvc.Commit{{
		Uid:           "old-1",
		DeviceId:      "device-a",
		SchemaVersion: SyncProtocolVersion - 1,
		Kind:          api.Write,
		Actor:         api.User,
		Action:        "旧版记录",
		CreatedAt:     "2026-12-01 09:00:00",
		Changes: []syncsvc.Change{{
			Table: "memory", RowKey: "m1", Op: api.Insert, After: &oldAfter,
		}},
	}}, syncsvc.CompactPolicy{}, syncsvc.DeviceRoster{}); err != nil {
		t.Fatalf("seed old commit: %v", err)
	}

	// 验证 head 带回旧 log_schema_version，直接推新版返回 409。
	var headBefore api.SyncHead
	if code := h.json(http.MethodGet, "/v1/sync/head", token, nil, &headBefore); code != http.StatusOK {
		t.Fatalf("head: %d", code)
	}
	if headBefore.SchemaVersion != SyncProtocolVersion || headBefore.LogSchemaVersion == nil || *headBefore.LogSchemaVersion != SyncProtocolVersion-1 {
		t.Fatalf("head 应报告服务端版本 %d 与云端旧协议 %d，实际 %+v", SyncProtocolVersion, SyncProtocolVersion-1, headBefore)
	}
	if headBefore.Generation == nil || *headBefore.Generation != 0 {
		t.Fatalf("初始 generation 应为 0，实际 %+v", headBefore.Generation)
	}

	pushBody := map[string]any{
		"base_seq": 1,
		"commits": []map[string]any{{
			"uid": "new-1", "device_id": "device-a", "schema_version": SyncProtocolVersion,
			"kind": "baseline", "actor": "system", "action": "新版", "created_at": "2026-12-01 10:00:00",
			"changes": []map[string]any{{"table": "memory", "row_key": "m1", "op": "insert", "after": map[string]any{}}},
		}},
	}
	var p problem
	if code := h.json(http.MethodPost, "/v1/sync/commits", token, pushBody, &p); code != http.StatusConflict || p.Extra["reason"] != "schema_rebaseline" {
		t.Fatalf("跨协议混推应返回 409 schema_rebaseline，得到 %d %+v", code, p)
	}

	// 旧客户端发出的旧协议提交仍会被服务端拒绝（400 invalid_request）。
	oldPush := map[string]any{
		"base_seq": 1,
		"commits": []map[string]any{{
			"uid": "old-2", "device_id": "device-old", "schema_version": SyncProtocolVersion - 1,
			"kind": "write", "actor": "user", "action": "旧版", "created_at": "2026-12-01 10:00:00",
			"changes": []map[string]any{{"table": "memory", "row_key": "m2", "op": "insert", "after": map[string]any{}}},
		}},
	}
	if code := h.json(http.MethodPost, "/v1/sync/commits", token, oldPush, &p); code != http.StatusBadRequest || p.Code != "invalid_request" {
		t.Fatalf("旧客户端推旧协议应回 400 invalid_request，得到 %d %+v", code, p)
	}

	// 首台升级设备重置云端提交序列并推送新版基线，generation 递增、其余设备据此重对齐。
	if code := h.json(http.MethodDelete, "/v1/sync/commits", token, map[string]string{"password": "password1"}, nil); code != http.StatusNoContent {
		t.Fatalf("reset sync commits: %d", code)
	}
	pushBody["base_seq"] = 0
	if code := h.json(http.MethodPost, "/v1/sync/commits", token, pushBody, nil); code != http.StatusOK {
		t.Fatalf("重置后推新版基线应成功，得到 %d", code)
	}
	var headAfter api.SyncHead
	if code := h.json(http.MethodGet, "/v1/sync/head", token, nil, &headAfter); code != http.StatusOK {
		t.Fatalf("head after rebaseline: %d", code)
	}
	if headAfter.Generation == nil || *headAfter.Generation != 1 || headAfter.LogSchemaVersion == nil || *headAfter.LogSchemaVersion != SyncProtocolVersion {
		t.Fatalf("重基线后 generation 应为 1、log_schema_version 应为 %d，实际 %+v", SyncProtocolVersion, headAfter)
	}
}
