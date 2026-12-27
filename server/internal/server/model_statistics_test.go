package server

import (
	"fmt"
	"io"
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
	if len(profile.Tasks) != 1 || profile.Tasks[0].Outcome != "success" || profile.Tasks[0].Points != .017 || profile.Tasks[0].FreePoints != .017 || profile.ReservedPoints != 0 {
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
	call("GET", stats+"?days=7&gate=app&purpose=chat&workload=foreground", testAdminToken, nil, &report, 200)
	if report.Tasks["complete"] != 2 || report.Points["total"] != .035 || report.Points["paid"] != 0 || report.Procurement["attempts"] != 2 || report.Procurement["total"] <= 0 || len(report.Routes) != 1 || len(report.Anomalies) != 0 {
		t.Fatalf("report=%+v", report)
	}
	var summary map[string]any
	call("GET", stats+"?days=7&summary=true", testAdminToken, nil, &summary, 200)
	for _, key := range []string{"prices", "anomalies", "routes", "payments", "failures"} {
		if _, exists := summary[key]; exists {
			t.Fatalf("overview must omit %s", key)
		}
	}
	daily := summary["daily"].([]any)
	var delivered float64
	for _, value := range daily {
		day := value.(map[string]any)
		if date := day["day"].(string); date < summary["from_day"].(string) || date > summary["to_day"].(string) {
			t.Fatalf("day outside report: %s", date)
		}
		delivered += day["complete"].(float64)
	}
	if delivered != report.Tasks["complete"] || summary["tasks"].(map[string]any)["total"] != report.Tasks["total"] ||
		summary["points"].(map[string]any)["total"] != report.Points["total"] {
		t.Fatalf("inconsistent overview: %+v", summary)
	}
	call("GET", stats+"?gate=key&summary=true", testAdminToken, nil, &summary, 200)
	if len(summary["daily"].([]any)) != 0 {
		t.Fatal("filter should yield an empty series")
	}
	call("GET", stats+"?gate=key", testAdminToken, nil, &report, 200)
	if report.Tasks["total"] != 0 || len(report.Routes) != 0 || report.Procurement["total"] != 0 {
		t.Fatalf("filtered=%+v", report)
	}
}
