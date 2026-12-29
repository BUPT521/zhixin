package server

import (
	"fmt"
	"io"
	"math"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

func TestModelAccountsAndStatistics(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"r","object":"response","output":[{"type":"message","content":[{"type":"output_text","text":"答"}]}],"usage":{"input_tokens":1500,"output_tokens":250,"total_tokens":1750}}`)
	}))
	defer upstream.Close()
	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	h.configureModel(upstream.URL+"/v1", "zhixin-chat")
	token, _ := h.seedAccount("report@b.cn", true)
	call := func(method, path, key string, in, out any, want int) {
		t.Helper()
		if code := h.json(method, path, key, in, out); code != want {
			t.Fatalf("%s %s=%d want %d", method, path, code, want)
		}
	}
	const stats = "/admin/v1/statistics"
	const usage = "/v1/llm/usage"
	call("GET", stats, token, nil, nil, 401)
	call("GET", stats+"?days=91", testAdminToken, nil, nil, 400)
	call("GET", stats+"?workload=unknown", testAdminToken, nil, nil, 400)
	call("PUT", "/v1/llm/policy", token, map[string]string{"mode": "bad"}, nil, 400)
	call("PUT", "/v1/llm/policy", token, llmproxy.SpendingPolicy{Mode: "never", DailyPaidLimit: 2}, nil, 200)
	var profile struct {
		llmproxy.AccountUsage
		Prices api.UserTariff          `json:"prices"`
		Policy llmproxy.SpendingPolicy `json:"policy"`
	}
	call("GET", usage, token, nil, &profile, 200)
	if profile.Prices.Version != "v1" || profile.Policy.Mode != "never" || profile.Tasks == nil {
		t.Fatalf("profile=%+v", profile)
	}
	req := func(id string, want int) {
		t.Helper()
		resp := h.do("POST", "/v1/llm/responses", token, strings.NewReader(`{"model":"zhixin-chat","input":[],"max_output_tokens":16}`), map[string]string{"Content-Type": "application/json", "X-Zhixin-Task-Id": id})
		defer resp.Body.Close()
		body, _ := io.ReadAll(resp.Body)
		if resp.StatusCode != want {
			t.Fatalf("task %q: %d %s", id, resp.StatusCode, body)
		}
	}
	req("t1", 200)
	req("t1", 409)
	req("wrong task", 400)
	call("GET", usage+"?task_id=t1", token, nil, &profile, 200)
	t1Points := 0.0036
	if len(profile.Tasks) == 1 && profile.Tasks[0].Points == 0.0072 {
		t1Points = 0.0072
	}
	if len(profile.Tasks) != 1 || profile.Tasks[0].Outcome != "success" || profile.Tasks[0].Points != t1Points || profile.Tasks[0].FreePoints != t1Points || profile.ReservedPoints != 0 {
		t.Fatalf("receipt=%+v", profile)
	}
	old := profile.Prices
	old.OutputPoints = 2000
	var next api.UserTariff
	call("PUT", "/admin/v1/tariff", testAdminToken, old, &next, 200)
	call("PUT", "/admin/v1/tariff", testAdminToken, old, nil, 409)
	if next.Version == old.Version || next.OutputPoints != 2000 {
		t.Fatalf("tariff=%+v", next)
	}
	req("t2", 200)
	var report struct {
		Tasks, Points, Procurement map[string]float64
		Routes                     []map[string]any
		Anomalies                  []any
	}
	call("GET", stats+"?days=1&gate=app&purpose=chat&workload=foreground", testAdminToken, nil, &report, 200)
	wantTotal := math.Abs(report.Points["total"]-(t1Points+0.0052)) < 1e-9 || math.Abs(report.Points["total"]-(t1Points+0.0104)) < 1e-9
	if report.Tasks["complete"] != 2 || !wantTotal || report.Points["paid"] != 0 || report.Procurement["attempts"] != 2 || report.Procurement["total"] <= 0 || len(report.Routes) != 1 || len(report.Anomalies) != 0 {
		t.Fatalf("report=%+v", report)
	}
	call("GET", stats+"?gate=key", testAdminToken, nil, &report, 200)
	if report.Tasks["total"] != 0 || len(report.Routes) != 0 || report.Procurement["total"] != 0 {
		t.Fatalf("filtered=%+v", report)
	}
}
