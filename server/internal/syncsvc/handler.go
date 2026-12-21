package syncsvc

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net/http"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/metrics"
)

// Handler exposes /v2/sync/* and /v1/sync/devices.
type Handler struct {
	svc      *Service
	log      *slog.Logger
	maxBytes int64
	metrics  *metrics.Registry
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
	case errors.Is(err, ErrGenerationMismatch), errors.Is(err, ErrBaselineChanged):
		return "conflict"
	case errors.Is(err, ErrStorageFull):
		return "storage_full"
	case errors.Is(err, ErrInvalid), errors.Is(err, ErrPushTooLarge), errors.Is(err, ErrPullTooLarge):
		return "invalid"
	default:
		return "error"
	}
}

func (h *Handler) State(w http.ResponseWriter, r *http.Request, params api.GetV2SyncStateParams) {
	p := auth.MustPrincipal(r.Context())
	state, err := h.svc.State(r.Context(), p.UserID)
	if err != nil {
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	if deviceID, ok := ValidateDeviceID(params.XDeviceId); ok {
		h.recordDevice(r.Context(), p.UserID, deviceID, -1)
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
	var in api.PostV2SyncPushJSONRequestBody
	if !httpx.DecodeJSON(w, r, h.maxBytes, &in) {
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

func (h *Handler) Pull(w http.ResponseWriter, r *http.Request, params api.GetV2SyncPullParams) {
	p := auth.MustPrincipal(r.Context())
	pos := httpx.Deref(params.AfterSeq, 0)
	gen := httpx.Deref(params.Generation, 0)
	page, err := h.svc.Pull(r.Context(), p.UserID, params.AfterSeq, params.Generation, params.Limit)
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
	if deviceID, ok := ValidateDeviceID(params.XDeviceId); ok {
		recordSeq := pos
		if gen == 0 || page.ResetRequired {
			recordSeq = 0
		}
		h.recordDevice(r.Context(), p.UserID, deviceID, recordSeq)
	}
	rows := make([]api.SyncRow, len(page.Rows))
	for i, row := range page.Rows {
		out := api.SyncRow{
			TableName: row.TableName,
			RowId:     row.RowID,
			ServerSeq: row.ServerSeq,
			UpdatedAt: row.UpdatedAt,
		}
		if row.DeletedAt != nil {
			d := *row.DeletedAt
			out.DeletedAt = &d
		}
		if row.Payload != nil {
			payload := row.Payload
			out.Payload = &payload
		}
		rows[i] = out
	}
	h.metrics.AddSyncRows("pull", len(page.Rows))
	httpx.WriteJSON(w, http.StatusOK, api.SyncPullPage{
		Head:          page.Head,
		Generation:    page.Generation,
		ResetRequired: page.ResetRequired,
		HasMore:       page.HasMore,
		Rows:          rows,
	})
}

func (h *Handler) Rebaseline(w http.ResponseWriter, r *http.Request, params api.PostV2SyncRebaselineParams) {
	p := auth.MustPrincipal(r.Context())
	var in api.PostV2SyncRebaselineJSONRequestBody
	if !httpx.DecodeJSON(w, r, MaxRebaselineBytes, &in) {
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

func (h *Handler) Devices(w http.ResponseWriter, r *http.Request, params api.GetV1SyncDevicesParams) {
	p := auth.MustPrincipal(r.Context())
	if deviceID, ok := ValidateDeviceID(params.XDeviceId); ok {
		h.recordDevice(r.Context(), p.UserID, deviceID, -1)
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

func (h *Handler) recordDevice(ctx context.Context, userID, deviceID string, position int64) {
	if RosterWriteSuppressed(ctx) {
		return
	}
	if err := h.svc.TouchDevice(ctx, userID, deviceID, position); err != nil {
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
	case errors.Is(err, ErrGenerationMismatch):
		status, code, detail = http.StatusConflict, httpx.CodeConflict,
			"cloud sync generation mismatch; pull latest state first"
	case errors.Is(err, ErrStorageFull):
		status, code, detail = http.StatusRequestEntityTooLarge, httpx.CodeStorageFull, err.Error()
	case errors.Is(err, ErrPushTooLarge), errors.Is(err, ErrPullTooLarge):
		status, code, detail = http.StatusRequestEntityTooLarge, httpx.CodePayloadTooLarge, err.Error()
	case errors.Is(err, ErrDeviceNotFound):
		status, code, detail = http.StatusNotFound, httpx.CodeNotFound, "device is not in the roster"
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
