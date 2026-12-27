package admin

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"maps"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

const SettingServiceOverrides = "service_overrides_v1"
const parserURL = "PDF_PARSER_URL"
const parserKey = "PDF_PARSER_KEY"
const parserProvider = "PDF_PARSER_PROVIDER"
const paddleToken = "PADDLEOCR_ACCESS_TOKEN"

// 一次成功保存会替换整个快照。独立版本使凭据轮换后脱敏值相同的两份配置也能区分。
type serviceSnapshot struct {
	fields []api.ServiceField
	etag   string
}

func newServiceSnapshot(fields []api.ServiceField) serviceSnapshot {
	return serviceSnapshot{fields: fields, etag: strconv.Quote(rand.Text())}
}

type ServiceSettings struct {
	mu        sync.Mutex
	store     SettingStore
	getenv    func(string) string
	box       *config.Box
	log       *slog.Logger
	maxJSON   int64
	overrides map[string]string
	serviceSnapshot
	running  map[string]string
	ApplyPDF func(config.LLMConfig)
}

// LoadServiceSettings 在连接数据库后、创建业务服务前应用已保存的配置。
func LoadServiceSettings(ctx context.Context, cfg config.Config, store SettingStore, getenv func(string) string, log *slog.Logger) (config.Config, *ServiceSettings, error) {
	s := &ServiceSettings{store: store, getenv: getenv, log: log, maxJSON: cfg.MaxJSONBytes, overrides: map[string]string{}}
	if len(cfg.SecretKey) > 0 {
		box, err := config.NewWithPrevious(cfg.SecretKey, cfg.SecretKeyPrevious)
		if err != nil {
			return cfg, nil, err
		}
		s.box = box
	}
	raw, ok, err := store.GetSetting(ctx, SettingServiceOverrides)
	if err != nil {
		return cfg, nil, err
	}
	if ok && raw != "" {
		if s.box == nil {
			return cfg, nil, errors.New("service settings require ZHIXIN_SECRET_KEY")
		}
		plain, err := s.box.Open(raw, SettingServiceOverrides)
		if err != nil {
			return cfg, nil, err
		}
		if err = json.Unmarshal([]byte(plain), &s.overrides); err != nil || s.overrides == nil {
			return cfg, nil, errors.New("invalid service settings")
		}
	}
	next, fields, err := s.preview(s.overrides)
	if err != nil {
		return cfg, nil, err
	}
	next.ReleaseManifest, next.Releases = cfg.ReleaseManifest, cfg.Releases
	next.Addr, next.NowPay = cfg.Addr, cfg.NowPay
	s.serviceSnapshot = newServiceSnapshot(fields)
	return next, s, nil
}

func option(key string) (serviceOption, bool) {
	for _, o := range serviceOptions {
		if o.key == key && o.mode != "deployment" {
			return o, true
		}
	}
	return serviceOption{}, false
}

func (s *ServiceSettings) preview(values map[string]string) (config.Config, []api.ServiceField, error) {
	for k, v := range values {
		o, ok := option(k)
		if !ok || len(v) > 4096 || strings.ContainsAny(v, "\r\n\x00") {
			return config.Config{}, nil, errors.New("配置项或内容无效")
		}
		if o.kind == "number" && !strings.HasSuffix(k, "_RATE") && !strings.HasSuffix(k, "_BYTES") && !strings.HasSuffix(k, "_MICRO_YUAN") {
			n, err := strconv.ParseInt(v, 10, 64)
			if err != nil || n > 1000000000 || (strings.HasSuffix(k, "_DAYS") && n > 100000) || (strings.HasSuffix(k, "_CONCURRENT") && n > 10000) {
				return config.Config{}, nil, fmt.Errorf("%s 超出允许范围", o.label)
			}
		}
	}
	resolved := map[string]string{}
	lookup := func(k string) string {
		if v, ok := values[strings.TrimPrefix(k, "ZHIXIN_")]; ok {
			return v
		}
		return s.getenv(k)
	}
	cfg, err := config.Preview(lookup, resolved)
	if err != nil {
		return cfg, nil, err
	}
	resolved["ZHIXIN_"+parserProvider] = cfg.LLM.PDFParserProvider
	resolved["ZHIXIN_UPLOAD_SESSION_DIR"] = cfg.UploadSessionDir
	resolved["ZHIXIN_UPLOAD_TEMP_BUDGET_BYTES"] = strconv.FormatInt(cfg.UploadTempBudgetBytes, 10)
	// 启动时记录重启项的实际生效值，后续保存只更换配置快照。
	boot := s.running == nil
	if boot {
		s.running = make(map[string]string)
	}
	fields := make([]api.ServiceField, 0, len(serviceOptions))
	for _, o := range serviceOptions {
		key := "ZHIXIN_" + o.key
		v, ok := resolved[key]
		if !ok {
			v = strings.TrimSpace(lookup(key))
		}
		active := v
		if o.mode == "restart" {
			if boot {
				s.running[o.key] = v
			}
			active = s.running[o.key]
		}
		_, overridden := values[o.key]
		fields = append(fields, api.ServiceField{
			Key: o.key, Label: o.label, Group: o.group, Kind: o.kind, Mode: o.mode,
			Active: displayServiceValue(o, active), Value: displayServiceValue(o, v),
			Overridden: overridden, PendingRestart: active != v,
		})
	}
	return cfg, fields, nil
}

func displayServiceValue(o serviceOption, v string) string {
	if o.kind == "secret" || o.kind == "status" {
		if v != "" {
			return "已配置"
		}
		return "未配置"
	}
	if o.key == parserURL && v != "" && !safeParserURL(v) {
		return "（地址已隐藏）"
	}
	return v
}

func safeParserURL(v string) bool {
	u, err := url.Parse(v)
	return err == nil && u.Hostname() != "" && u.User == nil && u.RawQuery == "" && u.Fragment == "" && (u.Scheme == "https" || u.Scheme == "http")
}

func (s *ServiceSettings) changes(in api.ServiceChanges) (map[string]string, error) {
	if in.Values == nil || in.Reset == nil || len(in.Values)+len(in.Reset) == 0 {
		return nil, errors.New("请提交修改或恢复项")
	}
	next := maps.Clone(s.overrides)
	reset := map[string]bool{}
	for _, k := range in.Reset {
		_, both := in.Values[k]
		if _, ok := option(k); !ok || both {
			return nil, errors.New("恢复项无效或与修改项重复")
		}
		delete(next, k)
		reset[k] = true
	}
	if reset[parserURL] != reset[parserKey] {
		return nil, errors.New("地址与密钥须一起恢复")
	}
	for k, v := range in.Values {
		o, ok := option(k)
		v = strings.TrimSpace(v)
		if !ok || (v == "" && o.kind != "secret" && o.kind != "provider" && o.kind != "url") {
			return nil, errors.New("配置项无效，请检查输入")
		}
		next[k] = v
	}
	if addr, ok := next[parserURL]; ok && addr != "" && !safeParserURL(addr) {
		return nil, errors.New("适配器地址须为 HTTP 或 HTTPS 地址，不能含账号、查询参数或片段")
	}
	// 地址变更时不向新服务发送原有凭据。保存密钥时同时固定其目标地址。
	if addr, changed := in.Values[parserURL]; changed {
		if _, provided := in.Values[parserKey]; !provided {
			next[parserKey] = ""
			if strings.TrimSpace(addr) == s.current(parserURL) {
				next[parserKey] = s.current(parserKey)
			}
		}
	}
	if _, changed := in.Values[parserKey]; changed {
		if _, ok := next[parserURL]; !ok {
			next[parserURL] = s.current(parserURL)
		}
	}
	if provider, ok := in.Values[parserProvider]; ok {
		switch provider {
		case "":
			next[parserURL] = ""
			next[parserKey] = ""
			next[paddleToken] = ""
		case "paddleocr":
			next[parserURL] = ""
			next[parserKey] = ""
		case "http":
			next[paddleToken] = ""
		default:
			return nil, errors.New("未知解析服务")
		}
	}
	return next, nil
}

func (s *ServiceSettings) current(k string) string {
	if v, ok := s.overrides[k]; ok {
		return v
	}
	return strings.TrimSpace(s.getenv("ZHIXIN_" + k))
}

func (s *ServiceSettings) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	if s == nil || s.box == nil || s.ApplyPDF == nil {
		httpx.WriteProblem(w, r, 503, httpx.CodeUnavailable, "服务配置存储不可用")
		return
	}
	if r.Method == http.MethodGet {
		s.mu.Lock()
		// 每次保存都会替换整份字段清单，已经发布的快照不会再被修改。
		snapshot := s.serviceSnapshot
		s.mu.Unlock()
		snapshot.write(w)
		return
	}
	var in api.ServiceChanges
	if !httpx.DecodeJSON(w, r, s.maxJSON, &in) {
		return
	}
	snapshot, status, err := s.save(r.Context(), in, r.Header.Get("If-Match"))
	if err != nil {
		if status == http.StatusBadRequest {
			httpx.WriteProblem(w, r, status, httpx.CodeInvalidRequest, err.Error())
		} else if status == http.StatusPreconditionFailed {
			httpx.WriteProblem(w, r, status, httpx.CodeConflict, err.Error())
		} else {
			httpx.WriteInternal(w, r, s.log, err)
		}
		return
	}
	snapshot.write(w)
}

func (snapshot serviceSnapshot) write(w http.ResponseWriter) {
	w.Header().Set("ETag", snapshot.etag)
	httpx.WriteJSON(w, http.StatusOK, snapshot.fields)
}

func (s *ServiceSettings) save(ctx context.Context, in api.ServiceChanges, expected string) (serviceSnapshot, int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !matchesSettings(expected, s.etag) {
		return serviceSnapshot{}, http.StatusPreconditionFailed, errSettingsChanged
	}
	next, err := s.changes(in)
	if err != nil {
		return serviceSnapshot{}, http.StatusBadRequest, err
	}
	cfg, fields, err := s.preview(next)
	if err != nil {
		return serviceSnapshot{}, http.StatusBadRequest, err
	}
	data, err := json.Marshal(next)
	if err != nil {
		return serviceSnapshot{}, http.StatusInternalServerError, err
	}
	sealed, err := s.box.Seal(string(data), SettingServiceOverrides)
	if err == nil {
		err = s.store.SetSetting(ctx, SettingServiceOverrides, sealed)
	}
	if err != nil {
		return serviceSnapshot{}, http.StatusInternalServerError, err
	}
	var keys []string
	for _, f := range fields {
		if _, ok := in.Values[f.Key]; ok {
			keys = append(keys, f.Key)
		}
	}
	s.ApplyPDF(cfg.LLM)
	s.serviceSnapshot, s.overrides = newServiceSnapshot(fields), next
	s.log.Info("admin audit", "action", "settings.service", "request_id", httpx.RequestIDFrom(ctx), "keys", keys, "reset", in.Reset)
	return s.serviceSnapshot, http.StatusOK, nil
}
