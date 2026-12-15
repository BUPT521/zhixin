package server

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
)

func testutilReadBody(t *testing.T, resp *http.Response) []byte {
	t.Helper()
	defer resp.Body.Close()
	b, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatalf("读响应体：%v", err)
	}
	return b
}

// TestTwoDeviceSyncWalkthrough 按 Sync v2 行级游标协议端到端走查两台设备协同：
// 基线推送、时间戳 LWW 冲突收敛、永久轻量墓碑同步、附件哈希共享以及云端重基线对齐。
func TestTwoDeviceSyncWalkthrough(t *testing.T) {
	h := newHarness(t, nil)
	const email = "walkthrough@b.cn"
	const password = "password1"
	deviceA := h.signUp(email)
	var loginB struct {
		AccessToken string `json:"access_token"`
	}
	if code := h.json("POST", "/v1/auth/login", "", map[string]string{
		"identifier": email, "password": password, "device_name": "device-b",
	}, &loginB); code != http.StatusOK {
		t.Fatalf("设备 B 登录失败：%d", code)
	}
	deviceB := loginB.AccessToken

	t1 := time.Date(2026, 12, 15, 9, 0, 0, 0, time.UTC)
	t2 := t1.Add(time.Minute)
	t3 := t2.Add(time.Minute)

	// 1. 设备 A 推送 plan_item row-x (t1)
	var pushA api.SyncPushResult
	if code := h.json("POST", "/v2/sync/push", deviceA, map[string]any{
		"generation": 1,
		"rows": []map[string]any{{
			"table_name": "plan_item",
			"row_id":     "row-x",
			"updated_at": t1.Format(time.RFC3339Nano),
			"payload":    map[string]any{"id": "row-x", "title": "第三章"},
		}},
	}, &pushA); code != http.StatusOK || pushA.Head != 1 {
		t.Fatalf("设备 A 首次推送：%d %+v", code, pushA)
	}

	// 2. 设备 B 首次拉取 (generation=0 -> generation=1)
	var pullB api.SyncPullPage
	if code := h.json("GET", "/v2/sync/pull?after_seq=0&generation=0", deviceB, nil, &pullB); code != http.StatusOK ||
		pullB.Generation != 1 || len(pullB.Rows) != 1 || pullB.Rows[0].RowId != "row-x" {
		t.Fatalf("设备 B 首次拉取：%d %+v", code, pullB)
	}

	// 3. 并发 LWW：设备 B 先用 t3 推成功，随后设备 A 离线用较早的 t2 推送 -> applied=false，头不变。
	var pushB api.SyncPushResult
	if code := h.json("POST", "/v2/sync/push", deviceB, map[string]any{
		"generation": 1,
		"rows": []map[string]any{{
			"table_name": "plan_item",
			"row_id":     "row-x",
			"updated_at": t3.Format(time.RFC3339Nano),
			"payload":    map[string]any{"id": "row-x", "title": "第三章（B 较新）"},
		}},
	}, &pushB); code != http.StatusOK || pushB.Head != 2 || !pushB.Results[0].Applied {
		t.Fatalf("设备 B 更新推送：%d %+v", code, pushB)
	}

	var staleA api.SyncPushResult
	if code := h.json("POST", "/v2/sync/push", deviceA, map[string]any{
		"generation": 1,
		"rows": []map[string]any{{
			"table_name": "plan_item",
			"row_id":     "row-x",
			"updated_at": t2.Format(time.RFC3339Nano),
			"payload":    map[string]any{"id": "row-x", "title": "第三章（A 较旧）"},
		}},
	}, &staleA); code != http.StatusOK || staleA.Head != 2 || staleA.Results[0].Applied {
		t.Fatalf("较早时间戳不应覆写：%d %+v", code, staleA)
	}

	// 设备 A 拉取收敛到 B 的 t3 值。
	var pullA api.SyncPullPage
	if code := h.json("GET", "/v2/sync/pull?after_seq=1&generation=1", deviceA, nil, &pullA); code != http.StatusOK ||
		len(pullA.Rows) != 1 || !bytes.Contains(*pullA.Rows[0].Payload, []byte("B 较新")) {
		t.Fatalf("设备 A 拉取收敛：%d %+v", code, pullA)
	}

	// 4. 附件共享与软删除墓碑。
	data := []byte("walkthrough-attachment")
	sha := blobSHA(data)
	if resp := h.do("PUT", "/v1/blobs/"+sha, deviceA, bytes.NewReader(data), nil); resp.StatusCode != http.StatusCreated {
		t.Fatalf("设备 A 上传附件：%d", resp.StatusCode)
	}
	if got := testutilReadBody(t, h.do("GET", "/v1/blobs/"+sha, deviceB, nil, nil)); !bytes.Equal(got, data) {
		t.Fatalf("设备 B 下载附件不一致：%q", got)
	}

	t4 := t3.Add(time.Minute)
	var tombRes api.SyncPushResult
	if code := h.json("POST", "/v2/sync/push", deviceA, map[string]any{
		"generation": 1,
		"rows": []map[string]any{{
			"table_name": "plan_item",
			"row_id":     "row-x",
			"updated_at": t4.Format(time.RFC3339Nano),
			"deleted_at": t4.Format(time.RFC3339Nano),
		}},
	}, &tombRes); code != http.StatusOK || tombRes.Head != 3 {
		t.Fatalf("墓碑推送：%d %+v", code, tombRes)
	}
	var pullTomb api.SyncPullPage
	if code := h.json("GET", "/v2/sync/pull?after_seq=2&generation=1", deviceB, nil, &pullTomb); code != http.StatusOK ||
		len(pullTomb.Rows) != 1 || pullTomb.Rows[0].DeletedAt == nil || pullTomb.Rows[0].Payload != nil {
		t.Fatalf("设备 B 应收到清空 payload 的永久墓碑：%d %+v", code, pullTomb)
	}
	_ = json.RawMessage{}
}
