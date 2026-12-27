package llmproxy

import (
	"context"
	"errors"
	"time"
)

// Accounting connects one reservation to an upstream attempt. Provider amounts
// are micro-yuan. The independent account amounts passed to Reserve and Settle
// are subdivisions of a point, never supplier prices.
type Accounting struct {
	RouteWeight                                                          int
	CacheSavedMicroYuan                                                  int64
	IsBackup                                                             bool
	FailureScope, FailureReason                                          string
	TaskID, StepID, AttemptID, RequestHash                               string
	Purpose, Model, ProviderID, Route                                    string
	Outcome, Reason, PriceVersion, ProcurementVersion, CostStatus        string
	Priority, AttemptNo                                                  int
	Background, AllowPaid, CachedReported                                bool
	MaxPoints, ProviderReserved, ProviderActual, LatencyMS, FirstTokenMS int64
}

type accountingKey struct{}

func WithAccounting(ctx context.Context, a Accounting) context.Context {
	return context.WithValue(ctx, accountingKey{}, a)
}

func AccountingFrom(ctx context.Context) (Accounting, bool) {
	a, ok := ctx.Value(accountingKey{}).(Accounting)
	if a.AttemptID == "" {
		a.AttemptID = ReservationID(ctx)
	}
	return a, ok
}

var (
	ErrTaskConflict  = errors.New("任务正在处理、已结算或与原请求不一致")
	ErrInvalidPolicy = errors.New("消费设置无效")
)

const (
	QuotaReasonConsent QuotaReason = "consent"
	QuotaReasonPolicy  QuotaReason = "policy"
)

type SpendingPolicy struct {
	Mode              string           `json:"mode"`
	DailyPaidLimit    int64            `json:"daily_paid_limit"`
	BackgroundPaid    bool             `json:"background_paid"`
	ForegroundReserve int64            `json:"foreground_reserve"`
	KeyLimits         map[string]int64 `json:"key_limits"`
}

type AccountUsage struct {
	FreeUnlimited  bool          `json:"free_unlimited"`
	FreeRemaining  float64       `json:"free_remaining"`
	ReservedPoints float64       `json:"reserved_points"`
	PaidUsedPoints float64       `json:"paid_used_points"`
	Tasks          []TaskReceipt `json:"tasks"`
}

type TaskReceipt struct {
	IsKey      bool       `json:"is_key"`
	TaskID     string     `json:"task_id"`
	Purpose    string     `json:"purpose"`
	Outcome    string     `json:"outcome"`
	Points     float64    `json:"points"`
	FreePoints float64    `json:"free_points"`
	PaidPoints float64    `json:"paid_points"`
	CreatedAt  time.Time  `json:"created_at"`
	SettledAt  *time.Time `json:"settled_at,omitempty"`
	DurationMS int64      `json:"duration_ms"`
}
