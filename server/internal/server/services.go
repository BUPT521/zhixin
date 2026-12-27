package server

import (
	"context"
	"log/slog"
	"strings"
	"time"

	"golang.org/x/time/rate"

	"github.com/BUPT521/zhixin/server/internal/admin"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/feedback"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/retention"
)

// 按键限流器共用空闲期限和键数上限，速率为零时沿用处理器的不限流约定。
func newLimiter(ratePerSecond float64, burst, keys int) *httpx.Limiter {
	if ratePerSecond <= 0 {
		return nil
	}
	return httpx.New(rate.Limit(ratePerSecond), burst, 15*time.Minute, keys)
}

func (a *assembly) limiter(ratePerSecond float64, burst int) *httpx.Limiter {
	return newLimiter(ratePerSecond, burst, a.cfg.RateLimitKeys)
}

func (a *assembly) registrationDomains(ctx context.Context) []string {
	fallback := a.cfg.RegisterEmailDomains
	if a.stores.Settings == nil {
		return fallback
	}
	raw, ok, err := a.stores.Settings.GetSetting(ctx, admin.SettingRegisterEmailDomains)
	if err != nil {
		a.log.Warn("load register_email_domains from settings", slog.String("error", err.Error()))
		return fallback
	}
	if !ok {
		return fallback
	}
	domains, err := config.ParseRegisterEmailDomains(raw)
	if err != nil {
		a.log.Warn("invalid register_email_domains in settings; keeping env fallback", slog.String("error", err.Error()))
		return fallback
	}
	return domains
}

func (a *assembly) accounts(ctx context.Context, startup startupDependencies) (*auth.Service, *auth.Handler) {
	cfg := a.cfg
	svc := auth.NewService(a.stores.Auth, cfg.AccessTTL, cfg.RefreshTTL)
	svc.SetPasswordBudget(cfg.Argon2MemoryBudgetMiB)
	svc.SetMaxSessions(cfg.MaxSessionsPerUser)
	svc.SetSecurityLog(a.log)
	domains := a.registrationDomains(ctx)
	svc.SetRegisterEmailDomains(domains)
	if len(domains) > 0 {
		a.log.Info("registration is limited to email domains", slog.String("domains", strings.Join(domains, ",")))
	}

	// 同一收件地址每天补充四次发信额度。实例的发信预算另外限制 SMTP 总用量。
	svc.ConfigureCodes(auth.NewSenders(startup.mailer), startup.codeSecret, cfg.CodeTTL, cfg.CodeCooldown)
	svc.SetSendLimiter(httpx.New(rate.Limit(4/(24*time.Hour).Seconds()), 4, 48*time.Hour, cfg.RateLimitKeys))
	svc.SetGlobalSendLimiter(httpx.NewGlobal(httpx.Limit{PerSecond: cfg.MailGlobalRatePerSecond, Burst: cfg.MailGlobalBurst}))
	h := auth.NewHandler(svc, a.log, cfg.MaxJSONBytes,
		a.limiter(cfg.AuthRatePerSecond, cfg.AuthBurst),
		a.limiter(cfg.RefreshRatePerSecond, cfg.RefreshBurst),
		a.limiter(cfg.CodeRatePerSecond, cfg.CodeBurst), a.clientHost)
	h.SetLoginFailLimiter(a.limiter(cfg.LoginFailRatePerSecond, cfg.LoginFailBurst))
	h.SetRegisterGlobalLimiter(a.limiter(cfg.RegisterGlobalRatePerSecond, cfg.RegisterGlobalBurst))
	return svc, h
}

func (a *assembly) modelProxy(router *llmproxy.Router, attachments *blobs.Service) *llmproxy.Proxy {
	cfg, st := a.cfg, a.stores
	proxy := llmproxy.NewRoutedHandler(cfg.LLM, router, st.Quota, st.Quota, cfg.Location, a.log)
	proxy.SetPDFParser(st.Blobs, attachments, nil)
	if st.ServiceSettings != nil {
		st.ServiceSettings.ApplyPDF = proxy.UpdatePDF
	}
	proxy.SetConcurrencyLimit(cfg.LLM.ConcurrentPerUser)
	proxy.SetOpenLimiter(a.limiter(cfg.LLM.OpenRatePerSecond, cfg.LLM.OpenBurst))
	proxy.SetMetrics(st.Metrics)
	if cfg.LLM.RequireVerifiedContact {
		proxy.SetContactVerifier(func(ctx context.Context, _ string) (bool, error) {
			return auth.MustPrincipal(ctx).ContactVerified, nil
		})
	}
	return proxy
}

func (a *assembly) feedbackHandler(svc *feedback.Service) *feedback.Handler {
	cfg := a.cfg
	h := feedback.NewHandler(svc, a.log, cfg.MaxJSONBytes,
		a.limiter(cfg.FeedbackRatePerSecond, cfg.FeedbackBurst), a.clientHost)
	h.SetGlobalLimiter(a.limiter(cfg.FeedbackGlobalRatePerSecond, cfg.FeedbackGlobalBurst))
	return h
}

func (a *assembly) retentionHandler(svc *retention.Service) *retention.Handler {
	cfg := a.cfg
	h := retention.NewHandler(svc, a.log, cfg.MaxJSONBytes,
		a.limiter(cfg.TelemetryRatePerSecond, cfg.TelemetryBurst), a.clientHost)
	h.SetGlobalLimiter(a.limiter(cfg.TelemetryGlobalRatePerSecond, cfg.TelemetryGlobalBurst))
	return h
}
