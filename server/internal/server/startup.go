package server

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"strings"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/glitchtip"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

type startupDependencies struct {
	mailer          auth.Mailer
	codeSecret      []byte
	telemetrySecret []byte
	box             *config.Box
	router          *llmproxy.Router
	glitchTip       *glitchtip.Client
}

func prepareStartup(ctx context.Context, cfg config.Config, catalog llmproxy.Catalog, log *slog.Logger, random io.Reader, setup bool) (startupDependencies, error) {
	strict := !setup && (cfg.AdminToken != "" || cfg.DatabaseURL != "" || cfg.NowPay != nil)
	mailer, err := auth.NewMailer(auth.MailerConfig{
		Addr:            cfg.SMTPAddr,
		From:            cfg.SMTPFrom,
		Username:        cfg.SMTPUsername,
		Password:        cfg.SMTPPassword,
		TLS:             cfg.SMTPTLS,
		LogOnly:         cfg.MailLog,
		MaxConcurrent:   cfg.SMTPMaxConcurrent,
		MaxAttempts:     cfg.SMTPMaxAttempts,
		MaxRetryAfter:   cfg.SMTPMaxRetryAfter,
		RetryAfterError: auth.ParseRetryAfterHint,
	}, log)
	if err != nil {
		return startupDependencies{}, fmt.Errorf("invalid SMTP configuration: %w", err)
	}
	if strict && strings.TrimSpace(cfg.SMTPAddr) == "" {
		return startupDependencies{}, errors.New("ZHIXIN_SMTP_ADDR is required for serving with administration, PostgreSQL or NowPay")
	}
	codeSecret := []byte(cfg.CodeSecret)
	if len(codeSecret) == 0 {
		codeSecret = make([]byte, 32)
		if _, err := io.ReadFull(random, codeSecret); err != nil {
			return startupDependencies{}, fmt.Errorf("generate verification code secret: %w", err)
		}
		if !setup {
			log.Warn("ZHIXIN_CODE_SECRET is empty: verification codes stop working after a restart")
		}
	}
	telemetrySecret := []byte(cfg.TelemetrySecret)
	if len(telemetrySecret) == 0 {
		telemetrySecret = make([]byte, 32)
		if _, err := io.ReadFull(random, telemetrySecret); err != nil {
			return startupDependencies{}, fmt.Errorf("generate telemetry secret: %w", err)
		}
		if !setup {
			log.Warn("ZHIXIN_TELEMETRY_SECRET is empty: install hashes change on restart and active counts inflate")
		}
	}

	if !setup {
		warnIfTempDirInMemory(log)
		warnIfTempDirLow(log, cfg.UploadTempBudgetBytes)
	}
	key := cfg.SecretKey
	var box *config.Box
	if len(key) > 0 {
		// 主密钥轮换期间配置了上一把密钥时，读取旧密文仍能解开；新写入的密文
		// 始终用当前密钥，实际重加密交给 zhixin-api reencrypt-provider-keys。
		box, err = config.NewWithPrevious(key, cfg.SecretKeyPrevious)
		if err != nil {
			return startupDependencies{}, fmt.Errorf("ZHIXIN_SECRET_KEY is unusable: %w", err)
		}
	}

	router := llmproxy.NewRouter(catalog, box, log)
	router.SetProbeTimeout(cfg.LLM.StreamTotalTimeout)
	if err := router.Reload(ctx); err != nil {
		return startupDependencies{}, fmt.Errorf("load model catalog: %w", err)
	}
	if strict {
		if err := router.ValidateStartup(); err != nil {
			return startupDependencies{}, err
		}
	} else if !setup && router.ModelCount() == 0 {
		log.Warn("no model configured")
	}
	// 先完成外部服务的配置检查，再恢复传输会话。恢复会清理过期文件并打开续传文件。
	var glitchTip *glitchtip.Client
	if cfg.GlitchTipURL != "" {
		glitchTip, err = glitchtip.New(cfg.GlitchTipURL, cfg.GlitchTipToken, 5*time.Second)
		if err != nil {
			return startupDependencies{}, err
		}
	}
	return startupDependencies{
		mailer:          mailer,
		codeSecret:      codeSecret,
		telemetrySecret: telemetrySecret,
		box:             box,
		router:          router,
		glitchTip:       glitchTip,
	}, nil
}
