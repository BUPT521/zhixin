package payment

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/base64"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

type failingReader struct{ err error }

func (f failingReader) Read([]byte) (int, error) { return 0, f.err }
func (f failingReader) Close() error             { return nil }

func pemEncode(blockType string, der []byte) string {
	return string(pem.EncodeToMemory(&pem.Block{Type: blockType, Bytes: der}))
}

func TestNewGatewayKeyFormatsAndRejections(t *testing.T) {
	merchantKey, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	alipayKey, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	smallKey, err := rsa.GenerateKey(rand.Reader, 1024)
	if err != nil {
		t.Fatal(err)
	}
	ecKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	pkcs8Merchant, err := x509.MarshalPKCS8PrivateKey(merchantKey)
	if err != nil {
		t.Fatal(err)
	}
	pkixAlipay, err := x509.MarshalPKIXPublicKey(&alipayKey.PublicKey)
	if err != nil {
		t.Fatal(err)
	}
	pkcs8EC, err := x509.MarshalPKCS8PrivateKey(ecKey)
	if err != nil {
		t.Fatal(err)
	}
	pkixEC, err := x509.MarshalPKIXPublicKey(&ecKey.PublicKey)
	if err != nil {
		t.Fatal(err)
	}

	validPrivPEM := pemEncode("PRIVATE KEY", pkcs8Merchant)
	validPubPEM := pemEncode("PUBLIC KEY", pkixAlipay)
	validPrivB64 := base64.StdEncoding.EncodeToString(x509.MarshalPKCS1PrivateKey(merchantKey))
	validPubB64 := base64.StdEncoding.EncodeToString(x509.MarshalPKCS1PublicKey(&alipayKey.PublicKey))

	t.Run("accepts PEM PKCS8 private and PKIX public keys", func(t *testing.T) {
		g, err := NewGateway("2026000000000001", validPrivPEM, validPubPEM)
		if err != nil {
			t.Fatalf("expected PEM keys to succeed, got %v", err)
		}
		if g.appID != "2026000000000001" || g.privateKey.N.Cmp(merchantKey.N) != 0 || g.publicKey.N.Cmp(alipayKey.N) != 0 {
			t.Fatalf("unexpected gateway keys parsed")
		}
	})

	cases := []struct {
		name    string
		priv    string
		pub     string
		wantErr string
	}{
		{"PEM private key with trailing data", validPrivPEM + "extra", validPubB64, "ZHIXIN_ALIPAY_PRIVATE_KEY"},
		{"invalid base64 private key", "!!!not-base64!!!", validPubB64, "ZHIXIN_ALIPAY_PRIVATE_KEY"},
		{"garbage DER private key", base64.StdEncoding.EncodeToString([]byte("garbage")), validPubB64, "ZHIXIN_ALIPAY_PRIVATE_KEY"},
		{"PKCS8 ECDSA private key", base64.StdEncoding.EncodeToString(pkcs8EC), validPubB64, "ZHIXIN_ALIPAY_PRIVATE_KEY"},
		{"1024-bit RSA private key", base64.StdEncoding.EncodeToString(x509.MarshalPKCS1PrivateKey(smallKey)), validPubB64, "ZHIXIN_ALIPAY_PRIVATE_KEY"},
		{"invalid base64 public key", validPrivB64, "!!!not-base64!!!", "ZHIXIN_ALIPAY_PUBLIC_KEY"},
		{"garbage DER public key", validPrivB64, base64.StdEncoding.EncodeToString([]byte("garbage")), "ZHIXIN_ALIPAY_PUBLIC_KEY"},
		{"PKIX ECDSA public key", validPrivB64, base64.StdEncoding.EncodeToString(pkixEC), "ZHIXIN_ALIPAY_PUBLIC_KEY"},
		{"PEM public key with trailing data", validPrivB64, validPubPEM + "trailing", "ZHIXIN_ALIPAY_PUBLIC_KEY"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := NewGateway("2026000000000001", tc.priv, tc.pub); err == nil || !strings.Contains(err.Error(), tc.wantErr) {
				t.Fatalf("NewGateway() err = %v, want substring %q", err, tc.wantErr)
			}
		})
	}
}

func TestCallFailureModes(t *testing.T) {
	t.Run("unmarshalable biz content fails in sign", func(t *testing.T) {
		g, _ := testGateway(t)
		_, err := g.Call(t.Context(), "alipay.aipay.nowpaydirect.charge.query", map[string]any{"bad": math.NaN()})
		if err == nil || !strings.Contains(err.Error(), "NaN") {
			t.Fatalf("expected JSON marshal error for NaN, got %v", err)
		}
	})

	t.Run("malformed endpoint returns ErrGateway", func(t *testing.T) {
		g, _ := testGateway(t)
		g.endpoint = "http://example.test/\x7f"
		_, err := g.Call(t.Context(), "alipay.aipay.nowpaydirect.charge.query", map[string]any{"k": "v"})
		if !errors.Is(err, ErrGateway) || !strings.Contains(err.Error(), "构造") {
			t.Fatalf("expected request build ErrGateway, got %v", err)
		}
	})

	t.Run("canceled context returns ErrGateway", func(t *testing.T) {
		g, _ := testGateway(t)
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			_, _ = w.Write([]byte(`{}`))
		}))
		t.Cleanup(server.Close)
		g.endpoint = server.URL
		ctx, cancel := context.WithCancel(t.Context())
		cancel()
		_, err := g.Call(ctx, "alipay.aipay.nowpaydirect.charge.query", map[string]any{"k": "v"})
		if !errors.Is(err, ErrGateway) || !strings.Contains(err.Error(), "超时或连接失败") {
			t.Fatalf("expected canceled ErrGateway, got %v", err)
		}
	})

	t.Run("client timeout returns ErrGateway", func(t *testing.T) {
		g, _ := testGateway(t)
		block := make(chan struct{})
		server := httptest.NewServer(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
			select {
			case <-block:
			case <-r.Context().Done():
			}
		}))
		t.Cleanup(func() {
			close(block)
			server.Close()
		})
		g.endpoint = server.URL
		g.client.Timeout = 25 * time.Millisecond
		_, err := g.Call(t.Context(), "alipay.aipay.nowpaydirect.charge.query", map[string]any{"k": "v"})
		if !errors.Is(err, ErrGateway) || !strings.Contains(err.Error(), "超时或连接失败") {
			t.Fatalf("expected timeout ErrGateway, got %v", err)
		}
	})

	t.Run("body read failure returns ErrGateway", func(t *testing.T) {
		g, _ := testGateway(t)
		g.client.Transport = roundTripFunc(func(_ *http.Request) (*http.Response, error) {
			return &http.Response{
				StatusCode: http.StatusOK,
				Body:       failingReader{err: errors.New("broken stream")},
				Header:     make(http.Header),
			}, nil
		})
		_, err := g.Call(t.Context(), "alipay.aipay.nowpaydirect.charge.query", map[string]any{"k": "v"})
		if !errors.Is(err, ErrGateway) || !strings.Contains(err.Error(), "读取") {
			t.Fatalf("expected read error ErrGateway, got %v", err)
		}
	})

	t.Run("response exceeding 64 KiB returns ErrGateway", func(t *testing.T) {
		g, _ := testGateway(t)
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			_, _ = w.Write([]byte(strings.Repeat("a", (64<<10)+1)))
		}))
		t.Cleanup(server.Close)
		g.endpoint = server.URL
		_, err := g.Call(t.Context(), "alipay.aipay.nowpaydirect.charge.query", map[string]any{"k": "v"})
		if !errors.Is(err, ErrGateway) || !strings.Contains(err.Error(), "超过") {
			t.Fatalf("expected oversized ErrGateway, got %v", err)
		}
	})

	t.Run("redirect is not followed", func(t *testing.T) {
		g, _ := testGateway(t)
		redirected := false
		target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			redirected = true
			w.WriteHeader(http.StatusOK)
		}))
		t.Cleanup(target.Close)
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			http.Redirect(w, r, target.URL, http.StatusFound)
		}))
		t.Cleanup(server.Close)
		g.endpoint = server.URL
		_, err := g.Call(t.Context(), "alipay.aipay.nowpaydirect.charge.query", map[string]any{"k": "v"})
		if !errors.Is(err, ErrGateway) || !strings.Contains(err.Error(), "HTTP 302") {
			t.Fatalf("expected HTTP 302 ErrGateway, got %v", err)
		}
		if redirected {
			t.Fatal("gateway client must not follow redirects")
		}
	})

	t.Run("malformed JSON envelope returns ErrGateway", func(t *testing.T) {
		g, _ := testGateway(t)
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			_, _ = w.Write([]byte(`not-json`))
		}))
		t.Cleanup(server.Close)
		g.endpoint = server.URL
		_, err := g.Call(t.Context(), "alipay.aipay.nowpaydirect.charge.query", map[string]any{"k": "v"})
		if !errors.Is(err, ErrGateway) || !strings.Contains(err.Error(), "解析") {
			t.Fatalf("expected parse ErrGateway, got %v", err)
		}
	})

	t.Run("missing business object or sign returns ErrGateway", func(t *testing.T) {
		g, key := testGateway(t)
		const reply = `{"code":"10000"}`
		cases := []struct {
			name string
			body string
		}{
			{"missing response object", fmt.Sprintf(`{"other_response":%s,"sign":%q}`, reply, testSignature(t, key, reply))},
			{"missing sign", fmt.Sprintf(`{"alipay_aipay_nowpaydirect_charge_query_response":%s}`, reply)},
			{"non-string sign", fmt.Sprintf(`{"alipay_aipay_nowpaydirect_charge_query_response":%s,"sign":123}`, reply)},
		}
		for _, tc := range cases {
			t.Run(tc.name, func(t *testing.T) {
				server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
					_, _ = io.WriteString(w, tc.body)
				}))
				t.Cleanup(server.Close)
				g.endpoint = server.URL
				_, err := g.Call(t.Context(), "alipay.aipay.nowpaydirect.charge.query", map[string]any{"k": "v"})
				if !errors.Is(err, ErrGateway) || !strings.Contains(err.Error(), "验签失败或缺少业务对象") {
					t.Fatalf("%s: expected verify ErrGateway, got %v", tc.name, err)
				}
			})
		}
	})
}

func TestVerifyRejectsMalformedSignaturesAndEmptyContent(t *testing.T) {
	g, _ := testGateway(t)
	encodedLen := base64.StdEncoding.EncodedLen(g.publicKey.Size())
	if g.verify([]byte(`{"code":"10000"}`), "short") {
		t.Fatal("wrong-length signature must fail")
	}
	badB64 := strings.Repeat("!", encodedLen)
	if g.verify([]byte(`{"code":"10000"}`), badB64) {
		t.Fatal("invalid base64 signature must fail")
	}
	zeroSig := base64.StdEncoding.EncodeToString(make([]byte, g.publicKey.Size()))
	if g.verify(nil, zeroSig) {
		t.Fatal("empty content must fail verification")
	}
}
