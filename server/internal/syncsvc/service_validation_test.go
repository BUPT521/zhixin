package syncsvc

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
)

// stubStore 是 Service 的存储替身：正常路径返回预置结果，异常路径由用例注入，
// 并把收到的参数记下来供断言。嵌入的 Store 为 nil，没有替换的方法被调用时会 panic，
// 提醒补桩。
type stubStore struct {
	Store

	state    State
	stateErr error

	pushResult PushResult
	pushErr    error
	pushUser   string
	pushGen    int64
	pushRows   []RowInput
	pushDevice string

	pullPage   PullPage
	pullErr    error
	pullUser   string
	pullAfter  int64
	pullGen    int64
	pullLimit  int
	pullBudget int64

	rbResult RebaselineResult
	rbErr    error
	rbExpect State
	rbRows   []RowInput
	rbDevice string

	startSession RebaselineSession
	startErr     error
	startExpect  State
	startExpires time.Time

	chunkResult RebaselineChunk
	chunkErr    error
	chunkUser   string
	chunkID     string
	chunkRows   []RowInput
	chunkNow    time.Time

	commitResult RebaselineResult
	commitErr    error
	commitUser   string
	commitID     string
	commitDevice string
	commitNow    time.Time

	expired    int64
	expiredErr error
	expiredAt  time.Time

	devices      []Device
	devicesErr   error
	devicesLimit int

	renameResult Device
	renameErr    error
	renameUser   string
	renameID     string
	renameAlias  string

	touches  []touchCall
	touchErr error

	resets   []string
	resetErr error

	orphans       []OrphanedAttachment
	orphansErr    error
	orphanBefore  time.Time
	orphanLimit   int
	reclaimed     []string
	reclaimErr    error
	reclaimBefore time.Time
	// onReclaim 在单条回收之前调用，供用例模拟回收中途上下文结束。
	onReclaim func()

	mu          sync.Mutex
	expiredRuns int
	orphanCalls int
}

type touchCall struct {
	UserID        string
	DeviceID      string
	Position      int64
	Generation    int64
	SchemaVersion int
}

func (s *stubStore) State(context.Context, string) (State, error) { return s.state, s.stateErr }

func (s *stubStore) Push(_ context.Context, userID string, clientGen int64, rows []RowInput, deviceID string) (PushResult, error) {
	s.pushUser, s.pushGen, s.pushRows, s.pushDevice = userID, clientGen, rows, deviceID
	return s.pushResult, s.pushErr
}

func (s *stubStore) PullPage(_ context.Context, userID string, afterSeq, clientGen int64, limit int, maxBytes int64) (PullPage, error) {
	s.pullUser, s.pullAfter, s.pullGen, s.pullLimit, s.pullBudget = userID, afterSeq, clientGen, limit, maxBytes
	return s.pullPage, s.pullErr
}

func (s *stubStore) Rebaseline(_ context.Context, _ string, expected State, rows []RowInput, deviceID string) (RebaselineResult, error) {
	s.rbExpect, s.rbRows, s.rbDevice = expected, rows, deviceID
	return s.rbResult, s.rbErr
}

func (s *stubStore) RebaselineStart(_ context.Context, _ string, expected State, expiresAt time.Time) (RebaselineSession, error) {
	s.startExpect, s.startExpires = expected, expiresAt
	return s.startSession, s.startErr
}

func (s *stubStore) RebaselineChunk(_ context.Context, userID, sessionID string, rows []RowInput, now time.Time) (RebaselineChunk, error) {
	s.chunkUser, s.chunkID, s.chunkRows, s.chunkNow = userID, sessionID, rows, now
	return s.chunkResult, s.chunkErr
}

func (s *stubStore) RebaselineCommit(_ context.Context, userID, sessionID, deviceID string, now time.Time) (RebaselineResult, error) {
	s.commitUser, s.commitID, s.commitDevice, s.commitNow = userID, sessionID, deviceID, now
	return s.commitResult, s.commitErr
}

func (s *stubStore) DeleteExpiredRebaselineSessions(_ context.Context, now time.Time) (int64, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.expiredRuns++
	s.expiredAt = now
	return s.expired, s.expiredErr
}

func (s *stubStore) Reset(_ context.Context, userID string) error {
	s.resets = append(s.resets, userID)
	return s.resetErr
}

func (s *stubStore) TouchDevice(_ context.Context, userID, deviceID string, position, generation int64, schemaVersion int) error {
	s.touches = append(s.touches, touchCall{userID, deviceID, position, generation, schemaVersion})
	return s.touchErr
}

func (s *stubStore) Devices(_ context.Context, _ string, limit int) ([]Device, error) {
	s.devicesLimit = limit
	return s.devices, s.devicesErr
}

func (s *stubStore) RenameDevice(_ context.Context, userID, deviceID, alias string) (Device, error) {
	s.renameUser, s.renameID, s.renameAlias = userID, deviceID, alias
	return s.renameResult, s.renameErr
}

func (s *stubStore) UnreferencedAttachmentsBefore(_ context.Context, before time.Time, limit int) ([]OrphanedAttachment, error) {
	s.mu.Lock()
	s.orphanCalls++
	s.mu.Unlock()
	s.orphanBefore, s.orphanLimit = before, limit
	return s.orphans, s.orphansErr
}

func (s *stubStore) ReclaimUnreferencedAttachment(_ context.Context, userID, sha string, before time.Time) error {
	if s.onReclaim != nil {
		s.onReclaim()
	}
	s.reclaimBefore = before
	if s.reclaimErr != nil {
		return s.reclaimErr
	}
	s.mu.Lock()
	s.reclaimed = append(s.reclaimed, userID+"/"+sha)
	s.mu.Unlock()
	return nil
}

// expiredAt 由 DeleteExpiredRebaselineSessions 记录，供 PruneLoop 用例核对截止时刻。
// 单独放在结构体末尾以避开上面字段对齐的阅读干扰。
func (s *stubStore) expiredAtTime() time.Time {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.expiredAt
}

func (s *stubStore) reclaimCount() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.reclaimed)
}

func (s *stubStore) orphanCallCount() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.orphanCalls
}

func newStubService(st Store) *Service {
	return NewService(st, 2, 43).SetLogger(slog.New(slog.NewTextHandler(io.Discard, nil)))
}

func stubRow(now time.Time) api.SyncRowInput {
	return api.SyncRowInput{TableName: api.Tag, RowId: "g1", UpdatedAt: now, Payload: rawPayload(`{"id":"g1"}`)}
}

// TestServicePushRejectsInvalidBatch 核对推送在交给存储之前就拒绝请求形状不对的
// 批次：世代为负、空批次、超过 200 行、单行字段不合法与单行载荷超上限，且被拒绝的
// 请求不触达存储。
func TestServicePushRejectsInvalidBatch(t *testing.T) {
	now := time.Date(2026, 12, 20, 8, 0, 0, 0, time.UTC)
	tooMany := make([]api.SyncRowInput, MaxPushRows+1)
	for i := range tooMany {
		tooMany[i] = stubRow(now)
	}
	oversized := stubRow(now)
	oversized.Payload = rawPayload(`{"x":"` + strings.Repeat("a", MaxRowBytes) + `"}`)
	cases := []struct {
		name string
		gen  int64
		rows []api.SyncRowInput
		want error
	}{
		{"世代为负", -1, []api.SyncRowInput{stubRow(now)}, ErrInvalid},
		{"空批次", 1, nil, ErrInvalid},
		{"超过单批行数上限", 1, tooMany, ErrInvalid},
		{"未知表名", 1, []api.SyncRowInput{{TableName: "unknown", RowId: "r1", UpdatedAt: now, Payload: rawPayload(`{}`)}}, ErrInvalid},
		{"活跃行缺载荷", 1, []api.SyncRowInput{{TableName: api.Tag, RowId: "r1", UpdatedAt: now}}, ErrInvalid},
		{"单行载荷超上限", 1, []api.SyncRowInput{oversized}, ErrPushTooLarge},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			st := &stubStore{}
			svc := newStubService(st)
			if _, err := svc.Push(context.Background(), "u1", tc.gen, tc.rows, "dev"); !errors.Is(err, tc.want) {
				t.Fatalf("应返回 %v，得到 %v", tc.want, err)
			}
			if st.pushRows != nil {
				t.Fatalf("被拒绝的批次不应交给存储：%+v", st.pushRows)
			}
		})
	}
}

// TestServicePushDelegatesNormalizedRows 核对通过校验之后交给存储的是规范化之后的
// 行：主键去掉首尾空白、时间截断到微秒、墓碑载荷清空，设备与世代原样传递。
func TestServicePushDelegatesNormalizedRows(t *testing.T) {
	now := time.Date(2026, 12, 20, 8, 0, 0, 123456789, time.UTC)
	live := api.SyncRowInput{TableName: api.Tag, RowId: "  g1  ", UpdatedAt: now, Payload: rawPayload(` {"id":"g1"} `)}
	deleted := now.Add(time.Minute)
	tomb := api.SyncRowInput{TableName: api.Memory, RowId: "m1", UpdatedAt: deleted, DeletedAt: &deleted, Payload: rawPayload(`{"id":"m1"}`)}
	st := &stubStore{pushResult: PushResult{Head: 2, Generation: 1, Results: []PushRowResult{{TableName: api.Tag, RowID: "g1", Applied: true, ServerSeq: 1}}}}
	svc := newStubService(st)
	res, err := svc.Push(context.Background(), "u1", 1, []api.SyncRowInput{live, tomb}, " dev-1 ")
	if err != nil {
		t.Fatalf("推送失败：%v", err)
	}
	if res.Head != 2 || len(res.Results) != 1 || !res.Results[0].Applied {
		t.Fatalf("推送结果应原样返回：%+v", res)
	}
	if st.pushUser != "u1" || st.pushGen != 1 || st.pushDevice != " dev-1 " {
		t.Fatalf("账号、世代与设备应原样传给存储：%q %d %q", st.pushUser, st.pushGen, st.pushDevice)
	}
	if len(st.pushRows) != 2 {
		t.Fatalf("应传给存储两行，得到 %d", len(st.pushRows))
	}
	if got := st.pushRows[0]; got.RowID != "g1" || !got.UpdatedAt.Equal(now.Truncate(time.Microsecond)) || string(got.Payload) != `{"id":"g1"}` {
		t.Fatalf("活跃行应裁剪主键、截断时间并保留载荷：%+v %s", got, got.Payload)
	}
	if got := st.pushRows[1]; got.Payload != nil || got.DeletedAt == nil {
		t.Fatalf("墓碑行应清空载荷并保留删除时间：%+v", got)
	}
}

// TestServicePullValidatesCursorAndPageSize 核对拉取参数边界：游标与世代不能为负，
// 页大小取 1 到 1000；非法参数不触达存储。
func TestServicePullValidatesCursorAndPageSize(t *testing.T) {
	neg1, neg2 := int64(-1), int64(-2)
	zero, over, max := 0, MaxPull+1, MaxPull
	cases := []struct {
		name    string
		after   *int64
		gen     *int64
		limit   *int
		wantErr bool
	}{
		{"游标为负", &neg1, nil, nil, true},
		{"世代为负", nil, &neg2, nil, true},
		{"页大小为 0", nil, nil, &zero, true},
		{"页大小超过上限", nil, nil, &over, true},
		{"缺省参数", nil, nil, nil, false},
		{"页大小取上限", nil, nil, &max, false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			st := &stubStore{}
			svc := newStubService(st)
			if _, err := svc.Pull(context.Background(), "u1", tc.after, tc.gen, tc.limit); tc.wantErr {
				if !errors.Is(err, ErrInvalid) {
					t.Fatalf("应返回 ErrInvalid，得到 %v", err)
				}
				if st.pullLimit != 0 {
					t.Fatal("非法参数不应触达存储")
				}
				return
			} else if err != nil {
				t.Fatalf("拉取失败：%v", err)
			}
		})
	}
}

// TestServicePullUsesPageBudget 核对缺省页大小 200、字节预算默认 4 MiB，并且
// SetMaxPullBytes 把预算夹在单行 2 MiB 与 32 MiB 之间。
func TestServicePullUsesPageBudget(t *testing.T) {
	after, gen := int64(7), int64(3)
	limit := 25
	for _, tc := range []struct {
		name       string
		set        func(*Service)
		wantBudget int64
	}{
		{"默认预算", func(*Service) {}, DefaultPullBytes},
		{"小于单行时按单行抬到下限", func(s *Service) { s.SetMaxPullBytes(1) }, MaxRowBytes + 512},
		{"超过上限时按上限", func(s *Service) { s.SetMaxPullBytes(100 << 20) }, MaxPullBytes},
		{"非正值忽略", func(s *Service) { s.SetMaxPullBytes(0) }, DefaultPullBytes},
	} {
		t.Run(tc.name, func(t *testing.T) {
			st := &stubStore{}
			svc := newStubService(st)
			tc.set(svc)
			if _, err := svc.Pull(context.Background(), "u1", &after, &gen, &limit); err != nil {
				t.Fatalf("拉取失败：%v", err)
			}
			if st.pullAfter != 7 || st.pullGen != 3 || st.pullLimit != 25 || st.pullBudget != tc.wantBudget {
				t.Fatalf("存储收到的参数不符：after=%d gen=%d limit=%d budget=%d", st.pullAfter, st.pullGen, st.pullLimit, st.pullBudget)
			}
		})
	}
}

// TestServiceRebaselineValidatesConfirmationAndRows 核对单步重基线的请求形状：
// 世代至少为 1、头游标非负、行清单不能缺省、行数不超过 50000；通过之后把确认的
// 世代与头游标交给存储。
func TestServiceRebaselineValidatesConfirmationAndRows(t *testing.T) {
	now := time.Date(2026, 12, 20, 9, 0, 0, 0, time.UTC)
	tooMany := make([]api.SyncRowInput, MaxRebaselineRows+1)
	for i := range tooMany {
		tooMany[i] = stubRow(now)
	}
	for _, tc := range []struct {
		name     string
		expected State
		rows     []api.SyncRowInput
	}{
		{"世代为 0", State{Generation: 0, Head: 0}, []api.SyncRowInput{}},
		{"头游标为负", State{Generation: 1, Head: -1}, []api.SyncRowInput{}},
		{"行清单缺省", State{Generation: 1, Head: 0}, nil},
		{"行数超过上限", State{Generation: 1, Head: 0}, tooMany},
	} {
		t.Run(tc.name, func(t *testing.T) {
			st := &stubStore{}
			svc := newStubService(st)
			if _, err := svc.Rebaseline(context.Background(), "u1", tc.expected, tc.rows, "dev"); !errors.Is(err, ErrInvalid) {
				t.Fatalf("应返回 ErrInvalid，得到 %v", err)
			}
			if st.rbRows != nil {
				t.Fatal("被拒绝的重基线不应触达存储")
			}
		})
	}

	st := &stubStore{rbResult: RebaselineResult{Head: 2, Generation: 2}}
	svc := newStubService(st)
	res, err := svc.Rebaseline(context.Background(), "u1", State{Generation: 1, Head: 1},
		[]api.SyncRowInput{stubRow(now)}, "dev-1")
	if err != nil || res.Generation != 2 || res.Head != 2 {
		t.Fatalf("重基线结果：%+v %v", res, err)
	}
	if st.rbExpect.Generation != 1 || st.rbExpect.Head != 1 || st.rbDevice != "dev-1" || len(st.rbRows) != 1 {
		t.Fatalf("确认值与设备应交给存储：%+v %q %d", st.rbExpect, st.rbDevice, len(st.rbRows))
	}
}

// TestServiceRebaselineStartSetsLimitsAndTTL 核对暂存会话的有效期为一小时、
// 响应带回 50000 行与 32 MiB 上限；请求形状不合法时直接拒绝。
func TestServiceRebaselineStartSetsLimitsAndTTL(t *testing.T) {
	for _, tc := range []struct {
		name     string
		expected State
	}{
		{"世代为 0", State{Generation: 0, Head: 0}},
		{"头游标为负", State{Generation: 1, Head: -1}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			st := &stubStore{}
			svc := newStubService(st)
			if _, err := svc.RebaselineStart(context.Background(), "u1", tc.expected); !errors.Is(err, ErrInvalid) {
				t.Fatalf("应返回 ErrInvalid，得到 %v", err)
			}
			if !st.startExpires.IsZero() {
				t.Fatal("被拒绝的请求不应触达存储")
			}
		})
	}

	now := time.Date(2026, 12, 20, 10, 0, 0, 0, time.UTC)
	st := &stubStore{startSession: RebaselineSession{SessionID: "session-1"}}
	svc := newStubService(st).SetClock(func() time.Time { return now })
	session, err := svc.RebaselineStart(context.Background(), "u1", State{Generation: 1, Head: 4})
	if err != nil {
		t.Fatalf("建立暂存会话失败：%v", err)
	}
	if session.MaxRows != MaxRebaselineRows || session.MaxBytes != MaxRebaselineBytes {
		t.Fatalf("响应应带回上限：%+v", session)
	}
	if !st.startExpires.Equal(now.Add(RebaselineSessionTTL)) {
		t.Fatalf("有效期为 %v，得到截止 %v", RebaselineSessionTTL, st.startExpires)
	}
	if st.startExpect.Generation != 1 || st.startExpect.Head != 4 {
		t.Fatalf("确认值应交给存储：%+v", st.startExpect)
	}
}

// TestServiceRebaselineChunkValidatesBlock 核对单块边界：会话编号不能为空、单块
// 至少一行、单块行数不超过 2000、序列化后不超过 16 MiB；超限按块过大结束，行内容
// 不合法按无效请求结束。
func TestServiceRebaselineChunkValidatesBlock(t *testing.T) {
	now := time.Date(2026, 12, 20, 11, 0, 0, 0, time.UTC)
	tooMany := make([]api.SyncRowInput, MaxRebaselineChunkRows+1)
	for i := range tooMany {
		tooMany[i] = stubRow(now)
	}
	oversized := make([]api.SyncRowInput, 9)
	big := `{"content":"` + strings.Repeat("x", MaxRowBytes-64) + `"}`
	for i := range oversized {
		row := stubRow(now)
		row.Payload = rawPayload(big)
		oversized[i] = row
	}
	cases := []struct {
		name      string
		sessionID string
		rows      []api.SyncRowInput
		want      error
	}{
		{"会话编号为空白", "  ", []api.SyncRowInput{stubRow(now)}, ErrInvalid},
		{"空块", "session-1", nil, ErrInvalid},
		{"超过单块行数上限", "session-1", tooMany, ErrRebaselineChunkTooLarge},
		{"超过单块字节上限", "session-1", oversized, ErrRebaselineChunkTooLarge},
		{"行内容不合法", "session-1", []api.SyncRowInput{{TableName: api.Tag, RowId: "r1", UpdatedAt: now}}, ErrInvalid},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			st := &stubStore{}
			svc := newStubService(st)
			if _, err := svc.RebaselineChunk(context.Background(), "u1", tc.sessionID, tc.rows); !errors.Is(err, tc.want) {
				t.Fatalf("应返回 %v，得到 %v", tc.want, err)
			}
			if !st.chunkNow.IsZero() {
				t.Fatal("被拒绝的块不应触达存储")
			}
		})
	}

	st := &stubStore{chunkResult: RebaselineChunk{ReceivedRows: 3, ReceivedBytes: 128}}
	svc := newStubService(st).SetClock(func() time.Time { return now })
	res, err := svc.RebaselineChunk(context.Background(), "u1", "session-1", []api.SyncRowInput{stubRow(now)})
	if err != nil || res.ReceivedRows != 3 || res.ReceivedBytes != 128 {
		t.Fatalf("分块结果：%+v %v", res, err)
	}
	if st.chunkUser != "u1" || st.chunkID != "session-1" || !st.chunkNow.Equal(now) || len(st.chunkRows) != 1 {
		t.Fatalf("账号、会话与时钟应交给存储：%q %q %v %d", st.chunkUser, st.chunkID, st.chunkNow, len(st.chunkRows))
	}
}

// TestServiceRebaselineCommitRequiresSession 核对提交必须有会话编号，通过之后把
// 设备与当前时钟交给存储。
func TestServiceRebaselineCommitRequiresSession(t *testing.T) {
	st := &stubStore{}
	svc := newStubService(st)
	if _, err := svc.RebaselineCommit(context.Background(), "u1", "  ", "dev"); !errors.Is(err, ErrInvalid) {
		t.Fatalf("空白会话编号应返回 ErrInvalid，得到 %v", err)
	}
	if st.commitID != "" {
		t.Fatal("被拒绝的提交不应触达存储")
	}

	now := time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)
	st = &stubStore{commitResult: RebaselineResult{Head: 5, Generation: 2}}
	svc = newStubService(st).SetClock(func() time.Time { return now })
	res, err := svc.RebaselineCommit(context.Background(), "u1", "session-1", "dev-1")
	if err != nil || res.Head != 5 || res.Generation != 2 {
		t.Fatalf("提交结果：%+v %v", res, err)
	}
	if st.commitUser != "u1" || st.commitID != "session-1" || st.commitDevice != "dev-1" || !st.commitNow.Equal(now) {
		t.Fatalf("提交参数不符合预期：%q %q %q %v", st.commitUser, st.commitID, st.commitDevice, st.commitNow)
	}
}

// TestServiceDeleteExpiredRebaselineSessions 核对过期会话清理按 UTC 当前时刻交给
// 存储，删除条数原样返回，存储失败原样上抛。
func TestServiceDeleteExpiredRebaselineSessions(t *testing.T) {
	now := time.Date(2026, 12, 20, 13, 0, 0, 0, time.UTC)
	st := &stubStore{expired: 4}
	svc := newStubService(st).SetClock(func() time.Time { return now })
	removed, err := svc.DeleteExpiredRebaselineSessions(context.Background())
	if err != nil || removed != 4 {
		t.Fatalf("清理结果：%d %v", removed, err)
	}
	if got := st.expiredAtTime(); !got.Equal(now) {
		t.Fatalf("应按 UTC 当前时刻清理，得到 %v", got)
	}

	boom := errors.New("prune failed")
	st = &stubStore{expiredErr: boom}
	if _, err := newStubService(st).DeleteExpiredRebaselineSessions(context.Background()); !errors.Is(err, boom) {
		t.Fatalf("存储失败应上抛，得到 %v", err)
	}
}

// TestServiceTouchDeviceNormalizesArguments 核对设备名册的参数边界：设备标识
// 不能为空或超过 64 字节，负位置归零，推进游标时须有世代，上报版本须与服务端一致。
func TestServiceTouchDeviceNormalizesArguments(t *testing.T) {
	cases := []struct {
		name    string
		device  string
		pos     int64
		version int
		want    error
	}{
		{"设备标识为空白", "  ", 0, 43, ErrInvalid},
		{"设备标识含 NUL", "phone\x001", 0, 43, ErrInvalid},
		{"设备标识超长", strings.Repeat("d", maxDeviceIDBytes+1), 0, 43, ErrInvalid},
		{"缺少游标所属世代", "device-1", 1, 43, ErrInvalid},
		{"上报版本过低", "device-1", 0, 42, ErrInvalid},
		{"上报版本超过服务端上限", "device-1", 0, 44, ErrInvalid},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			st := &stubStore{}
			if err := newStubService(st).TouchDevice(context.Background(), "u1", tc.device, tc.pos, 0, tc.version); !errors.Is(err, tc.want) {
				t.Fatalf("应返回 %v，得到 %v", tc.want, err)
			}
			if len(st.touches) != 0 {
				t.Fatal("被拒绝的调用不应触达存储")
			}
		})
	}

	st := &stubStore{}
	svc := newStubService(st)
	if err := svc.TouchDevice(context.Background(), "u1", "  device-1  ", -5, 0, 43); err != nil {
		t.Fatalf("负的位置应归零：%v", err)
	}
	if len(st.touches) != 1 {
		t.Fatalf("应写入一次名册，得到 %d", len(st.touches))
	}
	if got := st.touches[0]; got.UserID != "u1" || got.DeviceID != "device-1" || got.Position != 0 || got.SchemaVersion != 43 {
		t.Fatalf("名册参数应规范化：%+v", got)
	}
}

// TestServiceRenameDeviceValidatesAlias 核对别名去掉首尾空白之后最多 64 个字符，
// 设备标识必须存在；通过之后交给存储的是裁剪过的值。
func TestServiceRenameDeviceValidatesAlias(t *testing.T) {
	cases := []struct {
		name   string
		device string
		alias  string
	}{
		{"设备标识为空白", "  ", "手机"},
		{"设备标识含 NUL", "phone\x001", "手机"},
		{"设备标识超长", strings.Repeat("d", maxDeviceIDBytes+1), "手机"},
		{"别名超长", "device-1", strings.Repeat("字", maxAliasRunes+1)},
		{"别名含 NUL", "device-1", "手\x00机"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			st := &stubStore{}
			if _, err := newStubService(st).RenameDevice(context.Background(), "u1", tc.device, tc.alias); !errors.Is(err, ErrInvalid) {
				t.Fatalf("应返回 ErrInvalid，得到 %v", err)
			}
			if st.renameID != "" {
				t.Fatal("被拒绝的重命名不应触达存储")
			}
		})
	}

	st := &stubStore{renameResult: Device{DeviceID: "device-1", Alias: "主力手机"}}
	device, err := newStubService(st).RenameDevice(context.Background(), "u1", " device-1 ", "  主力手机  ")
	if err != nil || device.Alias != "主力手机" {
		t.Fatalf("重命名结果：%+v %v", device, err)
	}
	if st.renameUser != "u1" || st.renameID != "device-1" || st.renameAlias != "主力手机" {
		t.Fatalf("存储应收到裁剪后的设备与别名：%q %q %q", st.renameUser, st.renameID, st.renameAlias)
	}
}

// TestServiceResetDelegates 核对清除云端数据直接交给存储，失败原样上抛。
func TestServiceResetDelegates(t *testing.T) {
	st := &stubStore{}
	svc := newStubService(st)
	if err := svc.Reset(context.Background(), "u1"); err != nil {
		t.Fatalf("清除云端数据失败：%v", err)
	}
	if len(st.resets) != 1 || st.resets[0] != "u1" {
		t.Fatalf("存储应收到账号：%+v", st.resets)
	}

	boom := errors.New("reset failed")
	if err := newStubService(&stubStore{resetErr: boom}).Reset(context.Background(), "u1"); !errors.Is(err, boom) {
		t.Fatalf("存储失败应上抛，得到 %v", err)
	}
}

// TestServiceSetAttachmentGrace 核对宽限期可以覆盖，非正值沿用默认值。
func TestServiceSetAttachmentGrace(t *testing.T) {
	svc := newStubService(&stubStore{})
	if svc.attachmentGrace != DefaultAttachmentGrace {
		t.Fatalf("默认宽限期应为 %v，得到 %v", DefaultAttachmentGrace, svc.attachmentGrace)
	}
	svc.SetAttachmentGrace(time.Hour)
	if svc.attachmentGrace != time.Hour {
		t.Fatalf("覆盖之后的宽限期：%v", svc.attachmentGrace)
	}
	svc.SetAttachmentGrace(0)
	if svc.attachmentGrace != time.Hour {
		t.Fatalf("非正值的参数不应覆盖：%v", svc.attachmentGrace)
	}
}

// TestServiceReclaimExpiredOrphansFollowsGraceAndStops 核对回收按宽限期算截止
// 时间、上下文已结束时立即退出、回收失败的条目只记日志并计入失败而不是整轮失败。
func TestServiceReclaimExpiredOrphansFollowsGraceAndStops(t *testing.T) {
	now := time.Date(2026, 12, 20, 14, 0, 0, 0, time.UTC)
	orphan := OrphanedAttachment{UserID: "u1", SHA256: strings.Repeat("a", 64)}
	st := &stubStore{orphans: []OrphanedAttachment{orphan}}
	svc := newStubService(st).SetClock(func() time.Time { return now }).SetAttachmentGrace(2 * time.Hour)
	reclaimed, err := svc.ReclaimExpiredOrphans(context.Background())
	if err != nil || reclaimed != 1 {
		t.Fatalf("回收结果：%d %v", reclaimed, err)
	}
	if !st.orphanBefore.Equal(now.Add(-2*time.Hour)) || st.orphanLimit != 500 {
		t.Fatalf("应按宽限期与批大小取数：before=%v limit=%d", st.orphanBefore, st.orphanLimit)
	}
	if !st.reclaimBefore.Equal(st.orphanBefore) {
		t.Fatalf("回收条件应与取数条件一致：%v %v", st.reclaimBefore, st.orphanBefore)
	}

	// 上下文已经结束：不再取数与回收。
	st = &stubStore{orphans: []OrphanedAttachment{orphan}}
	canceled, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := newStubService(st).ReclaimExpiredOrphans(canceled); !errors.Is(err, context.Canceled) {
		t.Fatalf("上下文结束应返回 context.Canceled，得到 %v", err)
	}
	if !st.orphanBefore.IsZero() {
		t.Fatal("上下文结束时不应取数")
	}

	// 取数失败原样上抛；单条回收失败记日志并结束这一轮，返回已回收的条数。
	boom := errors.New("query failed")
	if _, err := newStubService(&stubStore{orphansErr: boom}).ReclaimExpiredOrphans(context.Background()); !errors.Is(err, boom) {
		t.Fatalf("取数失败应上抛，得到 %v", err)
	}
	failing := &stubStore{orphans: []OrphanedAttachment{orphan}, reclaimErr: errors.New("remove failed")}
	reclaimed, err = newStubService(failing).ReclaimExpiredOrphans(context.Background())
	if err != nil || reclaimed != 0 {
		t.Fatalf("单条回收失败不应让整轮失败：%d %v", reclaimed, err)
	}

	// 回收中途上下文结束：已回收的条数照常返回，剩余条目不再继续。
	later := OrphanedAttachment{UserID: "u2", SHA256: strings.Repeat("b", 64)}
	canceledMidway, cancelMidway := context.WithCancel(context.Background())
	first := true
	midway := &stubStore{orphans: []OrphanedAttachment{orphan, later}, onReclaim: func() {
		if first {
			first = false
			cancelMidway()
		}
	}}
	reclaimed, err = newStubService(midway).ReclaimExpiredOrphans(canceledMidway)
	if !errors.Is(err, context.Canceled) || reclaimed != 1 {
		t.Fatalf("回收中途结束应返回已回收 1 条与 context.Canceled：%d %v", reclaimed, err)
	}
}

func TestServiceReclaimExpiredOrphansCanceledOnLastItem(t *testing.T) {
	for _, tc := range []struct {
		name string
		err  error
		want int
	}{
		{"最后一项已完成", nil, 2},
		{"最后一项因取消失败", context.Canceled, 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			st := &stubStore{orphans: []OrphanedAttachment{
				{UserID: "u1", SHA256: strings.Repeat("a", 64)},
				{UserID: "u1", SHA256: strings.Repeat("b", 64)},
			}}
			st.onReclaim = func() {
				if st.reclaimCount() == 1 {
					cancel()
					st.reclaimErr = tc.err
				}
			}
			got, err := newStubService(st).ReclaimExpiredOrphans(ctx)
			if !errors.Is(err, context.Canceled) || got != tc.want {
				t.Fatalf("应返回已回收 %d 条与 context.Canceled，得到 %d %v", tc.want, got, err)
			}
		})
	}
}

// TestServicePruneLoopRunsImmediatelyAndStops 核对每日清理启动时先跑一次，删除
// 过期暂存会话；上下文结束之后循环退出。
func TestServicePruneLoopRunsImmediatelyAndStops(t *testing.T) {
	st := &stubStore{expired: 2}
	svc := newStubService(st)
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		svc.PruneLoop(ctx, slog.New(slog.NewTextHandler(io.Discard, nil)))
	}()
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		st.mu.Lock()
		runs := st.expiredRuns
		st.mu.Unlock()
		if runs > 0 {
			break
		}
		time.Sleep(5 * time.Millisecond)
	}
	cancel()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("上下文结束之后 PruneLoop 应当退出")
	}
	st.mu.Lock()
	defer st.mu.Unlock()
	if st.expiredRuns != 1 {
		t.Fatalf("启动时应清理一次，得到 %d 次", st.expiredRuns)
	}
}

func TestValidateBatchByteEstimateAndLimit(t *testing.T) {
	now := time.Date(2026, 12, 20, 8, 0, 0, 123456789, time.UTC)
	deleted := now.Add(time.Minute)
	cases := []struct {
		name string
		raw  api.SyncRowInput
	}{
		{"活跃行", api.SyncRowInput{TableName: api.Tag, RowId: "g1", UpdatedAt: now, Payload: rawPayload(`{"id":"g1","title":"线代"}`)}},
		{"无载荷墓碑", api.SyncRowInput{TableName: api.Memory, RowId: "m1", UpdatedAt: now, DeletedAt: &deleted}},
		{"带被丢弃载荷墓碑", api.SyncRowInput{TableName: api.Memory, RowId: "m2", UpdatedAt: now, DeletedAt: &deleted, Payload: rawPayload(`{"id":"m2"}`)}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			parsed, err := validateRowInputAt(tc.raw, now)
			if err != nil {
				t.Fatalf("校验失败：%v", err)
			}
			marshaled, err := json.Marshal(tc.raw)
			if err != nil {
				t.Fatalf("序列化失败：%v", err)
			}
			got := rowInputBytes(tc.raw, parsed)
			if got != int64(len(marshaled)) {
				t.Fatalf("估算字节数 %d 与 json.Marshal 长度 %d 不符", got, len(marshaled))
			}
			if _, err := validateBatch([]api.SyncRowInput{tc.raw}, got, now); err != nil {
				t.Fatalf("恰好等于上限应通过：%v", err)
			}
			if _, err := validateBatch([]api.SyncRowInput{tc.raw}, got-1, now); !errors.Is(err, ErrPushTooLarge) {
				t.Fatalf("超出 1 字节应返回 ErrPushTooLarge，得到 %v", err)
			}
		})
	}
}
