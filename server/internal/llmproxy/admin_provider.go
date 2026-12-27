package llmproxy

import (
	"errors"
	"log/slog"
	"net/http"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// validBaseURL 要求绝对的 http 或 https 地址，不带用户名、查询串与片段；
// 返回去掉末尾斜杠的形式，请求时直接拼接 /responses 或 /embeddings。
func validBaseURL(raw string) (string, string) {
	raw = strings.TrimSpace(raw)
	u, err := url.Parse(raw)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" ||
		u.User != nil || strings.ContainsAny(raw, "?#\\") || strings.ContainsFunc(raw, unicode.IsSpace) {
		return "", "base_url: want an absolute http or https URL without credentials, query or fragment"
	}
	if u.Port() != "" || strings.HasSuffix(u.Host, ":") {
		if port, err := strconv.ParseUint(u.Port(), 10, 16); err != nil || port == 0 {
			return "", "base_url: port must be between 1 and 65535"
		}
	}
	base := strings.TrimRight(u.String(), "/")
	if utf8.RuneCountInString(raw) > 512 || len(base) > 512 {
		return "", "base_url: at most 512 characters"
	}
	// 只拦截常见的完整接口路径，允许自定义网关使用其他前缀。
	path := strings.TrimRight(u.Path, "/")
	for _, endpoint := range []string{"/v1/models", "/v1/responses", "/v1/embeddings", "/v1/chat/completions", dashScopeEmbeddingPath} {
		if strings.HasSuffix(path, endpoint) {
			return "", "base_url: enter the base URL without the endpoint path"
		}
	}
	return base, ""
}

// CreateProvider 新建一个来源。编号已经存在时返回 409，不覆盖原来源：重复填写
// 编号时地址与 key 一起被换掉，是一个不容易发现的事故，修改已有来源请用
// PutProvider。
func (a *Admin) CreateProvider(w http.ResponseWriter, r *http.Request) {
	var in api.AdminProviderInput
	if !httpx.DecodeJSON(w, r, a.maxJSON, &in) {
		return
	}
	id := strings.TrimSpace(httpx.Deref(in.Id, ""))
	if !ValidProviderID(id) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "id: lowercase letters, digits, - and _, at most 32")
		return
	}
	if _, err := a.catalog.Provider(r.Context(), id); err == nil {
		httpx.WriteProblem(w, r, http.StatusConflict, httpx.CodeConflict, "provider already exists; edit it instead")
		return
	} else if !errors.Is(err, ErrNotFound) {
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	a.saveProvider(w, r, id, in, ProviderRecord{}, true)
}

// PutProvider 修改一个已有的来源，编号不存在时返回 404。新建来源请用
// CreateProvider。
func (a *Admin) PutProvider(w http.ResponseWriter, r *http.Request, id string, expected *time.Time) {
	if !ValidProviderID(id) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "id: lowercase letters, digits, - and _, at most 32")
		return
	}
	var in api.AdminProviderInput
	if !httpx.DecodeJSON(w, r, a.maxJSON, &in) {
		return
	}
	if in.Id != nil && strings.TrimSpace(*in.Id) != id {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "id must match the path")
		return
	}
	rec, err := a.catalog.Provider(r.Context(), id)
	if errors.Is(err, ErrNotFound) {
		if expected != nil {
			catalogConflict(w, r)
		} else {
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		}
		return
	}
	if err != nil {
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	if expected != nil && !expected.Equal(rec.UpdatedAt) {
		catalogConflict(w, r)
		return
	}
	a.saveProvider(w, r, id, in, rec, false)
}

func (a *Admin) saveProvider(w http.ResponseWriter, r *http.Request, id string, in api.AdminProviderInput, rec ProviderRecord, created bool) {
	base, detail := validBaseURL(in.BaseUrl)
	if detail != "" {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, detail)
		return
	}
	if a.proxy.cfg.RestrictProviders {
		u, _ := url.Parse(base)
		addr, ipErr := netip.ParseAddr(u.Hostname())
		if u.Scheme != "https" || (ipErr == nil && !publicProviderIP(addr)) {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "请填写可从公网访问的 HTTPS 地址，不能使用回环或内网地址")
			return
		}
	}
	if rec.APIKeySealed != "" && in.ApiKey == nil && rec.BaseURL != base {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "base_url changed: enter api_key again")
		return
	}
	rec.ID = id
	rec.BaseURL = base
	protocol := rec.Protocol
	if created {
		protocol = ProviderProtocolOpenAI
	}
	if in.Protocol != nil {
		protocol = ProviderProtocol(strings.TrimSpace(string(*in.Protocol)))
	}
	if !validProviderProtocol(protocol) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "protocol: openai or dashscope")
		return
	}
	if !created && protocol != rec.Protocol {
		models, err := a.catalog.Models(r.Context())
		if err != nil {
			httpx.WriteInternal(w, r, a.proxy.log, err)
			return
		}
		if names := ModelsUsingProvider(models, id); len(names) > 0 {
			httpx.WriteProblemExtra(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest,
				"protocol cannot be changed while routes use this provider",
				map[string]any{"models": names})
			return
		}
	}
	rec.Protocol = protocol
	rec.Limits = Limits{
		LimitGroup:    strings.TrimSpace(httpx.Deref(in.LimitGroup, rec.LimitGroup)),
		MaxConcurrent: httpx.Deref(in.MaxConcurrent, rec.MaxConcurrent),
		RPM:           httpx.Deref(in.Rpm, rec.RPM), TPM: httpx.Deref(in.Tpm, rec.TPM),
	}
	if !rec.Limits.valid() {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "来源的共享限额组、并发、RPM 或 TPM 无效")
		return
	}
	rec.Name = strings.TrimSpace(httpx.Deref(in.Name, ""))
	if rec.Name == "" {
		rec.Name = id
	}
	rec.Note = strings.TrimSpace(httpx.Deref(in.Note, ""))
	if utf8.RuneCountInString(rec.Name) > 64 || utf8.RuneCountInString(rec.Note) > 200 {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "name or note is too long")
		return
	}
	rec.Enabled = httpx.Deref(in.Enabled, true)
	if in.ApiKey != nil {
		key := strings.TrimSpace(*in.ApiKey)
		if utf8.RuneCountInString(key) > 512 {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "api_key: at most 512 characters")
			return
		}
		if (key == "" && *in.ApiKey != "") || strings.ContainsFunc(key, unicode.IsSpace) || strings.ContainsFunc(key, unicode.IsControl) {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "api_key must not contain whitespace or control characters")
			return
		}
		if key != "" && a.box == nil {
			httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, "ZHIXIN_SECRET_KEY is not set; keys cannot be stored")
			return
		}
		rec.APIKeySealed, rec.KeyHint = "", ""
		if key != "" {
			sealed, err := a.box.Seal(key, KeyAAD(id, base))
			if err != nil {
				httpx.WriteInternal(w, r, a.proxy.log, err)
				return
			}
			rec.APIKeySealed, rec.KeyHint = sealed, keyHint(key)
		}
	}
	var previous *time.Time
	if !created {
		at := rec.UpdatedAt
		previous = &at
	}
	rec.UpdatedAt = a.now().UTC()
	if err := a.catalog.PutProvider(r.Context(), rec, previous); err != nil {
		if errors.Is(err, ErrCatalogConflict) {
			catalogConflict(w, r)
			return
		}
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	action := "llm.provider.update"
	if created {
		action = "llm.provider.create"
	}
	snap, ok := a.publishCatalog(w, r, action,
		slog.String("provider_id", rec.ID),
		slog.String("protocol", string(rec.Protocol)),
		slog.Bool("enabled", rec.Enabled),
		slog.Bool("key_updated", in.ApiKey != nil))
	if !ok {
		return
	}
	saved, found := snap.byID[id]
	if !found {
		a.unconfirmedCatalog(w, r, errors.New("saved provider missing from the reloaded routes"))
		return
	}
	status := http.StatusOK
	if created {
		status = http.StatusCreated
	}
	httpx.WriteJSON(w, status, a.providerView(saved))
}

func (a *Admin) DeleteProvider(w http.ResponseWriter, r *http.Request, id string, expected *time.Time) {
	err := a.catalog.DeleteProvider(r.Context(), id, expected)
	switch {
	case errors.Is(err, ErrCatalogConflict):
		catalogConflict(w, r)
		return
	case errors.Is(err, ErrNotFound):
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		return
	case errors.Is(err, ErrProviderInUse):
		models, lerr := a.catalog.Models(r.Context())
		if lerr != nil {
			httpx.WriteInternal(w, r, a.proxy.log, lerr)
			return
		}
		httpx.WriteProblemExtra(w, r, http.StatusConflict, httpx.CodeConflict,
			"remove the routes that use this provider first", map[string]any{"models": ModelsUsingProvider(models, id)})
		return
	case err != nil:
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	if _, ok := a.publishCatalog(w, r, "llm.provider.delete",
		slog.String("provider_id", id)); !ok {
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
