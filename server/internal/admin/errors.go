package admin

import (
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"regexp"
	"strings"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/glitchtip"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

const (
	defaultErrorIssueLimit = 25
	defaultErrorEventLimit = 20
	maxErrorPageLimit      = 100
	maxCursorLength        = 512
)

var (
	errorIssueIDPattern = regexp.MustCompile(`^[0-9]{1,20}$`)
	errorEventIDPattern = regexp.MustCompile(`^[0-9a-fA-F-]{32,36}$`)
)

// ErrorsAdmin 承载管理后台的 GlitchTip 代理接口。
type ErrorsAdmin struct {
	client *glitchtip.Client
	log    *slog.Logger
}

func NewErrorsAdmin(client *glitchtip.Client, log *slog.Logger) *ErrorsAdmin {
	return &ErrorsAdmin{client: client, log: log}
}

func (a *ErrorsAdmin) configured(w http.ResponseWriter, r *http.Request) bool {
	if a != nil && a.client != nil {
		return true
	}
	httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeErrorsNotConfigured, "错误上报未配置")
	return false
}

func parsePageParams(limit *int, cursor *string, fallback int) (int, string, error) {
	selected := fallback
	if limit != nil {
		selected = *limit
	}
	if selected < 1 || selected > maxErrorPageLimit {
		return 0, "", fmt.Errorf("limit: 1 to %d", maxErrorPageLimit)
	}
	next := ""
	if cursor != nil {
		next = *cursor
	}
	if len(next) > maxCursorLength || strings.ContainsAny(next, "\r\n") {
		return 0, "", errors.New("cursor is invalid")
	}
	return selected, next, nil
}

func validIssueID(id string) bool { return errorIssueIDPattern.MatchString(id) }
func validEventID(id string) bool { return errorEventIDPattern.MatchString(id) }

func (a *ErrorsAdmin) upstreamFailed(w http.ResponseWriter, r *http.Request, err error, allowNotFound bool) {
	if errors.Is(err, glitchtip.ErrNotFound) {
		if allowNotFound {
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "错误问题或事件不存在")
			return
		}
		a.log.Warn("glitchtip request failed", slog.Int("status", http.StatusNotFound))
		httpx.WriteProblem(w, r, http.StatusBadGateway, httpx.CodeUpstreamFailed, "错误上报服务返回异常")
		return
	}
	var statusErr *glitchtip.StatusError
	switch {
	case errors.As(err, &statusErr):
		a.log.Warn("glitchtip request failed", slog.Int("status", statusErr.StatusCode))
		httpx.WriteProblem(w, r, http.StatusBadGateway, httpx.CodeUpstreamFailed, "错误上报服务返回异常")
	case errors.Is(err, glitchtip.ErrInvalidResponse), errors.Is(err, glitchtip.ErrResponseTooLarge):
		a.log.Warn("glitchtip request failed", slog.String("error", err.Error()))
		httpx.WriteProblem(w, r, http.StatusBadGateway, httpx.CodeUpstreamFailed, "错误上报服务返回异常")
	default:
		// 网络错误可能带内部地址，只写日志排查；响应保持通用说明，绝不带令牌。
		a.log.Warn("glitchtip unavailable", slog.String("error", err.Error()))
		httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, "错误上报服务暂不可用")
	}
}

func issueDTO(item glitchtip.Issue) api.AdminErrorIssue {
	return api.AdminErrorIssue{
		Id: item.ID, Type: item.Type, Summary: item.Summary, EventCount: item.EventCount,
		FirstSeen: item.FirstSeen, LastSeen: item.LastSeen,
		Resolved: item.Resolved, Muted: item.Muted,
	}
}

func eventSummaryDTO(item glitchtip.EventSummary) api.AdminErrorEventSummary {
	return api.AdminErrorEventSummary{
		Id: item.ID, EventId: item.EventID, CreatedAt: item.CreatedAt,
		Platform: item.Platform, Type: item.Type, Summary: item.Summary,
	}
}

func (a *ErrorsAdmin) ListIssues(w http.ResponseWriter, r *http.Request, params api.GetAdminV1ErrorsIssuesParams) {
	if !a.configured(w, r) {
		return
	}
	status := "unresolved"
	if params.Status != nil {
		status = strings.TrimSpace(*params.Status)
	}
	switch status {
	case "all", "unresolved", "resolved", "ignored":
	default:
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest,
			"status must be all, unresolved, resolved or ignored")
		return
	}
	limit, cursor, err := parsePageParams(params.Limit, params.Cursor, defaultErrorIssueLimit)
	if err != nil {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, err.Error())
		return
	}
	page, err := a.client.ListIssues(r.Context(), glitchtip.ListQuery{Status: status, Limit: limit, Cursor: cursor})
	if err != nil {
		a.upstreamFailed(w, r, err, false)
		return
	}
	out := api.AdminErrorIssuePage{
		Issues:     make([]api.AdminErrorIssue, 0, len(page.Issues)),
		NextCursor: page.NextCursor, HasMore: page.NextCursor != "", Total: page.Total,
	}
	for _, item := range page.Issues {
		out.Issues = append(out.Issues, issueDTO(item))
	}
	httpx.WriteJSON(w, http.StatusOK, out)
}

func (a *ErrorsAdmin) GetIssue(w http.ResponseWriter, r *http.Request, id string) {
	if !a.configured(w, r) {
		return
	}
	if !validIssueID(id) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "issue id must be digits")
		return
	}
	item, err := a.client.GetIssue(r.Context(), id)
	if err != nil {
		a.upstreamFailed(w, r, err, true)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, issueDTO(item))
}

func (a *ErrorsAdmin) UpdateIssue(w http.ResponseWriter, r *http.Request, id string) {
	if !a.configured(w, r) {
		return
	}
	if !validIssueID(id) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "issue id must be digits")
		return
	}
	var in api.PutAdminV1ErrorsIssuesIdJSONRequestBody
	if !httpx.DecodeJSON(w, r, 1024, &in) {
		return
	}
	if !in.Status.Valid() {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "status must be resolved or unresolved")
		return
	}
	item, err := a.client.SetResolved(r.Context(), id, in.Status == api.Resolved)
	a.log.Info("admin audit", slog.String("action", "errors.status"), slog.String("issue_id", id),
		slog.String("status", string(in.Status)), slog.Bool("success", err == nil), slog.String("request_id", httpx.RequestIDFrom(r.Context())))
	if err != nil {
		var statusErr *glitchtip.StatusError
		if errors.As(err, &statusErr) && statusErr.StatusCode == http.StatusForbidden {
			httpx.WriteProblem(w, r, http.StatusBadGateway, httpx.CodeUpstreamFailed, "GlitchTip 拒绝更新，请核对服务端令牌的 event:write 权限")
			return
		}
		a.upstreamFailed(w, r, err, true)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, issueDTO(item))
}

func (a *ErrorsAdmin) ListEvents(w http.ResponseWriter, r *http.Request, id string, params api.GetAdminV1ErrorsIssuesIdEventsParams) {
	if !a.configured(w, r) {
		return
	}
	if !validIssueID(id) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "issue id must be digits")
		return
	}
	limit, cursor, err := parsePageParams(params.Limit, params.Cursor, defaultErrorEventLimit)
	if err != nil {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, err.Error())
		return
	}
	page, err := a.client.ListEvents(r.Context(), id, glitchtip.ListQuery{Limit: limit, Cursor: cursor})
	if err != nil {
		a.upstreamFailed(w, r, err, true)
		return
	}
	out := api.AdminErrorEventPage{
		Events:     make([]api.AdminErrorEventSummary, 0, len(page.Events)),
		NextCursor: page.NextCursor, HasMore: page.NextCursor != "", Total: page.Total,
	}
	for _, item := range page.Events {
		out.Events = append(out.Events, eventSummaryDTO(item))
	}
	httpx.WriteJSON(w, http.StatusOK, out)
}

func (a *ErrorsAdmin) GetEvent(w http.ResponseWriter, r *http.Request, id, eventID string) {
	if !a.configured(w, r) {
		return
	}
	if !validIssueID(id) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "issue id must be digits")
		return
	}
	if !validEventID(eventID) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "event id is invalid")
		return
	}
	item, err := a.client.GetEvent(r.Context(), id, eventID)
	if err != nil {
		a.upstreamFailed(w, r, err, true)
		return
	}
	out := api.AdminErrorEvent{
		Id: item.ID, EventId: item.EventID, CreatedAt: item.CreatedAt,
		Platform: item.Platform, Type: item.Type, Summary: item.Summary,
		Frames: make([]api.AdminErrorFrame, 0, len(item.Frames)),
	}
	for _, frame := range item.Frames {
		out.Frames = append(out.Frames, api.AdminErrorFrame{
			Filename: frame.Filename, Function: frame.Function, Module: frame.Module,
			Package: frame.Package, Line: frame.Line, Column: frame.Column, InApp: frame.InApp,
		})
	}
	httpx.WriteJSON(w, http.StatusOK, out)
}
