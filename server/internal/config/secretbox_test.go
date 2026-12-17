package config

import (
	"encoding/base64"
	"errors"
	"strings"
	"testing"
)

func TestSealOpenRoundTrip(t *testing.T) {
	b := Random()
	sealed, err := b.Seal("sk-secret-1234", "p1")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(sealed, "v2:") || strings.Contains(sealed, "sk-secret") {
		t.Fatalf("密文格式不对或泄露了明文：%q", sealed)
	}
	again, _ := b.Seal("sk-secret-1234", "p1")
	if again == sealed {
		t.Fatal("同一明文两次加密应得到不同密文（随机 nonce）")
	}
	got, err := b.Open(sealed, "p1")
	if err != nil || got != "sk-secret-1234" {
		t.Fatalf("open: %q %v", got, err)
	}
	if _, err := b.Open(sealed, "p2"); !errors.Is(err, ErrUndecryptable) {
		t.Fatalf("附加数据不同时不能解密：%v", err)
	}
	if s, _ := b.Seal("", "p1"); s != "" {
		t.Fatalf("空字符串应保持为空，得到 %q", s)
	}
	if p, err := b.Open("", "p1"); p != "" || err != nil {
		t.Fatalf("空密文应得到空明文：%q %v", p, err)
	}
}

func TestOpenRejectsOtherKeyAndGarbage(t *testing.T) {
	sealed, _ := Random().Seal("sk-x", "a")
	for _, in := range []string{sealed, "v1:not-base64!", "plain", "v1:" + base64.StdEncoding.EncodeToString([]byte("short"))} {
		if _, err := Random().Open(in, "a"); !errors.Is(err, ErrUndecryptable) {
			t.Fatalf("%q: want ErrUndecryptable, got %v", in, err)
		}
	}
}

func TestParseKey(t *testing.T) {
	raw := make([]byte, 32)
	for i := range raw {
		raw[i] = byte(i * 7)
	}
	for _, enc := range []*base64.Encoding{base64.StdEncoding, base64.RawStdEncoding, base64.URLEncoding, base64.RawURLEncoding} {
		key, err := ParseKey(" " + enc.EncodeToString(raw) + "\n")
		if err != nil || string(key) != string(raw) {
			t.Fatalf("%v: %v", enc, err)
		}
	}
	if _, err := ParseKey(base64.StdEncoding.EncodeToString(raw[:16])); err == nil {
		t.Fatal("16 字节应被拒绝")
	}
	if _, err := ParseKey("@@@"); err == nil {
		t.Fatal("非 base64 应被拒绝")
	}
}

func TestLegacyCiphertextAndVersionBinding(t *testing.T) {
	b := Random()
	nonce := make([]byte, b.legacy.NonceSize())
	v1 := "v1:" + base64.StdEncoding.EncodeToString(b.legacy.Seal(nonce, nonce, []byte("key"), []byte("provider")))
	if plain, err := b.Open(v1, "provider"); err != nil || plain != "key" {
		t.Fatal(err)
	}
	v2, _ := b.Seal("key", "provider")
	for _, bad := range []string{"v2:" + v1[3:], "v1:" + v2[3:], "v3:" + v2[3:], v2[:12]} {
		if _, err := b.Open(bad, "provider"); !errors.Is(err, ErrUndecryptable) {
			t.Fatal("bad envelope accepted")
		}
	}
}

// TestPreviousKeyReadsOldCiphertexts 覆盖主密钥轮换：上一把密钥写出的 v2 与 v1
// 密文都能被新 Box 解开，新 Box 的 Seal 只用当前密钥，去掉上一把密钥之后旧密文
// 不再可读。
func TestPreviousKeyReadsOldCiphertexts(t *testing.T) {
	oldKey := make([]byte, 32)
	newKey := make([]byte, 32)
	for i := range oldKey {
		oldKey[i] = byte(i + 1)
		newKey[i] = byte(200 - i)
	}
	oldBox, err := New(oldKey)
	if err != nil {
		t.Fatal(err)
	}
	oldV2, err := oldBox.Seal("key-old", "p1")
	if err != nil {
		t.Fatal(err)
	}
	nonce := make([]byte, oldBox.legacy.NonceSize())
	oldV1 := "v1:" + base64.StdEncoding.EncodeToString(
		oldBox.legacy.Seal(nonce, nonce, []byte("key-v1"), []byte("p1")))

	rotated, err := NewWithPrevious(newKey, oldKey)
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct{ sealed, want string }{{oldV2, "key-old"}, {oldV1, "key-v1"}} {
		got, err := rotated.Open(c.sealed, "p1")
		if err != nil || got != c.want {
			t.Fatalf("用上一把密钥的密文应能解开：%q %v", got, err)
		}
		if _, err := rotated.Open(c.sealed, "p2"); !errors.Is(err, ErrUndecryptable) {
			t.Fatalf("附加数据不同时不能解密：%v", err)
		}
	}

	// Seal 只用当前密钥：新密文用新 Box（不带上一把）能解开，用旧 Box 解不开。
	fresh, err := rotated.Seal("key-new", "p1")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(fresh, "v2:") {
		t.Fatalf("新密文应为 v2：%q", fresh)
	}
	currentBox, _ := New(newKey)
	if got, err := currentBox.Open(fresh, "p1"); err != nil || got != "key-new" {
		t.Fatalf("当前密钥应能解开新密文：%q %v", got, err)
	}
	if _, err := oldBox.Open(fresh, "p1"); !errors.Is(err, ErrUndecryptable) {
		t.Fatalf("旧密钥不应能解开新密文：%v", err)
	}

	// 去掉上一把密钥之后，旧密文回到不可解密。
	if _, err := currentBox.Open(oldV2, "p1"); !errors.Is(err, ErrUndecryptable) {
		t.Fatalf("没有上一把密钥时旧 v2 密文应不可解密：%v", err)
	}
	if _, err := currentBox.Open(oldV1, "p1"); !errors.Is(err, ErrUndecryptable) {
		t.Fatalf("没有上一把密钥时旧 v1 密文应不可解密：%v", err)
	}
}

func TestNewWithPreviousRejectsBadKeys(t *testing.T) {
	key := make([]byte, 32)
	if _, err := NewWithPrevious(key[:16], nil); err == nil {
		t.Fatal("当前密钥长度不对时应报错")
	}
	if _, err := NewWithPrevious(key, key[:31]); err == nil {
		t.Fatal("上一把密钥长度不对时应报错")
	}
}
