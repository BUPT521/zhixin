package release

import (
	"crypto/ed25519"
	"crypto/mldsa"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

// baseTime 是测试里固定的当前时间；有效期与密钥窗口都以它为基准计算，避免用
// 系统时钟写出会过期的用例。
var baseTime = time.Date(2026, 12, 17, 10, 0, 0, 0, time.UTC)

const zeroSHA = "0000000000000000000000000000000000000000000000000000000000000000"

func testSHA(ch byte) string {
	return strings.Repeat(string(ch), 64)
}

// testKey 是一组测试用的 Ed25519 与 ML-DSA-65 密钥，同时保存可信密钥文件里
// 需要的有效期与撤销信息。
type testKey struct {
	id        string
	edPriv    ed25519.PrivateKey
	mldsaPriv *mldsa.PrivateKey
	notBefore time.Time
	notAfter  time.Time
	revokedAt *time.Time
}

func newTestKey(t *testing.T, id string) *testKey {
	t.Helper()
	_, edPriv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatalf("generate Ed25519 key: %v", err)
	}
	mldsaPriv, err := mldsa.GenerateKey(mldsa.MLDSA65())
	if err != nil {
		t.Fatalf("generate ML-DSA-65 key: %v", err)
	}
	return &testKey{
		id:        id,
		edPriv:    edPriv,
		mldsaPriv: mldsaPriv,
		notBefore: baseTime.Add(-24 * time.Hour),
		notAfter:  baseTime.Add(2 * 365 * 24 * time.Hour),
	}
}

func (k *testKey) edPublicBase64() string {
	return base64.StdEncoding.EncodeToString(k.edPriv.Public().(ed25519.PublicKey))
}

func (k *testKey) mldsaPublicBase64() string {
	return base64.StdEncoding.EncodeToString(k.mldsaPriv.PublicKey().Bytes())
}

// trustKey 返回可信密钥文件里的一条，只填 JSON 字段。
func (k *testKey) trustKey() TrustedKey {
	out := TrustedKey{
		ID:               k.id,
		Ed25519PublicKey: k.edPublicBase64(),
		MLDSAPublicKey:   k.mldsaPublicBase64(),
		NotBefore:        k.notBefore.Format(time.RFC3339),
		NotAfter:         k.notAfter.Format(time.RFC3339),
	}
	if k.revokedAt != nil {
		out.RevokedAt = k.revokedAt.Format(time.RFC3339)
	}
	return out
}

// signEntry 给一条记录补上两项签名。Ed25519 覆盖 SHA-256 的十六进制文本，
// ML-DSA-65 覆盖 v2 签名输入，与发版工具的做法一致。
func (k *testKey) signEntry(t *testing.T, e Entry) Entry {
	t.Helper()
	e.Signature = base64.StdEncoding.EncodeToString(ed25519.Sign(k.edPriv, []byte(e.SHA256)))
	sig, err := k.mldsaPriv.Sign(rand.Reader, Payload(e), nil)
	if err != nil {
		t.Fatalf("sign entry: %v", err)
	}
	e.MLDSASignature = base64.StdEncoding.EncodeToString(sig)
	return e
}

func defaultValidUntil() string {
	return baseTime.Add(90 * 24 * time.Hour).Format(time.RFC3339)
}

// signManifest 用给定密钥给清单外层签名，返回完整的文档。
func signManifest(t *testing.T, k *testKey, m Manifest, entries []Entry) *Document {
	t.Helper()
	if m.KeyID == "" {
		m.KeyID = k.id
	}
	if m.ValidUntil == "" {
		m.ValidUntil = defaultValidUntil()
	}
	payload, err := ManifestPayload(m, entries)
	if err != nil {
		t.Fatalf("manifest payload: %v", err)
	}
	m.Signature = base64.StdEncoding.EncodeToString(ed25519.Sign(k.edPriv, payload))
	sig, err := k.mldsaPriv.Sign(rand.Reader, payload, nil)
	if err != nil {
		t.Fatalf("sign manifest: %v", err)
	}
	m.MLDSASignature = base64.StdEncoding.EncodeToString(sig)
	return &Document{Manifest: &m, Releases: entries}
}

// sampleEntry 返回一条形状完整、尚未签名的 android 记录。
func sampleEntry() Entry {
	return Entry{
		Platform:    "android",
		Version:     "0.2.0",
		Build:       2,
		PublishedAt: "2026-12-21",
		URL:         "https://example.test/zhixin-0.2.0.apk",
		SHA256:      testSHA('a'),
		Size:        48200000,
		MinVersion:  "0.1.0",
		Notes:       "登录、云端备份与同步",
	}
}

func writeDocument(t *testing.T, doc *Document) string {
	t.Helper()
	data, err := json.Marshal(doc)
	if err != nil {
		t.Fatalf("marshal document: %v", err)
	}
	return writeRawFile(t, "releases.json", data)
}

func writeRawFile(t *testing.T, name string, data []byte) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatalf("write %s: %v", name, err)
	}
	return path
}

func writeTrustFile(t *testing.T, keys ...*testKey) string {
	t.Helper()
	trust := TrustFile{}
	for _, k := range keys {
		trust.Keys = append(trust.Keys, k.trustKey())
	}
	data, err := json.Marshal(trust)
	if err != nil {
		t.Fatalf("marshal trust file: %v", err)
	}
	return writeRawFile(t, "release-trust.json", data)
}

func statePath(t *testing.T) string {
	t.Helper()
	return filepath.Join(t.TempDir(), "release-state.json")
}

// flipLastByte 改动 base64 签名的最后一个字节再编码，长度与字符集不变，用来
// 构造“格式正确但验签失败”的签名。
func flipLastByte(t *testing.T, raw string) string {
	t.Helper()
	data, err := base64.StdEncoding.DecodeString(raw)
	if err != nil {
		t.Fatalf("decode signature: %v", err)
	}
	data[len(data)-1] ^= 0xff
	return base64.StdEncoding.EncodeToString(data)
}

func TestPayloadIsDeterministicAndMatchesDocumentedLayout(t *testing.T) {
	e := sampleEntry()
	e.Signature = base64.StdEncoding.EncodeToString(make([]byte, ed25519.SignatureSize))
	e.MLDSASignature = base64.StdEncoding.EncodeToString(make([]byte, mldsa.MLDSA65().SignatureSize()))

	first := Payload(e)
	if string(first) != string(Payload(e)) {
		t.Fatal("同一份记录两次生成的签名输入应当相同")
	}
	if !strings.HasPrefix(string(first), "zhixin.release.v2.") {
		t.Fatalf("v2 签名输入前缀不对：%q", string(first))
	}
	// 10 个字段各自 base64 后用英文句点连接。
	parts := strings.Split(strings.TrimPrefix(string(first), "zhixin.release.v2."), ".")
	if len(parts) != 10 {
		t.Fatalf("v2 签名输入应有 10 段，得到 %d: %q", len(parts), string(first))
	}
	if parts[0] != base64.StdEncoding.EncodeToString([]byte("android")) {
		t.Fatalf("第一段应是 platform 的 base64，得到 %q", parts[0])
	}
	if parts[2] != base64.StdEncoding.EncodeToString([]byte("2")) {
		t.Fatalf("第三段应是十进制 build 的 base64，得到 %q", parts[2])
	}
}

func TestManifestPayloadIsDeterministicAndNormalizesValidUntil(t *testing.T) {
	k := newTestKey(t, "release-2026-12")
	e := k.signEntry(t, sampleEntry())
	m := Manifest{KeyID: k.id, Sequence: 12, ValidUntil: "2027-03-17T08:00:00+08:00"}

	first, err := ManifestPayload(m, []Entry{e})
	if err != nil {
		t.Fatalf("manifest payload: %v", err)
	}
	second, err := ManifestPayload(m, []Entry{e})
	if err != nil {
		t.Fatalf("manifest payload: %v", err)
	}
	if string(first) != string(second) {
		t.Fatal("同一份清单两次生成的签名输入应当相同")
	}
	if !strings.HasPrefix(string(first), "zhixin.release.v3.") {
		t.Fatalf("v3 签名输入前缀不对：%q", string(first))
	}
	// 有效期按 UTC 秒级归一，与输入里的时区偏移无关。
	if !strings.Contains(string(first), base64.StdEncoding.EncodeToString([]byte("2027-03-17T00:00:00Z"))) {
		t.Fatalf("有效期没有归一成 UTC：%q", string(first))
	}
	if !strings.Contains(string(first), base64.StdEncoding.EncodeToString(Payload(e))) {
		t.Fatal("v3 签名输入应带上每条记录的 v2 签名输入")
	}
	if _, err := ManifestPayload(Manifest{KeyID: k.id, Sequence: 1, ValidUntil: "2027-03-17"}, nil); err == nil {
		t.Fatal("valid_until 不是 RFC3339 时应报错")
	}
}

func TestLoadReadsVerifiedManifest(t *testing.T) {
	k := newTestKey(t, "release-2026-12")
	e := k.signEntry(t, sampleEntry())
	e.KeyID = k.id
	doc := signManifest(t, k, Manifest{Sequence: 12}, []Entry{e})
	manifestPath := writeDocument(t, doc)
	trustPath := writeTrustFile(t, k)
	state := statePath(t)

	loaded, err := LoadAt(baseTime, manifestPath, trustPath, state)
	if err != nil {
		t.Fatalf("load: %v", err)
	}
	if loaded == nil || loaded.Manifest == nil {
		t.Fatal("应读到 manifest 外层签名")
	}
	if loaded.Manifest.KeyID != k.id || loaded.Manifest.Sequence != 12 || loaded.Manifest.ValidUntil != defaultValidUntil() {
		t.Fatalf("manifest 字段不对：%+v", loaded.Manifest)
	}
	if len(loaded.Releases) != 1 {
		t.Fatalf("应读到 1 条，得到 %d", len(loaded.Releases))
	}
	got := loaded.Releases[0]
	if got.Platform != "android" || got.Version != "0.2.0" || got.Build != 2 {
		t.Fatalf("基本字段不对：%+v", got)
	}
	if got.URL != "https://example.test/zhixin-0.2.0.apk" || got.Size != 48200000 || got.MinVersion != "0.1.0" {
		t.Fatalf("可选字段不对：%+v", got)
	}
	if got.KeyID != k.id {
		t.Fatalf("条目 key_id 不对：%q", got.KeyID)
	}

	// 通过后按状态文件写回序号与构建号，权限为 0600（Windows 上不核对权限位）。
	data, err := os.ReadFile(state)
	if err != nil {
		t.Fatalf("状态文件没有写回: %v", err)
	}
	var saved stateFile
	if err := json.Unmarshal(data, &saved); err != nil {
		t.Fatalf("状态文件不是合法 JSON: %v", err)
	}
	if saved.Sequence != 12 || saved.Builds["android"].Build != 2 || saved.Builds["android"].SHA256 != testSHA('a') {
		t.Fatalf("状态文件内容不对：%+v", saved)
	}
	if runtime.GOOS != "windows" {
		info, err := os.Stat(state)
		if err != nil {
			t.Fatalf("stat state: %v", err)
		}
		if info.Mode().Perm() != 0o600 {
			t.Fatalf("状态文件权限应为 0600，得到 %v", info.Mode().Perm())
		}
	}
}

func TestLoadTrimsAndAllowsEmptyList(t *testing.T) {
	k := newTestKey(t, "release-2026-12")
	// 签名覆盖的是去掉两端空白之后的值，清单里多写空白仍能通过验证。
	e := k.signEntry(t, sampleEntry())
	doc := signManifest(t, k, Manifest{Sequence: 1}, []Entry{e})
	doc.Releases[0].Platform = " android "
	doc.Releases[0].Version = " 0.2.0 "
	loaded, err := LoadAt(baseTime, writeDocument(t, doc), writeTrustFile(t, k), statePath(t))
	if err != nil {
		t.Fatalf("load: %v", err)
	}
	if loaded.Releases[0].Platform != "android" || loaded.Releases[0].Version != "0.2.0" {
		t.Fatalf("两端空白应去掉：%+v", loaded.Releases[0])
	}

	empty, err := LoadAt(baseTime, writeRawFile(t, "empty.json", []byte(`{"releases":[]}`)), "", "")
	if err != nil {
		t.Fatalf("空清单应被接受：%v", err)
	}
	if len(empty.Releases) != 0 || empty.Manifest != nil {
		t.Fatalf("空清单应返回 0 条且没有外层签名：%+v", empty)
	}
}

func TestLoadWithoutFile(t *testing.T) {
	doc, err := Load("   ", "", "")
	if err != nil {
		t.Fatalf("空路径表示还没有配置，不应报错：%v", err)
	}
	if doc != nil {
		t.Fatalf("空路径应返回 nil，得到 %+v", doc)
	}
	if _, err := Load(filepath.Join(t.TempDir(), "missing.json"), "", ""); err == nil {
		t.Fatal("文件不存在时应报错")
	}
}

func TestLoadRejectsBadManifest(t *testing.T) {
	k := newTestKey(t, "release-2026-12")
	trustPath := writeTrustFile(t, k)
	good := `{"platform":"android","version":"0.2.0","build":1,"url":"https://example.test/a.apk","sha256":"` + zeroSHA + `"}`
	cases := []struct {
		name string
		body string
	}{
		{"不是 JSON", "releases: android"},
		{"顶层多一段内容", `{"releases":[]} {}`},
		{"未知字段", `{"releases":[],"channel":"beta"}`},
		{"缺 platform", `{"releases":[{"version":"0.2.0","build":1,"url":"https://example.test/a.apk","sha256":"` + zeroSHA + `"}]}`},
		{"平台取值不是小写", `{"releases":[{"platform":"Android","version":"0.2.0","build":1,"url":"https://example.test/a.apk","sha256":"` + zeroSHA + `"}]}`},
		{"平台带空格以外的符号", `{"releases":[{"platform":"android/arm64","version":"0.2.0","build":1,"url":"https://example.test/a.apk","sha256":"` + zeroSHA + `"}]}`},
		{"缺 version", `{"releases":[{"platform":"android","build":1,"url":"https://example.test/a.apk","sha256":"` + zeroSHA + `"}]}`},
		{"版本名不是三段", `{"releases":[{"platform":"android","version":"0.4","build":1,"url":"https://example.test/a.apk","sha256":"` + zeroSHA + `"}]}`},
		{"版本名带 v 前缀", `{"releases":[{"platform":"android","version":"v0.4.0","build":1,"url":"https://example.test/a.apk","sha256":"` + zeroSHA + `"}]}`},
		{"最低版本名不是三段", `{"releases":[{"platform":"android","version":"0.4.0","build":1,"min_version":"0.4","url":"https://example.test/a.apk","sha256":"` + zeroSHA + `"}]}`},
		{"缺 sha256", `{"releases":[{"platform":"android","version":"0.2.0","build":1,"url":"https://example.test/a.apk"}]}`},
		{"缺 build", `{"releases":[{"platform":"android","version":"0.4.0","url":"https://example.test/a.apk","sha256":"` + zeroSHA + `"}]}`},
		{"build 是 0", `{"releases":[{"platform":"android","version":"0.4.0","build":0,"url":"https://example.test/a.apk","sha256":"` + zeroSHA + `"}]}`},
		{"负数 build", `{"releases":[{"platform":"android","version":"0.2.0","build":-1,"url":"https://example.test/a.apk","sha256":"` + zeroSHA + `"}]}`},
		{"负数 size", `{"releases":[{"platform":"android","version":"0.2.0","build":1,"url":"https://example.test/a.apk","sha256":"` + zeroSHA + `","size":-1}]}`},
		{"地址为空", `{"releases":[{"platform":"android","version":"0.2.0","build":1,"url":"","sha256":"` + zeroSHA + `"}]}`},
		{"地址没有主机", `{"releases":[{"platform":"android","version":"0.2.0","build":1,"url":"https:///a.apk","sha256":"` + zeroSHA + `"}]}`},
		{"地址协议不对", `{"releases":[{"platform":"android","version":"0.2.0","build":1,"url":"ftp://example.test/a.apk","sha256":"` + zeroSHA + `"}]}`},
		{"地址不是 https", `{"releases":[{"platform":"android","version":"0.2.0","build":1,"url":"http://example.test/a.apk","sha256":"` + zeroSHA + `"}]}`},
		{"哈希格式不对", `{"releases":[{"platform":"android","version":"0.2.0","build":1,"url":"https://example.test/a.apk","sha256":"abc"}]}`},
		{"签名格式不对", `{"releases":[{"platform":"android","version":"0.2.0","build":1,"url":"https://example.test/a.apk","sha256":"` + zeroSHA + `","signature":"not-base64"}]}`},
		{"平台重复", `{"releases":[` + good + `,` + good + `]}`},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			_, err := LoadAt(baseTime, writeRawFile(t, "releases.json", []byte(tc.body)), trustPath, statePath(t))
			if err == nil {
				t.Fatal("不合法的清单应当报错")
			}
		})
	}
}

func TestLoadErrorMessageNamesThePlatform(t *testing.T) {
	_, err := LoadAt(baseTime, writeRawFile(t, "releases.json",
		[]byte(`{"releases":[{"platform":"android","version":"0.2.0","build":1,"url":"ftp://x/a.apk"}]}`)), "", "")
	if err == nil {
		t.Fatal("应当报错")
	}
	if !strings.Contains(err.Error(), "android") {
		t.Fatalf("错误信息应指出是哪一条：%v", err)
	}
}

// TestUnsignedManifestStopsDistribution 守住旧版单层清单的口径：没有 manifest
// 时返回 ErrUnsignedManifest，配置层据此记警告并停止下发，不阻塞启动。
func TestUnsignedManifestStopsDistribution(t *testing.T) {
	k := newTestKey(t, "release-2026-12")
	e := k.signEntry(t, sampleEntry())
	doc := &Document{Releases: []Entry{e}}
	_, err := LoadAt(baseTime, writeDocument(t, doc), writeTrustFile(t, k), statePath(t))
	if !errors.Is(err, ErrUnsignedManifest) {
		t.Fatalf("没有 manifest 时应返回 ErrUnsignedManifest，得到 %v", err)
	}
}

func TestExpiredManifestStopsDistribution(t *testing.T) {
	k := newTestKey(t, "release-2026-12")
	e := k.signEntry(t, sampleEntry())
	doc := signManifest(t, k, Manifest{Sequence: 1, ValidUntil: baseTime.Add(-time.Minute).Format(time.RFC3339)}, []Entry{e})
	_, err := LoadAt(baseTime, writeDocument(t, doc), writeTrustFile(t, k), statePath(t))
	if !errors.Is(err, ErrExpiredManifest) {
		t.Fatalf("过期清单应返回 ErrExpiredManifest，得到 %v", err)
	}
}

func TestManifestReplayStopsDistribution(t *testing.T) {
	k := newTestKey(t, "release-2026-12")
	trustPath := writeTrustFile(t, k)
	state := statePath(t)

	first := sampleEntry()
	first.Build = 2
	first = k.signEntry(t, first)
	if _, err := LoadAt(baseTime, writeDocument(t, signManifest(t, k, Manifest{Sequence: 5}, []Entry{first})), trustPath, state); err != nil {
		t.Fatalf("第一次加载应通过：%v", err)
	}

	cases := []struct {
		name    string
		doc     *Document
		wantErr string
	}{
		{
			name: "序号回退",
			doc:  signManifest(t, k, Manifest{Sequence: 4}, []Entry{k.signEntry(t, first)}),
		},
		{
			name: "同序号内容不同",
			doc: func() *Document {
				e := first
				e.Version = "0.2.1"
				return signManifest(t, k, Manifest{Sequence: 5}, []Entry{k.signEntry(t, e)})
			}(),
		},
		{
			name: "构建号回退",
			doc: func() *Document {
				e := first
				e.Build = 1
				return signManifest(t, k, Manifest{Sequence: 6}, []Entry{k.signEntry(t, e)})
			}(),
		},
		{
			name: "同构建号哈希不同",
			doc: func() *Document {
				e := first
				e.SHA256 = testSHA('b')
				return signManifest(t, k, Manifest{Sequence: 6}, []Entry{k.signEntry(t, e)})
			}(),
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			_, err := LoadAt(baseTime, writeDocument(t, tc.doc), trustPath, state)
			if !errors.Is(err, ErrManifestReplay) {
				t.Fatalf("应返回 ErrManifestReplay，得到 %v", err)
			}
		})
	}

	// 正常前进的清单通过，并更新状态文件。
	next := first
	next.Build = 3
	next.SHA256 = testSHA('c')
	next = k.signEntry(t, next)
	if _, err := LoadAt(baseTime, writeDocument(t, signManifest(t, k, Manifest{Sequence: 6}, []Entry{next})), trustPath, state); err != nil {
		t.Fatalf("前进的清单应通过：%v", err)
	}
	data, err := os.ReadFile(state)
	if err != nil {
		t.Fatal(err)
	}
	var saved stateFile
	if err := json.Unmarshal(data, &saved); err != nil {
		t.Fatal(err)
	}
	if saved.Sequence != 6 || saved.Builds["android"].Build != 3 || saved.Builds["android"].SHA256 != testSHA('c') {
		t.Fatalf("状态文件没有前进：%+v", saved)
	}
}

func TestUntrustedManifestRefusesToLoad(t *testing.T) {
	k := newTestKey(t, "release-2026-12")
	trustPath := writeTrustFile(t, k)
	newDoc := func() *Document {
		e := k.signEntry(t, sampleEntry())
		return signManifest(t, k, Manifest{Sequence: 1}, []Entry{e})
	}
	cases := []struct {
		name   string
		mutate func(*Document)
	}{
		{"manifest 的 Ed25519 签名被改", func(d *Document) { d.Manifest.Signature = flipLastByte(t, d.Manifest.Signature) }},
		{"manifest 的 ML-DSA-65 签名被改", func(d *Document) { d.Manifest.MLDSASignature = flipLastByte(t, d.Manifest.MLDSASignature) }},
		{"记录的 Ed25519 签名被改", func(d *Document) { d.Releases[0].Signature = flipLastByte(t, d.Releases[0].Signature) }},
		{"记录的 ML-DSA-65 签名被改", func(d *Document) { d.Releases[0].MLDSASignature = flipLastByte(t, d.Releases[0].MLDSASignature) }},
		{"记录内容被改", func(d *Document) { d.Releases[0].SHA256 = testSHA('d') }},
		{"不认识的密钥编号", func(d *Document) { d.Manifest.KeyID = "release-2030-01" }},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			doc := newDoc()
			tc.mutate(doc)
			_, err := LoadAt(baseTime, writeDocument(t, doc), trustPath, statePath(t))
			if !errors.Is(err, ErrManifestUntrusted) {
				t.Fatalf("应返回 ErrManifestUntrusted，得到 %v", err)
			}
		})
	}
}

func TestEntryWithoutKeyIDTriesAllValidKeys(t *testing.T) {
	oldKey := newTestKey(t, "release-2026-12")
	nextKey := newTestKey(t, "release-2027-01")
	entries := []Entry{nextKey.signEntry(t, sampleEntry())}
	entries[0].KeyID = ""
	doc := signManifest(t, oldKey, Manifest{Sequence: 1}, entries)

	trustPath := writeTrustFile(t, oldKey, nextKey)
	if _, err := LoadAt(baseTime, writeDocument(t, doc), trustPath, statePath(t)); err != nil {
		t.Fatalf("条目没写 key_id 时应逐把尝试可信密钥：%v", err)
	}

	// 撤掉签发记录的那把密钥之后，逐把尝试也不能通过。
	revoked := baseTime.Add(-time.Hour)
	nextKey.revokedAt = &revoked
	if _, err := LoadAt(baseTime, writeDocument(t, doc), writeTrustFile(t, oldKey, nextKey), statePath(t)); !errors.Is(err, ErrManifestUntrusted) {
		t.Fatalf("撤销的密钥不应再能验证记录，得到 %v", err)
	}
}

func TestTrustedKeyWindowAndRevocation(t *testing.T) {
	cases := []struct {
		name  string
		setup func(*testKey)
	}{
		{"还没生效", func(k *testKey) { k.notBefore = baseTime.Add(time.Hour) }},
		{"已经过期", func(k *testKey) {
			k.notBefore = baseTime.Add(-2 * time.Hour)
			k.notAfter = baseTime.Add(-time.Hour)
		}},
		{"已经撤销", func(k *testKey) {
			revoked := baseTime.Add(-time.Minute)
			k.revokedAt = &revoked
		}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			k := newTestKey(t, "release-2026-12")
			e := k.signEntry(t, sampleEntry())
			doc := signManifest(t, k, Manifest{Sequence: 1}, []Entry{e})
			tc.setup(k)
			_, err := LoadAt(baseTime, writeDocument(t, doc), writeTrustFile(t, k), statePath(t))
			if !errors.Is(err, ErrManifestUntrusted) {
				t.Fatalf("应返回 ErrManifestUntrusted，得到 %v", err)
			}
		})
	}
}

func TestParseTrustFileRejectsBadFiles(t *testing.T) {
	k := newTestKey(t, "release-2026-12")
	good := k.trustKey()
	cases := []struct {
		name string
		body string
	}{
		{"不是 JSON", "keys: []"},
		{"未知字段", `{"keys":[],"extra":1}`},
		{"没有密钥", `{"keys":[]}`},
		{"缺 id", trustJSON(t, replace(good, func(k *TrustedKey) { k.ID = "" }))},
		{"id 重复", trustJSON(t, good, good)},
		{"缺 Ed25519 公钥", trustJSON(t, replace(good, func(k *TrustedKey) { k.Ed25519PublicKey = "" }))},
		{"Ed25519 公钥长度不对", trustJSON(t, replace(good, func(k *TrustedKey) {
			k.Ed25519PublicKey = base64.StdEncoding.EncodeToString([]byte("short"))
		}))},
		{"Ed25519 公钥不是 base64", trustJSON(t, replace(good, func(k *TrustedKey) { k.Ed25519PublicKey = "!!" }))},
		{"缺 ML-DSA 公钥", trustJSON(t, replace(good, func(k *TrustedKey) { k.MLDSAPublicKey = "" }))},
		{"ML-DSA 公钥长度不对", trustJSON(t, replace(good, func(k *TrustedKey) {
			k.MLDSAPublicKey = base64.StdEncoding.EncodeToString([]byte("short"))
		}))},
		{"缺 not_before", trustJSON(t, replace(good, func(k *TrustedKey) { k.NotBefore = "" }))},
		{"缺 not_after", trustJSON(t, replace(good, func(k *TrustedKey) { k.NotAfter = "" }))},
		{"时间不是 RFC3339", trustJSON(t, replace(good, func(k *TrustedKey) { k.NotBefore = "2026-12-01" }))},
		{"起点不早于终点", trustJSON(t, replace(good, func(k *TrustedKey) { k.NotAfter = k.NotBefore }))},
		{"撤销时间不是 RFC3339", trustJSON(t, replace(good, func(k *TrustedKey) { k.RevokedAt = "2027-06-01" }))},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := ParseTrustFile(writeRawFile(t, "trust.json", []byte(tc.body))); err == nil {
				t.Fatal("不合法的可信密钥文件应当报错")
			}
		})
	}

	// 合法的信任文件能读回并保留全部密钥。
	trust, err := ParseTrustFile(writeTrustFile(t, k))
	if err != nil {
		t.Fatalf("parse trust: %v", err)
	}
	if len(trust.Keys) != 1 || trust.Keys[0].ID != k.id || trust.Keys[0].ed25519Key == nil || trust.Keys[0].mlDsaKey == nil {
		t.Fatalf("可信密钥没有正确解析：%+v", trust.Keys)
	}
}

// replace 复制一份可信密钥再改字段，避免用例之间互相影响。
func replace(k TrustedKey, mutate func(*TrustedKey)) TrustedKey {
	mutate(&k)
	return k
}

// trustJSON 拼出可信密钥文件的 JSON。
func trustJSON(t *testing.T, keys ...TrustedKey) string {
	t.Helper()
	data, err := json.Marshal(TrustFile{Keys: keys})
	if err != nil {
		t.Fatalf("marshal trust: %v", err)
	}
	return string(data)
}

func TestManifestMissingEntrySignatureNamesThePlatform(t *testing.T) {
	k := newTestKey(t, "release-2026-12")
	e := k.signEntry(t, sampleEntry())
	e.MLDSASignature = ""
	doc := signManifest(t, k, Manifest{Sequence: 1}, []Entry{e})
	_, err := ParseFile(writeDocument(t, doc))
	if err == nil || !strings.Contains(err.Error(), "android") || !strings.Contains(err.Error(), "ml_dsa_signature") {
		t.Fatalf("缺少条目 ML-DSA 签名时应指出平台，得到 %v", err)
	}
}

func TestLoadRequiresTrustAndStateFiles(t *testing.T) {
	k := newTestKey(t, "release-2026-12")
	e := k.signEntry(t, sampleEntry())
	doc := signManifest(t, k, Manifest{Sequence: 1}, []Entry{e})
	path := writeDocument(t, doc)
	if _, err := LoadAt(baseTime, path, "", statePath(t)); err == nil {
		t.Fatal("缺少可信密钥文件时应报错")
	}
	if _, err := LoadAt(baseTime, path, writeTrustFile(t, k), ""); err == nil {
		t.Fatal("缺少状态文件时应报错")
	}
}

func TestLoadIsIdempotentForSameManifest(t *testing.T) {
	k := newTestKey(t, "release-2026-12")
	e := k.signEntry(t, sampleEntry())
	doc := signManifest(t, k, Manifest{Sequence: 3}, []Entry{e})
	path := writeDocument(t, doc)
	trustPath := writeTrustFile(t, k)
	state := statePath(t)
	for i := 0; i < 2; i++ {
		if _, err := LoadAt(baseTime, path, trustPath, state); err != nil {
			t.Fatalf("第 %d 次加载同一份清单应通过：%v", i+1, err)
		}
	}
}
