package admin

import (
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/feedback"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

// 本文件放账号、反馈与设置管理用到的存储替身：真实 PostgreSQL 存储只会返回成功，
// 处理器里的读取失败分支要靠替身走到。

// stubAccounts 是账号存储的替身，记录最近一次列表参数以便核对分页校验的顺序。
type stubAccounts struct {
	records  []auth.AccountRecord
	total    int
	listErr  error
	user     auth.User
	userErr  error
	idents   []auth.Identity
	identErr error

	lastQuery  string
	lastLimit  int
	lastOffset int
}

func (s *stubAccounts) ListAccounts(_ context.Context, query string, limit, offset int) ([]auth.AccountRecord, int, error) {
	s.lastQuery, s.lastLimit, s.lastOffset = query, limit, offset
	if s.listErr != nil {
		return nil, 0, s.listErr
	}
	return s.records, s.total, nil
}

func (s *stubAccounts) UserByID(_ context.Context, _ string) (auth.User, error) {
	if s.userErr != nil {
		return auth.User{}, s.userErr
	}
	return s.user, nil
}

func (s *stubAccounts) Identities(_ context.Context, _ string) ([]auth.Identity, error) {
	if s.identErr != nil {
		return nil, s.identErr
	}
	return s.idents, nil
}

// stubQuotaAdmin 是额度覆盖的替身，读取失败或保存失败时用来走到 500 分支。
type stubQuotaAdmin struct {
	overrides map[string]llmproxy.QuotaOverride
	readErr   error
	setErr    error
	clearErr  error

	setUser  string
	setDaily *int64
	setNote  string
	cleared  string
}

func (s *stubQuotaAdmin) QuotaOverrides(_ context.Context, _ []string) (map[string]llmproxy.QuotaOverride, error) {
	if s.readErr != nil {
		return nil, s.readErr
	}
	if s.overrides == nil {
		return map[string]llmproxy.QuotaOverride{}, nil
	}
	return s.overrides, nil
}

func (s *stubQuotaAdmin) SetQuotaOverride(_ context.Context, userID string, daily *int64, note string) error {
	s.setUser, s.setDaily, s.setNote = userID, daily, note
	return s.setErr
}

func (s *stubQuotaAdmin) ClearQuotaOverride(_ context.Context, userID string) error {
	s.cleared = userID
	return s.clearErr
}

// stubQuota 只实现账号详情用到的用量读取，其余写入方法不会被调用。
type stubQuota struct {
	used    map[llmproxy.Kind]int64
	usedErr error
}

func (s *stubQuota) Used(_ context.Context, _, _ string, kind llmproxy.Kind) (int64, error) {
	if s.usedErr != nil {
		return 0, s.usedErr
	}
	return s.used[kind], nil
}

func (s *stubQuota) DailyLimit(context.Context, string) (int64, bool, error) {
	return 0, false, nil
}

func (s *stubQuota) Reserve(context.Context, string, string, llmproxy.Kind, string, int64) (int64, error) {
	return 0, nil
}

func (s *stubQuota) Settle(context.Context, string, string, llmproxy.Kind, string, int64, int64, llmproxy.Usage, llmproxy.SettleAttempt) error {
	return nil
}

func (s *stubQuota) InstanceUsed(context.Context, string) (int64, error) { return 0, nil }

// stubPoints 是积分读取的替身，用来覆盖开通收款、余额已知与各类读取失败。
type stubPoints struct {
	view        llmproxy.PointsView
	viewErr     error
	charges     []llmproxy.PointCharge
	chargeErr   error
	enabled     bool
	refreshErr  error
	refreshUser string
	chargeLimit int
}

func (s *stubPoints) Points(context.Context, string, string) (llmproxy.PointsView, error) {
	return s.view, s.viewErr
}

func (s *stubPoints) PointCharges(_ context.Context, _ string, limit int) ([]llmproxy.PointCharge, error) {
	s.chargeLimit = limit
	return s.charges, s.chargeErr
}

func (s *stubPoints) RefreshPoints(_ context.Context, userID string) (bool, error) {
	s.refreshUser = userID
	return s.enabled, s.refreshErr
}

// stubPointGranter 是本地赠送额度池的替身。
type stubPointGranter struct {
	grant      llmproxy.PointGrant
	created    bool
	grantErr   error
	grants     []llmproxy.PointGrant
	listErr    error
	lastUser   string
	lastReqID  string
	lastPoints int64
	lastNote   string
	lastLimit  int
}

func (s *stubPointGranter) GrantPoints(_ context.Context, userID, requestID string, points int64, note string) (llmproxy.PointGrant, bool, error) {
	s.lastUser, s.lastReqID, s.lastPoints, s.lastNote = userID, requestID, points, note
	if s.grantErr != nil {
		return llmproxy.PointGrant{}, false, s.grantErr
	}
	return s.grant, s.created, nil
}

func (s *stubPointGranter) PointGrants(_ context.Context, _ string, limit int) ([]llmproxy.PointGrant, error) {
	s.lastLimit = limit
	return s.grants, s.listErr
}

// stubFeedbackStore 是反馈存储的替身，用来覆盖读取与删除失败。
type stubFeedbackStore struct {
	items   []feedback.ListItem
	total   int
	listErr error
	item    feedback.Item
	getErr  error
	delErr  error
	deleted string

	listQuery  string
	listLimit  int
	listOffset int
}

func (s *stubFeedbackStore) ListFeedback(_ context.Context, query string, limit, offset int) ([]feedback.ListItem, int, error) {
	s.listQuery, s.listLimit, s.listOffset = query, limit, offset
	return s.items, s.total, s.listErr
}

func (s *stubFeedbackStore) FeedbackByID(context.Context, string) (feedback.Item, error) {
	return s.item, s.getErr
}

func (s *stubFeedbackStore) DeleteFeedback(_ context.Context, id string) error {
	s.deleted = id
	return s.delErr
}

// stubSettingStore 是动态配置存储的替身；raw 为空时表示没有这一行。
type stubSettingStore struct {
	raw    string
	ok     bool
	getErr error
	setErr error
	saved  string
}

func (s *stubSettingStore) GetSetting(context.Context, string) (string, bool, error) {
	return s.raw, s.ok, s.getErr
}

func (s *stubSettingStore) SetSetting(_ context.Context, _, value string) error {
	s.saved = value
	return s.setErr
}

// stubDomains 记录热生效的注册邮箱域名清单。
type stubDomains struct {
	domains []string
	calls   int
}

func (s *stubDomains) SetRegisterEmailDomains(domains []string) {
	s.domains = domains
	s.calls++
}

func (s *stubDomains) RegisterEmailDomains() []string { return s.domains }

// timeOf 返回 UTC 的确定时刻，避免用例依赖本机时区。
func timeOf(year int, month time.Month, day, hour int) time.Time {
	return time.Date(year, month, day, hour, 0, 0, 0, time.UTC)
}

// discardLog 是测试用的静默日志，处理器的审计与失败日志不写进测试输出。
func discardLog() *slog.Logger { return slog.New(slog.NewTextHandler(io.Discard, nil)) }

// decodeBody 把处理器的 JSON 响应解成 v，解不开时让用例失败并给出响应原文。
func decodeBody[T any](t *testing.T, rec *httptest.ResponseRecorder) T {
	t.Helper()
	var v T
	if err := json.Unmarshal(rec.Body.Bytes(), &v); err != nil {
		t.Fatalf("响应不是合法 JSON：%v，正文为 %s", err, rec.Body.String())
	}
	return v
}

// problemCodeOf 返回 problem+json 响应里的 code。
func problemCodeOf(t *testing.T, rec *httptest.ResponseRecorder) string {
	t.Helper()
	var problem struct {
		Code string `json:"code"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &problem); err != nil {
		t.Fatalf("problem 响应不是合法 JSON：%v，正文为 %s", err, rec.Body.String())
	}
	return problem.Code
}

// 替身必须满足处理器接收的接口，接口以后变宽时在编译期就能发现。
var (
	_ AccountStore          = (*stubAccounts)(nil)
	_ llmproxy.Quota        = (*stubQuota)(nil)
	_ llmproxy.QuotaAdmin   = (*stubQuotaAdmin)(nil)
	_ llmproxy.Points       = (*stubPoints)(nil)
	_ llmproxy.PointGranter = (*stubPointGranter)(nil)
	_ FeedbackStore         = (*stubFeedbackStore)(nil)
	_ SettingStore          = (*stubSettingStore)(nil)
	_ EmailDomainApplier    = (*stubDomains)(nil)
)
