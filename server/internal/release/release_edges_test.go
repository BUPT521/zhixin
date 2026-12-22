package release

import (
	"crypto/ed25519"
	"crypto/mldsa"
	"encoding/base64"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestVerifyDocumentEdgeCases(t *testing.T) {
	k := newTestKey(t, "release-2026-12")
	e := k.signEntry(t, sampleEntry())
	doc := signManifest(t, k, Manifest{Sequence: 1}, []Entry{e})

	if err := VerifyDocument(baseTime, nil, nil); err != nil {
		t.Fatalf("nil document should return nil, got %v", err)
	}
	if err := VerifyDocument(baseTime, &Document{}, nil); err != nil {
		t.Fatalf("empty document without manifest should return nil, got %v", err)
	}
	if err := VerifyDocument(baseTime, &Document{Releases: []Entry{e}}, nil); !errors.Is(err, ErrUnsignedManifest) {
		t.Fatalf("unsigned document with entries: got %v, want ErrUnsignedManifest", err)
	}
	if err := VerifyDocument(baseTime, doc, nil); err == nil {
		t.Fatal("signed document with nil trust should fail")
	}

	// Entry references a key_id that does not exist in trust file.
	badEntry := k.signEntry(t, sampleEntry())
	badEntry.KeyID = "missing-key"
	docBadEntryKey := signManifest(t, k, Manifest{Sequence: 2}, []Entry{badEntry})
	trust, err := ParseTrustFile(writeTrustFile(t, k))
	if err != nil {
		t.Fatal(err)
	}
	if err := VerifyDocument(baseTime, docBadEntryKey, trust); !errors.Is(err, ErrManifestUntrusted) {
		t.Fatalf("unknown entry key_id: got %v, want ErrManifestUntrusted", err)
	}

	// entryKeys with empty keyID and no active keys.
	expiredTrust := &TrustFile{Keys: []TrustedKey{{
		ID:        "old",
		notBefore: baseTime.Add(-2 * time.Hour),
		notAfter:  baseTime.Add(-time.Hour),
	}}}
	if _, err := expiredTrust.entryKeys("", baseTime); !errors.Is(err, ErrManifestUntrusted) {
		t.Fatalf("no active keys: got %v, want ErrManifestUntrusted", err)
	}

	// Invalid base64 signatures in verifyEd25519 / verifyMLDSA.
	if err := verifyEd25519(k.edPriv.Public().(ed25519.PublicKey), []byte("msg"), "!!!"); err == nil {
		t.Fatal("verifyEd25519 should reject invalid base64")
	}
	if err := verifyMLDSA(k.mldsaPriv.PublicKey(), []byte("msg"), "!!!"); err == nil {
		t.Fatal("verifyMLDSA should reject invalid base64")
	}
}

func TestValidateShapeManifestAndURLEdges(t *testing.T) {
	k := newTestKey(t, "release-2026-12")
	edSig := base64.StdEncoding.EncodeToString(make([]byte, ed25519.SignatureSize))
	mlSig := base64.StdEncoding.EncodeToString(make([]byte, mldsa.MLDSA65().SignatureSize()))

	cases := []struct {
		name string
		doc  *Document
		want string
	}{
		{
			name: "manifest 缺 key_id",
			doc:  &Document{Manifest: &Manifest{Sequence: 1, ValidUntil: defaultValidUntil(), Signature: edSig, MLDSASignature: mlSig}},
			want: "key_id",
		},
		{
			name: "manifest sequence 非正",
			doc:  &Document{Manifest: &Manifest{KeyID: k.id, Sequence: 0, ValidUntil: defaultValidUntil(), Signature: edSig, MLDSASignature: mlSig}},
			want: "sequence",
		},
		{
			name: "manifest 缺 ml_dsa_signature",
			doc:  &Document{Manifest: &Manifest{KeyID: k.id, Sequence: 1, ValidUntil: defaultValidUntil(), Signature: edSig}},
			want: "ml_dsa_signature",
		},
		{
			name: "manifest valid_until 非 RFC3339",
			doc:  &Document{Manifest: &Manifest{KeyID: k.id, Sequence: 1, ValidUntil: "not-a-time", Signature: edSig, MLDSASignature: mlSig}},
			want: "RFC3339",
		},
		{
			name: "manifest signature 长度不对",
			doc:  &Document{Manifest: &Manifest{KeyID: k.id, Sequence: 1, ValidUntil: defaultValidUntil(), Signature: "AAAA", MLDSASignature: mlSig}},
			want: "signature",
		},
		{
			name: "manifest ml_dsa_signature 长度不对",
			doc:  &Document{Manifest: &Manifest{KeyID: k.id, Sequence: 1, ValidUntil: defaultValidUntil(), Signature: edSig, MLDSASignature: "AAAA"}},
			want: "ml_dsa_signature",
		},
		{
			name: "条目 ml_dsa_signature 长度不对",
			doc: func() *Document {
				e := k.signEntry(t, sampleEntry())
				e.MLDSASignature = "AAAA"
				return &Document{
					Manifest: &Manifest{KeyID: k.id, Sequence: 1, ValidUntil: defaultValidUntil(), Signature: edSig, MLDSASignature: mlSig},
					Releases: []Entry{e},
				}
			}(),
			want: "ml_dsa_signature",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			err := validateShape(tc.doc)
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("got %v, want substring %q", err, tc.want)
			}
		})
	}

	if err := checkURL("://bad-url"); err == nil || !strings.Contains(err.Error(), "不是合法的地址") {
		t.Fatalf("malformed url: got %v", err)
	}
	if err := checkBase64Size("manifest", "signature", "AAAA\n", 3); err == nil {
		t.Fatal("non-canonical base64 with newline should be rejected")
	}
}

func TestParseTrustFileAndStateFileErrors(t *testing.T) {
	t.Run("可信密钥文件不存在或包含多个 JSON 对象", func(t *testing.T) {
		if _, err := ParseTrustFile(filepath.Join(t.TempDir(), "missing.json")); err == nil {
			t.Fatal("missing trust file should fail")
		}
		multi := writeRawFile(t, "trust-multi.json", []byte(`{"keys":[]} {}`))
		if _, err := ParseTrustFile(multi); err == nil || !strings.Contains(err.Error(), "只能有一个 JSON 对象") {
			t.Fatalf("got %v", err)
		}
	})

	t.Run("LoadAt 遇到损坏或不可读状态文件与无法写回状态文件", func(t *testing.T) {
		k := newTestKey(t, "release-2026-12")
		e := k.signEntry(t, sampleEntry())
		doc := signManifest(t, k, Manifest{Sequence: 1}, []Entry{e})
		manifestPath := writeDocument(t, doc)
		trustPath := writeTrustFile(t, k)

		badState := writeRawFile(t, "state.json", []byte("{not-json"))
		if _, err := LoadAt(baseTime, manifestPath, trustPath, badState); err == nil || !strings.Contains(err.Error(), "不是合法的 JSON") {
			t.Fatalf("corrupted state: got %v", err)
		}

		dirAsState := t.TempDir()
		if _, err := LoadAt(baseTime, manifestPath, trustPath, dirAsState); err == nil {
			t.Fatal("directory as state file should fail readState")
		}

		missingParent := filepath.Join(t.TempDir(), "no-such-dir", "state.json")
		if _, err := LoadAt(baseTime, manifestPath, trustPath, missingParent); err == nil {
			t.Fatal("missing parent dir should fail writeState")
		}
	})

	t.Run("stateFile.equal 对比全部字段差异", func(t *testing.T) {
		base := stateFile{Sequence: 1, ContentSHA256: "abc", Builds: map[string]stateBuild{"android": {Build: 2, SHA256: "x"}}}
		if !base.equal(stateFile{Sequence: 1, ContentSHA256: "abc", Builds: map[string]stateBuild{"android": {Build: 2, SHA256: "x"}}}) {
			t.Fatal("identical states should be equal")
		}
		if base.equal(stateFile{Sequence: 2, ContentSHA256: "abc", Builds: base.Builds}) {
			t.Fatal("different sequence should not be equal")
		}
		if base.equal(stateFile{Sequence: 1, ContentSHA256: "abc", Builds: map[string]stateBuild{"android": {Build: 3, SHA256: "x"}}}) {
			t.Fatal("different build should not be equal")
		}
		if base.equal(stateFile{Sequence: 1, ContentSHA256: "abc", Builds: map[string]stateBuild{}}) {
			t.Fatal("different builds len should not be equal")
		}
	})

	t.Run("LoadAt 遇到损坏或缺失的清单与可信密钥文件", func(t *testing.T) {
		k := newTestKey(t, "release-2026-12")
		e := k.signEntry(t, sampleEntry())
		doc := signManifest(t, k, Manifest{Sequence: 1}, []Entry{e})
		manifestPath := writeDocument(t, doc)
		if _, err := LoadAt(baseTime, manifestPath, filepath.Join(t.TempDir(), "missing-trust.json"), statePath(t)); err == nil {
			t.Fatal("missing trust file in LoadAt should fail")
		}
		// Write a valid-length invalid state file already covered; also verify os.ErrNotExist returns zero state.
		st, err := readState(filepath.Join(t.TempDir(), "absent.json"))
		if err != nil || st.Sequence != 0 || len(st.Builds) != 0 {
			t.Fatalf("absent state got %+v err=%v", st, err)
		}
		_ = os.Remove(manifestPath)
	})
}
