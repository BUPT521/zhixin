package auth

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"strings"
	"sync"
	"testing"
	"time"
)

// startFakeSMTP 启动本地回环 SMTP 测试服务，在用例结束时关闭监听并等待处理协程退出。
func startFakeSMTP(t *testing.T, handle func(conn net.Conn)) string {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	t.Cleanup(func() {
		_ = ln.Close()
		wg.Wait()
	})
	wg.Add(1)
	go func() {
		defer wg.Done()
		for {
			conn, err := ln.Accept()
			if err != nil {
				return
			}
			_ = conn.SetDeadline(time.Now().Add(3 * time.Second))
			handle(conn)
			_ = conn.Close()
		}
	}()
	return ln.Addr().String()
}

func readLine(r *bufio.Reader) string {
	line, _ := r.ReadString('\n')
	return strings.TrimSpace(line)
}

func TestNewMailerConfigBranches(t *testing.T) {
	log := slog.New(slog.NewTextHandler(&bytes.Buffer{}, nil))

	m, err := NewMailer(MailerConfig{Addr: "  ", LogOnly: false}, log)
	if err != nil || m != nil {
		t.Fatalf("empty addr LogOnly=false: (%v, %v), want (nil, nil)", m, err)
	}
	m, err = NewMailer(MailerConfig{Addr: "", LogOnly: true}, log)
	if err != nil {
		t.Fatalf("empty addr LogOnly=true err: %v", err)
	}
	if _, ok := m.(*logMailer); !ok {
		t.Fatalf("expected *logMailer, got %T", m)
	}

	for _, tc := range []struct {
		name string
		cfg  MailerConfig
	}{
		{"missing_port", MailerConfig{Addr: "smtp.example.test", From: "a@b.cn"}},
		{"zero_port", MailerConfig{Addr: "smtp.example.test:0", From: "a@b.cn"}},
		{"empty_host", MailerConfig{Addr: ":587", From: "a@b.cn"}},
		{"host_with_space", MailerConfig{Addr: "smtp host:587", From: "a@b.cn"}},
		{"bad_from", MailerConfig{Addr: "smtp.example.test:587", From: "not-an-address"}},
		{"unknown_tls", MailerConfig{Addr: "smtp.example.test:587", From: "a@b.cn", TLS: "bogus"}},
		{"username_without_password", MailerConfig{Addr: "smtp.example.test:587", From: "a@b.cn", Username: "u"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := NewMailer(tc.cfg, log); err == nil {
				t.Fatalf("%s: expected error", tc.name)
			}
		})
	}

	for _, tlsMode := range []string{"", "starttls", "implicit", "none"} {
		t.Run("tls_"+tlsMode, func(t *testing.T) {
			got, err := NewMailer(MailerConfig{
				Addr: "smtp.example.test:587",
				From: "Sender <noreply@example.test>",
				TLS:  tlsMode,
			}, log)
			if err != nil {
				t.Fatalf("NewMailer tls=%q err: %v", tlsMode, err)
			}
			sm, ok := got.(*smtpMailer)
			if !ok {
				t.Fatalf("expected *smtpMailer, got %T", got)
			}
			if sm.cfg.From != "noreply@example.test" {
				t.Fatalf("From = %q, want noreply@example.test", sm.cfg.From)
			}
		})
	}
}

func TestLogMailerSendWritesWarnLog(t *testing.T) {
	var buf bytes.Buffer
	log := slog.New(slog.NewTextHandler(&buf, nil))
	m := &logMailer{log: log}
	msg := MailMessage{Subject: "验证码", Text: "code 654321", HTML: "<p>654321</p>"}
	if err := m.Send(t.Context(), "u@example.test", msg); err != nil {
		t.Fatalf("logMailer.Send err: %v", err)
	}
	out := buf.String()
	for _, want := range []string{"level=WARN", "u@example.test", "验证码", "654321"} {
		if !strings.Contains(out, want) {
			t.Fatalf("log missing %q: %s", want, out)
		}
	}
}

func TestParseRetryAfterHintEdgeBranches(t *testing.T) {
	for _, tc := range []struct {
		name string
		err  error
		want time.Duration
	}{
		{"no_digits", errors.New("retry-after: soon"), 0},
		{"zero", errors.New("retry-after: 0"), 0},
		{"clamped_to_max", errors.New("retry-after: 9999999"), maxParseRetryAfter},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := ParseRetryAfterHint(tc.err); got != tc.want {
				t.Fatalf("ParseRetryAfterHint(%v) = %v, want %v", tc.err, got, tc.want)
			}
		})
	}
}

func TestSMTPMailerDeliverPlainAndAuth(t *testing.T) {
	var mu sync.Mutex
	var gotAuth, gotData string
	addr := startFakeSMTP(t, func(conn net.Conn) {
		r := bufio.NewReader(conn)
		_, _ = fmt.Fprint(conn, "220 fake ESMTP\r\n")
		for {
			line := readLine(r)
			if line == "" {
				return
			}
			upper := strings.ToUpper(line)
			switch {
			case strings.HasPrefix(upper, "EHLO"):
				_, _ = fmt.Fprint(conn, "250-fake\r\n250 AUTH PLAIN\r\n")
			case strings.HasPrefix(upper, "AUTH PLAIN"):
				mu.Lock()
				gotAuth = line
				mu.Unlock()
				_, _ = fmt.Fprint(conn, "235 ok\r\n")
			case strings.HasPrefix(upper, "MAIL FROM:"):
				_, _ = fmt.Fprint(conn, "250 ok\r\n")
			case strings.HasPrefix(upper, "RCPT TO:"):
				_, _ = fmt.Fprint(conn, "250 ok\r\n")
			case upper == "DATA":
				_, _ = fmt.Fprint(conn, "354 end with dot\r\n")
				var body strings.Builder
				for {
					dataLine, err := r.ReadString('\n')
					if err != nil {
						return
					}
					if strings.TrimRight(dataLine, "\r\n") == "." {
						break
					}
					body.WriteString(dataLine)
				}
				mu.Lock()
				gotData = body.String()
				mu.Unlock()
				_, _ = fmt.Fprint(conn, "250 queued\r\n")
			case upper == "QUIT":
				_, _ = fmt.Fprint(conn, "221 bye\r\n")
				return
			}
		}
	})

	m := NewSMTPMailer(MailerConfig{
		Addr:        addr,
		From:        "noreply@example.test",
		Username:    "user",
		Password:    "pass",
		TLS:         "none",
		MaxAttempts: 1,
	})
	// 先模拟一次临时失败，成功发送后应当清零熔断计数。
	m.record(errors.New("placeholder"))
	m.failures = 2
	msg := MailMessage{Subject: "知新", Text: "code 123456", HTML: "<p>123456</p>"}
	if err := m.Send(t.Context(), "student@example.test", msg); err != nil {
		t.Fatalf("plain+auth Send err: %v", err)
	}
	if m.failures != 0 {
		t.Fatalf("failures = %d after success, want 0", m.failures)
	}
	mu.Lock()
	defer mu.Unlock()
	if !strings.HasPrefix(gotAuth, "AUTH PLAIN ") {
		t.Fatalf("expected AUTH PLAIN, got %q", gotAuth)
	}
	if !strings.Contains(gotData, "123456") {
		t.Fatalf("SMTP DATA missing message body: %q", gotData)
	}
}

func TestSMTPMailerDeliverErrorPaths(t *testing.T) {
	// 无效地址直接进入 deliver 的 SplitHostPort 错误分支。
	badAddrMailer := NewSMTPMailer(MailerConfig{Addr: "no-port", From: "a@b.cn", TLS: "none", MaxAttempts: 1})
	if err := badAddrMailer.deliver(t.Context(), "c@d.cn", []byte("body")); err == nil || !strings.Contains(err.Error(), "host:port") {
		t.Fatalf("bad addr deliver err = %v", err)
	}

	cases := []struct {
		name     string
		tlsMode  string
		username string
		password string
		wantSub  string
		handle   func(net.Conn)
	}{
		{
			name:    "implicit_tls_handshake_fail",
			tlsMode: "implicit",
			wantSub: "连接 SMTP 失败",
			handle: func(conn net.Conn) {
				_, _ = fmt.Fprint(conn, "220 not-tls\r\n")
			},
		},
		{
			name:    "greeting_421",
			tlsMode: "none",
			wantSub: "握手失败",
			handle: func(conn net.Conn) {
				_, _ = fmt.Fprint(conn, "421 service unavailable\r\n")
			},
		},
		{
			name:    "starttls_unsupported",
			tlsMode: "starttls",
			wantSub: "不支持 STARTTLS",
			handle: func(conn net.Conn) {
				r := bufio.NewReader(conn)
				_, _ = fmt.Fprint(conn, "220 fake\r\n")
				_ = readLine(r) // EHLO
				_, _ = fmt.Fprint(conn, "250 fake\r\n")
			},
		},
		{
			name:    "starttls_negotiation_fail",
			tlsMode: "starttls",
			wantSub: "STARTTLS 失败",
			handle: func(conn net.Conn) {
				r := bufio.NewReader(conn)
				_, _ = fmt.Fprint(conn, "220 fake\r\n")
				_ = readLine(r) // EHLO
				_, _ = fmt.Fprint(conn, "250-fake\r\n250 STARTTLS\r\n")
				_ = readLine(r) // STARTTLS
				_, _ = fmt.Fprint(conn, "220 go ahead\r\nnot-a-tls-record")
			},
		},
		{
			name:     "auth_535_rejected",
			tlsMode:  "none",
			username: "u",
			password: "p",
			wantSub:  "鉴权失败",
			handle: func(conn net.Conn) {
				r := bufio.NewReader(conn)
				_, _ = fmt.Fprint(conn, "220 fake\r\n")
				_ = readLine(r) // EHLO
				_, _ = fmt.Fprint(conn, "250-fake\r\n250 AUTH PLAIN\r\n")
				_ = readLine(r) // AUTH
				_, _ = fmt.Fprint(conn, "535 bad credentials\r\n")
			},
		},
		{
			name:    "mail_from_550",
			tlsMode: "none",
			wantSub: "发件人被拒绝",
			handle: func(conn net.Conn) {
				r := bufio.NewReader(conn)
				_, _ = fmt.Fprint(conn, "220 fake\r\n")
				_ = readLine(r) // EHLO
				_, _ = fmt.Fprint(conn, "250 fake\r\n")
				_ = readLine(r) // MAIL FROM
				_, _ = fmt.Fprint(conn, "550 sender rejected\r\n")
			},
		},
		{
			name:    "rcpt_to_550",
			tlsMode: "none",
			wantSub: "收件人被拒绝",
			handle: func(conn net.Conn) {
				r := bufio.NewReader(conn)
				_, _ = fmt.Fprint(conn, "220 fake\r\n")
				_ = readLine(r) // EHLO
				_, _ = fmt.Fprint(conn, "250 fake\r\n")
				_ = readLine(r) // MAIL FROM
				_, _ = fmt.Fprint(conn, "250 ok\r\n")
				_ = readLine(r) // RCPT TO
				_, _ = fmt.Fprint(conn, "550 recipient rejected\r\n")
			},
		},
		{
			name:    "data_cmd_550",
			tlsMode: "none",
			wantSub: "开始正文失败",
			handle: func(conn net.Conn) {
				r := bufio.NewReader(conn)
				_, _ = fmt.Fprint(conn, "220 fake\r\n")
				_ = readLine(r) // EHLO
				_, _ = fmt.Fprint(conn, "250 fake\r\n")
				_ = readLine(r) // MAIL FROM
				_, _ = fmt.Fprint(conn, "250 ok\r\n")
				_ = readLine(r) // RCPT TO
				_, _ = fmt.Fprint(conn, "250 ok\r\n")
				_ = readLine(r) // DATA
				_, _ = fmt.Fprint(conn, "550 data rejected\r\n")
			},
		},
		{
			name:    "data_commit_451",
			tlsMode: "none",
			wantSub: "提交正文失败",
			handle: func(conn net.Conn) {
				r := bufio.NewReader(conn)
				_, _ = fmt.Fprint(conn, "220 fake\r\n")
				_ = readLine(r) // EHLO
				_, _ = fmt.Fprint(conn, "250 fake\r\n")
				_ = readLine(r) // MAIL FROM
				_, _ = fmt.Fprint(conn, "250 ok\r\n")
				_ = readLine(r) // RCPT TO
				_, _ = fmt.Fprint(conn, "250 ok\r\n")
				_ = readLine(r) // DATA
				_, _ = fmt.Fprint(conn, "354 ok\r\n")
				for {
					line, err := r.ReadString('\n')
					if err != nil || strings.TrimRight(line, "\r\n") == "." {
						break
					}
				}
				_, _ = fmt.Fprint(conn, "451 try later\r\n")
			},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			addr := startFakeSMTP(t, tc.handle)
			m := NewSMTPMailer(MailerConfig{
				Addr:        addr,
				From:        "noreply@example.test",
				Username:    tc.username,
				Password:    tc.password,
				TLS:         tc.tlsMode,
				MaxAttempts: 1,
			})
			err := m.Send(t.Context(), "student@example.test", MailMessage{Subject: "s", Text: "b", HTML: "<p>b</p>"})
			if err == nil || !strings.Contains(err.Error(), tc.wantSub) {
				t.Fatalf("%s: err = %v, want substring %q", tc.name, err, tc.wantSub)
			}
			// 永久失败（如 535/550）不应计入熔断次数。
			if tc.name == "auth_535_rejected" && m.failures != 0 {
				t.Fatalf("permanent auth error should not increment failures, got %d", m.failures)
			}
		})
	}
}

func TestSMTPMailerRetryWaitAndCancel(t *testing.T) {
	oldDelays := retryDelays
	retryDelays = []time.Duration{5 * time.Millisecond}
	t.Cleanup(func() { retryDelays = oldDelays })

	var mu sync.Mutex
	attempts := 0
	addr := startFakeSMTP(t, func(conn net.Conn) {
		mu.Lock()
		attempts++
		n := attempts
		mu.Unlock()
		r := bufio.NewReader(conn)
		if n == 1 {
			_, _ = fmt.Fprint(conn, "421 busy\r\n")
			return
		}
		_, _ = fmt.Fprint(conn, "220 fake\r\n")
		for {
			line := readLine(r)
			if line == "" {
				return
			}
			upper := strings.ToUpper(line)
			switch {
			case strings.HasPrefix(upper, "EHLO"):
				_, _ = fmt.Fprint(conn, "250 fake\r\n")
			case strings.HasPrefix(upper, "MAIL FROM:"), strings.HasPrefix(upper, "RCPT TO:"):
				_, _ = fmt.Fprint(conn, "250 ok\r\n")
			case upper == "DATA":
				_, _ = fmt.Fprint(conn, "354 ok\r\n")
				for {
					dl, err := r.ReadString('\n')
					if err != nil || strings.TrimRight(dl, "\r\n") == "." {
						break
					}
				}
				_, _ = fmt.Fprint(conn, "250 ok\r\n")
			case upper == "QUIT":
				_, _ = fmt.Fprint(conn, "221 bye\r\n")
				return
			}
		}
	})

	m := NewSMTPMailer(MailerConfig{Addr: addr, From: "a@b.cn", TLS: "none", MaxAttempts: 2})
	if err := m.Send(t.Context(), "u@b.cn", MailMessage{Subject: "s", Text: "b"}); err != nil {
		t.Fatalf("expected retry to succeed, got %v", err)
	}
	mu.Lock()
	got := attempts
	mu.Unlock()
	if got != 2 {
		t.Fatalf("attempts = %d, want 2", got)
	}

	// 重试等待期间上下文取消，应直接返回 context.Canceled。
	ctx, cancel := context.WithCancel(t.Context())
	m2 := NewSMTPMailer(MailerConfig{
		Addr:        addr,
		From:        "a@b.cn",
		TLS:         "none",
		MaxAttempts: 2,
		RetryAfterError: func(error) time.Duration {
			cancel()
			return time.Second
		},
	})
	retryAddr := startFakeSMTP(t, func(conn net.Conn) {
		_, _ = fmt.Fprint(conn, "421 busy\r\n")
	})
	m2.cfg.Addr = retryAddr
	if err := m2.Send(ctx, "u@b.cn", MailMessage{Subject: "s", Text: "b"}); !errors.Is(err, context.Canceled) {
		t.Fatalf("cancel during retry wait err = %v, want context.Canceled", err)
	}
}

func TestSMTPMailerBreakerExpiryAndMaxPause(t *testing.T) {
	m := NewSMTPMailer(MailerConfig{Addr: "127.0.0.1:1"})
	tempErr := &net.OpError{Op: "dial", Err: errors.New("refused")}
	for i := 0; i < mailBreakerThreshold+10; i++ {
		m.record(tempErr)
	}
	left := m.PausedFor()
	if left <= 0 || left > mailBreakerMaxPause {
		t.Fatalf("PausedFor() = %v, want (0, %v]", left, mailBreakerMaxPause)
	}
	// 熔断期限已过时 paused() 应返回 0。
	m.mu.Lock()
	m.pausedUntil = time.Now().Add(-time.Second)
	m.mu.Unlock()
	if got := m.PausedFor(); got != 0 {
		t.Fatalf("expired breaker PausedFor() = %v, want 0", got)
	}
}
