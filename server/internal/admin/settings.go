package admin

import (
	"context"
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

// MemorySettingStore 是用于测试与无数据库模式的内存配置存储。
type MemorySettingStore struct {
	mu     sync.RWMutex
	values map[string]string
}

func NewMemorySettingStore() *MemorySettingStore {
	return &MemorySettingStore{values: map[string]string{}}
}

func (m *MemorySettingStore) GetSetting(_ context.Context, key string) (string, bool, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	v, ok := m.values[key]
	return v, ok, nil
}

func (m *MemorySettingStore) SetSetting(_ context.Context, key, value string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.values[key] = value
	return nil
}

// EmailDomainApplier 由 auth.Service 满足，在配置更新时热生效。
type EmailDomainApplier interface {
	SetRegisterEmailDomains(domains []string)
	RegisterEmailDomains() []string
}

// SettingsAdmin 承载 /admin/v1/settings 处理器，支持热更新注册邮箱域名白名单。
type SettingsAdmin struct {
	store   SettingStore
	domains EmailDomainApplier
	maxJSON int64
	log     *slog.Logger
}

func NewSettingsAdmin(store SettingStore, domains EmailDomainApplier, maxJSON int64, log *slog.Logger) *SettingsAdmin {
	return &SettingsAdmin{store: store, domains: domains, maxJSON: maxJSON, log: log}
}

func (s *SettingsAdmin) Get(w http.ResponseWriter, r *http.Request) {
	domains := s.domains.RegisterEmailDomains()
	if s.store != nil {
		if raw, ok, err := s.store.GetSetting(r.Context(), SettingRegisterEmailDomains); err != nil {
			httpx.WriteInternal(w, r, s.log, err)
			return
		} else if ok {
			if parsed, parseErr := config.ParseRegisterEmailDomains(raw); parseErr == nil {
				domains = parsed
			}
		}
	}
	if domains == nil {
		domains = []string{}
	}
	httpx.WriteJSON(w, http.StatusOK, api.AdminSettings{RegisterEmailDomains: domains})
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
	encoded := "*"
	if len(cleaned) > 0 {
		encoded = strings.Join(cleaned, ",")
	}
	if s.store != nil {
		if err := s.store.SetSetting(r.Context(), SettingRegisterEmailDomains, encoded); err != nil {
			httpx.WriteInternal(w, r, s.log, err)
			return
		}
	}
	s.domains.SetRegisterEmailDomains(cleaned)
	httpx.WriteJSON(w, http.StatusOK, api.AdminSettings{RegisterEmailDomains: cleaned})
}
