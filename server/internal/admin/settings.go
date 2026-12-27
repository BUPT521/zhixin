package admin

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"strings"
	"sync"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

const SettingRegisterEmailDomains = "register_email_domains"

// SettingStore 持久化动态运行配置，生产由 PostgreSQL app_setting 实现。
type SettingStore interface {
	GetSetting(ctx context.Context, key string) (string, bool, error)
	SetSetting(ctx context.Context, key, value string) error
}

// EmailDomainApplier 由 auth.Service 满足，在配置更新时热生效。
type EmailDomainApplier interface {
	SetRegisterEmailDomains(domains []string)
	RegisterEmailDomains() []string
}

// SettingsAdmin 承载 /admin/v1/settings 处理器，支持热更新注册邮箱域名白名单。
type SettingsAdmin struct {
	mu      sync.Mutex
	store   SettingStore
	domains EmailDomainApplier
	maxJSON int64
	log     *slog.Logger
}

func NewSettingsAdmin(store SettingStore, domains EmailDomainApplier, maxJSON int64, log *slog.Logger) *SettingsAdmin {
	return &SettingsAdmin{store: store, domains: domains, maxJSON: maxJSON, log: log}
}

var errSettingsChanged = errors.New("配置已更新，请重新读取并核对后再保存")

// 后台读取的都是完整配置，保存时使用同一份快照的强 ETag。
func matchesSettings(expected, current string) bool {
	if expected == "" || expected == "*" {
		return true
	}
	for tag := range strings.SplitSeq(expected, ",") {
		if strings.TrimSpace(tag) == current {
			return true
		}
	}
	return false
}

func domainsETag(list []string) string {
	return fmt.Sprintf(`"%x"`, sha256.Sum256([]byte(strings.Join(list, ","))))
}

func writeDomains(w http.ResponseWriter, domains []string) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("ETag", domainsETag(domains))
	httpx.WriteJSON(w, http.StatusOK, api.AdminSettings{RegisterEmailDomains: domains})
}

func (s *SettingsAdmin) Get(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	domains, err := s.readDomainsLocked(r.Context())
	s.mu.Unlock()
	if err != nil {
		httpx.WriteInternal(w, r, s.log, err)
		return
	}
	writeDomains(w, domains)
}

func (s *SettingsAdmin) readDomainsLocked(ctx context.Context) ([]string, error) {
	domains := s.domains.RegisterEmailDomains()
	if s.store != nil {
		if raw, ok, err := s.store.GetSetting(ctx, SettingRegisterEmailDomains); err != nil {
			return nil, err
		} else if ok {
			if parsed, parseErr := config.ParseRegisterEmailDomains(raw); parseErr == nil {
				domains = parsed
			}
		}
	}
	if domains == nil {
		domains = []string{}
	}
	return domains, nil
}

func (s *SettingsAdmin) Put(w http.ResponseWriter, r *http.Request) {
	var in api.AdminSettingsInput
	if !httpx.DecodeJSON(w, r, s.maxJSON, &in) {
		return
	}
	// 只有显式空数组或 ["*"] 才能开放注册。
	if in.RegisterEmailDomains == nil {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "register_email_domains 必须是数组")
		return
	}
	cleaned, err := config.ValidateEmailDomainList(in.RegisterEmailDomains)
	if err != nil {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, err.Error())
		return
	}
	if err := s.saveDomains(r.Context(), cleaned, r.Header.Get("If-Match")); err != nil {
		if errors.Is(err, errSettingsChanged) {
			httpx.WriteProblem(w, r, http.StatusPreconditionFailed, httpx.CodeConflict, err.Error())
			return
		}
		httpx.WriteInternal(w, r, s.log, err)
		return
	}
	writeDomains(w, cleaned)
}

func (s *SettingsAdmin) saveDomains(ctx context.Context, cleaned []string, expected string) error {
	encoded := "*"
	if len(cleaned) > 0 {
		encoded = strings.Join(cleaned, ",")
	}
	// 同一次保存的持久化和热更新必须保持顺序。
	s.mu.Lock()
	defer s.mu.Unlock()
	if expected != "" {
		current, err := s.readDomainsLocked(ctx)
		if err != nil {
			return err
		}
		if !matchesSettings(expected, domainsETag(current)) {
			return errSettingsChanged
		}
	}
	if s.store != nil {
		if err := s.store.SetSetting(ctx, SettingRegisterEmailDomains, encoded); err != nil {
			return err
		}
	}
	s.domains.SetRegisterEmailDomains(cleaned)
	s.log.Info("admin audit",
		slog.String("action", "settings.update"),
		slog.String("request_id", httpx.RequestIDFrom(ctx)),
		slog.String("key", SettingRegisterEmailDomains),
		slog.String("value", encoded))
	return nil
}
