package config

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// twoArgEnv 模拟 Load 里读配置的两参形式：键不存在时回落到默认值。
func twoArgEnv(m map[string]string) func(string, string) string {
	return func(k, fallback string) string {
		if value, ok := m[k]; ok {
			return value
		}
		return fallback
	}
}

func env(m map[string]string) func(string) string {
	return func(k string) string { return m[k] }
}

func TestLoadDefaults(t *testing.T) {
	cfg, err := Load(env(nil))
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if cfg.Addr != ":8080" || cfg.AccessTTL != time.Hour || cfg.RefreshTTL != 720*time.Hour {
		t.Fatalf("unexpected defaults: %+v", cfg)
	}
	if cfg.LLM.DailyFreePoints != 40 || cfg.LLM.DailyMicroYuan != 80000 || cfg.LLM.InstanceDailyMicroYuan != 6400000 || cfg.LLM.MaxAttempts != 3 {
		t.Fatalf("unexpected llm defaults: %+v", cfg.LLM)
	}
	if len(cfg.RegisterEmailDomains) != 1 || cfg.RegisterEmailDomains[0] != "bupt.cn" {
		t.Fatalf("内测期间注册默认只允许 bupt.cn，得到 %v", cfg.RegisterEmailDomains)
	}
	if !cfg.ReconcileEnabled {
		t.Fatal("ZHIXIN_RECONCILE_ENABLED 默认应开启")
	}
}

func TestLoadRegisterEmailDomains(t *testing.T) {
	cases := []struct {
		raw  string
		want []string
		bad  bool
	}{
		{raw: "BUPT.cn", want: []string{"bupt.cn"}},
		{raw: " @bupt.cn , example.com ", want: []string{"bupt.cn", "example.com"}},
		{raw: "*", want: nil},
		{raw: "", want: []string{"bupt.cn"}},
		{raw: "bupt.cn,", bad: true},
		{raw: "bupt", bad: true},
		{raw: "bupt.cn, *.example.com", bad: true},
		{raw: "bupt.cn, @", bad: true},
	}
	for _, tc := range cases {
		got, err := Load(env(map[string]string{"ZHIXIN_REGISTER_EMAIL_DOMAINS": tc.raw}))
		if tc.bad {
			if err == nil || !strings.Contains(err.Error(), "ZHIXIN_REGISTER_EMAIL_DOMAINS") {
				t.Fatalf("%q 应当被拒绝，得到 %v", tc.raw, err)
			}
			continue
		}
		if err != nil {
			t.Fatalf("%q: %v", tc.raw, err)
		}
		if len(got.RegisterEmailDomains) != len(tc.want) {
			t.Fatalf("%q: got %v, want %v", tc.raw, got.RegisterEmailDomains, tc.want)
		}
		for i := range tc.want {
			if got.RegisterEmailDomains[i] != tc.want[i] {
				t.Fatalf("%q: got %v, want %v", tc.raw, got.RegisterEmailDomains, tc.want)
			}
		}
	}
}

func TestLoadRejectsBadValues(t *testing.T) {
	_, err := Load(env(map[string]string{
		"ZHIXIN_ACCESS_TTL":            "soon",
		"ZHIXIN_LLM_DAILY_FREE_POINTS": "-1",
	}))
	if err == nil {
		t.Fatal("want error")
	}
	for _, key := range []string{"ZHIXIN_ACCESS_TTL", "ZHIXIN_LLM_DAILY_FREE_POINTS"} {
		if !strings.Contains(err.Error(), key) {
			t.Errorf("error %q does not name %s", err, key)
		}
	}
}

func TestLoadRequiresAccessShorterThanRefresh(t *testing.T) {
	_, err := Load(env(map[string]string{"ZHIXIN_ACCESS_TTL": "800h"}))
	if err == nil {
		t.Fatal("want error")
	}
	// 前面有别的配置写错时，TTL 校验也不能被跳过（S16）。
	_, err = Load(env(map[string]string{
		"ZHIXIN_ACCESS_TTL":            "800h",
		"ZHIXIN_LLM_DAILY_FREE_POINTS": "-1",
	}))
	if err == nil || !strings.Contains(err.Error(), "ZHIXIN_ACCESS_TTL") {
		t.Fatalf("无关错误不应跳过 TTL 校验：%v", err)
	}
}

// TestLoadRejectsNonBooleanSwitch 守住布尔项只认 0 与 1：写成 true、yes 这类值时
// 报错，而不是静默当成关闭。拼错验证门槛会直接关掉聊天与嵌入的 403（S16）。
func TestLoadRejectsNonBooleanSwitch(t *testing.T) {
	for _, key := range []string{
		"ZHIXIN_RECONCILE_ENABLED",
		"ZHIXIN_APPLY_SCHEMA",
		"ZHIXIN_S3_USE_SSL",
		"ZHIXIN_MAIL_LOG",
		"ZHIXIN_LLM_REQUIRE_VERIFIED_CONTACT",
	} {
		for _, value := range []string{"true", "yes", "2", "-1"} {
			if _, err := Load(env(map[string]string{key: value})); err == nil ||
				!strings.Contains(err.Error(), key) {
				t.Errorf("%s=%s 应当报错，得到 %v", key, value, err)
			}
		}
	}
	// 0 与 1 照常读入。
	cfg, err := Load(env(map[string]string{
		"ZHIXIN_RECONCILE_ENABLED":            "0",
		"ZHIXIN_APPLY_SCHEMA":                 "0",
		"ZHIXIN_LLM_REQUIRE_VERIFIED_CONTACT": "0",
	}))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.ReconcileEnabled || cfg.ApplySchema || cfg.LLM.RequireVerifiedContact {
		t.Fatalf("0 与 1 没有原样读入：reconcile=%v apply=%v verified=%v",
			cfg.ReconcileEnabled, cfg.ApplySchema, cfg.LLM.RequireVerifiedContact)
	}
}

func TestLoadS3(t *testing.T) {
	cfg, err := Load(env(map[string]string{
		"ZHIXIN_S3_ENDPOINT":   "minio:9000",
		"ZHIXIN_S3_ACCESS_KEY": "ak",
		"ZHIXIN_S3_SECRET_KEY": "sk",
		"ZHIXIN_S3_REFERER":    "https://zhixin.chensiyuan.work",
	}))
	if err != nil {
		t.Fatal(err)
	}
	if !cfg.S3.Configured() || cfg.S3.Bucket != "zhixin" || !cfg.S3.UseSSL {
		t.Fatalf("s3 = %+v", cfg.S3)
	}
	if cfg.S3.Referer != "https://zhixin.chensiyuan.work" {
		t.Fatalf("referer = %q", cfg.S3.Referer)
	}
	if cfg.MaxAttachmentBytes != 33554432 {
		t.Fatalf("attachment limit = %d", cfg.MaxAttachmentBytes)
	}
}

// TestLoadRejectsBadS3Referer 守住 Referer 只能是绝对地址且不含空白：写成域名
// 或带空格时启动报错，而不是发出一个对象存储会拒绝的请求头。
func TestLoadRejectsBadS3Referer(t *testing.T) {
	for _, value := range []string{
		"zhixin.chensiyuan.work",
		"https://zhixin.chensiyuan.work/ with space",
	} {
		_, err := Load(env(map[string]string{
			"ZHIXIN_S3_ENDPOINT":   "minio:9000",
			"ZHIXIN_S3_ACCESS_KEY": "ak",
			"ZHIXIN_S3_SECRET_KEY": "sk",
			"ZHIXIN_S3_REFERER":    value,
		}))
		if err == nil || !strings.Contains(err.Error(), "ZHIXIN_S3_REFERER") {
			t.Errorf("ZHIXIN_S3_REFERER=%q 应当报错，得到 %v", value, err)
		}
	}
}

func TestLoadS3RejectsPartialConfig(t *testing.T) {
	_, err := Load(env(map[string]string{
		"ZHIXIN_S3_ENDPOINT": "minio:9000",
	}))
	if err == nil || !strings.Contains(err.Error(), "ZHIXIN_S3_ACCESS_KEY") {
		t.Fatalf("want a missing credential error, got %v", err)
	}
	_, err = Load(env(map[string]string{
		"ZHIXIN_S3_ENDPOINT":   "https://minio:9000",
		"ZHIXIN_S3_ACCESS_KEY": "ak",
		"ZHIXIN_S3_SECRET_KEY": "sk",
	}))
	if err == nil || !strings.Contains(err.Error(), "ZHIXIN_S3_ENDPOINT") {
		t.Fatalf("want a scheme error, got %v", err)
	}
}

func TestLoadWithoutReleaseFile(t *testing.T) {
	cfg, err := Load(env(nil))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.ReleaseFile != "" || len(cfg.Releases) != 0 {
		t.Fatalf("默认没有发布清单：%+v", cfg)
	}
	if cfg.FeedbackRatePerSecond <= 0 || cfg.FeedbackBurst < 1 {
		t.Fatalf("反馈默认应开启限流：%+v", cfg)
	}
	if len(cfg.TrustedProxies) != 0 {
		t.Fatal("没有配置反代时不应相信 X-Forwarded-For")
	}
}

// TestLoadDefaultsForHardening 守住本轮新增配置的默认值：改动默认值等于改动
// 线上行为，需要同时改 README 与 ADR-0028。
func TestLoadDefaultsForHardening(t *testing.T) {
	cfg, err := Load(env(nil))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.BodyIdleTimeout != 60*time.Second {
		t.Fatalf("body idle timeout = %v", cfg.BodyIdleTimeout)
	}
	if cfg.MaxSessionsPerUser != 20 {
		t.Fatalf("max sessions = %d", cfg.MaxSessionsPerUser)
	}
	if cfg.Argon2MemoryBudgetMiB != 256 {
		t.Fatalf("argon2 budget = %d", cfg.Argon2MemoryBudgetMiB)
	}
	if cfg.LoginFailRatePerSecond <= 0 || cfg.LoginFailBurst != 10 {
		t.Fatalf("login fail budget = %v/%d", cfg.LoginFailRatePerSecond, cfg.LoginFailBurst)
	}
	if cfg.RateLimitKeys != 100000 {
		t.Fatalf("rate limit keys = %d", cfg.RateLimitKeys)
	}
	if cfg.MaxAccountAttachmentBytes != 2<<30 {
		t.Fatalf("account attachment bytes = %d", cfg.MaxAccountAttachmentBytes)
	}
	if cfg.SyncPullMaxBytes != 4<<20 {
		t.Fatalf("sync pull bytes = %d", cfg.SyncPullMaxBytes)
	}
	if cfg.AttachmentOrphanGrace != 24*time.Hour {
		t.Fatalf("未引用附件回收宽限期默认 24 小时，得到 %v", cfg.AttachmentOrphanGrace)
	}
	if cfg.LLM.PDFParserPageMicroYuan != 2000 {
		t.Fatalf("PDF 每页默认单价应为 2000 微元，得到 %d", cfg.LLM.PDFParserPageMicroYuan)
	}
	if !cfg.LLM.RequireVerifiedContact || cfg.LLM.ConcurrentPerUser != 4 {
		t.Fatalf("llm gates = %+v", cfg.LLM)
	}
	if cfg.LLM.InstanceDailyMicroYuan <= cfg.LLM.DailyMicroYuan {
		t.Fatalf("实例总预算应大于单账号预算：%+v", cfg.LLM)
	}
	if cfg.LLM.MaxResponseBytes != 32<<20 {
		t.Fatalf("llm response bytes = %d", cfg.LLM.MaxResponseBytes)
	}
	if cfg.LLM.MaxInstanceBytes != 512<<20 {
		t.Fatalf("llm instance bytes = %d", cfg.LLM.MaxInstanceBytes)
	}
	if cfg.LLM.StreamIdleTimeout <= 0 || cfg.LLM.StreamTotalTimeout <= cfg.LLM.StreamIdleTimeout {
		t.Fatalf("llm stream timeouts = %+v", cfg.LLM)
	}
	if cfg.FeedbackKeepDays != 365 {
		t.Fatalf("feedback keep days = %d", cfg.FeedbackKeepDays)
	}
	if cfg.FeedbackGlobalRatePerSecond <= 0 || cfg.TelemetryGlobalRatePerSecond <= 0 {
		t.Fatal("反馈与匿名上报的全局写入上限默认应开启")
	}
	if cfg.RegisterGlobalRatePerSecond <= 0 || cfg.RegisterGlobalBurst != 10 {
		t.Fatalf("注册的全局上限默认应开启：%v/%d", cfg.RegisterGlobalRatePerSecond, cfg.RegisterGlobalBurst)
	}
	if cfg.UnverifiedKeepDays != 7 {
		t.Fatalf("未验证账号默认保留 7 天，得到 %d", cfg.UnverifiedKeepDays)
	}
	if cfg.BackupReconcileInterval != 24*time.Hour {
		t.Fatalf("对象存储对账默认每天一次，得到 %v", cfg.BackupReconcileInterval)
	}
}

// TestLoadClosableValues 守住“0 表示关闭”的配置项：周期对账设 0 只在启动时跑
// 一次，反馈清理设 0 不清理，后台占比 0 与 100 都不单独限制后台，前台保留名额
// 可以设 0。负数仍然拒绝：只有 0 表示关闭，负值多半是写错。
func TestLoadClosableValues(t *testing.T) {
	cfg, err := Load(env(map[string]string{
		"ZHIXIN_BACKUP_RECONCILE_INTERVAL":       "0",
		"ZHIXIN_FEEDBACK_KEEP_DAYS":              "0",
		"ZHIXIN_LLM_FOREGROUND_RESERVED":         "0",
		"ZHIXIN_LLM_BACKGROUND_INSTANCE_PERCENT": "0",
	}))
	if err != nil {
		t.Fatalf("0 是合法值：%v", err)
	}
	if cfg.BackupReconcileInterval != 0 || cfg.FeedbackKeepDays != 0 ||
		cfg.LLM.ForegroundReserved != 0 || cfg.LLM.BackgroundInstancePercent != 0 {
		t.Fatalf("0 没有原样读入：%+v", cfg)
	}

	for _, tc := range []struct{ key, val string }{
		{"ZHIXIN_BACKUP_RECONCILE_INTERVAL", "-1h"},
		{"ZHIXIN_FEEDBACK_KEEP_DAYS", "-1"},
		{"ZHIXIN_LLM_FOREGROUND_RESERVED", "-1"},
		{"ZHIXIN_LLM_BACKGROUND_INSTANCE_PERCENT", "-1"},
		{"ZHIXIN_LLM_BACKGROUND_INSTANCE_PERCENT", "101"},
	} {
		if _, err := Load(env(map[string]string{tc.key: tc.val})); err == nil ||
			!strings.Contains(err.Error(), tc.key) {
			t.Fatalf("%s=%s 应当被拒绝，得到 %v", tc.key, tc.val, err)
		}
	}

	// 100 表示不单独限制后台，仍然合法。
	cfg, err = Load(env(map[string]string{"ZHIXIN_LLM_BACKGROUND_INSTANCE_PERCENT": "100"}))
	if err != nil || cfg.LLM.BackgroundInstancePercent != 100 {
		t.Fatalf("100 应当合法：%+v, %v", cfg.LLM, err)
	}
}

func TestLoadAttachmentGraceAndPDFOptions(t *testing.T) {
	cfg, err := Load(env(map[string]string{
		"ZHIXIN_ATTACHMENT_ORPHAN_GRACE":    "48h",
		"ZHIXIN_PDF_PARSER_URL":             "http://pdf-worker.local/parse",
		"ZHIXIN_PDF_PARSER_KEY":             "secret-pdf-key",
		"ZHIXIN_PDF_PARSER_PAGE_MICRO_YUAN": "4000",
	}))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.AttachmentOrphanGrace != 48*time.Hour || cfg.LLM.PDFParserURL != "http://pdf-worker.local/parse" ||
		cfg.LLM.PDFParserKey != "secret-pdf-key" || cfg.LLM.PDFParserPageMicroYuan != 4000 {
		t.Fatalf("grace/pdf options: grace=%v llm=%+v", cfg.AttachmentOrphanGrace, cfg.LLM)
	}
	if _, err := Load(env(map[string]string{"ZHIXIN_PDF_PARSER_URL": "ftp://bad"})); err == nil ||
		!strings.Contains(err.Error(), "ZHIXIN_PDF_PARSER_URL") {
		t.Fatalf("invalid PDF URL should fail, got %v", err)
	}
}

func TestLoadTrustedProxies(t *testing.T) {
	cfg, err := Load(env(map[string]string{
		"ZHIXIN_TRUSTED_PROXIES": "203.0.113.10, 10.0.0.0/8, 2001:db8::1/64",
	}))
	if err != nil {
		t.Fatal(err)
	}
	if len(cfg.TrustedProxies) != 3 {
		t.Fatalf("proxies = %+v", cfg.TrustedProxies)
	}
	if got := cfg.TrustedProxies[0].String(); got != "203.0.113.10/32" {
		t.Fatalf("first = %q", got)
	}
	if got := cfg.TrustedProxies[2].String(); got != "2001:db8::/64" {
		t.Fatalf("third = %q", got)
	}

	for _, raw := range []string{"nope", "0.0.0.0/0", "::/0"} {
		if _, err := Load(env(map[string]string{"ZHIXIN_TRUSTED_PROXIES": raw})); err == nil {
			t.Fatalf("%q 应当被拒绝", raw)
		}
	}
}

// TestLoadProductionSelfCheck 守住生产配置自检：配置了数据库之后，验证码不能
// 写日志、两个密钥必须固定。
func TestLoadProductionSelfCheck(t *testing.T) {
	base := map[string]string{
		"ZHIXIN_DATABASE_URL":     "postgres://example/zhixin",
		"ZHIXIN_CODE_SECRET":      "code-secret",
		"ZHIXIN_TELEMETRY_SECRET": "telemetry-secret",
		"ZHIXIN_SMTP_ADDR":        "smtp.example.test:587",
		"ZHIXIN_SMTP_FROM":        "noreply@example.test",
		"ZHIXIN_SMTP_USERNAME":    "noreply",
		"ZHIXIN_SMTP_PASSWORD":    "pw",
		"ZHIXIN_SMTP_TLS":         "starttls",
	}
	if _, err := Load(env(base)); err != nil {
		t.Fatalf("合法生产配置不应报错：%v", err)
	}

	cases := []struct {
		name string
		key  string
		val  string
		want string
	}{
		{"验证码写日志", "ZHIXIN_MAIL_LOG", "1", "ZHIXIN_MAIL_LOG"},
		{"缺验证码密钥", "ZHIXIN_CODE_SECRET", "", "ZHIXIN_CODE_SECRET"},
		{"缺匿名统计密钥", "ZHIXIN_TELEMETRY_SECRET", "", "ZHIXIN_TELEMETRY_SECRET"},
		{"非回环 SMTP 不加密", "ZHIXIN_SMTP_TLS", "none", "ZHIXIN_SMTP_TLS"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			m := map[string]string{}
			for k, v := range base {
				m[k] = v
			}
			if tc.val == "" {
				delete(m, tc.key)
			} else {
				m[tc.key] = tc.val
			}
			_, err := Load(env(m))
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("want %s error, got %v", tc.want, err)
			}
		})
	}

	// 回环地址的 SMTP 在 none 模式下允许，供本机联调。
	loopback := map[string]string{
		"ZHIXIN_SMTP_ADDR":     "127.0.0.1:2525",
		"ZHIXIN_SMTP_FROM":     "noreply@example.test",
		"ZHIXIN_SMTP_USERNAME": "noreply",
		"ZHIXIN_SMTP_PASSWORD": "pw",
		"ZHIXIN_SMTP_TLS":      "none",
	}
	if _, err := Load(env(loopback)); err != nil {
		t.Fatalf("回环 SMTP 的明文联调应允许：%v", err)
	}
}

func TestLoadReadsReleaseManifest(t *testing.T) {
	path := filepath.Join(t.TempDir(), "releases.json")
	body := `{"releases":[{"platform":"android","version":"0.2.0","build":2,"url":"https://example.test/a.apk","sha256":"0000000000000000000000000000000000000000000000000000000000000000","signature":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA==","ml_dsa_signature":"` + strings.Repeat("A", 4412) + `"}]}`
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatalf("write: %v", err)
	}
	cfg, err := Load(env(map[string]string{"ZHIXIN_RELEASE_FILE": path}))
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if len(cfg.Releases) != 1 || cfg.Releases[0].Version != "0.2.0" {
		t.Fatalf("清单没有读入：%+v", cfg.Releases)
	}
}

func TestLoadRejectsBadReleaseManifest(t *testing.T) {
	path := filepath.Join(t.TempDir(), "releases.json")
	if err := os.WriteFile(path, []byte(`{"releases":[{"platform":"android"}]}`), 0o600); err != nil {
		t.Fatalf("write: %v", err)
	}
	_, err := Load(env(map[string]string{"ZHIXIN_RELEASE_FILE": path}))
	if err == nil || !strings.Contains(err.Error(), "version") {
		t.Fatalf("清单不合法时启动应报错，得到 %v", err)
	}
}

func TestLoadModelRoutingDefaults(t *testing.T) {
	cfg, err := Load(env(nil))
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if cfg.LLM.MicroYuanPerPoint != 2000 || cfg.LLM.EmbeddingMaxInputs != 256 || cfg.LLM.MaxAttempts != 3 || cfg.LLM.HeaderTimeout != time.Minute {
		t.Fatalf("unexpected routing defaults: %+v", cfg.LLM)
	}
	if cfg.AdminToken != "" || cfg.SecretKey != nil {
		t.Fatalf("后台默认关闭：%+v", cfg)
	}
}

func TestLoadAdminAndSecretKey(t *testing.T) {
	key := "MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY=" // 32 字节
	long := strings.Repeat("a", 32)
	cases := []struct {
		name string
		env  map[string]string
		want string // 空表示应当通过
	}{
		{"short token", map[string]string{"ZHIXIN_ADMIN_TOKEN": "short"}, "ZHIXIN_ADMIN_TOKEN"},
		{"bad key", map[string]string{"ZHIXIN_SECRET_KEY": "c2hvcnQ="}, "ZHIXIN_SECRET_KEY"},
		{"db without key", map[string]string{"ZHIXIN_ADMIN_TOKEN": long, "ZHIXIN_DATABASE_URL": "postgres://x"}, "ZHIXIN_SECRET_KEY is required"},
		{"db with key", map[string]string{"ZHIXIN_ADMIN_TOKEN": long, "ZHIXIN_DATABASE_URL": "postgres://x", "ZHIXIN_SECRET_KEY": key}, ""},
		{"memory without key", map[string]string{"ZHIXIN_ADMIN_TOKEN": long}, ""},
	}
	for _, c := range cases {
		if c.env["ZHIXIN_DATABASE_URL"] != "" {
			c.env["ZHIXIN_CODE_SECRET"] = "code-secret"
			c.env["ZHIXIN_TELEMETRY_SECRET"] = "telemetry-secret"
		}
		cfg, err := Load(env(c.env))
		switch {
		case c.want == "" && err != nil:
			t.Fatalf("%s: %v", c.name, err)
		case c.want != "" && (err == nil || !strings.Contains(err.Error(), c.want)):
			t.Fatalf("%s: want error containing %q, got %v", c.name, c.want, err)
		case c.name == "db with key" && len(cfg.SecretKey) != 32:
			t.Fatalf("%s: key not parsed", c.name)
		}
	}
}

// 旧密码摘要的升级截止时间来自环境变量，只接受 RFC3339；空值表示不设截止，
// 写错时拒绝启动。
func TestLoadLegacyPasswordDeadline(t *testing.T) {
	cfg, err := Load(env(map[string]string{"ZHIXIN_LEGACY_PASSWORD_DEADLINE": "2027-01-01T00:00:00Z"}))
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if want := time.Date(2027, 1, 1, 0, 0, 0, 0, time.UTC); !cfg.LegacyPasswordDeadline.Equal(want) {
		t.Fatalf("截止时间应为 %v，得到 %v", want, cfg.LegacyPasswordDeadline)
	}
	cfg, err = Load(env(nil))
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if !cfg.LegacyPasswordDeadline.IsZero() {
		t.Fatalf("未配置时不应设截止：%v", cfg.LegacyPasswordDeadline)
	}
	for _, raw := range []string{"2027-01-01", "2027-13-01T00:00:00Z", "tomorrow"} {
		if _, err := Load(env(map[string]string{"ZHIXIN_LEGACY_PASSWORD_DEADLINE": raw})); err == nil ||
			!strings.Contains(err.Error(), "ZHIXIN_LEGACY_PASSWORD_DEADLINE") {
			t.Fatalf("%q: want ZHIXIN_LEGACY_PASSWORD_DEADLINE error, got %v", raw, err)
		}
	}
}

// 即刻收的商品 ID 从「即刻收」小程序复制，形态固定；回调地址写错时启动就该拒绝，
// 而不是等到第一次购买才报错。
func TestParseNowPay(t *testing.T) {
	for _, c := range []struct {
		name string
		env  map[string]string
		want string // 期望的错误片段，空表示应当通过
	}{
		{"https callback", map[string]string{"ZHIXIN_NOWPAY_CALLBACK_URL": "https://app.example.com/nowpay/return"}, ""},
		{"http callback", map[string]string{"ZHIXIN_NOWPAY_CALLBACK_URL": "http://app.example.com/r"}, "CALLBACK_URL"},
		{"callback with fragment", map[string]string{"ZHIXIN_NOWPAY_CALLBACK_URL": "https://app.example.com/r#x"}, "CALLBACK_URL"},
	} {
		t.Run(c.name, func(t *testing.T) {
			_, err := parseNowPay(twoArgEnv(c.env), "np_d_f83a7c91")
			switch {
			case c.want == "" && err != nil:
				t.Fatalf("want no error, got %v", err)
			case c.want != "" && (err == nil || !strings.Contains(err.Error(), c.want)):
				t.Fatalf("want error containing %q, got %v", c.want, err)
			}
		})
	}
	if _, err := parseNowPay(twoArgEnv(nil), "not a product id"); err == nil {
		t.Fatal("商品 ID 带空格时应当拒绝")
	}
}

// 积分折算比例同时用于核销与前台展示，默认 2000 微元，写错时启动直接失败。
func TestLoadMicroYuanPerPoint(t *testing.T) {
	cfg, err := Load(env(nil))
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if cfg.LLM.MicroYuanPerPoint != 2000 {
		t.Fatalf("默认比例应为 2000，得到 %d", cfg.LLM.MicroYuanPerPoint)
	}
	cfg, err = Load(env(map[string]string{"ZHIXIN_MICRO_YUAN_PER_POINT": "500"}))
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if cfg.LLM.MicroYuanPerPoint != 500 {
		t.Fatalf("自定义比例应为 500，得到 %d", cfg.LLM.MicroYuanPerPoint)
	}
	for _, raw := range []string{"0", "一千", "1000000001"} {
		if _, err := Load(env(map[string]string{"ZHIXIN_MICRO_YUAN_PER_POINT": raw})); err == nil ||
			!strings.Contains(err.Error(), "MICRO_YUAN_PER_POINT") {
			t.Fatalf("比例 %q 应当被拒绝，得到 %v", raw, err)
		}
	}
}

func TestLoadUploadBudgetAndRequestLimits(t *testing.T) {
	cfg, err := Load(env(nil))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.UploadTempBudgetBytes != 1<<30 || cfg.SyncMaxConcurrent != 4 || cfg.BodyTotalTimeout != 30*time.Minute {
		t.Fatalf("default upload budget, sync concurrency, body timeout = %d, %d, %v", cfg.UploadTempBudgetBytes, cfg.SyncMaxConcurrent, cfg.BodyTotalTimeout)
	}

	cfg, err = Load(env(map[string]string{
		"ZHIXIN_MAX_ATTACHMENT_BYTES": "2147483648",
	}))
	if err != nil || cfg.UploadTempBudgetBytes != 8<<30 {
		t.Fatalf("budget derived from the larger attachment limit = %d, err = %v", cfg.UploadTempBudgetBytes, err)
	}

	cfg, err = Load(env(map[string]string{
		"ZHIXIN_MAX_BACKUP_BYTES":         "2147483648",
		"ZHIXIN_UPLOAD_TEMP_BUDGET_BYTES": "2147483648",
		"ZHIXIN_SYNC_MAX_CONCURRENT":      "2",
		"ZHIXIN_BODY_TOTAL_TIMEOUT":       "45m",
	}))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.UploadTempBudgetBytes != 2<<30 || cfg.SyncMaxConcurrent != 2 || cfg.BodyTotalTimeout != 45*time.Minute {
		t.Fatalf("configured upload budget, sync concurrency, body timeout = %d, %d, %v", cfg.UploadTempBudgetBytes, cfg.SyncMaxConcurrent, cfg.BodyTotalTimeout)
	}
}

func TestLoadRejectsInvalidUploadAndBodyLimits(t *testing.T) {
	for _, tc := range []struct {
		values map[string]string
		key    string
	}{
		{map[string]string{"ZHIXIN_UPLOAD_TEMP_BUDGET_BYTES": "1"}, "ZHIXIN_UPLOAD_TEMP_BUDGET_BYTES"},
		{map[string]string{"ZHIXIN_MAX_BACKUP_BYTES": "9223372036854775807"}, "ZHIXIN_UPLOAD_TEMP_BUDGET_BYTES"},
		{map[string]string{"ZHIXIN_SYNC_MAX_CONCURRENT": "0"}, "ZHIXIN_SYNC_MAX_CONCURRENT"},
		{map[string]string{"ZHIXIN_BODY_TOTAL_TIMEOUT": "0s"}, "ZHIXIN_BODY_TOTAL_TIMEOUT"},
	} {
		t.Run(tc.key, func(t *testing.T) {
			_, err := Load(env(tc.values))
			if err == nil || !strings.Contains(err.Error(), tc.key) {
				t.Fatalf("want error for %s, got %v", tc.key, err)
			}
		})
	}
}

func TestRemoteStorageAndMailRequireTLS(t *testing.T) {
	for key, values := range map[string]map[string]string{
		"ZHIXIN_S3_USE_SSL": {"ZHIXIN_S3_ENDPOINT": "minio:9000", "ZHIXIN_S3_USE_SSL": "0", "ZHIXIN_S3_ACCESS_KEY": "ak", "ZHIXIN_S3_SECRET_KEY": "sk"},
		"ZHIXIN_SMTP_TLS":   {"ZHIXIN_SMTP_ADDR": "mail.example.test:25", "ZHIXIN_SMTP_TLS": "none", "ZHIXIN_SMTP_FROM": "sender@example.test"},
	} {
		if _, err := Load(env(values)); err == nil || !strings.Contains(err.Error(), key) {
			t.Fatalf("%s: %v", key, err)
		}
	}
}

func TestUnsignedReleaseDoesNotBlockStartupOrReachClients(t *testing.T) {
	path := filepath.Join(t.TempDir(), "releases.json")
	body := `{"releases":[{"platform":"android","version":"0.5.0","build":2,"url":"https://example.test/app.apk","sha256":"` + strings.Repeat("0", 64) + `","signature":"` + strings.Repeat("A", 86) + `=="}]}`
	if err := os.WriteFile(path, []byte(body), 0600); err != nil {
		t.Fatal(err)
	}
	cfg, err := Load(env(map[string]string{"ZHIXIN_RELEASE_FILE": path}))
	if err != nil || len(cfg.Releases) != 0 {
		t.Fatalf("unexpected unsigned release: %v", err)
	}
}

// 主密钥轮换的上一把密钥按 32 字节 base64 解析，空值表示没有配置，格式不对时
// 拒绝启动。
func TestLoadPreviousSecretKey(t *testing.T) {
	key := "MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY="   // 32 字节
	other := "YWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXowMTIzNDU=" // 另 32 字节
	cfg, err := Load(env(map[string]string{
		"ZHIXIN_SECRET_KEY":          key,
		"ZHIXIN_SECRET_KEY_PREVIOUS": other,
	}))
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if len(cfg.SecretKey) != 32 || len(cfg.SecretKeyPrevious) != 32 || string(cfg.SecretKey) == string(cfg.SecretKeyPrevious) {
		t.Fatalf("两把密钥应分别解析：%d %d", len(cfg.SecretKey), len(cfg.SecretKeyPrevious))
	}
	cfg, err = Load(env(map[string]string{"ZHIXIN_SECRET_KEY": key}))
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if cfg.SecretKeyPrevious != nil {
		t.Fatalf("未配置上一把密钥时应为空：%v", cfg.SecretKeyPrevious)
	}
	if _, err := Load(env(map[string]string{"ZHIXIN_SECRET_KEY_PREVIOUS": "c2hvcnQ="})); err == nil ||
		!strings.Contains(err.Error(), "ZHIXIN_SECRET_KEY_PREVIOUS") {
		t.Fatalf("坏密钥应报 ZHIXIN_SECRET_KEY_PREVIOUS，得到 %v", err)
	}
}
