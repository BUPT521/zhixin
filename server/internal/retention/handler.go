package retention

import (
	"errors"
	"log/slog"
	"net/http"
	"strconv"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// Handler 提供 POST /v1/telemetry/active、/device 与 /features。公开接口：没有
// 账号的设备也要能上报，处理器不读 Authorization；限流按来源地址，防止脚本刷表。
type Handler struct {
	svc   *Service
	log   *slog.Logger
	write *httpx.PublicWrite
}

func NewHandler(
	svc *Service,
	log *slog.Logger,
	maxBytes int64,
	limits *httpx.Limiter,
	clientHost func(*http.Request) string,
) *Handler {
	return &Handler{
		svc:   svc,
		log:   log,
		write: httpx.NewPublicWrite(maxBytes, limits, clientHost),
	}
}

// SetGlobalLimiter 设置整个实例的匿名上报写入上限。装配处按配置建一个限流器
// 之后调用一次；不调用时只按来源地址限制，与之前的行为一致。传 nil 表示关闭。
func (h *Handler) SetGlobalLimiter(l *httpx.Limiter) { h.write.SetGlobalLimiter(l) }

// Report 接收一次未登录设备的匿名活跃、全设备日活与可选功能位。成功与“今天
// 已经记录过”都返回 204，客户端不需要区分；字段不合法返回 400。
func (h *Handler) Report(w http.ResponseWriter, r *http.Request) {
	var in api.TelemetryPing
	if !h.write.Decode(w, r, &in) {
		return
	}
	day, remaining := h.svc.dayWindow()
	h.writeResult(w, r, h.svc.recordInstall(r.Context(), pingFromTelemetry(in), day), day, remaining)
}

// Device 接收一次登录设备的每日活跃：只写全设备日活与当天功能位，不写匿名安装
// 活跃或登录账号活跃；响应与校验规则同 [Handler.Report]。
func (h *Handler) Device(w http.ResponseWriter, r *http.Request) {
	var in api.TelemetryPing
	if !h.write.Decode(w, r, &in) {
		return
	}
	day, remaining := h.svc.dayWindow()
	h.writeResult(w, r, h.svc.recordDevice(r.Context(), pingFromTelemetry(in), day), day, remaining)
}

// Features 接收登录设备或当天新增功能位的补报，只写功能表，不写匿名活跃。
func (h *Handler) Features(w http.ResponseWriter, r *http.Request) {
	var in api.TelemetryFeaturesPing
	if !h.write.Decode(w, r, &in) {
		return
	}
	ping := Ping{InstallID: in.InstallId}
	if in.Features != nil {
		ping.Features = *in.Features
	}
	day, remaining := h.svc.dayWindow()
	h.writeResult(w, r, h.svc.recordFeatures(r.Context(), ping, day), day, remaining)
}

func pingFromTelemetry(in api.TelemetryPing) Ping {
	ping := Ping{InstallID: in.InstallId}
	if in.AppVersion != nil {
		ping.AppVersion = *in.AppVersion
	}
	if in.Platform != nil {
		ping.Platform = *in.Platform
	}
	if in.Features != nil {
		ping.Features = *in.Features
	}
	return ping
}

func (h *Handler) writeResult(w http.ResponseWriter, r *http.Request, err error, day string, remaining time.Duration) {
	switch {
	case errors.Is(err, ErrInvalid):
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest,
			"install_id, app_version, platform or features is invalid")
	case err != nil:
		httpx.WriteInternal(w, r, h.log, err)
	default:
		// 客户端只保存自然日与剩余时间，不依赖它自己的日期切分已上报状态。
		w.Header().Set("X-Zhixin-Day", day)
		w.Header().Set("X-Zhixin-Day-Remaining-Seconds", strconv.FormatInt(int64(remaining/time.Second), 10))
		w.WriteHeader(http.StatusNoContent)
	}
}
