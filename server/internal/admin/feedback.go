package admin

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"strings"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/feedback"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// FeedbackStore 是反馈管理需要的存储子集，由 PostgreSQL
// 实现提供；公开提交与保留期清理仍走 feedback.Store。
type FeedbackStore interface {
	ListFeedback(ctx context.Context, query string, limit, offset int) ([]feedback.ListItem, int, error)
	FeedbackByID(ctx context.Context, id string) (feedback.Item, error)
	DeleteFeedback(ctx context.Context, id string) error
}

// FeedbackAdmin 承载 /admin/v1/feedback 下的处理器。
type FeedbackAdmin struct {
	store FeedbackStore
	log   *slog.Logger
}

// NewFeedbackAdmin 组装反馈管理接口。
func NewFeedbackAdmin(store FeedbackStore, log *slog.Logger) *FeedbackAdmin {
	return &FeedbackAdmin{store: store, log: log}
}

func (a *FeedbackAdmin) List(w http.ResponseWriter, r *http.Request, params api.GetAdminV1FeedbackParams) {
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
	items, total, err := a.store.ListFeedback(r.Context(), query, limit, offset)
	if err != nil {
		httpx.WriteInternal(w, r, a.log, err)
		return
	}
	data := make([]api.AdminFeedback, 0, len(items))
	for _, item := range items {
		data = append(data, api.AdminFeedback{
			Id:             item.ID,
			CreatedAt:      item.CreatedAt,
			Content:        item.Content,
			Contact:        item.Contact,
			AppVersion:     item.AppVersion,
			Platform:       item.Platform,
			HasDiagnostics: item.HasDiagnostics,
		})
	}
	httpx.WriteJSON(w, http.StatusOK, api.AdminFeedbackList{
		Data: data, Total: int64(total), Limit: limit, Offset: offset,
	})
}

func (a *FeedbackAdmin) Get(w http.ResponseWriter, r *http.Request, id string) {
	item, err := a.store.FeedbackByID(r.Context(), id)
	if errors.Is(err, feedback.ErrNotFound) {
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		return
	}
	if err != nil {
		httpx.WriteInternal(w, r, a.log, err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, api.AdminFeedbackDetail{
		Id:          item.ID,
		CreatedAt:   item.CreatedAt,
		Content:     item.Content,
		Contact:     item.Contact,
		AppVersion:  item.AppVersion,
		Platform:    item.Platform,
		Diagnostics: item.Diagnostics,
	})
}

func (a *FeedbackAdmin) Delete(w http.ResponseWriter, r *http.Request, id string) {
	if err := a.store.DeleteFeedback(r.Context(), id); err != nil {
		if errors.Is(err, feedback.ErrNotFound) {
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
			return
		}
		httpx.WriteInternal(w, r, a.log, err)
		return
	}
	a.log.Info("admin audit",
		slog.String("action", "feedback.delete"),
		slog.String("request_id", httpx.RequestIDFrom(r.Context())),
		slog.String("feedback_id", id))
	w.WriteHeader(http.StatusNoContent)
}
