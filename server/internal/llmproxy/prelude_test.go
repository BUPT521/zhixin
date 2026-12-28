package llmproxy

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/testutil"
)

// sseEvent 把一个事件写成 SSE 的一行 data；测试里的来源都按这个形状回应。
func sseEvent(payload string) string { return "data: " + payload + "\n\n" }

// newPreludeTestServer 起两条路由的代理：primary 是首条候选，backup 是备用，
// 两者的行为由测试各自写。
func newPreludeTestServer(t *testing.T, cfgFirstOutput time.Duration, primary, backup http.Handler) (*testEnv, *atomic.Int64, *atomic.Int64) {
	t.Helper()
	var primaryHits, backupHits atomic.Int64
	primarySrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		primaryHits.Add(1)
		primary.ServeHTTP(w, r)
	}))
	t.Cleanup(primarySrv.Close)
	backupSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		backupHits.Add(1)
		backup.ServeHTTP(w, r)
	}))
	t.Cleanup(backupSrv.Close)

	cfg := baseConfig()
	cfg.FirstOutputTimeout = cfgFirstOutput
	env := newTestServer(t, cfg, func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "primary", primarySrv.URL, "k1")
		putProvider(t, c, box, "backup", backupSrv.URL, "k2")
		putModel(t, c, ModelRecord{Name: "m", Kind: KindChat, Routes: []Route{
			{ProviderID: "primary", UpstreamModel: "a", Priority: 1},
			{ProviderID: "backup", UpstreamModel: "b", Priority: 2},
		}})
	})
	return env, &primaryHits, &backupHits
}

// streamReply 让备用来源回一条完整的流式回答。
func streamReply(text string) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, sseEvent(`{"type":"response.output_text.delta","delta":"`+text+`"}`))
		fmt.Fprint(w, sseEvent(`{"type":"response.completed","response":{"usage":{"total_tokens":5}}}`))
	})
}

// chatBody 的统一计量输入为 49，测试价目对每个输入和输出单位分别收取 1 和 2。
// 用户只支付交付的回答，来源上报的用量单独核对。
func checkChatPoints(t *testing.T, env *testEnv, token string, want int64) {
	t.Helper()
	var quota struct {
		Used int64 `json:"used_points"`
	}
	code := env.c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &quota)
	if code != http.StatusOK || quota.Used != want {
		t.Fatalf("预期消耗 %d 积分，得到 HTTP %d，已用 %d", want, code, quota.Used)
	}
}

// TestStreamPreludeReasoningBeforeOutput 核对正文之前的思考增量不会被当成
// “首字前的事件太多”而整次换来源。思考型模型在正文之前会连续输出 reasoning
// 增量，开启思考的第三方客户端因此会在每条路由上都撞上旧的 64 KiB 上限。
func TestStreamPreludeReasoningBeforeOutput(t *testing.T) {
	var reasoningHits atomic.Int64
	primary := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		reasoningHits.Add(1)
		w.Header().Set("Content-Type", "text/event-stream")
		filler := strings.Repeat("想", 30)
		// 约 180 KB 的思考增量：超过旧的 64 KiB 上限，在 1 MiB 以内。
		for i := 0; i < 2000; i++ {
			fmt.Fprint(w, sseEvent(`{"type":"response.reasoning_summary_text.delta","delta":"`+filler+`"}`))
		}
		fmt.Fprint(w, sseEvent(`{"type":"response.output_text.delta","delta":"答"}`))
		fmt.Fprint(w, sseEvent(`{"type":"response.completed","response":{"usage":{"total_tokens":5}}}`))
	})
	env, _, backupHits := newPreludeTestServer(t, 3*time.Second, primary, streamReply("备"))
	token := signIn(t, env.authSvc, "reasoning-prelude@b.cn")

	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token,
		bytes.NewReader(chatBody(true)), roundBudgetHeaders(10000))
	body := testutil.ReadBody(t, resp)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(body), "答") {
		t.Fatalf("首条来源应交付自己的正文，得到 %d %q", resp.StatusCode, body)
	}
	if reasoningHits.Load() != 1 || backupHits.Load() != 0 {
		t.Fatalf("不该换来源，得到 primary=%d backup=%d", reasoningHits.Load(), backupHits.Load())
	}
}

// TestStreamSwitchesAfterOpeningEvents 核对响应头与开场事件之后、首段正文之前
// 上游断开时换下一条候选：客户端只看到备用来源的正文，开场事件不外泄。
func TestStreamSwitchesAfterOpeningEvents(t *testing.T) {
	primary := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, sseEvent(`{"type":"response.created"}`))
		fmt.Fprint(w, sseEvent(`{"type":"response.in_progress"}`))
		fmt.Fprint(w, sseEvent(`{"type":"response.output_item.added","item":{"type":"message"}}`))
		w.(http.Flusher).Flush()
	})
	env, primaryHits, backupHits := newPreludeTestServer(t, time.Second, primary, streamReply("备"))
	token := signIn(t, env.authSvc, "prelude@b.cn")

	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token,
		bytes.NewReader(chatBody(true)), roundBudgetHeaders(5000))
	body := testutil.ReadBody(t, resp)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(body), "备") {
		t.Fatalf("应换到备用来源并转发它的正文，得到 %d %q", resp.StatusCode, body)
	}
	if strings.Contains(string(body), "response.created") {
		t.Fatalf("首条候选的开场事件不应转给客户端，得到 %q", body)
	}
	checkChatPoints(t, env, token, 49+1*2)
	if primaryHits.Load() != 1 || backupHits.Load() != 1 {
		t.Fatalf("每个来源应各尝试一次，得到 primary=%d backup=%d", primaryHits.Load(), backupHits.Load())
	}
}

func TestStreamSwitchesBeforeCompleteOutput(t *testing.T) {
	for _, tc := range []struct {
		name, ending string
		reported     int64
	}{
		{"unfinished tool", sseEvent(`{"type":"response.function_call_arguments.delta","delta":"{"}`), 0},
		{"failed", sseEvent(`{"type":"response.failed","response":{"usage":{"total_tokens":7}}}`), 7},
		{"empty completion", sseEvent(`{"type":"response.completed","response":{"usage":{"total_tokens":7}}}`), 7},
	} {
		t.Run(tc.name, func(t *testing.T) {
			primary := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				w.Header().Set("Content-Type", "text/event-stream")
				fmt.Fprint(w, sseEvent(`{"type":"response.created"}`), tc.ending)
			})
			env, primaryHits, backupHits := newPreludeTestServer(t, time.Second, primary, streamReply("备用正文"))
			token := signIn(t, env.authSvc, "complete-output@b.cn")
			resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token,
				bytes.NewReader(chatBody(true)), roundBudgetHeaders(5000))
			body := testutil.ReadBody(t, resp)
			if resp.StatusCode != http.StatusOK || !strings.Contains(string(body), "备用正文") || strings.Contains(string(body), "response.created") {
				t.Fatalf("应只交付备用来源，得到 %d %q", resp.StatusCode, body)
			}
			if primaryHits.Load() != 1 || backupHits.Load() != 1 {
				t.Fatalf("每条来源应尝试一次，得到 primary=%d backup=%d", primaryHits.Load(), backupHits.Load())
			}
			checkChatPoints(t, env, token, 49+4*2)
			if tc.reported > 0 {
				records := env.log.routeUsage(t)
				if len(records) != 2 {
					t.Fatalf("应保存两次尝试的用量，得到 %+v", records)
				}
				for _, record := range records {
					switch usageString(t, record, "provider_id") {
					case "primary":
						if usageInt(t, record, "tokens") != tc.reported ||
							!usageBool(t, record, "first_attempt") ||
							usageString(t, record, "outcome") == "success" {
							t.Fatalf("首发应按上游实际用量记为失败，得到 %+v", record)
						}
					case "backup":
						if usageInt(t, record, "tokens") != 5 || usageBool(t, record, "first_attempt") ||
							usageString(t, record, "outcome") != "success" {
							t.Fatalf("备用尝试应记为切换成功，得到 %+v", record)
						}
					}
				}
			}
		})
	}
}

func TestStreamBindsRouteAfterCompleteToolCall(t *testing.T) {
	primary := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, sseEvent(`{"type":"response.function_call_arguments.delta","delta":"{"}`))
		fmt.Fprint(w, sseEvent(`{"type":"response.output_item.done","item":{"type":"function_call","name":"read_material","call_id":"c1","arguments":"{}"}}`))
	})
	env, _, backupHits := newPreludeTestServer(t, time.Second, primary, streamReply("备用正文"))
	token := signIn(t, env.authSvc, "complete-tool@b.cn")
	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token,
		bytes.NewReader(chatBody(true)), roundBudgetHeaders(5000))
	body := testutil.ReadBody(t, resp)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(body), "read_material") || backupHits.Load() != 0 {
		t.Fatalf("完整工具调用之后应沿用当前来源，得到 %d %q，备用尝试 %d 次", resp.StatusCode, body, backupHits.Load())
	}
}

// TestStreamBindsRouteAfterFirstOutput 核对第一段正文到达之后不再换路：上游随后
// 断开时保留已经显示的正文，不把另一条来源的回答接在同一处。
func TestStreamBindsRouteAfterFirstOutput(t *testing.T) {
	primary := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, sseEvent(`{"type":"response.created"}`))
		fmt.Fprint(w, sseEvent(`{"type":"response.output_text.delta","delta":"半"}`))
		w.(http.Flusher).Flush()
	})
	env, _, backupHits := newPreludeTestServer(t, time.Second, primary, streamReply("备用"))
	token := signIn(t, env.authSvc, "bind@b.cn")

	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token,
		bytes.NewReader(chatBody(true)), roundBudgetHeaders(5000))
	body := testutil.ReadBody(t, resp)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(body), "半") {
		t.Fatalf("应保留首条候选已经给出的正文，得到 %d %q", resp.StatusCode, body)
	}
	if backupHits.Load() != 0 {
		t.Fatalf("首段正文之后不应再换路，备用来源被调用了 %d 次", backupHits.Load())
	}
}

// preludeCharges 保留每次尝试的结算金额，避免只核对最后一次结算。
type preludeCharges struct {
	stubPDFQuota
	units []int64
}

func (q *preludeCharges) Settle(_ context.Context, _, _ string, _ Kind, _ string, _, actual int64, _ Usage, _ SettleAttempt) error {
	q.units = append(q.units, actual)
	return nil
}

// 首字时限从发起请求开始。响应头和开场事件已用去 40 ms，不能再等完整的 100 ms。
// 用管道和虚拟时钟观察请求取消，避免将网络关闭通知的延迟计入首字时间。
func TestStreamPreludeTimeoutSwitches(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		cfg := baseConfig()
		cfg.FirstOutputTimeout = 100 * time.Millisecond
		price := microYuanScale
		route := func(id string, priority int) Route {
			return Route{ProviderID: id, UpstreamModel: id, Priority: priority, Enabled: true, Weight: 1,
				InputPrice: &price, CachedInputPrice: &price, OutputPrice: &price}
		}
		catalog := &failingReloadCatalog{
			providers: []ProviderRecord{
				{ID: "primary", BaseURL: "https://primary.invalid", Enabled: true},
				{ID: "backup", BaseURL: "https://backup.invalid", Enabled: true},
			},
			models: []ModelRecord{{Name: "m", Kind: KindChat, Enabled: true, Routes: []Route{
				route("primary", 1), route("backup", 2),
			}}},
		}
		log := slog.New(slog.DiscardHandler)
		router := NewRouter(catalog, nil, log)
		if err := router.Reload(t.Context()); err != nil {
			t.Fatal(err)
		}
		charges := &preludeCharges{}
		proxy := NewRoutedHandler(cfg, router, charges, nil, time.UTC, log)
		var requests []string
		var canceled time.Duration
		proxy.client.Transport = testRoundTripper(func(r *http.Request) (*http.Response, error) {
			_ = r.Body.Close()
			requests = append(requests, r.URL.Host)
			if r.URL.Host == "backup.invalid" {
				rec := httptest.NewRecorder()
				streamReply("备").ServeHTTP(rec, r)
				return rec.Result(), nil
			}
			start := time.Now()
			time.Sleep(40 * time.Millisecond)
			rd, wr := io.Pipe()
			go func() {
				defer wr.Close()
				if _, err := io.WriteString(wr, sseEvent(`{"type":"response.created"}`)); err != nil {
					t.Error(err)
					return
				}
				select {
				case <-r.Context().Done():
					canceled = time.Since(start)
				case <-time.After(800 * time.Millisecond):
					io.WriteString(wr, sseEvent(`{"type":"response.output_text.delta","delta":"迟"}`))
				}
			}()
			return &http.Response{StatusCode: http.StatusOK, Header: http.Header{"Content-Type": {"text/event-stream"}}, Body: rd}, nil
		})

		budget := int64(5000)
		resp := callResponses(t.Context(), proxy, string(chatBody(true)), RequestOptions{RoundBudgetMs: &budget})
		synctest.Wait()
		if resp.Code != http.StatusOK || !strings.Contains(resp.Body.String(), "备") || strings.Contains(resp.Body.String(), "response.created") {
			t.Fatalf("应只交付备用来源的回答，得到 %d %q", resp.Code, resp.Body.String())
		}
		if canceled != cfg.FirstOutputTimeout || !slices.Equal(requests, []string{"primary.invalid", "backup.invalid"}) {
			t.Fatalf("主来源应在首字时限到达时取消，再换到备用来源，实际 %v %v", canceled, requests)
		}
		if !slices.Equal(charges.units, []int64{0, 49 + 1*2}) {
			t.Fatalf("只应对交付的备用回答计费，得到 %v", charges.units)
		}
	})
}

// TestCandidatesExhaustedProblem 核对没有任何来源交付有效输出时的返回：502
// upstream_failed，并在 extra.reason 里标明来源已经全部试过，客户端据此进入
// 降级或恢复提示。
func TestCandidatesExhaustedProblem(t *testing.T) {
	// 两条来源都在收到请求之后直接断开：两次尝试都以连接错误结束，最后没有
	// 可以转给客户端的上游状态。
	broken := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if conn, _, err := w.(http.Hijacker).Hijack(); err == nil {
			_ = conn.Close()
		}
	})
	env, primaryHits, backupHits := newPreludeTestServer(t, time.Second, broken, broken)
	token := signIn(t, env.authSvc, "exhausted@b.cn")

	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token,
		bytes.NewReader(chatBody(true)), roundBudgetHeaders(5000))
	if resp.StatusCode != http.StatusBadGateway {
		t.Fatalf("候选全部失败应回 502，得到 %d", resp.StatusCode)
	}
	problem := testutil.ReadProblem(t, resp)
	if problem.Code != string(httpx.CodeUpstreamFailed) || problem.Extra["reason"] != "candidates_exhausted" {
		t.Fatalf("应标明候选已经耗尽，得到 %+v", problem)
	}
	if primaryHits.Load() != 1 || backupHits.Load() != 1 {
		t.Fatalf("两条候选都应被试过，得到 primary=%d backup=%d", primaryHits.Load(), backupHits.Load())
	}
	checkChatPoints(t, env, token, 0)
}

// TestStreamPreludeIsBoundedByBytes 核对开场事件达到暂存上限时换到备用来源。
func TestStreamPreludeIsBoundedByBytes(t *testing.T) {
	const padding = "0123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789"
	event := sseEvent(`{"type":"response.created","padding":"` + padding + `"}`)
	// 按当前上限换算条数，上限调整之后用例仍然成立。
	count := maxPreludeBytes/len(event) + 2
	primary := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		flusher := w.(http.Flusher)
		for range count {
			fmt.Fprint(w, event)
		}
		flusher.Flush()
		fmt.Fprint(w, sseEvent(`{"type":"response.output_text.delta","delta":"正文"}`))
		fmt.Fprint(w, sseEvent(`{"type":"response.completed","response":{"usage":{"total_tokens":5}}}`))
	})
	env, primaryHits, backupHits := newPreludeTestServer(t, 5*time.Second, primary, streamReply("备用"))
	token := signIn(t, env.authSvc, "prelude-bytes@b.cn")

	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token,
		bytes.NewReader(chatBody(true)), roundBudgetHeaders(5000))
	body := testutil.ReadBody(t, resp)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(body), "备用") || strings.Contains(string(body), "response.created") {
		t.Fatalf("暂存达到上限后应只交付备用来源，得到 %d %q", resp.StatusCode, body)
	}
	if primaryHits.Load() != 1 || backupHits.Load() != 1 {
		t.Fatalf("达到上限后应尝试备用来源，得到 primary=%d backup=%d", primaryHits.Load(), backupHits.Load())
	}
}

// TestStreamPreludeReasoningOverLimitContinuesWaiting 核对正文之前的思考增量超过
// 1 MiB 暂存上限时不再按故障中断，而是清除思考暂存并保留开场事件继续等待首字。
func TestStreamPreludeReasoningOverLimitContinuesWaiting(t *testing.T) {
	chunk := sseEvent(`{"type":"response.reasoning_summary_text.delta","delta":"` + strings.Repeat("思", 400) + `"}`)
	count := maxPreludeBytes/len(chunk) + 200
	primary := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, sseEvent(`{"type":"response.created","id":"r1"}`))
		flusher := w.(http.Flusher)
		for range count {
			fmt.Fprint(w, chunk)
		}
		flusher.Flush()
		fmt.Fprint(w, sseEvent(`{"type":"response.output_text.delta","delta":"长思考回答"}`))
		fmt.Fprint(w, sseEvent(`{"type":"response.completed","response":{"usage":{"total_tokens":8}}}`))
	})
	env, primaryHits, backupHits := newPreludeTestServer(t, 5*time.Second, primary, streamReply("备"))
	token := signIn(t, env.authSvc, "long-reasoning@b.cn")

	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token,
		bytes.NewReader(chatBody(true)), roundBudgetHeaders(10000))
	body := testutil.ReadBody(t, resp)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(body), "长思考回答") || !strings.Contains(string(body), "response.created") {
		t.Fatalf("超过 1 MiB 的思考流仍应交付原来源正文与开场事件，得到 %d %q", resp.StatusCode, body)
	}
	if primaryHits.Load() != 1 || backupHits.Load() != 0 {
		t.Fatalf("思考增量超限不应触发换路，得到 primary=%d backup=%d", primaryHits.Load(), backupHits.Load())
	}
	m, _ := env.proxy.router.current().model("m")
	if got := env.proxy.router.health.modelViews(m)[0]; got.route.failures != 0 || got.source.failures != 0 {
		t.Fatalf("正常完成的长思考不应累计失败，得到 %+v", got)
	}
}

// TestStreamPreludeReasoningScanLimitLeavesRouteHealthy 核对思考流达到扫描上限而
// 仍然没有首字时虽然换到备用来源，但只单独归类而不增加首条路由的失败计数。
func TestStreamPreludeReasoningScanLimitLeavesRouteHealthy(t *testing.T) {
	got := readPrelude(strings.NewReader(strings.Repeat(
		sseEvent(`{"type":"response.reasoning_text.delta","delta":"`+strings.Repeat("a", 80)+`"}`), 12,
	)), 256, 512)
	if !errors.Is(got.err, errReasoningPreludeTooLarge) {
		t.Fatalf("思考流超过扫描上限应返回专门错误，得到 %+v", got)
	}

	chunk := sseEvent(`{"type":"response.reasoning_text.delta","delta":"` + strings.Repeat("想", 400) + `"}`)
	count := maxPreludeBytes/len(chunk) + 200
	primary := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		for range count {
			fmt.Fprint(w, chunk)
		}
	})
	env, primaryHits, backupHits := newPreludeTestServer(t, 5*time.Second, primary, streamReply("备用答案"))
	env.proxy.scanLimit = maxPreludeBytes + 4096
	token := signIn(t, env.authSvc, "reasoning-scan-cap@b.cn")

	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token,
		bytes.NewReader(chatBody(true)), roundBudgetHeaders(5000))
	body := testutil.ReadBody(t, resp)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(body), "备用答案") {
		t.Fatalf("思考流触及扫描上限后应切换备用来源，得到 %d %q", resp.StatusCode, body)
	}
	if primaryHits.Load() != 1 || backupHits.Load() != 1 {
		t.Fatalf("应依次尝试两条来源，得到 primary=%d backup=%d", primaryHits.Load(), backupHits.Load())
	}
	m, _ := env.proxy.router.current().model("m")
	views := env.proxy.router.health.modelViews(m)
	if views[0].route.failures != 0 || views[0].source.failures != 0 {
		t.Fatalf("思考流超限不应累计首条路由故障计数，得到 %+v", views[0])
	}
}
