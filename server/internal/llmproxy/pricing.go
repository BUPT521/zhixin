package llmproxy

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"math"
	"net/http"
	"regexp"
	"strconv"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// User prices never depend on which provider eventually serves a request.
type TariffStore interface {
	CurrentTariff(context.Context) (api.UserTariff, error)
	PublishTariff(context.Context, api.UserTariff) (api.UserTariff, error)
	TaskTariff(ctx context.Context, user, key, task, model, purpose, day string) (api.UserTariff, string, error)
}
type SpendingStore interface {
	SpendingPolicy(context.Context, string) (SpendingPolicy, error)
	SaveSpendingPolicy(context.Context, string, SpendingPolicy) error
	AccountUsageForTask(context.Context, string, string, string) (AccountUsage, error)
}
type priceKey struct{}
type pricedTask struct {
	Accounting
	prices   api.UserTariff
	quoted   int64
	attempts int
}

// 未接入持久化价目时沿用与新库一致的初始版本。
func initialTariff() api.UserTariff {
	return api.UserTariff{
		Version: "v1", InputPoints: 500, OutputPoints: 1000,
		EmbeddingPoints: 50, PdfPagePoints: 1, ImageTokens: estimatedImageTokens,
	}
}

func customerUnits(pr api.UserTariff, k Kind, input, output int64) int64 {
	rate := pr.InputPoints
	if k == KindEmbedding {
		rate = pr.EmbeddingPoints
		output = 0
	}
	if input == 0 && output == 0 {
		return 0
	}
	return max(1, costFromTerms([2]int64{input, rate * config.PointUnits}, [2]int64{output, pr.OutputPoints * config.PointUnits}))
}
func pageUnits(pr api.UserTariff) int64 {
	return int64(math.Round(pr.PdfPagePoints * float64(config.PointUnits)))
}
func quotedPoints(r *http.Request) float64 {
	t, _ := r.Context().Value(priceKey{}).(*pricedTask)
	if t == nil {
		return 0
	}
	return float64(t.quoted) / float64(config.PointUnits)
}

var identifier = regexp.MustCompile(`^[a-zA-Z0-9_.:-]{1,64}$`)

func writeTaskConflict(w http.ResponseWriter, r *http.Request) {
	httpx.WriteProblem(w, r, 409, "task_conflict", "task is pending, already delivered or inconsistent; check original receipt")
}

func (p *Proxy) priceRequest(w http.ResponseWriter, r *http.Request, model, purpose string, body any, background bool) (*http.Request, string, bool) {
	pr := auth.MustPrincipal(r.Context())
	day := p.day()
	taskID, stepID := r.Header.Get("X-Zhixin-Task-Id"), r.Header.Get("X-Zhixin-Step-Id")
	if pr.KeyID != "" {
		taskID, stepID = r.Header.Get("Idempotency-Key"), "1"
	}
	if taskID == "" {
		taskID = rand.Text()
	}
	if stepID == "" {
		stepID = "1"
	}
	a := Accounting{TaskID: taskID, StepID: stepID, Purpose: purpose, Model: model, Background: background, AllowPaid: r.Header.Get("X-Zhixin-Allow-Paid") == "1"}
	if !identifier.MatchString(taskID) || !identifier.MatchString(stepID) {
		httpx.WriteProblem(w, r, 400, httpx.CodeInvalidRequest, "invalid task or step identifier")
		return r, day, false
	}
	if raw := r.Header.Get("X-Zhixin-Max-Points"); raw != "" {
		cap, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || cap < 0 || cap > 1000000 || (cap == 0 && purpose != "pdf") {
			httpx.WriteProblem(w, r, 400, httpx.CodeInvalidRequest, "invalid maximum points")
			return r, day, false
		}
		if cap == 0 {
			p.writeQuotaExceeded(w, r, pr.UserID, day, KindPDF, QuotaReasonPolicy)
			return r, day, false
		}
		a.MaxPoints = cap
	}
	prices := initialTariff()
	if store, ok := p.quota.(TariffStore); ok {
		var err error
		prices, day, err = store.TaskTariff(r.Context(), pr.UserID, pr.KeyID, taskID, model, purpose, day)
		if err != nil {
			if errors.Is(err, ErrTaskConflict) {
				writeTaskConflict(w, r)
			} else {
				httpx.WriteInternal(w, r, p.log, err)
			}
			return r, day, false
		}
	}
	a.PriceVersion = prices.Version
	// The app can resume a failed streaming step via the equivalent JSON
	// transport. All model input and output limits remain part of its identity.
	if fields, ok := body.(map[string]json.RawMessage); ok && pr.KeyID == "" {
		canonical := make(map[string]json.RawMessage, len(fields))
		for k, v := range fields {
			if k != "stream" {
				canonical[k] = v
			}
		}
		body = canonical
	}
	hash := sha256.New()
	_ = json.NewEncoder(hash).Encode([]any{pr.UserID, pr.KeyID, taskID, stepID, model, purpose, body})
	a.RequestHash = hex.EncodeToString(hash.Sum(nil))
	t := &pricedTask{Accounting: a, prices: prices}
	return r.WithContext(context.WithValue(r.Context(), priceKey{}, t)), day, true
}

func (p *Proxy) AccountUsage(w http.ResponseWriter, r *http.Request, params api.GetV1LlmUsageParams) {
	s, ok := p.quota.(SpendingStore)
	ts, priced := p.quota.(TariffStore)
	if !ok || !priced {
		httpx.WriteProblem(w, r, 503, httpx.CodeUnavailable, "account usage unavailable")
		return
	}
	id := auth.MustPrincipal(r.Context()).UserID
	task := ""
	if params.TaskId != nil {
		task = *params.TaskId
		if !identifier.MatchString(task) {
			httpx.WriteProblem(w, r, 400, httpx.CodeInvalidRequest, "invalid task identifier")
			return
		}
	}
	policy, err := s.SpendingPolicy(r.Context(), id)
	if err != nil {
		httpx.WriteInternal(w, r, p.log, err)
		return
	}
	usage, err := s.AccountUsageForTask(r.Context(), id, p.day(), task)
	if err != nil {
		httpx.WriteInternal(w, r, p.log, err)
		return
	}
	prices, err := ts.CurrentTariff(r.Context())
	if err != nil {
		httpx.WriteInternal(w, r, p.log, err)
		return
	}
	if usage.Tasks == nil {
		usage.Tasks = []TaskReceipt{}
	}
	if policy.KeyLimits == nil {
		policy.KeyLimits = map[string]int64{}
	}
	httpx.WriteJSON(w, 200, struct {
		AccountUsage
		Policy SpendingPolicy `json:"policy"`
		Prices api.UserTariff `json:"prices"`
	}{usage, policy, prices})
}
func (p *Proxy) UpdatePolicy(w http.ResponseWriter, r *http.Request) {
	s, ok := p.quota.(SpendingStore)
	if !ok {
		httpx.WriteProblem(w, r, 503, httpx.CodeUnavailable, "policy storage unavailable")
		return
	}
	var policy SpendingPolicy
	if !httpx.DecodeJSON(w, r, 64<<10, &policy) {
		return
	}
	if policy.KeyLimits == nil {
		policy.KeyLimits = map[string]int64{}
	}
	err := s.SaveSpendingPolicy(r.Context(), auth.MustPrincipal(r.Context()).UserID, policy)
	if errors.Is(err, ErrInvalidPolicy) {
		httpx.WriteProblem(w, r, 400, httpx.CodeInvalidRequest, "invalid spending policy or key")
		return
	}
	if err != nil {
		httpx.WriteInternal(w, r, p.log, err)
		return
	}
	httpx.WriteJSON(w, 200, policy)
}
func (a *Admin) PublishTariff(w http.ResponseWriter, r *http.Request) {
	s, ok := a.proxy.quota.(TariffStore)
	if !ok {
		httpx.WriteProblem(w, r, 503, httpx.CodeUnavailable, "tariff storage unavailable")
		return
	}
	var v api.UserTariff
	if !httpx.DecodeJSON(w, r, 4096, &v) {
		return
	}
	valid := func(i int64) bool { return i > 0 && i <= 1000000 }
	if v.Version == "" || v.ImageTokens != estimatedImageTokens || !valid(v.InputPoints) || !valid(v.OutputPoints) || !valid(v.EmbeddingPoints) || v.PdfPagePoints <= 0 || v.PdfPagePoints > 1000 || math.Abs(float64(pageUnits(v))-v.PdfPagePoints*float64(config.PointUnits)) > 1e-8 {
		httpx.WriteProblem(w, r, 400, httpx.CodeInvalidRequest, "invalid tariff, PDF unit step is 0.0005 points")
		return
	}
	out, err := s.PublishTariff(r.Context(), v)
	if errors.Is(err, ErrTaskConflict) {
		httpx.WriteProblem(w, r, 409, httpx.CodeConflict, "tariff changed, reload before publishing")
		return
	}
	if err != nil {
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	httpx.WriteJSON(w, 200, out)
}
