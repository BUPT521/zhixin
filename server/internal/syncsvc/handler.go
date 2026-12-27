package syncsvc

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"time"

	"github.com/google/uuid"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/metrics"
)

// Handler exposes /v2/sync/* and /v1/sync/devices.
type Handler struct {
	svc        *Service
	stopEvents <-chan struct{}
	eventAuth  *auth.Service
	log        *slog.Logger
	maxBytes   int64
	metrics    *metrics.Registry
}

func NewHandler(svc *Service, log *slog.Logger, maxBytes int64) *Handler {
	if maxBytes <= 0 {
		maxBytes = MaxRequestBytes
	}
	return &Handler{svc: svc, log: log, maxBytes: min(maxBytes, MaxRequestBytes)}
}

// SetMetrics 注入业务指标注册表；传 nil 时不导出指标。
func (h *Handler) SetMetrics(m *metrics.Registry) *Handler {
	h.metrics = m
	return h
}

func syncMetricOutcome(err error) string {
	switch {
	case err == nil:
		return "ok"
	case errors.Is(err, ErrGenerationMismatch), errors.Is(err, ErrBaselineChanged), errors.Is(err, ErrAttachmentNotReady):
		return "conflict"
	case errors.Is(err, ErrStorageFull):
		return "storage_full"
	case errors.Is(err, ErrRebaselineSessionNotFound), errors.Is(err, ErrRebaselineSessionExpired):
		return "not_found"
	case errors.Is(err, ErrInvalid), errors.Is(err, ErrPushTooLarge), errors.Is(err, ErrPullTooLarge),
		errors.Is(err, ErrRebaselineChunkTooLarge), errors.Is(err, ErrRebaselineTooLarge),
		errors.Is(err, ErrSchemaMismatch):
		return "invalid"
	default:
		return "error"
	}
}

func (h *Handler) writeSchemaMismatch(w http.ResponseWriter, r *http.Request, operation string) {
	h.metrics.IncSyncOperation(operation, "invalid")
	httpx.WriteProblemExtra(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest,
		fmt.Sprintf("client schema version must be %d", h.svc.ClientSchemaVersion()),
		map[string]any{
			"resource":       "sync",
			"reason":         "schema_mismatch",
			"schema_version": h.svc.ClientSchemaVersion(),
		})
}

func (h *Handler) State(w http.ResponseWriter, r *http.Request, params api.GetV2SyncStateParams) {
	p := auth.MustPrincipal(r.Context())
	version := params.XSchemaVersion
	if err := h.svc.CheckSchemaVersion(version); err != nil {
		h.writeSchemaMismatch(w, r, "state")
		return
	}
	state, err := h.svc.State(r.Context(), p.UserID)
	if err != nil {
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	if deviceID, ok := ValidateDeviceID(params.XDeviceId); ok {
		h.recordDevice(r.Context(), p.UserID, deviceID, 0, state.Generation, version)
	}
	out := api.SyncState{
		Head:                state.Head,
		Generation:          state.Generation,
		SchemaVersion:       h.svc.ClientSchemaVersion(),
		SyncProtocolVersion: h.svc.SyncProtocolVersion(),
	}
	if !state.UpdatedAt.IsZero() {
		at := state.UpdatedAt
		out.UpdatedAt = &at
	}
	httpx.WriteJSON(w, http.StatusOK, out)
}

func (h *Handler) Push(w http.ResponseWriter, r *http.Request, params api.PostV2SyncPushParams) {
	p := auth.MustPrincipal(r.Context())
	if err := h.svc.CheckSchemaVersion(params.XSchemaVersion); err != nil {
		h.writeSchemaMismatch(w, r, "push")
		return
	}
	var in api.PostV2SyncPushJSONRequestBody
	if !httpx.DecodeGzipJSON(w, r, h.maxBytes, &in) {
		return
	}
	deviceID, _ := ValidateDeviceID(params.XDeviceId)
	res, err := h.svc.Push(r.Context(), p.UserID, in.Generation, in.Rows, deviceID)
	h.metrics.IncSyncOperation("push", syncMetricOutcome(err))
	if err != nil {
		extra := map[string]any{}
		if errors.Is(err, ErrGenerationMismatch) {
			extra["reason"] = "generation_mismatch"
			extra["generation"] = res.Generation
			extra["head"] = res.Head
		}
		if h.writeSyncProblem(w, r, err, "sync push failed validation", extra) {
			return
		}
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	apiResults := make([]api.SyncRowPushResult, len(res.Results))
	applied := 0
	for i, item := range res.Results {
		if item.Applied {
			applied++
		}
		apiResults[i] = api.SyncRowPushResult{
			TableName: item.TableName,
			RowId:     item.RowID,
			Applied:   item.Applied,
			ServerSeq: item.ServerSeq,
		}
	}
	h.metrics.AddSyncRows("push_applied", applied)
	h.metrics.AddSyncRows("push_skipped", len(res.Results)-applied)
	httpx.WriteJSON(w, http.StatusOK, api.SyncPushResult{
		Head:       res.Head,
		Generation: res.Generation,
		Results:    apiResults,
	})
}

// 客户端按时间文本匹配本轮回显，整秒和末尾零也要保留三位毫秒（01 D7）。
// 已有更细精度的时间只换算到 UTC，不丢弃用于 LWW 比较的有效位。
func syncRowTime(t time.Time) string {
	if t.Nanosecond()%int(time.Millisecond) != 0 {
		return t.UTC().Format(time.RFC3339Nano)
	}
	return t.UTC().Format("2006-01-02T15:04:05.000Z")
}

func (h *Handler) Pull(w http.ResponseWriter, r *http.Request, params api.GetV2SyncPullParams) {
	p := auth.MustPrincipal(r.Context())
	version := params.XSchemaVersion
	if err := h.svc.CheckSchemaVersion(version); err != nil {
		h.writeSchemaMismatch(w, r, "pull")
		return
	}
	pos := httpx.Deref(params.AfterSeq, 0)
	gen := httpx.Deref(params.Generation, 0)
	page, err := h.svc.Pull(r.Context(), p.UserID, params.AfterSeq, params.Generation, params.Limit)
	var body []byte
	if err == nil {
		body, err = encodePullPage(&page, h.svc.maxPullBytes)
	}
	h.metrics.IncSyncOperation("pull", syncMetricOutcome(err))
	if err != nil {
		extra := map[string]any{}
		if errors.Is(err, ErrGenerationMismatch) {
			extra["reason"] = "generation_mismatch"
			extra["generation"] = page.Generation
			extra["head"] = page.Head
		}
		detail := fmt.Sprintf("after_seq and generation must be non-negative and limit between 1 and %d", MaxPull)
		if h.writeSyncProblem(w, r, err, detail, extra) {
			return
		}
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	// 多页拉取的中间页不写设备名册，避免反复锁定 sync_account。
	if deviceID, ok := ValidateDeviceID(params.XDeviceId); ok && (!page.HasMore || gen == 0 || page.ResetRequired) {
		recordSeq := min(pos, page.Head)
		if gen == 0 || page.ResetRequired {
			recordSeq = 0
		}
		h.recordDevice(r.Context(), p.UserID, deviceID, recordSeq, page.Generation, version)
	}
	h.metrics.AddSyncRows("pull", len(page.Rows))
	w.Header().Set("Content-Type", "application/json")
	_, _ = w.Write(body)
}

// 数据库按存储字节预选整行，响应还包含游标、时间戳与转义后的主键。
// 在写响应头和扣下载额度前核对完整 JSON，超限时只保留前缀，余行留给下一页。
func encodePullPage(page *PullPage, limit int64) ([]byte, error) {
	// 在计量之前按客户端回显的时间精度编码，避免分页与实际传输的字节数不一致。
	type pullRow struct {
		api.SyncRow
		UpdatedAt string `json:"updated_at"`
		DeletedAt string `json:"deleted_at,omitempty"`
	}
	rows := make([]pullRow, len(page.Rows))
	for i, row := range page.Rows {
		out := pullRow{
			SyncRow: api.SyncRow{
				TableName: row.TableName,
				RowId:     row.RowID,
				ServerSeq: row.ServerSeq,
			},
			UpdatedAt: syncRowTime(row.UpdatedAt),
		}
		if row.DeletedAt != nil {
			out.DeletedAt = syncRowTime(*row.DeletedAt)
		}
		if row.Payload != nil {
			out.Payload = &page.Rows[i].Payload
		}
		rows[i] = out
	}
	out := struct {
		api.SyncPullPage
		Rows []pullRow `json:"rows"`
	}{
		SyncPullPage: api.SyncPullPage{
			Head:          page.Head,
			Generation:    page.Generation,
			ResetRequired: page.ResetRequired,
			HasMore:       page.HasMore,
		},
		Rows: rows,
	}
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	// 独立的 JSON 响应无需将公式和代码里的 <、>、& 展开为六字节转义。
	enc.SetEscapeHTML(false)
	for {
		if err := enc.Encode(out); err != nil {
			return nil, err
		}
		if int64(buf.Len()) <= limit {
			page.Rows = page.Rows[:len(out.Rows)]
			page.HasMore = out.HasMore
			return buf.Bytes(), nil
		}
		if len(out.Rows) <= 1 {
			return nil, ErrPullTooLarge
		}
		out.Rows = out.Rows[:len(out.Rows)/2]
		out.HasMore = true
		buf.Reset()
	}
}

func (h *Handler) Rebaseline(w http.ResponseWriter, r *http.Request, params api.PostV2SyncRebaselineParams) {
	p := auth.MustPrincipal(r.Context())
	if err := h.svc.CheckSchemaVersion(params.XSchemaVersion); err != nil {
		h.writeSchemaMismatch(w, r, "rebaseline")
		return
	}
	var in api.PostV2SyncRebaselineJSONRequestBody
	if !httpx.DecodeGzipJSON(w, r, MaxRebaselineBytes, &in) {
		return
	}
	deviceID, _ := ValidateDeviceID(params.XDeviceId)
	if in.ExpectedHead == nil {
		h.writeSyncProblem(w, r, ErrInvalid, "expected_head is required", nil)
		return
	}
	res, err := h.svc.Rebaseline(r.Context(), p.UserID, State{Generation: in.ExpectedGeneration, Head: *in.ExpectedHead}, in.Rows, deviceID)
	h.metrics.IncSyncOperation("rebaseline", syncMetricOutcome(err))
	if err != nil {
		if h.writeSyncProblem(w, r, err, "rebaseline failed validation", nil) {
			return
		}
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	h.metrics.AddSyncRows("rebaseline", len(in.Rows))
	httpx.WriteJSON(w, http.StatusOK, api.SyncRebaselineResult{
		Head:       res.Head,
		Generation: res.Generation,
	})
}

func (h *Handler) RebaselineStart(w http.ResponseWriter, r *http.Request, params api.PostV2SyncRebaselineStartParams) {
	p := auth.MustPrincipal(r.Context())
	if err := h.svc.CheckSchemaVersion(params.XSchemaVersion); err != nil {
		h.writeSchemaMismatch(w, r, "rebaseline_start")
		return
	}
	var in api.PostV2SyncRebaselineStartJSONRequestBody
	if !httpx.DecodeJSON(w, r, h.maxBytes, &in) {
		return
	}
	if in.ExpectedHead == nil {
		h.writeSyncProblem(w, r, ErrInvalid, "expected_head is required", nil)
		return
	}
	session, err := h.svc.RebaselineStart(r.Context(), p.UserID, State{
		Generation: in.ExpectedGeneration,
		Head:       *in.ExpectedHead,
	})
	h.metrics.IncSyncOperation("rebaseline_start", syncMetricOutcome(err))
	if err != nil {
		extra := map[string]any{}
		if errors.Is(err, ErrGenerationMismatch) {
			extra["reason"] = "generation_mismatch"
			extra["generation"] = session.Generation
			extra["head"] = session.Head
		}
		if h.writeSyncProblem(w, r, err,
			"expected_generation must be at least 1 and expected_head must be non-negative", extra) {
			return
		}
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	sessionID, err := uuid.Parse(session.SessionID)
	if err != nil {
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, api.SyncRebaselineStartResult{
		SessionId: sessionID,
		ExpiresAt: session.ExpiresAt,
		MaxRows:   session.MaxRows,
		MaxBytes:  session.MaxBytes,
	})
}

func (h *Handler) RebaselineChunk(w http.ResponseWriter, r *http.Request, sessionID uuid.UUID, params api.PostV2SyncRebaselineSessionIdChunkParams) {
	p := auth.MustPrincipal(r.Context())
	if err := h.svc.CheckSchemaVersion(params.XSchemaVersion); err != nil {
		h.writeSchemaMismatch(w, r, "rebaseline_chunk")
		return
	}
	var in api.PostV2SyncRebaselineSessionIdChunkJSONRequestBody
	if !httpx.DecodeGzipJSON(w, r, h.maxBytes, &in) {
		return
	}
	res, err := h.svc.RebaselineChunk(r.Context(), p.UserID, sessionID.String(), in.Rows)
	h.metrics.IncSyncOperation("rebaseline_chunk", syncMetricOutcome(err))
	if err != nil {
		if h.writeSyncProblem(w, r, err,
			fmt.Sprintf("rows must be 1 to %d with at most %d bytes per chunk", MaxRebaselineChunkRows, MaxRebaselineChunkBytes), nil) {
			return
		}
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	h.metrics.AddSyncRows("rebaseline_chunk", len(in.Rows))
	httpx.WriteJSON(w, http.StatusOK, api.SyncRebaselineChunkResult{
		ReceivedRows:  res.ReceivedRows,
		ReceivedBytes: res.ReceivedBytes,
	})
}

func (h *Handler) RebaselineCommit(w http.ResponseWriter, r *http.Request, sessionID uuid.UUID, params api.PostV2SyncRebaselineSessionIdCommitParams) {
	p := auth.MustPrincipal(r.Context())
	if err := h.svc.CheckSchemaVersion(params.XSchemaVersion); err != nil {
		h.writeSchemaMismatch(w, r, "rebaseline_commit")
		return
	}
	deviceID, _ := ValidateDeviceID(params.XDeviceId)
	res, err := h.svc.RebaselineCommit(r.Context(), p.UserID, sessionID.String(), deviceID)
	h.metrics.IncSyncOperation("rebaseline_commit", syncMetricOutcome(err))
	if err != nil {
		if h.writeSyncProblem(w, r, err, "rebaseline commit failed validation", nil) {
			return
		}
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	h.metrics.AddSyncRows("rebaseline_commit", int(res.Head))
	httpx.WriteJSON(w, http.StatusOK, api.SyncRebaselineResult{
		Head:       res.Head,
		Generation: res.Generation,
	})
}

func (h *Handler) Devices(w http.ResponseWriter, r *http.Request, params api.GetV1SyncDevicesParams) {
	p := auth.MustPrincipal(r.Context())
	if err := h.svc.CheckSchemaVersion(params.XSchemaVersion); err != nil {
		h.writeSchemaMismatch(w, r, "devices")
		return
	}
	if deviceID, ok := ValidateDeviceID(params.XDeviceId); ok {
		h.recordDevice(r.Context(), p.UserID, deviceID, 0, 0, params.XSchemaVersion)
	}
	devices, err := h.svc.Devices(r.Context(), p.UserID)
	if err != nil {
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	out := api.SyncDeviceList{Devices: make([]api.SyncDevice, 0, len(devices))}
	for _, d := range devices {
		out.Devices = append(out.Devices, apiDevice(d))
	}
	httpx.WriteJSON(w, http.StatusOK, out)
}

func (h *Handler) RenameDevice(w http.ResponseWriter, r *http.Request) {
	p := auth.MustPrincipal(r.Context())
	var in api.SyncDeviceRename
	if !httpx.DecodeJSON(w, r, h.maxBytes, &in) {
		return
	}
	device, err := h.svc.RenameDevice(r.Context(), p.UserID, in.DeviceId, in.Alias)
	if err != nil {
		if h.writeSyncProblem(w, r, err,
			fmt.Sprintf("device_id must be 1 to %d bytes and alias at most %d characters after trimming", maxDeviceIDBytes, maxAliasRunes), nil) {
			return
		}
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, apiDevice(device))
}

func apiDevice(d Device) api.SyncDevice {
	return api.SyncDevice{
		DeviceId:  d.DeviceID,
		Alias:     d.Alias,
		SyncedSeq: d.SyncedSeq,
		LastSeen:  d.LastSeen,
	}
}

type rosterWriteKey struct{}

// RosterWriteSuppressed 报告这次请求是否跳过设备名册更新。
func RosterWriteSuppressed(ctx context.Context) bool {
	suppressed, _ := ctx.Value(rosterWriteKey{}).(bool)
	return suppressed
}

// SuppressRosterWrite 让清除期间的只读请求跳过设备名册更新。
func SuppressRosterWrite(ctx context.Context) context.Context {
	return context.WithValue(ctx, rosterWriteKey{}, true)
}

// recordDevice 记录通过结构版本校验的设备。
func (h *Handler) recordDevice(ctx context.Context, userID, deviceID string, position, generation int64, schemaVersion int) {
	if RosterWriteSuppressed(ctx) {
		return
	}
	if err := h.svc.TouchDevice(ctx, userID, deviceID, position, generation, schemaVersion); err != nil {
		h.log.Warn("cannot record a sync device",
			slog.String("user_id", userID),
			slog.String("device_id", deviceID),
			slog.String("error", err.Error()),
		)
	}
}

func (h *Handler) writeSyncProblem(w http.ResponseWriter, r *http.Request, err error, invalidDetail string, extra map[string]any) bool {
	var (
		status int
		code   httpx.Code
		detail string
	)
	switch {
	case errors.Is(err, ErrInvalid):
		status, code, detail = http.StatusBadRequest, httpx.CodeInvalidRequest, invalidDetail
	case errors.Is(err, ErrBaselineChanged):
		status, code, detail = http.StatusConflict, httpx.CodeConflict, "cloud state changed; confirm replacement again"
		extra = map[string]any{"reason": "baseline_changed"}
	case errors.Is(err, ErrAttachmentNotReady):
		status, code, detail = http.StatusConflict, httpx.CodeConflict, "recheck and upload missing attachments before retrying"
		extra = map[string]any{"reason": "attachment_not_ready"}
	case errors.Is(err, ErrGenerationMismatch):
		status, code, detail = http.StatusConflict, httpx.CodeConflict,
			"cloud sync generation mismatch; pull latest state first"
	case errors.Is(err, ErrStorageFull):
		status, code, detail = http.StatusRequestEntityTooLarge, httpx.CodeStorageFull, err.Error()
	case errors.Is(err, ErrPushTooLarge), errors.Is(err, ErrPullTooLarge):
		status, code, detail = http.StatusRequestEntityTooLarge, httpx.CodePayloadTooLarge, err.Error()
	case errors.Is(err, ErrDeviceNotFound):
		status, code, detail = http.StatusNotFound, httpx.CodeNotFound, "device is not in the roster"
	case errors.Is(err, ErrRebaselineSessionNotFound):
		status, code, detail = http.StatusNotFound, httpx.CodeNotFound, "rebaseline session not found"
	case errors.Is(err, ErrRebaselineSessionExpired):
		status, code, detail = http.StatusNotFound, httpx.CodeNotFound, "rebaseline session has expired"
	case errors.Is(err, ErrRebaselineChunkTooLarge), errors.Is(err, ErrRebaselineTooLarge):
		status, code, detail = http.StatusRequestEntityTooLarge, httpx.CodePayloadTooLarge, err.Error()
	default:
		return false
	}
	if extra == nil {
		extra = map[string]any{}
	}
	if _, ok := extra["resource"]; !ok {
		extra["resource"] = "sync"
	}
	httpx.WriteProblemExtra(w, r, status, code, detail, extra)
	return true
}
