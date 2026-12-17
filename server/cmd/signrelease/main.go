// Command signrelease signs an Android release with ML-DSA-65.
package main

import (
	"crypto/mldsa"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/BUPT521/zhixin/server/internal/release"
)

func payload(e release.Entry) []byte {
	parts := []string{e.Platform, e.Version, strconv.FormatInt(e.Build, 10), e.PublishedAt,
		e.URL, e.SHA256, e.Signature, strconv.FormatInt(e.Size, 10), e.MinVersion, e.Notes}
	for i, v := range parts {
		parts[i] = base64.StdEncoding.EncodeToString([]byte(v))
	}
	return []byte("zhixin.release.v2." + strings.Join(parts, "."))
}

func main() {
	seed, err := base64.StdEncoding.DecodeString(os.Getenv("RELEASE_MLDSA_SEED"))
	if err != nil || len(seed) != mldsa.PrivateKeySize {
		log.Fatal("expected a base64 ML-DSA seed of 32 bytes")
	}
	key, err := mldsa.NewPrivateKey(mldsa.MLDSA65(), seed)
	if err != nil {
		log.Fatal(err)
	}
	public := base64.StdEncoding.EncodeToString(key.PublicKey().Bytes())
	if len(os.Args) == 2 && os.Args[1] == "public" {
		fmt.Println(public)
		return
	}
	if public != os.Getenv("RELEASE_MLDSA_PUBLIC_KEY") {
		log.Fatal("ML-DSA public key mismatch")
	}
	if len(os.Args) != 7 {
		log.Fatal("usage: signrelease version build sha256 signature size output")
	}
	build, err := strconv.ParseInt(os.Args[2], 10, 64)
	if err != nil {
		log.Fatal(err)
	}
	size, err := strconv.ParseInt(os.Args[5], 10, 64)
	if err != nil {
		log.Fatal(err)
	}
	e := release.Entry{Platform: "android", Version: os.Args[1], Build: build, PublishedAt: time.Now().UTC().Format(time.DateOnly),
		URL: strings.TrimSpace(os.Getenv("RELEASE_URL")), SHA256: os.Args[3], Signature: os.Args[4], Size: size,
		MinVersion: strings.TrimSpace(os.Getenv("RELEASE_MIN_VERSION")), Notes: strings.TrimSpace(os.Getenv("RELEASE_NOTES"))}
	sig, err := key.Sign(rand.Reader, payload(e), nil)
	if err != nil {
		log.Fatal(err)
	}
	e.MLDSASignature = base64.StdEncoding.EncodeToString(sig)
	data, err := json.Marshal(map[string][]release.Entry{"releases": {e}})
	if err != nil {
		log.Fatal(err)
	}
	if err := os.WriteFile(os.Args[6], data, 0644); err != nil {
		log.Fatal(err)
	}
	entries, err := release.Load(os.Args[6])
	if err != nil {
		log.Fatal(err)
	}
	if len(entries) != 1 || entries[0] != e || mldsa.Verify(key.PublicKey(), payload(entries[0]), sig, nil) != nil {
		log.Fatal("invalid release")
	}
}
