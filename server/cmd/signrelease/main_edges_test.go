package main

import (
	"bytes"
	"crypto/ed25519"
	"crypto/mldsa"
	"crypto/rand"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/release"
)

func TestRunRejectsInvalidSizeAndOutputFailure(t *testing.T) {
	t.Run("size 为负数或非整数时失败", func(t *testing.T) {
		for _, badSize := range []string{"-1", "abc"} {
			f := newSignFixture(t)
			args := f.args(filepath.Join(t.TempDir(), "releases.json"))
			args[4] = badSize
			err := run(args, f.getenv(), f.now, &bytes.Buffer{})
			if err == nil || !strings.Contains(err.Error(), "size") {
				t.Fatalf("size=%q: got %v, want size error", badSize, err)
			}
		}
	})

	t.Run("输出路径是已有目录时写文件失败", func(t *testing.T) {
		f := newSignFixture(t)
		dir := t.TempDir()
		if err := run(f.args(dir), f.getenv(), f.now, &bytes.Buffer{}); err == nil {
			t.Fatal("writing to a directory should fail")
		}
	})

	t.Run("RELEASE_TRUST_FILE 缺失时自检失败", func(t *testing.T) {
		f := newSignFixture(t)
		f.env["RELEASE_TRUST_FILE"] = filepath.Join(t.TempDir(), "missing-trust.json")
		output := filepath.Join(t.TempDir(), "releases.json")
		if err := run(f.args(output), f.getenv(), f.now, &bytes.Buffer{}); err == nil {
			t.Fatal("missing RELEASE_TRUST_FILE should fail selfCheck")
		}
	})

	t.Run("ML-DSA seed 非法 base64 时失败", func(t *testing.T) {
		f := newSignFixture(t)
		f.env["RELEASE_MLDSA_SEED"] = "not-base64!!!"
		output := filepath.Join(t.TempDir(), "releases.json")
		err := run(f.args(output), f.getenv(), f.now, &bytes.Buffer{})
		if err == nil || !strings.Contains(err.Error(), "32 bytes") {
			t.Fatalf("got %v, want 32 bytes error", err)
		}
	})
}

func TestSelfCheckDetectsCorruptedSignatures(t *testing.T) {
	f := newSignFixture(t)
	output := filepath.Join(t.TempDir(), "releases.json")
	if err := run(f.args(output), f.getenv(), f.now, &bytes.Buffer{}); err != nil {
		t.Fatalf("run: %v", err)
	}
	doc, err := release.ParseFile(output)
	if err != nil {
		t.Fatalf("parse output: %v", err)
	}
	want := doc.Releases[0]
	edPub := f.edPriv.Public().(ed25519.PublicKey)
	badEdSig := make([]byte, ed25519.SignatureSize)
	badMLSig := make([]byte, mldsa.MLDSA65().SignatureSize())
	goodPayload := []byte("zhixin.release.v3.test")
	goodEdSig := ed25519.Sign(f.edPriv, goodPayload)
	goodMLSig, err := f.mldsaPriv.Sign(rand.Reader, goodPayload, nil)
	if err != nil {
		t.Fatal(err)
	}

	if err := selfCheck(filepath.Join(t.TempDir(), "missing.json"), f.now, want, goodPayload, goodEdSig, goodMLSig, edPub, f.mldsaPriv.PublicKey(), ""); err == nil {
		t.Fatal("missing manifest path should fail selfCheck")
	}

	mismatchEntry := want
	mismatchEntry.Notes = "other"
	if err := selfCheck(output, f.now, mismatchEntry, goodPayload, goodEdSig, goodMLSig, edPub, f.mldsaPriv.PublicKey(), ""); err == nil || !strings.Contains(err.Error(), "不一致") {
		t.Fatalf("mismatched entry: got %v", err)
	}

	if err := selfCheck(output, f.now, want, goodPayload, badEdSig, goodMLSig, edPub, f.mldsaPriv.PublicKey(), ""); err == nil || !strings.Contains(err.Error(), "Ed25519") {
		t.Fatalf("bad Ed25519 sig: got %v", err)
	}
	if err := selfCheck(output, f.now, want, goodPayload, goodEdSig, badMLSig, edPub, f.mldsaPriv.PublicKey(), ""); err == nil || !strings.Contains(err.Error(), "ML-DSA-65") {
		t.Fatalf("bad ML-DSA sig: got %v", err)
	}
}

func TestMainBinaryPublicAndFailure(t *testing.T) {
	bin := filepath.Join(t.TempDir(), "signrelease.exe")
	build := exec.Command("go", "build", "-o", bin, ".")
	if out, err := build.CombinedOutput(); err != nil {
		t.Fatalf("go build: %v\n%s", err, out)
	}

	f := newSignFixture(t)
	cmd := exec.Command(bin, "public")
	cmd.Env = append(os.Environ(), "RELEASE_MLDSA_SEED="+f.env["RELEASE_MLDSA_SEED"])
	out, err := cmd.Output()
	if err != nil {
		t.Fatalf("signrelease public failed: %v", err)
	}
	if strings.TrimSpace(string(out)) != f.env["RELEASE_MLDSA_PUBLIC_KEY"] {
		t.Fatalf("public output=%q, want %q", strings.TrimSpace(string(out)), f.env["RELEASE_MLDSA_PUBLIC_KEY"])
	}

	failCmd := exec.Command(bin)
	failCmd.Env = []string{}
	if err := failCmd.Run(); err == nil {
		t.Fatal("expected non-zero exit when RELEASE_MLDSA_SEED is missing")
	}
}
