package retention

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"
)

func newTestService(store Store, secret string) *Service {
	svc := NewService(store, []byte(secret), time.UTC)
	svc.now = func() time.Time { return time.Date(2026, 11, 18, 10, 0, 0, 0, time.UTC) }
	return svc
}

func TestHashInstallIsStableAndSecretBound(t *testing.T) {
	store := OpenTestStore(t, "u1", "user-1")
	first := newTestService(store, "a")
	second := newTestService(store, "b")

	const id = "0f8fad5b-d9cb-469f-a165-70867728950e"
	h1, err := first.hashInstall(id)
	if err != nil {
		t.Fatalf("hash: %v", err)
	}
	if len(h1) != 64 {
		t.Fatalf("哈希应为 64 位十六进制，得到 %q", h1)
	}
	again, _ := first.hashInstall(" " + id + " ")
	if again != h1 {
		t.Fatalf("两端空白应去掉且同一标识哈希稳定：%q %q", h1, again)
	}
	other, _ := second.hashInstall(id)
	if other == h1 {
		t.Fatal("换一个密钥应当得到不同的哈希，否则重启后无法区分新旧")
	}
}

func TestHashInstallRejectsUnsafeCharacters(t *testing.T) {
	svc := newTestService(OpenTestStore(t, "u1", "user-1"), "a")
	for _, id := range []string{
		"short",
		strings.Repeat("a", maxInstallRunes+1),
		"0f8fad5b d9cb 469f a165 70867728950e",
		"0f8fad5b-d9cb-469f-a165-70867728950e;drop",
		"安装标识安装标识安装标识安装标识",
	} {
		if _, err := svc.hashInstall(id); !errors.Is(err, ErrInvalid) {
			t.Fatalf("%q 应当被拒绝，得到 %v", id, err)
		}
	}
}

func TestRecordInstallUsesServerDay(t *testing.T) {
	store := OpenTestStore(t, "u1", "user-1")
	svc := newTestService(store, "a")
	ping := Ping{InstallID: "0f8fad5b-d9cb-469f-a165-70867728950e"}
	if err := svc.RecordInstall(context.Background(), ping); err != nil {
		t.Fatalf("record: %v", err)
	}
	// 日期由服务端的 now 与配置时区决定，客户端不带日期。
	if got := store.count(t, "SELECT count(*) FROM install_active"); got != 1 {
		t.Fatalf("应只保存一行，得到 %d", got)
	}
	if got := store.count(t, "SELECT count(*) FROM device_active"); got != 1 {
		t.Fatalf("未登录活跃同时写入全设备日活一行，得到 %d", got)
	}
	var key [2]string
	if err := store.SQL.QueryRow(t.Context(), "SELECT install_hash,day::text FROM install_active").Scan(&key[0], &key[1]); err != nil {
		t.Fatal(err)
	}
	if key[1] != "2026-11-18" {
		t.Fatalf("应记在服务端自然日 2026-11-18，得到 %q", key[1])
	}
	if svc.today() != "2026-11-18" {
		t.Fatalf("today = %q", svc.today())
	}
}

func TestRecordDeviceUsesServerDayAndSkipsAnonymousAndUserActive(t *testing.T) {
	store := OpenTestStore(t, "u1", "user-1")
	svc := newTestService(store, "a")
	ping := Ping{
		InstallID:  "0f8fad5b-d9cb-469f-a165-70867728950e",
		AppVersion: "0.5.0-dev+7",
		Platform:   "android",
		Features:   []string{"ai_chat"},
	}
	for i := 0; i < 2; i++ {
		if err := svc.RecordDevice(context.Background(), ping); err != nil {
			t.Fatalf("record device: %v", err)
		}
	}
	var version, platform, day string
	if err := store.SQL.QueryRow(t.Context(),
		"SELECT app_version, platform, day::text FROM device_active").Scan(&version, &platform, &day); err != nil {
		t.Fatal(err)
	}
	if version != "0.5.0-dev+7" || platform != "android" || day != "2026-11-18" {
		t.Fatalf("登录设备活跃字段不对：%q %q %q", version, platform, day)
	}
	if got := store.count(t, "SELECT count(*) FROM device_active"); got != 1 {
		t.Fatalf("重复上报应只留一行全设备日活，得到 %d", got)
	}
	if got := store.count(t, "SELECT count(*) FROM install_feature_active"); got != 1 {
		t.Fatalf("登录设备功能位应只留一行，得到 %d", got)
	}
	if got := store.count(t, "SELECT count(*) FROM install_active"); got != 0 {
		t.Fatalf("登录设备不应写匿名活跃，得到 %d", got)
	}
	if got := store.count(t, "SELECT count(*) FROM user_active"); got != 0 {
		t.Fatalf("遥测不应写账号活跃，得到 %d", got)
	}
}

func TestDayWindowUsesConfiguredLocation(t *testing.T) {
	loc := time.FixedZone("UTC+8", 8*60*60)
	svc := NewService(nil, []byte("a"), loc)
	svc.now = func() time.Time { return time.Date(2026, 11, 18, 16, 30, 0, 0, time.UTC) }

	day, remaining := svc.dayWindow()
	if day != "2026-11-19" {
		t.Fatalf("day = %q", day)
	}
	// 本地时间是 11-19 00:30，距离 11-20 00:00 还有 23 小时 30 分。
	if remaining != 23*time.Hour+30*time.Minute {
		t.Fatalf("remaining = %s", remaining)
	}
}

func TestPruneRemovesOnlyRowsOutsideKeepWindow(t *testing.T) {
	store := OpenTestStore(t, "u1", "user-1")
	svc := newTestService(store, "a")
	ctx := context.Background()
	if err := store.MarkInstallActive(ctx, "old", "2026-05-01"); err != nil {
		t.Fatalf("seed old: %v", err)
	}
	if err := store.MarkInstallActive(ctx, "fresh", "2026-11-18"); err != nil {
		t.Fatalf("seed fresh: %v", err)
	}
	if err := store.MarkInstallActive(ctx, "edge", "2026-05-22"); err != nil {
		t.Fatalf("seed edge: %v", err)
	}

	if err := svc.Prune(ctx); err != nil {
		t.Fatalf("prune: %v", err)
	}
	if got := store.count(t, "SELECT count(*) FROM install_active"); got != 2 {
		t.Fatalf("保留期外的一行应被删除，留下 2 行，得到 %d", got)
	}
	if store.hasDay(t, "installs", "old", "2026-05-01") {
		t.Fatal("2026-05-01 应被删除")
	}
	// 2026-11-18 往前 180 天是 2026-05-22，等于起点的那一天保留。
	if !store.hasDay(t, "installs", "edge", "2026-05-22") {
		t.Fatal("保留期起点当天不应被删除")
	}
}

func TestPruneRemovesUserActiveAfterKeepWindow(t *testing.T) {
	store := OpenTestStore(t, "u1", "user-1")
	svc := newTestService(store, "a")
	ctx := context.Background()
	// 2026-11-18 往前 400 天是 2025-10-14。
	if err := store.MarkUserActive(ctx, "u1", "2025-10-13"); err != nil {
		t.Fatalf("seed old: %v", err)
	}
	if err := store.MarkUserActive(ctx, "u1", "2025-10-14"); err != nil {
		t.Fatalf("seed edge: %v", err)
	}
	if err := store.MarkUserActive(ctx, "u1", "2026-11-18"); err != nil {
		t.Fatalf("seed fresh: %v", err)
	}

	if err := svc.Prune(ctx); err != nil {
		t.Fatalf("prune: %v", err)
	}
	if got := store.count(t, "SELECT count(*) FROM user_active"); got != 2 {
		t.Fatalf("保留期外的一行应被删除，留下 2 行，得到 %d", got)
	}
	if store.hasDay(t, "users", "u1", "2025-10-13") {
		t.Fatal("2025-10-13 应被删除")
	}
	if !store.hasDay(t, "users", "u1", "2025-10-14") {
		t.Fatal("保留期起点当天不应被删除")
	}
}

func TestPruneRemovesFeatureRowsAfterKeepWindow(t *testing.T) {
	store := OpenTestStore(t, "u1", "user-1")
	svc := newTestService(store, "a")
	ctx := context.Background()
	for _, day := range []string{"2026-05-21", "2026-05-22", "2026-11-18"} {
		if err := store.RecordInstallActive(ctx, "h", day, "", "", []string{"library"}); err != nil {
			t.Fatalf("seed feature %s: %v", day, err)
		}
	}
	if err := svc.Prune(ctx); err != nil {
		t.Fatalf("prune: %v", err)
	}
	if got := store.count(t, "SELECT count(*) FROM install_feature_active"); got != 2 {
		t.Fatalf("功能表应只留保留期内两行，得到 %d", got)
	}
	if got := store.count(t, "SELECT count(*) FROM install_feature_active WHERE day='2026-05-22'"); got != 1 {
		t.Fatalf("保留期起点当天不应删除，得到 %d", got)
	}
	if got := store.count(t, "SELECT count(*) FROM device_active"); got != 2 {
		t.Fatalf("全设备日活应只留保留期内两行，得到 %d", got)
	}
	if got := store.count(t, "SELECT count(*) FROM device_active WHERE day='2026-05-22'"); got != 1 {
		t.Fatalf("全设备日活保留期起点当天不应删除，得到 %d", got)
	}
}

func TestRecordUserActiveWritesOncePerDay(t *testing.T) {
	store := OpenTestStore(t, "u1", "user-1")
	svc := newTestService(store, "a")
	ctx := context.Background()

	for i := 0; i < 3; i++ {
		if err := svc.RecordUserActive(ctx, "u1"); err != nil {
			t.Fatalf("record: %v", err)
		}
	}
	if got := store.count(t, "SELECT count(*) FROM user_active"); got != 1 {
		t.Fatalf("同一天应只写一行，得到 %d", got)
	}

	svc.now = func() time.Time { return time.Date(2026, 11, 19, 8, 0, 0, 0, time.UTC) }
	if err := svc.RecordUserActive(ctx, "u1"); err != nil {
		t.Fatalf("record next day: %v", err)
	}
	if got := store.count(t, "SELECT count(*) FROM user_active"); got != 2 {
		t.Fatalf("第二天应再写一行，得到 %d", got)
	}
}

func TestRecordUserActiveRetriesAfterStoreFailure(t *testing.T) {
	store := &sometimesFailingStore{TestStore: OpenTestStore(t, "u1", "user-1")}
	svc := NewService(store, []byte("a"), time.UTC)
	ctx := context.Background()
	if err := svc.RecordUserActive(ctx, "u1"); err == nil {
		t.Fatal("第一次写失败应返回错误")
	}
	// 失败不缓存，下一次请求会再试并成功。
	if err := svc.RecordUserActive(ctx, "u1"); err != nil {
		t.Fatalf("第二次应成功：%v", err)
	}
}

// sometimesFailingStore 第一次写用户活跃时失败，之后成功。
type sometimesFailingStore struct {
	*TestStore
	failed bool
}

func (s *sometimesFailingStore) MarkUserActive(ctx context.Context, userID, day string) error {
	if !s.failed {
		s.failed = true
		return errors.New("db down")
	}
	return s.TestStore.MarkUserActive(ctx, userID, day)
}
