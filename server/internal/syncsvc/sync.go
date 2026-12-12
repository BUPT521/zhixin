// Package syncsvc keeps one linear commit log per account (ADR-0008 step 2).
//
// The server does not merge. A push must be based on the current server head;
// otherwise it is rejected with 409 and the client pulls, applies the remote
// commits locally as new local commits (so undo keeps working), and pushes
// again. Each commit carries the client's commit uid in uid, so a retried push
// is a no-op that answers with the sequence numbers the commits already hold
// (ADR-0040, ADR-0054). Field-level conflict handling stays on the client: the
// two-device protocol walkthrough of 2026-11-18 kept "last write wins,
// overwritten values stay in the history"
// (server/internal/server/sync_walkthrough_test.go).
//
// The log is compactable. An account whose device uploaded a checkpoint as an
// attachment may register it as the snapshot of sequence N, and commits that
// the snapshot already covers are deleted after the retention window, never
// past the position of a device that was active recently (ADR-0043, ADR-0054).
// A pull whose position falls behind the retained lower bound is answered with
// 410 history_compacted, and the client re-clones from the snapshot instead of
// replaying the log from sequence 1.
package syncsvc

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
)

// Change 与 Commit 直接使用契约生成的类型，服务端不再维护手写镜像。
//
// Change 的 before/after 在契约里声明为 json.RawMessage（x-go-type），行内容
// 原样转发：既不经 interface{} 解码，也不会把大整数变成 float64 而改变数值。
type (
	Change = api.Change
	Commit = api.Commit
)

var (
	// ErrHeadMoved means the push was not based on the current server head.
	ErrHeadMoved = errors.New("sync: server head moved")
	// ErrInvalid means a commit or a snapshot registration failed validation.
	ErrInvalid      = errors.New("sync: invalid commit")
	ErrPushTooLarge = errors.New("sync: push exceeds byte limit")
	ErrStorageFull  = errors.New("sync: account storage limit reached")
	ErrPullTooLarge = errors.New("sync: a stored commit exceeds the pull limit")
	// ErrSnapshotStale 表示登记的快照位置比已经保存的旧，不能回退覆盖
	// （ADR-0043）。
	ErrSnapshotStale = errors.New("sync: snapshot is older than the stored one")
	// ErrSnapshotAttachmentMissing 表示登记的快照附件不在这个账号名下：客户端可能
	// 还没传完，或者哈希传错了。处理器按 404 返回，与附件接口的“没有这份内容”一致。
	ErrSnapshotAttachmentMissing = errors.New("sync: snapshot attachment is not stored for the account")
	// ErrHistoryCompacted 表示客户端的位置落在已经删除的区间，需要按快照重新克隆
	// （ADR-0043）。具体位置由 *CompactedError 带上。
	ErrHistoryCompacted = errors.New("sync: history was compacted")
	// ErrDeviceNotFound 表示要改名的设备不在这个账号的名册里（ADR-0048）。
	ErrDeviceNotFound = errors.New("sync: device is not in the roster")
	// ErrRefLimit 表示写入之后未删除的名字会超过每账号上限（ADR-0054）。处理器按
	// 400 invalid_request 返回。
	ErrRefLimit = errors.New("sync: too many named refs")
	// ErrSchemaRebaselineRequired 表示云端当前提交序列属于更旧的同步协议版本，
	// 须先按新版本重置或重建云端基线之后再继续推送（ADR-0102、Z1）。
	ErrSchemaRebaselineRequired = errors.New("sync: cloud log schema version differs; rebaseline required")
)

const (
	// MaxPushBytes 是整批推送的累计字节上限，单条提交另受 MaxCommitBytes 约束。
	MaxPushBytes = 16 << 20
	// MaxCommitBytes 是单条提交序列化之后的字节上限，也是拉取页预算的下限：
	// 一页预算至少容纳一条提交（S12）。
	MaxCommitBytes = 2 << 20
	// MaxPullBytes 是拉取页预算的配置上限，页预算默认取 DefaultPullBytes。
	MaxPullBytes = 16 << 20
	// MaxRequestBytes 是同步写接口单次 JSON 请求体的上限。
	MaxRequestBytes  = 16 << 20
	MaxAccountBytes  = 256 << 20
	DefaultPullBytes = 4 << 20
	// DefaultSnapshotBytes 是单个快照附件的默认上限，装配时用单个附件的上限覆盖：
	// 快照走附件接口上传，大小的第一层限制在那边（ADR-0043）。
	DefaultSnapshotBytes = 32 << 20
	// DefaultCompactKeep 是快照位置之下仍然保留提交的默认时间窗口，让落后不多的
	// 设备继续增量拉取，不必每次登记快照都重新克隆（ADR-0043）。
	DefaultCompactKeep = 7 * 24 * time.Hour

	// MaxRefNameRunes 是命名版本名字规范化之后允许的最大字符数（ADR-0054）。
	MaxRefNameRunes = 30
	// MaxRefsPerAccount 是每账号未删除命名版本的上限，墓碑不计入（ADR-0054）。
	MaxRefsPerAccount = 200
	// MaxRefNoteRunes 是命名版本备注的字符数上限，与契约的 maxLength 一致。
	MaxRefNoteRunes = 200
	// MaxRefUIDBytes 是命名版本引用与提交身份的长度上限，与提交的 uid 规则一致。
	MaxRefUIDBytes = 64
)

// Snapshot 是账号当前快照的指针：快照覆盖到的序列位置、附件哈希、客户端算出的
// 整库摘要与登记时间。服务端只保存与转发，不解析附件内容，也不校验摘要。
// AssetHashes 非空（含空切片）时随同登记整组替换当前账号的业务与历史附件引用集合。
type Snapshot struct {
	Seq         int64
	SHA256      string
	Digest      string
	CreatedAt   time.Time
	AssetHashes []string
}

// OrphanedAttachment 表示跨账号扫描时发现的一条已过宽限期的待回收附件。
type OrphanedAttachment struct {
	UserID string
	SHA256 string
}

// State 是一个账号的序列状态。
//
// EarliestSeq 是保留下界，即第一条仍然可以拉取的序号；没有删除过提交时为 1，
// 压缩之后等于已经删除到的位置加一。Head 是最后分配的序号，两者之差就是仍然
// 保留的提交条数；ProtocolVersion 是云端现有提交序列的同步协议版本，Generation
// 在每次重置或清空重建时加一。
type State struct {
	Head            int64
	EarliestSeq     int64
	ProtocolVersion int
	Generation      int64
	Snapshot        *Snapshot
}

// CompactPolicy 是压缩的配置口径（ADR-0043、ADR-0047、ADR-0054）。能不能删、
// 不能越过哪个位置由存储实现在自己的事务里按设备名册现算：名册与提交序列在同一
// 把账号锁下读写，策略在事务外先读一遍会让并发推进的名册与删除决定各看一份状态。
type CompactPolicy struct {
	// Keep 是快照位置之下仍然要保留的提交时间窗口：服务端收到时间早于它减去
	// 当前时间的提交在登记快照时删除。预算不够时忽略它，删掉快照位置及之前的
	// 全部提交。
	Keep time.Duration
	// Enabled 是压缩开关。关闭时不许删除，登记只写指针，预算压力也不删提交，
	// 仍超限就返回 ErrStorageFull（ADR-0047）。
	Enabled bool
	// DeviceActive 是判断设备活跃的窗口；窗口内出现过且不支持快照的设备会挡住
	// 常规压缩（ADR-0047）。
	DeviceActive time.Duration
	// Now 是这次操作的服务端时间，零值由存储实现取当前时间。窗口、保留期与
	// 设备位置都按它计算，同一事务里的判断因此只有一个时间基准。
	Now time.Time
}

// Device 是账号名册里的一台设备（ADR-0048、ADR-0054）。SnapshotCapable 对应
// 唯一的 snapshot 能力；SyncedSeq 是这台设备已经应用到的服务端序号。
type Device struct {
	DeviceID        string
	Alias           string
	SnapshotCapable bool
	SyncedSeq       int64
	LastSeen        time.Time
}

// Ref 是一个命名版本（ADR-0054）。DeletedAt 非零表示这一行是墓碑；服务端只保存
// 与转发名字、提交身份与备注，不核对提交是否存在。
type Ref struct {
	Name            string
	CommitUID       string
	Note            string
	UpdatedAt       time.Time
	DeletedAt       time.Time
	SourceUpdatedAt time.Time
}

func (r Ref) SourceTime() time.Time {
	if r.SourceUpdatedAt.IsZero() {
		return r.UpdatedAt
	}
	return r.SourceUpdatedAt
}

// CompactedError 报告客户端的位置落在已经删除的区间，并带上删除之后的账号
// 状态，处理器把保留下界与快照指针写进 410 的 extra。
type CompactedError struct {
	State State
}

func (e *CompactedError) Error() string {
	return fmt.Sprintf("sync: position is behind the retained lower bound %d", e.State.EarliestSeq)
}

// Is 让 errors.Is(err, ErrHistoryCompacted) 成立。
func (e *CompactedError) Is(target error) bool { return target == ErrHistoryCompacted }

// Store is the per-account commit log, device roster and named refs.
type Store interface {
	// State returns the head, the retained lower bound and the snapshot pointer.
	State(ctx context.Context, userID string) (State, error)
	// Append atomically checks base == head and appends commits whose uid is
	// new. It returns the head after the call and one sequence number per
	// commit in request order: a new commit gets its assigned number, a
	// duplicate gets the number it was stored with. When the account budget
	// would be exceeded, the commits the snapshot covers are deleted first if
	// policy allows it; ErrStorageFull is returned when that is not enough.
	// The device roster is updated in the same transaction: a claim advances
	// that device's position, otherwise every device named by a commit is
	// ensured. A rejected push leaves the roster untouched.
	Append(ctx context.Context, userID string, base int64, commits []Commit, policy CompactPolicy, roster DeviceRoster) (AppendResult, error)
	// After returns commits with seq greater than after, at most limit of them,
	// in sequence order.
	After(ctx context.Context, userID string, after int64, limit int) ([]Commit, error)
	// PullPage atomically reads the account sync state and the bounded page of
	// commits with seq > after under the same snapshot (REPEATABLE READ in
	// PostgreSQL), so concurrent compaction or reset cannot split the state
	// read from the commit read.
	PullPage(ctx context.Context, userID string, after int64, limit int, maxBytes int64) (State, []Commit, error)
	// RegisterSnapshot stores the newest snapshot pointer, marks the old
	// attachment as orphaned when the pointer moves to another hash, and, when
	// policy allows it, compacts commits the snapshot makes unnecessary without
	// passing the position of a recently active device. The position is checked
	// while the account state is locked, in this order: a seq outside 1..head is
	// ErrInvalid, then a seq older than the stored pointer is ErrSnapshotStale.
	// Both stores keep that order so a direct call answers seq=0 the same way.
	RegisterSnapshot(ctx context.Context, userID string, snap Snapshot, policy CompactPolicy) (State, error)
	// Reset deletes every commit, the dedup rows, the snapshot pointer, the
	// device roster and the named refs of the account, sets the head back to 0
	// and clears the orphan marks of its attachments. An empty log is not an
	// error; a failure anywhere is returned.
	Reset(ctx context.Context, userID string) error
	// OrphanedAttachmentsBefore lists the hashes that gave way before the
	// cutoff, excluding the current snapshot pointer (ADR-0047).
	OrphanedAttachmentsBefore(ctx context.Context, userID string, before time.Time) ([]string, error)
	// ReclaimOrphan removes the bytes of an old snapshot attachment first, then
	// its attachment index row. A missing object counts as already deleted; a
	// failure keeps the index row so that the next registration retries
	// (ADR-0047).
	ReclaimOrphan(ctx context.Context, userID, sha string) error
	// TouchDevice records a sync request that carried a device id: last_seen
	// becomes the server time, the snapshot capability is replaced and the
	// synced position moves to the larger of the stored one and position,
	// bounded by the current head (ADR-0048, ADR-0054).
	TouchDevice(ctx context.Context, userID, deviceID string, snapshotCapable bool, position int64) error
	// Devices lists the roster, newest first, at most limit rows.
	Devices(ctx context.Context, userID string, limit int) ([]Device, error)
	// RenameDevice changes the alias of a known device and returns the updated
	// row; an unknown device returns ErrDeviceNotFound.
	RenameDevice(ctx context.Context, userID, deviceID, alias string) (Device, error)
	// Refs lists every named ref of the account, tombstones included.
	Refs(ctx context.Context, userID string) ([]Ref, error)
	// PutRef stores one named ref or its tombstone and returns the row that is
	// stored afterwards. A write older than the stored deletion time does not
	// revive the name; it returns the existing tombstone. ErrRefLimit is
	// returned when a new name would exceed the per-account limit.
	PutRef(ctx context.Context, userID string, ref Ref) (Ref, error)
	// PruneTombstonesBefore deletes named-ref tombstones whose deleted_at is
	// older than before, returning the number of removed rows.
	PruneTombstonesBefore(ctx context.Context, before time.Time) (int64, error)
	// SyncAssets replaces the account's referenced attachment set at seq,
	// clears orphan marks for hashes still in the set (or the active snapshot),
	// and marks unreferenced attachments as orphaned (Z11).
	SyncAssets(ctx context.Context, userID string, seq int64, hashes []string) (State, error)
	// OrphanedAttachmentsAllBefore returns orphaned attachments older than
	// before across all accounts for scheduled reclamation (Z11).
	OrphanedAttachmentsAllBefore(ctx context.Context, before time.Time, limit int) ([]OrphanedAttachment, error)
	// PruneSeenCommitsBefore deletes deduplication rows that have been
	// compacted away (seq <= trimmed_through) and were seen before cutoff (Z14).
	PruneSeenCommitsBefore(ctx context.Context, before time.Time) (int64, error)
}

// BytesReconciler 是可选的对账能力：定期核对 sync_state.bytes_used 与
// sync_commit 实际汇总字节是否一致并在有偏差时修正与记录告警（Z13）。
type BytesReconciler interface {
	ReconcileSyncBytes(ctx context.Context) (int, error)
}

// MemoryBlobTracker 让内存实现的 syncsvc 能同步维护 blobs.ObjectStore 里的
// 附件回收标记并在到期后真正删除对象与索引行、释放配额（Z11）。
type MemoryBlobTracker interface {
	ClearOrphaned(userID string, hashes []string)
	ReconcileRefs(userID string, live map[string]bool, now time.Time)
	OrphanedBefore(userID string, before time.Time, exclude map[string]bool) []string
	AllOrphanedBefore(before time.Time, excludeByUser map[string]map[string]bool, limit int) []struct{ UserID, SHA256 string }
	// Reclaimable 报告这个哈希是否仍然待回收。回收读到列表之后，登记或上报可能
	// 让哈希重新投入使用，删除之前要再看一次。
	Reclaimable(userID, sha string) bool
	ReclaimObject(ctx context.Context, userID, sha string) error
}

// AppendResult 是一次推送的结果：调用之后的 head，以及与请求逐条对应的序号。
// 整批重放时序号都是原来的，设备位置只按 base 推进。
type AppendResult struct {
	Head int64
	Seqs []int64
}

// DeviceClaim 是一次推送携带的设备标识与快照能力。请求没有可用的设备标识时不留
// 这一项，名册只按提交里出现的设备标识补行。
type DeviceClaim struct {
	DeviceID        string
	SnapshotCapable bool
}

// DeviceRoster 是一次推送成功后要写进设备名册的更新。Touch 非空表示请求带了设备
// 标识，更新这一台的能力与位置；否则按 Ensure 里的设备标识补行。两种更新都在
// Append 的事务里完成，名册不会与提交序列各写一半。
type DeviceRoster struct {
	Touch  *DeviceClaim
	Ensure []string
}

// memoryLog 是一个账号在内存里的序列。
//
// commits 只保存仍然保留的提交，且序号连续：第一个元素的序号是 trimmedThrough
// 加一，所以 head 等于 trimmedThrough 加提交条数。seen 与 commits 分开保存，
// 压缩删掉旧提交之后，已经接收过的提交身份仍然按它去重（ADR-0043），并记着它们
// 原来的序号（ADR-0054）。
type memoryLog struct {
	commits         []Commit
	sizes           []int64
	bytes           int64
	trimmedThrough  int64
	protocolVersion int
	generation      int64
	seen            map[string]int64
	seenAt          map[string]time.Time
	snapshot        *Snapshot
	hasAssetRefs    bool
	assetRefs       map[string]bool
	// orphans 是让位的旧快照附件哈希与让位时间，devices 是设备名册，refs 是命名
	// 版本（ADR-0047、ADR-0048、ADR-0054）。三者随 Reset 一起清掉。
	orphans map[string]time.Time
	devices map[string]*memoryDevice
	refs    map[string]Ref
}

// memoryDevice 是内存名册里的一台设备。
type memoryDevice struct {
	alias           string
	snapshotCapable bool
	syncedSeq       int64
	firstSeen       time.Time
	lastSeen        time.Time
}

// head 返回最后分配的序号。
func (l *memoryLog) head() int64 { return l.trimmedThrough + int64(len(l.commits)) }

// MemoryStore is a Store kept in process memory.
type MemoryStore struct {
	mu       sync.Mutex
	logs     map[string]*memoryLog
	maxBytes int64
	now      func() time.Time
	// orphanReclaimer 模拟对象字节与附件索引的删除，只给测试用：它返回错误时
	// 索引行保留，与 PostgreSQL 实现的失败语义一致。
	orphanReclaimer func(userID, sha string) error
	blobTracker     MemoryBlobTracker
}

func NewMemoryStore() *MemoryStore {
	return &MemoryStore{logs: map[string]*memoryLog{}, maxBytes: MaxAccountBytes, now: time.Now}
}

// SetBlobTracker 接入内存附件存储的待回收跟踪器，供端到端 HTTP 测试验证 Z11。
func (m *MemoryStore) SetBlobTracker(t MemoryBlobTracker) *MemoryStore {
	m.blobTracker = t
	return m
}

// SetOrphanReclaimer 给内存实现换一个回收动作，测试用它记录被回收的哈希并模拟
// 字节或索引删除失败；为空时回收只清掉待回收标记。
func (m *MemoryStore) SetOrphanReclaimer(fn func(userID, sha string) error) *MemoryStore {
	m.orphanReclaimer = fn
	return m
}

// SetMaxAccountBytes 压低账号序列预算，只用于测试与本地联调：预算路径要在小
// 数据量下走通，不能真的写满 256 MiB。
func (m *MemoryStore) SetMaxAccountBytes(n int64) *MemoryStore {
	if n > 0 {
		m.maxBytes = n
	}
	return m
}

func (m *MemoryStore) ensure(userID string) *memoryLog {
	l := m.logs[userID]
	if l == nil {
		l = &memoryLog{
			seen:      map[string]int64{},
			seenAt:    map[string]time.Time{},
			assetRefs: map[string]bool{},
			orphans:   map[string]time.Time{},
			devices:   map[string]*memoryDevice{},
			refs:      map[string]Ref{},
		}
		m.logs[userID] = l
	}
	return l
}

func (m *MemoryStore) State(_ context.Context, userID string) (State, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if l := m.logs[userID]; l != nil {
		return stateOf(l), nil
	}
	return State{EarliestSeq: 1}, nil
}

func stateOf(l *memoryLog) State {
	state := State{
		Head:            l.head(),
		EarliestSeq:     l.trimmedThrough + 1,
		ProtocolVersion: l.protocolVersion,
		Generation:      l.generation,
	}
	if l.snapshot != nil {
		snap := *l.snapshot
		snap.AssetHashes = nil
		state.Snapshot = &snap
	}
	return state
}

// AppendPlan 是一次推送的去重与排号结果（ADR-0054）。
type AppendPlan struct {
	// Fresh 是仍然要写入的提交，按请求顺序（重复的已经去掉），第 i 条的序号是
	// FreshSeqs[i]。
	Fresh []Commit
	// FreshSeqs 与 Fresh 一一对应，是这次新分配的序号。
	FreshSeqs []int64
	// Seqs 与请求里的提交逐条对应：新提交是接下来要分配的序号，重复提交是它在
	// 服务端已经占用的序号。
	Seqs []int64
	// NewHead 是写入之后的 head；整批都是重复提交时等于当前 head。
	NewHead int64
}

// AllDuplicates 报告这批提交是否全部是服务端已经接收过的。
func (p AppendPlan) AllDuplicates() bool { return len(p.Fresh) == 0 }

// PlanAppend filters request uids the account has already stored, gives every
// commit its sequence number and checks that a batch with new commits is based
// on the current head. Both the in-memory and the PostgreSQL store call this,
// so the rules live in one place.
//
// seen maps a stored uid to the sequence number it was assigned; head is the
// current head. A fully replayed push succeeds whatever its base: the client
// simply did not see the previous response.
func PlanAppend(head, base int64, commits []Commit, seen map[string]int64) (AppendPlan, error) {
	plan := AppendPlan{Seqs: make([]int64, len(commits))}
	next := head
	taken := make(map[string]int64, len(seen))
	for k, v := range seen {
		taken[k] = v
	}
	for i, c := range commits {
		if seq, ok := taken[c.Uid]; ok {
			plan.Seqs[i] = seq
			continue
		}
		next++
		taken[c.Uid] = next
		plan.Seqs[i] = next
		plan.Fresh = append(plan.Fresh, c)
		plan.FreshSeqs = append(plan.FreshSeqs, next)
	}
	plan.NewHead = next
	if plan.AllDuplicates() {
		return plan, nil
	}
	if base != head {
		return plan, ErrHeadMoved
	}
	return plan, nil
}

func (m *MemoryStore) Append(_ context.Context, userID string, base int64, commits []Commit, policy CompactPolicy, roster DeviceRoster) (AppendResult, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	l := m.ensure(userID)
	head := l.head()
	plan, err := PlanAppend(head, base, commits, l.seen)
	if err != nil {
		return AppendResult{Head: head}, err
	}
	if plan.AllDuplicates() {
		l.applyDeviceRoster(roster, base, head, false, m.now().UTC())
		return AppendResult{Head: head, Seqs: plan.Seqs}, nil
	}
	fresh := plan.Fresh
	if head > 0 && l.protocolVersion > 0 && len(fresh) > 0 && l.protocolVersion != fresh[0].SchemaVersion {
		return AppendResult{Head: head}, ErrSchemaRebaselineRequired
	}
	sizes := make([]int64, len(fresh))
	var added int64
	for i, c := range fresh {
		b, err := json.Marshal(c)
		if err != nil {
			return AppendResult{Head: head}, err
		}
		sizes[i] = int64(len(b)) + 256
		added += sizes[i]
	}
	if l.bytes+added > m.maxBytes {
		// 预算不够时先算压缩能腾出多少：只有确实能装下才动提交序列，装不下就
		// 原样返回，与 PostgreSQL 在同一事务里回滚的语义一致，被拒绝的推送不会
		// 推进 EarliestSeq（ADR-0043、ADR-0047、ADR-0054）。
		freed := int64(0)
		allowDelete, _ := m.policyLocked(userID, policy, roster)
		if allowDelete && l.snapshot != nil {
			freed = l.bytesThrough(l.snapshot.Seq)
		}
		if l.bytes-freed+added > m.maxBytes {
			return AppendResult{Head: head}, ErrStorageFull
		}
		l.compactThrough(l.snapshot.Seq)
	}
	received := m.now()
	receivedUTC := received.UTC()
	for i, c := range fresh {
		seq := plan.FreshSeqs[i]
		c.Seq = &seq
		c.ReceivedAt = &received
		l.commits = append(l.commits, c)
		l.sizes = append(l.sizes, sizes[i])
		l.bytes += sizes[i]
		l.seen[c.Uid] = seq
		l.seenAt[c.Uid] = receivedUTC
	}
	if len(fresh) > 0 {
		l.protocolVersion = fresh[0].SchemaVersion
	}
	// 名册与提交序列在同一次写入里更新：推送成功之后不再单独补写设备行，
	// 也不再用序号比较猜测有没有新提交（ADR-0048、ADR-0054）。
	l.applyDeviceRoster(roster, base, l.head(), true, received.UTC())
	return AppendResult{Head: l.head(), Seqs: plan.Seqs}, nil
}

func (m *MemoryStore) After(_ context.Context, userID string, after int64, limit int) ([]Commit, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.commitsAfterLocked(userID, after, limit), nil
}

// PullPage 在同一把互斥锁下读取账号状态与分页提交，保证压缩或清空不会夹在两次读取之间。
func (m *MemoryStore) PullPage(_ context.Context, userID string, after int64, limit int, _ int64) (State, []Commit, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	l := m.logs[userID]
	if l == nil {
		return State{EarliestSeq: 1}, nil, nil
	}
	state := stateOf(l)
	if after+1 < state.EarliestSeq {
		return state, nil, nil
	}
	return state, m.commitsAfterLocked(userID, after, limit), nil
}

func (m *MemoryStore) commitsAfterLocked(userID string, after int64, limit int) []Commit {
	l := m.logs[userID]
	if l == nil {
		return nil
	}
	if after < l.trimmedThrough {
		after = l.trimmedThrough
	}
	start := after - l.trimmedThrough
	if start >= int64(len(l.commits)) {
		return nil
	}
	end := min(start+int64(limit), int64(len(l.commits)))
	return append([]Commit(nil), l.commits[start:end]...)
}

func (m *MemoryStore) RegisterSnapshot(_ context.Context, userID string, snap Snapshot, policy CompactPolicy) (State, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	l := m.ensure(userID)
	head := l.head()
	if snap.Seq < 1 || snap.Seq > head {
		return stateOf(l), ErrInvalid
	}
	if l.snapshot != nil && snap.Seq < l.snapshot.Seq {
		return stateOf(l), ErrSnapshotStale
	}
	now := m.now()
	if snap.CreatedAt.IsZero() {
		snap.CreatedAt = now.UTC()
	}
	// 旧指针让位时记下旧哈希与让位时间：同一哈希重复让位保留最早的时间；新指针的
	// 哈希原本在待回收表里时删掉那一项，避免回收一份重新投入使用的附件；登记回旧
	// 指针时它同样不再是待回收（ADR-0047）。
	old := l.snapshot
	if old != nil && old.SHA256 != "" && old.SHA256 != snap.SHA256 {
		if _, ok := l.orphans[old.SHA256]; !ok {
			l.orphans[old.SHA256] = now.UTC()
		}
	}
	delete(l.orphans, snap.SHA256)
	stored := snap
	stored.AssetHashes = nil
	l.snapshot = &stored
	// 引用集合只按“当前位置”的投影整组替换：登记位置落后于 head 时，清单来自那份
	// 旧投影，另一台设备在那之后推的附件不在清单里，照单替换会把它们标成待回收，
	// 而引用它们的提交仍在序列里。与 SyncAssets 的 seq == head 口径一致，落后的
	// 清单只忽略，指针照常登记（ADR-0047、Z11）。
	if snap.AssetHashes != nil && snap.Seq == head {
		l.setAssetRefsLocked(snap.AssetHashes)
		if m.blobTracker != nil {
			m.blobTracker.ReconcileRefs(userID, l.liveHashesLocked(), now.UTC())
		}
	} else if m.blobTracker != nil {
		clear := []string{snap.SHA256}
		if old != nil && old.SHA256 != "" {
			clear = append(clear, old.SHA256)
		}
		m.blobTracker.ClearOrphaned(userID, clear)
	}
	// 常规压缩按保留期与设备位置：快照位置及之前、早于保留窗口、且不越过活跃
	// 设备最小位置的提交删除（ADR-0043、ADR-0054）。压缩开关关闭或有活跃设备
	// 没有声明能力时只写指针，不删提交（ADR-0047）。
	allowDelete, floor := m.policyLocked(userID, policy, DeviceRoster{})
	if allowDelete && policy.Keep > 0 {
		l.compactOlder(snap.Seq, floor, policy.Keep, now.Add(-policy.Keep))
	}
	return stateOf(l), nil
}

func (l *memoryLog) setAssetRefsLocked(hashes []string) {
	l.hasAssetRefs = true
	l.assetRefs = make(map[string]bool, len(hashes))
	for _, h := range hashes {
		l.assetRefs[h] = true
	}
}

func (l *memoryLog) liveHashesLocked() map[string]bool {
	live := make(map[string]bool, len(l.assetRefs)+1)
	for h := range l.assetRefs {
		live[h] = true
	}
	if l.snapshot != nil && l.snapshot.SHA256 != "" {
		live[l.snapshot.SHA256] = true
	}
	return live
}

// SyncAssets 在 seq == head 时替换本账号仍被引用的业务与历史附件集合，并为不再处于
// 集合且不是当前快照指针的附件标记待回收时间（Z11）。
func (m *MemoryStore) SyncAssets(_ context.Context, userID string, seq int64, hashes []string) (State, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	l := m.ensure(userID)
	head := l.head()
	if seq < 0 || seq > head {
		return stateOf(l), ErrInvalid
	}
	if seq != head {
		return stateOf(l), ErrHeadMoved
	}
	l.setAssetRefsLocked(hashes)
	now := m.now().UTC()
	for sha := range l.orphans {
		if l.assetRefs[sha] || (l.snapshot != nil && l.snapshot.SHA256 == sha) {
			delete(l.orphans, sha)
		}
	}
	if m.blobTracker != nil {
		m.blobTracker.ReconcileRefs(userID, l.liveHashesLocked(), now)
	}
	return stateOf(l), nil
}

// OrphanedAttachmentsBefore 列出早于 before 让位的哈希，排除当前快照指针与仍在引用的附件。
func (m *MemoryStore) OrphanedAttachmentsBefore(_ context.Context, userID string, before time.Time) ([]string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	l := m.logs[userID]
	if l == nil {
		return nil, nil
	}
	seen := make(map[string]bool, len(l.orphans))
	out := make([]string, 0, len(l.orphans))
	live := l.liveHashesLocked()
	for sha, at := range l.orphans {
		// 宽限期从第一次让位算起，同一哈希重新使用时标记已经清掉；当前指针与仍在引用的哈希不回收。
		if !at.Before(before) || (l.snapshot != nil && l.snapshot.SHA256 == sha) || (l.hasAssetRefs && l.assetRefs[sha]) {
			continue
		}
		seen[sha] = true
		out = append(out, sha)
	}
	if m.blobTracker != nil {
		for _, sha := range m.blobTracker.OrphanedBefore(userID, before, live) {
			if !seen[sha] {
				out = append(out, sha)
			}
		}
	}
	sort.Strings(out)
	return out, nil
}

// OrphanedAttachmentsAllBefore 跨账号列出过宽限期的待回收附件（Z11）。
func (m *MemoryStore) OrphanedAttachmentsAllBefore(_ context.Context, before time.Time, limit int) ([]OrphanedAttachment, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []OrphanedAttachment
	added := map[string]bool{}
	excludeByUser := make(map[string]map[string]bool, len(m.logs))
	for userID, l := range m.logs {
		live := l.liveHashesLocked()
		excludeByUser[userID] = live
		for sha, at := range l.orphans {
			if !at.Before(before) || live[sha] {
				continue
			}
			key := userID + "/" + sha
			added[key] = true
			out = append(out, OrphanedAttachment{UserID: userID, SHA256: sha})
			if limit > 0 && len(out) >= limit {
				return out, nil
			}
		}
	}
	if m.blobTracker != nil {
		for _, item := range m.blobTracker.AllOrphanedBefore(before, excludeByUser, limit) {
			key := item.UserID + "/" + item.SHA256
			if added[key] {
				continue
			}
			out = append(out, OrphanedAttachment{UserID: item.UserID, SHA256: item.SHA256})
			if limit > 0 && len(out) >= limit {
				break
			}
		}
	}
	return out, nil
}

// ReclaimOrphan 在同一把锁里复核这一份哈希仍然待回收、不是当前快照指针、也没有被
// 资产引用，再删字节与标记。调用方读到待回收列表之后，并发登记或上报都可能让它
// 重新投入使用；删除之前再看一次，避免删掉当前快照的附件。任何一步失败都保留标记。
func (m *MemoryStore) ReclaimOrphan(ctx context.Context, userID, sha string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	l := m.logs[userID]
	syncOrphan := false
	if l != nil {
		_, syncOrphan = l.orphans[sha]
	}
	blobOrphan := m.blobTracker != nil && m.blobTracker.Reclaimable(userID, sha)
	if !syncOrphan && !blobOrphan {
		return nil
	}
	if l != nil && l.snapshot != nil && l.snapshot.SHA256 == sha {
		return nil
	}
	if l != nil && l.hasAssetRefs && l.assetRefs[sha] {
		return nil
	}
	if m.orphanReclaimer != nil {
		if err := m.orphanReclaimer(userID, sha); err != nil {
			return err
		}
	}
	if m.blobTracker != nil {
		if err := m.blobTracker.ReclaimObject(ctx, userID, sha); err != nil {
			return err
		}
	}
	if l != nil {
		delete(l.orphans, sha)
	}
	return nil
}

// TouchDevice 更新名册：快照能力整组替换，位置按 position 取较大值且不超过当前
// head，别名不动，最近出现时间只在能力或位置确实变化时前进——没有变化的一轮同步
// 不再多写一行（ADR-0048）。
func (m *MemoryStore) TouchDevice(_ context.Context, userID, deviceID string, snapshotCapable bool, position int64) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	l := m.ensure(userID)
	l.touchDevice(deviceID, snapshotCapable, position, m.now().UTC())
	return nil
}

// touchDevice 在已经持有锁的情况下更新一台设备的名册行。
func (l *memoryLog) touchDevice(deviceID string, snapshotCapable bool, position int64, now time.Time) {
	head := l.head()
	position = min(position, head)
	if d, ok := l.devices[deviceID]; ok {
		next := max(d.syncedSeq, position)
		if d.snapshotCapable == snapshotCapable && next == d.syncedSeq {
			return
		}
		d.snapshotCapable = snapshotCapable
		d.syncedSeq = next
		d.lastSeen = now
		return
	}
	l.devices[deviceID] = &memoryDevice{
		snapshotCapable: snapshotCapable,
		syncedSeq:       position,
		firstSeen:       now,
		lastSeen:        now,
	}
}

// ensureDevice 在已经持有锁的情况下补一行设备：已有行只更新最近出现时间，能力、
// 位置与别名保持原样。DeviceRoster.Ensure 用它在推送事务里补行。
func (l *memoryLog) ensureDevice(deviceID string, now time.Time) {
	if d, ok := l.devices[deviceID]; ok {
		d.lastSeen = now
		return
	}
	l.devices[deviceID] = &memoryDevice{firstSeen: now, lastSeen: now}
}

// applyDeviceRoster 把一次推送的设备更新写进名册。带设备标识时把位置推进到
// base（有新提交时取新 head），否则按提交里出现的设备标识补行；两种写入都在
// Append 的锁或事务里完成。
func (l *memoryLog) applyDeviceRoster(roster DeviceRoster, base, head int64, fresh bool, now time.Time) {
	if roster.Touch != nil {
		position := base
		if fresh {
			position = max(position, head)
		}
		l.touchDevice(roster.Touch.DeviceID, roster.Touch.SnapshotCapable, position, now)
		return
	}
	for _, deviceID := range roster.Ensure {
		l.ensureDevice(deviceID, now)
	}
}

// Devices 按最近出现时间倒序列出名册，最多 limit 条。
func (m *MemoryStore) Devices(_ context.Context, userID string, limit int) ([]Device, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	l := m.logs[userID]
	if l == nil {
		return nil, nil
	}
	out := make([]Device, 0, len(l.devices))
	for id, d := range l.devices {
		out = append(out, Device{
			DeviceID:        id,
			Alias:           d.alias,
			SnapshotCapable: d.snapshotCapable,
			SyncedSeq:       d.syncedSeq,
			LastSeen:        d.lastSeen,
		})
	}
	sort.Slice(out, func(i, j int) bool {
		if !out[i].LastSeen.Equal(out[j].LastSeen) {
			return out[i].LastSeen.After(out[j].LastSeen)
		}
		return out[i].DeviceID < out[j].DeviceID
	})
	if limit > 0 && len(out) > limit {
		out = out[:limit]
	}
	return out, nil
}

// RenameDevice 改本账号已有设备的别名，未知设备返回 ErrDeviceNotFound。
func (m *MemoryStore) RenameDevice(_ context.Context, userID, deviceID, alias string) (Device, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	l := m.logs[userID]
	if l == nil {
		return Device{}, ErrDeviceNotFound
	}
	d, ok := l.devices[deviceID]
	if !ok {
		return Device{}, ErrDeviceNotFound
	}
	d.alias = alias
	return Device{
		DeviceID:        deviceID,
		Alias:           d.alias,
		SnapshotCapable: d.snapshotCapable,
		SyncedSeq:       d.syncedSeq,
		LastSeen:        d.lastSeen,
	}, nil
}

// policyLocked 在进程内的同一把锁下按名册解析压缩策略。roster 是这次推送正要写
// 进名册的更新：先把 Touch 并入判断，旧客户端在这一次请求里推进名册时，本次预算
// 压缩就不会删掉它需要的提交。Ensure 的新行没有能力声明，仍按原来的顺序在提交
// 写入之后补，不影响这里的判断。
func (m *MemoryStore) policyLocked(userID string, policy CompactPolicy, roster DeviceRoster) (allowDelete bool, floor int64) {
	l := m.logs[userID]
	if l == nil || !policy.Enabled {
		return false, 0
	}
	now := policy.Now
	if now.IsZero() {
		now = m.now().UTC()
	}
	since := now.Add(-policy.DeviceActive)
	active := l.devices
	if roster.Touch != nil {
		active = make(map[string]*memoryDevice, len(l.devices)+1)
		for id, d := range l.devices {
			active[id] = d
		}
		device := &memoryDevice{}
		if known, ok := active[roster.Touch.DeviceID]; ok {
			*device = *known
		}
		device.snapshotCapable = roster.Touch.SnapshotCapable
		device.lastSeen = now
		active[roster.Touch.DeviceID] = device
	}
	found := false
	for _, d := range active {
		if d.lastSeen.Before(since) {
			continue
		}
		if !d.snapshotCapable {
			return false, 0
		}
		if !found || d.syncedSeq < floor {
			floor = d.syncedSeq
			found = true
		}
	}
	return true, floor
}

// Refs 按名字列出全部命名版本，包括墓碑。
func (m *MemoryStore) Refs(_ context.Context, userID string) ([]Ref, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	l := m.logs[userID]
	if l == nil {
		return nil, nil
	}
	out := make([]Ref, 0, len(l.refs))
	for _, ref := range l.refs {
		out = append(out, ref)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Name < out[j].Name })
	return out, nil
}

// PutRef 写入一个命名版本：后写覆盖先写，写入时间不晚于已存删除时间时不复活；
// 返回写入之后存储里的那一行。新增一个未删除的名字会超过上限时返回 ErrRefLimit。
func (m *MemoryStore) PutRef(_ context.Context, userID string, ref Ref) (Ref, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	l := m.ensure(userID)
	current, exists := l.refs[ref.Name]
	source, currentSource := ref.SourceTime(), current.SourceTime()
	switch {
	case exists && !current.DeletedAt.IsZero() && !ref.DeletedAt.IsZero():
		// 两个墓碑：保留本机编辑时间较晚的一个，时间相同保留原来的。
		if !source.After(currentSource) {
			return current, nil
		}
	case exists && !current.DeletedAt.IsZero():
		// 名字已经是墓碑，写入时间必须晚于墓碑记录的时间才复活。
		if !source.After(currentSource) {
			return current, nil
		}
	case exists && !ref.DeletedAt.IsZero():
		// 旧设备晚到的删除不能盖掉较新的有效名字；时间相同按删除生效。
		if source.Before(currentSource) {
			return current, nil
		}
	}
	// 写入一个名字会新增一个未删除的名字：原来的行不存在或已经是墓碑时都要看上限。
	if ref.DeletedAt.IsZero() && (!exists || !current.DeletedAt.IsZero()) {
		alive := 0
		for _, other := range l.refs {
			if other.DeletedAt.IsZero() {
				alive++
			}
		}
		if alive >= MaxRefsPerAccount {
			return Ref{}, ErrRefLimit
		}
	}
	l.refs[ref.Name] = ref
	return ref, nil
}

// SplitCapabilities 把逗号分隔的能力声明解析成小写名字：去首尾空白、丢掉空项、
// 按出现顺序去重（ADR-0048）。能力名现在只用来判断有没有 snapshot。
func SplitCapabilities(raw string) []string {
	out := make([]string, 0, 4)
	seen := map[string]bool{}
	for _, part := range strings.Split(raw, ",") {
		name := strings.ToLower(strings.TrimSpace(part))
		if name == "" || seen[name] {
			continue
		}
		seen[name] = true
		out = append(out, name)
	}
	return out
}

// bytesThrough 返回序号不大于 through 的提交占用的字节数，用于判断预算压力下的
// 压缩是否真的能把待写入的提交装下。
func (l *memoryLog) bytesThrough(through int64) int64 {
	n := min(max(0, through-l.trimmedThrough), int64(len(l.sizes)))
	var total int64
	for _, size := range l.sizes[:n] {
		total += size
	}
	return total
}

// compactThrough 删除序号不大于 through 的提交前缀，用于预算压力下的压缩。
func (l *memoryLog) compactThrough(through int64) {
	l.dropPrefix(min(through-l.trimmedThrough, int64(len(l.commits))))
}

// compactOlder 删除序号不大于 through、不越过 floor（为正时）、且服务端收到时间
// 早于 cutoff 的提交前缀。
func (l *memoryLog) compactOlder(through, floor int64, keep time.Duration, cutoff time.Time) {
	if keep <= 0 {
		return
	}
	if floor > 0 {
		through = min(through, floor)
	}
	drop := int64(0)
	for i, c := range l.commits {
		if c.Seq == nil || *c.Seq > through || c.ReceivedAt == nil || !c.ReceivedAt.Before(cutoff) {
			break
		}
		drop = int64(i) + 1
	}
	l.dropPrefix(drop)
}

// dropPrefix 删掉前 n 条仍然保留的提交并推进保留下界。
func (l *memoryLog) dropPrefix(n int64) {
	if n <= 0 {
		return
	}
	n = min(n, int64(len(l.commits)))
	for _, size := range l.sizes[:n] {
		l.bytes -= size
	}
	l.commits = append([]Commit(nil), l.commits[n:]...)
	l.sizes = append([]int64(nil), l.sizes[n:]...)
	l.trimmedThrough += n
	if len(l.commits) == 0 {
		l.commits, l.sizes = nil, nil
	}
}

func (m *MemoryStore) DeleteUser(_ context.Context, userID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	delete(m.logs, userID)
	return nil
}

// Reset 清空一个账号的提交序列、去重记录、快照指针、待回收标记、引用表、设备名册与命名
// 版本，并把重置代次加一；空账号也分配新的重置代次。
func (m *MemoryStore) Reset(_ context.Context, userID string) error {
	m.mu.Lock()
	var nextGen int64 = 1
	if old := m.logs[userID]; old != nil {
		nextGen = old.generation + 1
	}
	m.logs[userID] = &memoryLog{
		generation: nextGen,
		seen:       map[string]int64{},
		seenAt:     map[string]time.Time{},
		assetRefs:  map[string]bool{},
		orphans:    map[string]time.Time{},
		devices:    map[string]*memoryDevice{},
		refs:       map[string]Ref{},
	}
	tracker := m.blobTracker
	m.mu.Unlock()
	if tracker != nil {
		tracker.ClearOrphaned(userID, nil)
	}
	return nil
}

// PruneSeenCommitsBefore 删除已经超过保留下界（seq <= trimmedThrough）且接收时间
// 早于 before 的去重记录（Z14）。
func (m *MemoryStore) PruneSeenCommitsBefore(_ context.Context, before time.Time) (int64, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var removed int64
	for _, l := range m.logs {
		for uid, seq := range l.seen {
			if seq > l.trimmedThrough {
				continue
			}
			at := l.seenAt[uid]
			if !at.IsZero() && at.Before(before) {
				delete(l.seen, uid)
				delete(l.seenAt, uid)
				removed++
			}
		}
	}
	return removed, nil
}

// PruneTombstonesBefore 删除 deleted_at 早于 before 的命名版本墓碑。
func (m *MemoryStore) PruneTombstonesBefore(_ context.Context, before time.Time) (int64, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var removed int64
	for _, l := range m.logs {
		for name, ref := range l.refs {
			if !ref.DeletedAt.IsZero() && ref.DeletedAt.Before(before) {
				delete(l.refs, name)
				removed++
			}
		}
	}
	return removed, nil
}

// Validate checks the shape of a commit, not its business meaning: the server
// never interprets learning content. Kind, Op and Actor are checked through the
// generated enum validators, so the contract stays the only value list.
func Validate(c Commit, schemaVersion int) error {
	switch {
	case c.Uid == "" || len(c.Uid) > MaxRefUIDBytes,
		!c.Kind.Valid(),
		c.DeviceId == "" || len(c.DeviceId) > maxDeviceIDBytes,
		c.SchemaVersion != schemaVersion,
		!c.Actor.Valid(),
		c.Action == "",
		len(c.Changes) == 0:
		return ErrInvalid
	}
	for _, ch := range c.Changes {
		if ch.Table == "" || ch.RowKey == "" || !ch.Op.Valid() {
			return ErrInvalid
		}
		needBefore := ch.Op == api.Update || ch.Op == api.Delete
		needAfter := ch.Op == api.Insert || ch.Op == api.Update
		if (needBefore && ch.Before == nil) || (needAfter && ch.After == nil) {
			return ErrInvalid
		}
	}
	return nil
}
