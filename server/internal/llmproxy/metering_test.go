package llmproxy

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// settleFailingQuota 让结算固定失败，用来核对 settle 不把错误就地吞掉。
type settleFailingQuota struct {
	QuotaStore
	err error
}

func (q settleFailingQuota) Settle(context.Context, string, string, Kind, string, int64, int64, Usage, SettleAttempt) error {
	return q.err
}

// TestSettleReturnsTheQuotaError 核对结算失败会交回调用方：由它连着请求号与用量写
// 日志，预留的补退与待补偿记录由额度实现负责（ADR-0086）。
func TestSettleReturnsTheQuotaError(t *testing.T) {
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	router := NewRouter(OpenTestStore(t), config.Random(), log)
	if err := router.Reload(context.Background()); err != nil {
		t.Fatalf("reload: %v", err)
	}
	want := errors.New("结算超时")
	quota := settleFailingQuota{QuotaStore: OpenTestStore(t, "u1", "u2"), err: want}
	p := NewRoutedHandler(baseConfig(), router, quota, quota, time.UTC, log)
	r := httptest.NewRequest(http.MethodPost, "/v1/llm/responses", nil)
	if err := p.settle(r, "u1", "2026-11-18", KindChat, "", 100, 50, Usage{}, attemptOf(false)); !errors.Is(err, want) {
		t.Fatalf("settle 应把额度实现的错误交回调用方，得到 %v", err)
	}
}

func TestSettlementFailureLog(t *testing.T) {
	const day = "2026-11-18"
	for _, kind := range []Kind{KindPDF, KindChat} {
		t.Run(string(kind), func(t *testing.T) {
			var logs bytes.Buffer
			quota := &stubPDFQuota{settleErr: errors.New("settlement timeout")}
			p := &Proxy{quota: quota, log: slog.New(slog.NewJSONHandler(&logs, nil))}
			r := httptest.NewRequest(http.MethodPost, "/", strings.NewReader("private-content"))
			r.Header.Set("X-Request-Id", "request-test")
			r.Header.Set("Authorization", "Bearer private-credential")
			var reservationID string
			httpx.RequestID(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				ctx, cancel := context.WithCancel(auth.WithPrincipal(r.Context(), auth.Principal{UserID: "user", KeyID: "key-id"}))
				defer cancel()
				if kind == KindPDF {
					reservation := WithReservation(ctx)
					reservationID = ReservationID(reservation)
					cancel()
					p.settlePDF(reservation, "user", day, "key-id", 100, 30, false)
					return
				}
				price := ptr64(1_000_000)
				route := liveRoute{Route: Route{InputPrice: price, CachedInputPrice: price, OutputPrice: price}}
				model := &liveModel{ModelRecord: ModelRecord{Kind: KindChat}}
				finish, err := p.budget(r.WithContext(ctx), "user", day, model)(route, Usage{Input: 100}, true)
				if err != nil {
					t.Fatal(err)
				}
				stream := sseEvent(`{"type":"response.output_text.delta","delta":"private-answer"}`) +
					sseEvent(`{"type":"response.completed","response":{"usage":{"input_tokens":20,"output_tokens":10,"total_tokens":30}}}`)
				result, _, err, failed := p.copyStream(w, strings.NewReader(stream))
				if (err != nil && !errors.Is(err, io.EOF)) || failed || !result.success {
					t.Fatalf("stream failed: %+v, %v", result, err)
				}
				cancel()
				finish(result)
			})).ServeHTTP(httptest.NewRecorder(), r)
			if strings.Contains(logs.String(), "private-") || strings.Contains(logs.String(), "key-id") || strings.Contains(logs.String(), `"user_id"`) {
				t.Fatal("request or response leaked into logs")
			}
			wantUnits := int64(30)
			if kind == KindChat {
				// 上游实报 input_tokens=20 小于估算 100，按 20 加交付输出 5×4=20 结算。
				wantUnits = 40
			}
			count := 0
			for line := range bytes.Lines(logs.Bytes()) {
				var row map[string]any
				if err := json.Unmarshal(line, &row); err != nil {
					t.Fatal(err)
				}
				if row["msg"] != "settle llm usage" {
					continue
				}
				count++
				id, _ := row["reservation_id"].(string)
				if id == "" || (reservationID != "" && id != reservationID) {
					t.Fatalf("invalid reservation ID: %q", id)
				}
				for key, want := range map[string]any{
					"level": "ERROR", "request_id": "request-test",
					"day": day, "kind": string(kind), "personal_api": true,
					"reserved_units": float64(100), "billed_units": float64(wantUnits),
					"error": "settlement timeout",
				} {
					if row[key] != want {
						t.Errorf("%s=%v, want %v", key, row[key], want)
					}
				}
			}
			if count != 1 || quota.settled != wantUnits {
				t.Fatalf("failure logs=%d settled=%d", count, quota.settled)
			}
		})
	}
}
