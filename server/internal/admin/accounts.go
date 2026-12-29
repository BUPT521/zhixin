// Package admin 是管理后台的账号管理：列出与搜索账号、注销账号，以及
// 调整单个账号的每日模型额度。
//
// 账号与登录方式由 auth 存储提供，额度由 llmproxy 的额度存储提供，注销复用
// auth.Service 的账号清理；这里只做管理接口的校验、分页与视图组装，不重新实现
// 额度判定或账号删除。管理令牌由 internal/admin 的中间件校验。
package admin

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/oapi-codegen/runtime/types"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

const (
	maxNote = 200
	// maxCharges 是后台详情里列出的最近核销流水条数；流水只用于对账，不做完整
	// 翻页，需要看更早的流水时按运维手册查库。
	maxCharges = 5
	// maxGrants 是后台详情里列出的最近手动发放流水条数。
	maxGrants = 10
	// maxGrantRequestID 是发放幂等键的字节上限。
	maxGrantRequestID = 64
	// pointsQueryTimeout 是“刷新余额”等即刻收一次查询的上限，与核销队列里的余额
	// 刷新同一量级；超时按即刻收不可用返回，副本保持原值。
	pointsQueryTimeout = 8 * time.Second
)

// ErrAccountBusy 表示这个账号有云端写入在途，注销要等它们结束再试。装配处把
// 云端写入互斥的独占入口接到注销上，处理器据此回 409 conflict。
var ErrAccountBusy = errors.New("admin: another cloud operation is in progress")

// AccountStore 是账号管理需要的 auth 存储子集。账号列表与管理接口都不看密码，
// 但复用 auth.Store 的实现，避免另一套账号索引。
type AccountStore interface {
	ListAccounts(ctx context.Context, query string, limit, offset int) ([]auth.AccountRecord, int, error)
	UserByID(ctx context.Context, id string) (auth.User, error)
	Identities(ctx context.Context, userID string) ([]auth.Identity, error)
}

// Admin 承载 /admin/v1/accounts 下的处理器。
type AccountAdmin struct {
	accounts   AccountStore
	quota      llmproxy.Quota
	quotaAdmin llmproxy.QuotaAdmin
	points     llmproxy.Points
	grants     llmproxy.PointGranter
	delete     func(ctx context.Context, userID string) error
	// dailyDefault 是实例默认的每日免费积分，后台只按积分显示与调整额度。
	dailyDefault int64
	loc          *time.Location
	now          func() time.Time
	log          *slog.Logger
	maxJSON      int64
}

// NewAccountAdmin 组装账号管理接口。quota、quotaAdmin、points 与 grants 由 server.Build
// 分别注入，这里同时用到用量读取、额度覆盖、即刻收积分视图与本地赠送额度池，
// 各自演进互不影响。del 由 server.Build 注入 auth.Service 的注销方法。
func NewAccountAdmin(accounts AccountStore, quota llmproxy.Quota, quotaAdmin llmproxy.QuotaAdmin, points llmproxy.Points,
	grants llmproxy.PointGranter, del func(context.Context, string) error, dailyDefault int64, loc *time.Location, log *slog.Logger, maxJSON int64) *AccountAdmin {
	return &AccountAdmin{
		accounts:     accounts,
		quota:        quota,
		quotaAdmin:   quotaAdmin,
		points:       points,
		grants:       grants,
		delete:       del,
		dailyDefault: dailyDefault,
		loc:          loc,
		now:          time.Now,
		log:          log,
		maxJSON:      maxJSON,
	}
}

// List 列出与搜索账号。分页参数越界按 invalid_request 拒绝，而不是悄悄截断：
// 页面翻页时传错位置应当看得见。
func (a *AccountAdmin) List(w http.ResponseWriter, r *http.Request, params api.GetAdminV1AccountsParams) {
	limit, err := Limit(params.Limit)
	if err != nil {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, err.Error())
		return
	}
	offset, err := Offset(params.Offset)
	if err != nil {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, err.Error())
		return
	}
	query := strings.TrimSpace(httpx.Deref(params.Query, ""))
	if err := Query(query); err != nil {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, err.Error())
		return
	}
	records, total, err := a.accounts.ListAccounts(r.Context(), query, limit, offset)
	if err != nil {
		httpx.WriteInternal(w, r, a.log, err)
		return
	}
	ids := make([]string, 0, len(records))
	for _, record := range records {
		ids = append(ids, record.User.ID)
	}
	overrides, err := a.quotaAdmin.QuotaOverrides(r.Context(), ids)
	if err != nil {
		httpx.WriteInternal(w, r, a.log, err)
		return
	}
	data := make([]api.AdminAccount, 0, len(records))
	for _, record := range records {
		data = append(data, a.accountView(record, overrides[record.User.ID]))
	}
	httpx.WriteJSON(w, http.StatusOK, api.AdminAccountList{
		Data: data, Total: int64(total), Limit: limit, Offset: offset,
	})
}

// Get 读取一个账号的登录方式、额度、今日已结算用量与积分视图。用量与积分只读，
// 不推进任何计数，也不调用即刻收。
func (a *AccountAdmin) Get(w http.ResponseWriter, r *http.Request, id string) {
	record, ok := a.load(w, r, id)
	if !ok {
		return
	}
	override, err := a.override(r.Context(), id)
	if err != nil {
		httpx.WriteInternal(w, r, a.log, err)
		return
	}
	now := a.now().In(a.loc)
	usage, err := a.usage(r.Context(), id, now)
	if err != nil {
		httpx.WriteInternal(w, r, a.log, err)
		return
	}
	points, err := a.pointsView(r.Context(), id, now.Format(time.DateOnly))
	if err != nil {
		httpx.WriteInternal(w, r, a.log, err)
		return
	}
	view := a.accountView(record, override)
	view.Usage = &usage
	view.Points = points
	httpx.WriteJSON(w, http.StatusOK, view)
}

// RefreshPoints 同步查一次这个账号的积分余额并覆盖本地副本，返回刷新后的积分视图。
// 支付宝一侧的余额仍为只读，手动增加购买额度走 GrantPoints。
func (a *AccountAdmin) RefreshPoints(w http.ResponseWriter, r *http.Request, id string) {
	if _, ok := a.loadUser(w, r, id); !ok {
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), pointsQueryTimeout)
	defer cancel()
	enabled, err := a.points.RefreshPoints(ctx, id)
	if err != nil {
		a.log.Warn("refresh the nowpay balance", "user_id", id, "error", err)
		httpx.WriteProblem(w, r, http.StatusBadGateway, httpx.CodeUpstreamFailed,
			"query the points balance from the payment provider")
		return
	}
	if !enabled {
		httpx.WriteProblem(w, r, http.StatusConflict, httpx.CodeConflict,
			"points purchases are not enabled on this instance")
		return
	}
	view, err := a.pointsView(r.Context(), id, a.now().In(a.loc).Format(time.DateOnly))
	if err != nil {
		httpx.WriteInternal(w, r, a.log, err)
		return
	}
	a.log.Info("admin audit",
		slog.String("action", "account.points.refresh"),
		slog.String("request_id", httpx.RequestIDFrom(r.Context())),
		slog.String("target_user_id", id))
	httpx.WriteJSON(w, http.StatusOK, view)
}

// GrantPoints 向账号的本地赠送额度池追加正整数积分，按 (user_id, request_id) 幂等。
// 不改动支付宝即刻收余额副本，在未开通即刻收的实例上同样生效。
func (a *AccountAdmin) GrantPoints(w http.ResponseWriter, r *http.Request, id string) {
	if _, ok := a.loadUser(w, r, id); !ok {
		return
	}
	var in api.PostAdminV1AccountsIdPointsGrantsJSONRequestBody
	if !httpx.DecodeJSON(w, r, a.maxJSON, &in) {
		return
	}
	requestID := strings.TrimSpace(in.RequestId)
	if requestID == "" || len(requestID) > maxGrantRequestID {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest,
			fmt.Sprintf("request_id must contain 1 to %d bytes", maxGrantRequestID))
		return
	}
	note := strings.TrimSpace(in.Note)
	if note == "" || utf8.RuneCountInString(note) > maxNote {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest,
			fmt.Sprintf("note must contain 1 to %d characters", maxNote))
		return
	}
	if in.Points < 1 || in.Points > config.MaxDailyFreePoints {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest,
			fmt.Sprintf("points must be between 1 and %d", config.MaxDailyFreePoints))
		return
	}
	grant, created, err := a.grants.GrantPoints(r.Context(), id, requestID, in.Points, note)
	if err != nil {
		switch {
		case errors.Is(err, auth.ErrNotFound):
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		case errors.Is(err, llmproxy.ErrGrantConflict):
			httpx.WriteProblem(w, r, http.StatusConflict, httpx.CodeConflict,
				"request_id belongs to a different grant")
		case errors.Is(err, llmproxy.ErrGrantLimitExceeded):
			httpx.WriteProblem(w, r, http.StatusConflict, httpx.CodeConflict,
				"total granted points exceed the limit")
		default:
			httpx.WriteInternal(w, r, a.log, err)
		}
		return
	}
	a.log.Info("admin audit",
		slog.String("action", "account.points.grant"),
		slog.String("request_id", httpx.RequestIDFrom(r.Context())),
		slog.String("target_user_id", id),
		slog.String("grant_id", grant.ID),
		slog.String("idempotency_key", requestID),
		slog.Int64("points", grant.Points),
		slog.Bool("created", created))
	view, err := a.pointsView(r.Context(), id, a.now().In(a.loc).Format(time.DateOnly))
	if err != nil {
		httpx.WriteInternal(w, r, a.log, err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, view)
}

// PutQuota 整体替换账号的共享额度覆盖值。额度与备注都为空时等同于清除，
// 与数据库里不留一条空覆盖行的处理一致。
func (a *AccountAdmin) PutQuota(w http.ResponseWriter, r *http.Request, id string) {
	if _, ok := a.loadUser(w, r, id); !ok {
		return
	}
	var in api.PutAdminV1AccountsIdQuotaJSONRequestBody
	if !httpx.DecodeJSON(w, r, a.maxJSON, &in) {
		return
	}
	note := strings.TrimSpace(httpx.Deref(in.Note, ""))
	if utf8.RuneCountInString(note) > maxNote {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "note is too long")
		return
	}
	if in.DailyPoints != nil && (*in.DailyPoints < 1 || *in.DailyPoints > config.MaxDailyFreePoints) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest,
			fmt.Sprintf("daily_points: 1 to %d, or null for the instance default", config.MaxDailyFreePoints))
		return
	}
	if err := a.quotaAdmin.SetQuotaOverride(r.Context(), id, in.DailyPoints, note); err != nil {
		httpx.WriteInternal(w, r, a.log, err)
		return
	}
	if in.DailyPoints != nil {
		a.log.Info("admin audit",
			slog.String("action", "account.quota.set"),
			slog.String("request_id", httpx.RequestIDFrom(r.Context())),
			slog.String("target_user_id", id),
			slog.Int64("daily_points", *in.DailyPoints))
	} else {
		a.log.Info("admin audit",
			slog.String("action", "account.quota.set"),
			slog.String("request_id", httpx.RequestIDFrom(r.Context())),
			slog.String("target_user_id", id),
			slog.String("daily_points", "default"))
	}
	record, ok := a.load(w, r, id)
	if !ok {
		return
	}
	override, err := a.override(r.Context(), id)
	if err != nil {
		httpx.WriteInternal(w, r, a.log, err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, a.accountView(record, override))
}

// DeleteQuota 清除覆盖行，账号回到实例默认额度；没有覆盖行时同样返回 204。
func (a *AccountAdmin) DeleteQuota(w http.ResponseWriter, r *http.Request, id string) {
	if _, ok := a.loadUser(w, r, id); !ok {
		return
	}
	if err := a.quotaAdmin.ClearQuotaOverride(r.Context(), id); err != nil {
		httpx.WriteInternal(w, r, a.log, err)
		return
	}
	a.log.Info("admin audit",
		slog.String("action", "account.quota.delete"),
		slog.String("request_id", httpx.RequestIDFrom(r.Context())),
		slog.String("target_user_id", id))
	w.WriteHeader(http.StatusNoContent)
}

// DeleteAccount 注销账号。请求体里的 user_id 必须与路径一致：管理页与脚本都把
// 编号再提交一次，编号看错时不会删掉另一个账号。清理与账号本人删号相同。
func (a *AccountAdmin) DeleteAccount(w http.ResponseWriter, r *http.Request, id string) {
	var in api.DeleteAdminV1AccountsIdJSONRequestBody
	if !httpx.DecodeJSON(w, r, a.maxJSON, &in) {
		return
	}
	if strings.TrimSpace(in.UserId) != id {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "user_id must match the path")
		return
	}
	if err := a.delete(r.Context(), id); err != nil {
		switch {
		case errors.Is(err, ErrAccountBusy):
			// 这个账号有云端写入在途（推送、上传、快照登记或清除），清理对象存储与
			// 在途写入会互相等锁，也可能在按前缀清理之后留下孤儿字节；稍后重试。
			httpx.WriteProblem(w, r, http.StatusConflict, httpx.CodeConflict, "another cloud operation is in progress")
		case errors.Is(err, auth.ErrNotFound):
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		default:
			httpx.WriteInternal(w, r, a.log, err)
		}
		return
	}
	a.log.Info("admin audit",
		slog.String("action", "account.delete"),
		slog.String("request_id", httpx.RequestIDFrom(r.Context())),
		slog.String("target_user_id", id))
	w.WriteHeader(http.StatusNoContent)
}

func (a *AccountAdmin) loadUser(w http.ResponseWriter, r *http.Request, id string) (auth.User, bool) {
	user, err := a.accounts.UserByID(r.Context(), id)
	if errors.Is(err, auth.ErrNotFound) {
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		return auth.User{}, false
	}
	if err != nil {
		httpx.WriteInternal(w, r, a.log, err)
		return auth.User{}, false
	}
	return user, true
}

func (a *AccountAdmin) load(w http.ResponseWriter, r *http.Request, id string) (auth.AccountRecord, bool) {
	user, ok := a.loadUser(w, r, id)
	if !ok {
		return auth.AccountRecord{}, false
	}
	identities, err := a.accounts.Identities(r.Context(), id)
	if err != nil {
		httpx.WriteInternal(w, r, a.log, err)
		return auth.AccountRecord{}, false
	}
	return auth.AccountRecord{User: user, Identities: identities}, true
}

func (a *AccountAdmin) override(ctx context.Context, id string) (llmproxy.QuotaOverride, error) {
	overrides, err := a.quotaAdmin.QuotaOverrides(ctx, []string{id})
	if err != nil {
		return llmproxy.QuotaOverride{}, err
	}
	return overrides[id], nil
}

// usage 按服务端时区取今天的已结算用量；在途预留不计入，页面据此判断今天的
// 消耗而不是此刻的临时占用。
func (a *AccountAdmin) usage(ctx context.Context, id string, now time.Time) (api.AdminAccountUsage, error) {
	day := now.Format(time.DateOnly)
	chat, err := a.quota.Used(ctx, id, day, llmproxy.KindChat)
	if err != nil {
		return api.AdminAccountUsage{}, err
	}
	embedding, err := a.quota.Used(ctx, id, day, llmproxy.KindEmbedding)
	if err != nil {
		return api.AdminAccountUsage{}, err
	}
	pdf, err := a.quota.Used(ctx, id, day, llmproxy.KindPDF)
	if err != nil {
		return api.AdminAccountUsage{}, err
	}
	return api.AdminAccountUsage{
		Day: types.Date{Time: now}, ChatMicroYuan: chat, EmbeddingMicroYuan: embedding, PdfMicroYuan: pdf,
	}, nil
}

// pointsView 组装积分视图：本地赠送池（总是返回）与即刻收余额副本、最近几条流水。
// 没有开通收款时即刻收部分为空，但手动发放的购买额度照常展示；开通收款但账号还没有
// 副本时只给已核销积分，可用积分等副本同步之后再显示，不把缺失写成零（ADR-0073）。
func (a *AccountAdmin) pointsView(ctx context.Context, id, day string) (*api.AdminAccountPoints, error) {
	points, err := a.points.Points(ctx, id, day)
	if err != nil {
		return nil, err
	}
	grants, err := a.grants.PointGrants(ctx, id, maxGrants)
	if err != nil {
		return nil, err
	}
	view := &api.AdminAccountPoints{
		Enabled:          points.ChargedKnown,
		ChargedToday:     points.Charged,
		Charges:          []api.AdminPointCharge{},
		GrantTotal:       points.GrantTotal,
		GrantRemaining:   points.GrantRemaining,
		GrantUsedToday:   points.GrantUsedToday,
		GrantWaivedToday: points.GrantWaivedToday,
		Grants:           make([]api.AdminPointGrant, 0, len(grants)),
	}
	for _, grant := range grants {
		view.Grants = append(view.Grants, api.AdminPointGrant{
			Id: grant.ID, Points: grant.Points, Note: grant.Note, CreatedAt: grant.CreatedAt,
		})
	}
	if points.RemainingKnown {
		remaining := points.Remaining
		view.Remaining = &remaining
	}
	if !points.SyncedAt.IsZero() {
		synced := points.SyncedAt
		view.SyncedAt = &synced
	}
	if !view.Enabled {
		return view, nil
	}
	charges, err := a.points.PointCharges(ctx, id, maxCharges)
	if err != nil {
		return nil, err
	}
	for _, charge := range charges {
		view.Charges = append(view.Charges, api.AdminPointCharge{
			Id: charge.ID, Day: types.Date{Time: charge.Day}, Points: charge.Points,
			CostMicroYuan: charge.CostMicroYuan, Status: api.AdminPointChargeStatus(charge.Status),
			CreatedAt: charge.CreatedAt, UpdatedAt: charge.UpdatedAt,
		})
	}
	return view, nil
}

// accountView 把账号、登录方式与覆盖行合成响应。生效额度优先取覆盖值，没有
// 覆盖时用实例默认值；覆盖项本身只在有调整时返回。
func (a *AccountAdmin) accountView(record auth.AccountRecord, override llmproxy.QuotaOverride) api.AdminAccount {
	identities := make([]api.AdminAccountIdentity, 0, len(record.Identities))
	for _, identity := range record.Identities {
		identities = append(identities, api.AdminAccountIdentity{
			Kind:       identityKind(identity.Kind),
			Identifier: identity.Identifier,
			Verified:   !identity.VerifiedAt.IsZero(),
		})
	}
	quota := api.AdminAccountQuota{
		DailyPoints:        effectiveLimit(override.DailyPoints, a.dailyDefault),
		DefaultDailyPoints: a.dailyDefault,
		Note:               override.Note,
	}
	if override.DailyPoints != nil {
		value := *override.DailyPoints
		quota.DailyPointsOverride = &value
	}
	if !override.UpdatedAt.IsZero() {
		updated := override.UpdatedAt
		quota.UpdatedAt = &updated
	}
	return api.AdminAccount{
		Id: record.User.ID, CreatedAt: record.User.CreatedAt,
		Identities: identities, Quota: quota,
	}
}

func effectiveLimit(override *int64, fallback int64) int64 {
	if override != nil {
		return *override
	}
	return fallback
}

// identityKind 把存储里的登录方式转成契约的取值。三种取值一一对应，以后加
// 新种类时直接透传，不会把它误标成邮箱。
func identityKind(kind string) api.IdentityKind {
	switch kind {
	case auth.KindEmail:
		return api.Email
	case auth.KindPhone:
		return api.Phone
	case auth.KindWechat:
		return api.Wechat
	default:
		return api.IdentityKind(kind)
	}
}
