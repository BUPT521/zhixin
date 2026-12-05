// Package authtest 是账号用的测试辅助：注册需要邮箱验证码，这里装一个把验证码留在
// 内存里的发送通道，再走一遍“先发码、再注册”的两步，让不关心发信的用例拿到一个
// 已登录、邮箱已确认的账号。
package authtest

import (
	"context"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
)

// captureSender 只把验证码留在内存里，供 SignUp 取回；它替代生产里的 SMTP 发信。
type captureSender struct{ code string }

func (s *captureSender) CanSend(kind string) bool { return kind == auth.KindEmail }

func (s *captureSender) SendCode(_ context.Context, _, _, _, code string, _ time.Duration) error {
	s.code = code
	return nil
}

// SignUp 在用例里注册一个账号并返回令牌。注册需要邮箱验证码，这里装一个把验证码
// 留在内存里的发送通道，再走一遍“先发码、再注册”的两步；账号注册出来就是已验证的，
// 与生产一致。
func SignUp(t *testing.T, svc *auth.Service, email string) auth.Tokens {
	t.Helper()
	sender := &captureSender{}
	svc.ConfigureCodes(sender, []byte("test-code-secret"), 10*time.Minute, time.Minute)
	ctx := context.Background()
	if err := svc.RequestRegisterVerification(ctx, email); err != nil {
		t.Fatalf("request register code %s: %v", email, err)
	}
	tokens, err := svc.Register(ctx, email, "password1", sender.code, "")
	if err != nil {
		t.Fatalf("register %s: %v", email, err)
	}
	return tokens
}
