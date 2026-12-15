// Package syncsvc 实现知新 Sync v2 行级最后写入胜出（LWW）游标增量同步与云端重基线（ADR-0120、ADR-0125）。
package syncsvc

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/BUPT521/zhixin/server/internal/api"
)

const (
	// MaxRowBytes 是单条业务行 JSON payload 的字节上限。
	MaxRowBytes = 2 << 20
	// MaxPushBytes 是单次增量推送请求的最大载荷字节数。
	MaxPushBytes = 16 << 20
	// MaxRebaselineBytes 是全库重基线提交的最大载荷字节数。
	MaxRebaselineBytes = 32 << 20
	// MaxRequestBytes 是处理器解码同步写请求的请求体上限。
	MaxRequestBytes = MaxRebaselineBytes
	// DefaultPullBytes 与 MaxPullBytes 约束一次拉取返回的数据总量。
	DefaultPullBytes = 4 << 20
	MaxPullBytes     = 32 << 20
	// MaxAccountBytes 是单账号活跃同步行与墓碑在云端占用的总预算（256 MiB）。
	MaxAccountBytes = 256 << 20

	MaxPushRows       = 200
	MaxRebaselineRows = 50000
	DefaultPull       = 200
	MaxPull           = 1000

	DefaultAttachmentGrace = 24 * time.Hour

	deviceListLimit  = 50
	maxDeviceIDBytes = 64
	maxAliasRunes    = 64
	maxRowIDBytes    = 128
)

var (
	ErrInvalid            = errors.New("sync: invalid request")
	ErrGenerationMismatch = errors.New("sync: cloud generation mismatch")
	ErrPushTooLarge       = errors.New("sync: push exceeds size limit")
	ErrPullTooLarge       = errors.New("sync: next row exceeds pull page budget")
	ErrStorageFull        = errors.New("sync: account sync storage limit reached")
	ErrDeviceNotFound     = errors.New("sync: device is not in the roster")
)

type State struct {
	Head       int64
	Generation int64
	UpdatedAt  time.Time
}

type RowKey struct {
	TableName api.SyncTable
	RowID     string
}

type RowInput struct {
	TableName api.SyncTable
	RowID     string
	UpdatedAt time.Time
	DeletedAt *time.Time
	Payload   json.RawMessage
}

type Row struct {
	TableName api.SyncTable
	RowID     string
	ServerSeq int64
	UpdatedAt time.Time
	DeletedAt *time.Time
	Payload   json.RawMessage
}

type PushRowResult struct {
	TableName api.SyncTable
	RowID     string
	Applied   bool
	ServerSeq int64
}

type PushResult struct {
	Head       int64
	Generation int64
	Results    []PushRowResult
}

type PullPage struct {
	Head          int64
	Generation    int64
	ResetRequired bool
	HasMore       bool
	Rows          []Row
}

type RebaselineResult struct {
	Head       int64
	Generation int64
}

type Device struct {
	DeviceID  string
	Alias     string
	SyncedSeq int64
	LastSeen  time.Time
}

type OrphanedAttachment struct {
	UserID string
	SHA256 string
}

// Store 是 Sync v2 持久层契约，PostgreSQL 与内存实现遵循同一套世代与 LWW 判定语义。
type Store interface {
	State(ctx context.Context, userID string) (State, error)
	Push(ctx context.Context, userID string, clientGen int64, rows []RowInput, deviceID string) (PushResult, error)
	PullPage(ctx context.Context, userID string, afterSeq, clientGen int64, limit int, maxBytes int64) (PullPage, error)
	Rebaseline(ctx context.Context, userID string, rows []RowInput, deviceID string) (RebaselineResult, error)
	Reset(ctx context.Context, userID string) error
	TouchDevice(ctx context.Context, userID, deviceID string, position int64) error
	Devices(ctx context.Context, userID string, limit int) ([]Device, error)
	RenameDevice(ctx context.Context, userID, deviceID, alias string) (Device, error)
	UnreferencedAttachmentsBefore(ctx context.Context, before time.Time, limit int) ([]OrphanedAttachment, error)
	ReclaimUnreferencedAttachment(ctx context.Context, userID, sha string, before time.Time) error
	DeleteUser(ctx context.Context, userID string) error
}

// MemoryBlobTracker 对接内存附件索引，供本地测试与端到端校验未引用附件回收。
type MemoryBlobTracker interface {
	UnreferencedBefore(before time.Time, referencedByUser map[string]map[string]bool, limit int) []struct{ UserID, SHA256 string }
	Reclaimable(userID, sha string, before time.Time) bool
	ReclaimObject(ctx context.Context, userID, sha string) error
}

// EffectiveTimestamp 取 max(updated_at, deleted_at) 并截断至微秒（对齐 PostgreSQL TIMESTAMPTZ 精度）。
func EffectiveTimestamp(updatedAt time.Time, deletedAt *time.Time) time.Time {
	ts := updatedAt.UTC().Truncate(time.Microsecond)
	if deletedAt != nil {
		d := deletedAt.UTC().Truncate(time.Microsecond)
		if d.After(ts) {
			ts = d
		}
	}
	return ts
}

// ValidateRowInput 校验并规范化来自推送或重基线请求的单行数据。
func ValidateRowInput(in api.SyncRowInput) (RowInput, error) {
	if !in.TableName.Valid() {
		return RowInput{}, ErrInvalid
	}
	rowID := strings.TrimSpace(in.RowId)
	if rowID == "" || len(rowID) > maxRowIDBytes || in.UpdatedAt.IsZero() {
		return RowInput{}, ErrInvalid
	}
	updatedAt := in.UpdatedAt.UTC().Truncate(time.Microsecond)
	var deletedAt *time.Time
	var payload json.RawMessage
	if in.DeletedAt != nil {
		if in.DeletedAt.IsZero() {
			return RowInput{}, ErrInvalid
		}
		d := in.DeletedAt.UTC().Truncate(time.Microsecond)
		deletedAt = &d
		payload = nil
	} else {
		if in.Payload == nil {
			return RowInput{}, ErrInvalid
		}
		trimmed := bytes.TrimSpace(*in.Payload)
		if len(trimmed) == 0 || trimmed[0] != '{' || !json.Valid(trimmed) {
			return RowInput{}, ErrInvalid
		}
		if len(trimmed) > MaxRowBytes {
			return RowInput{}, ErrPushTooLarge
		}
		payload = append(json.RawMessage(nil), trimmed...)
	}
	return RowInput{
		TableName: in.TableName,
		RowID:     rowID,
		UpdatedAt: updatedAt,
		DeletedAt: deletedAt,
		Payload:   payload,
	}, nil
}

// MemoryStore 是用于开发与测试的内存 Sync v2 存储实现。
type MemoryStore struct {
	mu              sync.Mutex
	accounts        map[string]*memoryAccount
	maxBytes        int64
	now             func() time.Time
	blobTracker     MemoryBlobTracker
	orphanReclaimer func(userID, sha string) error
}

type memoryAccount struct {
	head       int64
	generation int64
	updatedAt  time.Time
	rows       map[RowKey]Row
	devices    map[string]*memoryDevice
}

type memoryDevice struct {
	alias     string
	syncedSeq int64
	firstSeen time.Time
	lastSeen  time.Time
}

func NewMemoryStore() *MemoryStore {
	return &MemoryStore{
		accounts: map[string]*memoryAccount{},
		maxBytes: MaxAccountBytes,
		now:      time.Now,
	}
}

func (m *MemoryStore) SetClock(fn func() time.Time) *MemoryStore {
	if fn != nil {
		m.now = fn
	}
	return m
}

func (m *MemoryStore) SetMaxAccountBytes(n int64) *MemoryStore {
	if n > 0 {
		m.maxBytes = n
	}
	return m
}

func (m *MemoryStore) SetBlobTracker(t MemoryBlobTracker) *MemoryStore {
	m.blobTracker = t
	return m
}

func (m *MemoryStore) SetOrphanReclaimer(fn func(userID, sha string) error) *MemoryStore {
	m.orphanReclaimer = fn
	return m
}

func (m *MemoryStore) ensure(userID string) *memoryAccount {
	a := m.accounts[userID]
	if a == nil {
		a = &memoryAccount{
			generation: 1,
			updatedAt:  m.now().UTC(),
			rows:       map[RowKey]Row{},
			devices:    map[string]*memoryDevice{},
		}
		m.accounts[userID] = a
	}
	return a
}

func (a *memoryAccount) totalBytes() int64 {
	var sum int64
	for _, row := range a.rows {
		sum += estimatedRowBytes(row)
	}
	return sum
}

func estimatedRowBytes(row Row) int64 {
	return int64(len(row.Payload) + len(row.TableName) + len(row.RowID) + 128)
}

func cloneRow(row Row) Row {
	out := row
	if row.DeletedAt != nil {
		d := *row.DeletedAt
		out.DeletedAt = &d
	}
	if row.Payload != nil {
		out.Payload = append(json.RawMessage(nil), row.Payload...)
	}
	return out
}

func (m *MemoryStore) State(_ context.Context, userID string) (State, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	a := m.accounts[userID]
	if a == nil {
		return State{Head: 0, Generation: 1}, nil
	}
	return State{Head: a.head, Generation: a.generation, UpdatedAt: a.updatedAt}, nil
}

func (m *MemoryStore) Push(_ context.Context, userID string, clientGen int64, rows []RowInput, deviceID string) (PushResult, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	a := m.ensure(userID)
	if clientGen != a.generation {
		return PushResult{Head: a.head, Generation: a.generation}, ErrGenerationMismatch
	}
	var addedEst int64
	for _, in := range rows {
		addedEst += int64(len(in.Payload) + len(in.TableName) + len(in.RowID) + 128)
	}
	if a.totalBytes()+addedEst > m.maxBytes {
		return PushResult{Head: a.head, Generation: a.generation}, ErrStorageFull
	}

	now := m.now().UTC()
	results := make([]PushRowResult, len(rows))
	changed := false
	for i, in := range rows {
		key := RowKey{TableName: in.TableName, RowID: in.RowID}
		existing, exists := a.rows[key]
		inTS := EffectiveTimestamp(in.UpdatedAt, in.DeletedAt)
		if exists && !inTS.After(EffectiveTimestamp(existing.UpdatedAt, existing.DeletedAt)) {
			results[i] = PushRowResult{
				TableName: in.TableName,
				RowID:     in.RowID,
				Applied:   false,
				ServerSeq: existing.ServerSeq,
			}
			continue
		}
		a.head++
		changed = true
		var deletedCopy *time.Time
		if in.DeletedAt != nil {
			d := *in.DeletedAt
			deletedCopy = &d
		}
		var payloadCopy json.RawMessage
		if deletedCopy == nil && in.Payload != nil {
			payloadCopy = append(json.RawMessage(nil), in.Payload...)
		}
		a.rows[key] = Row{
			TableName: in.TableName,
			RowID:     in.RowID,
			ServerSeq: a.head,
			UpdatedAt: in.UpdatedAt,
			DeletedAt: deletedCopy,
			Payload:   payloadCopy,
		}
		results[i] = PushRowResult{
			TableName: in.TableName,
			RowID:     in.RowID,
			Applied:   true,
			ServerSeq: a.head,
		}
	}
	if changed {
		a.updatedAt = now
	}
	if deviceID != "" {
		a.ensureDeviceOnly(deviceID, now)
	}
	return PushResult{Head: a.head, Generation: a.generation, Results: results}, nil
}

func (m *MemoryStore) PullPage(_ context.Context, userID string, afterSeq, clientGen int64, limit int, maxBytes int64) (PullPage, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	a := m.accounts[userID]
	if a == nil {
		if clientGen > 1 {
			return PullPage{Head: 0, Generation: 1}, ErrGenerationMismatch
		}
		return PullPage{Head: 0, Generation: 1, Rows: []Row{}}, nil
	}
	if clientGen > a.generation {
		return PullPage{Head: a.head, Generation: a.generation}, ErrGenerationMismatch
	}
	resetRequired := clientGen > 0 && clientGen < a.generation
	effectiveAfter := afterSeq
	if resetRequired {
		effectiveAfter = 0
	}

	matching := make([]Row, 0, len(a.rows))
	for _, row := range a.rows {
		if row.ServerSeq > effectiveAfter {
			matching = append(matching, cloneRow(row))
		}
	}
	sort.Slice(matching, func(i, j int) bool { return matching[i].ServerSeq < matching[j].ServerSeq })

	hasMore := false
	if len(matching) > limit {
		matching = matching[:limit]
		hasMore = true
	}
	trimmed, cut := trimPullRows(matching, maxBytes)
	if cut {
		hasMore = true
	}
	if len(trimmed) == 0 && len(matching) > 0 {
		return PullPage{Head: a.head, Generation: a.generation}, ErrPullTooLarge
	}
	return PullPage{
		Head:          a.head,
		Generation:    a.generation,
		ResetRequired: resetRequired,
		HasMore:       hasMore,
		Rows:          trimmed,
	}, nil
}

func trimPullRows(rows []Row, maxBytes int64) ([]Row, bool) {
	if maxBytes <= 0 || len(rows) == 0 {
		return rows, false
	}
	const pullEnvelopeSlack = 256
	var total int64
	for i := range rows {
		b, err := json.Marshal(rows[i])
		if err == nil {
			total += int64(len(b))
		}
		limit := maxBytes
		if i == 0 {
			limit += pullEnvelopeSlack
		}
		if total > limit {
			return rows[:i], true
		}
	}
	return rows, false
}

func (m *MemoryStore) Rebaseline(_ context.Context, userID string, rows []RowInput, deviceID string) (RebaselineResult, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var totalEst int64
	for _, in := range rows {
		totalEst += int64(len(in.Payload) + len(in.TableName) + len(in.RowID) + 128)
	}
	if totalEst > m.maxBytes {
		return RebaselineResult{}, ErrStorageFull
	}
	a := m.ensure(userID)
	now := m.now().UTC()
	a.rows = make(map[RowKey]Row, len(rows))
	var seq int64
	for _, in := range rows {
		seq++
		var deletedCopy *time.Time
		if in.DeletedAt != nil {
			d := *in.DeletedAt
			deletedCopy = &d
		}
		var payloadCopy json.RawMessage
		if deletedCopy == nil && in.Payload != nil {
			payloadCopy = append(json.RawMessage(nil), in.Payload...)
		}
		a.rows[RowKey{TableName: in.TableName, RowID: in.RowID}] = Row{
			TableName: in.TableName,
			RowID:     in.RowID,
			ServerSeq: seq,
			UpdatedAt: in.UpdatedAt,
			DeletedAt: deletedCopy,
			Payload:   payloadCopy,
		}
	}
	a.head = seq
	a.generation++
	a.updatedAt = now
	for id, dev := range a.devices {
		if id == deviceID {
			dev.syncedSeq = seq
			dev.lastSeen = now
		} else {
			dev.syncedSeq = 0
		}
	}
	if deviceID != "" && a.devices[deviceID] == nil {
		a.devices[deviceID] = &memoryDevice{syncedSeq: seq, firstSeen: now, lastSeen: now}
	}
	return RebaselineResult{Head: a.head, Generation: a.generation}, nil
}

func (m *MemoryStore) Reset(_ context.Context, userID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	var nextGen int64 = 2
	if old := m.accounts[userID]; old != nil {
		nextGen = old.generation + 1
	}
	m.accounts[userID] = &memoryAccount{
		head:       0,
		generation: nextGen,
		updatedAt:  m.now().UTC(),
		rows:       map[RowKey]Row{},
		devices:    map[string]*memoryDevice{},
	}
	return nil
}

func (a *memoryAccount) ensureDeviceOnly(deviceID string, now time.Time) {
	if _, ok := a.devices[deviceID]; ok {
		return
	}
	a.devices[deviceID] = &memoryDevice{firstSeen: now, lastSeen: now}
}

func (a *memoryAccount) touchDevice(deviceID string, position int64, now time.Time) {
	position = min(max(0, position), a.head)
	if d, ok := a.devices[deviceID]; ok {
		next := max(d.syncedSeq, position)
		if next == d.syncedSeq {
			return
		}
		d.syncedSeq = next
		d.lastSeen = now
		return
	}
	a.devices[deviceID] = &memoryDevice{
		syncedSeq: position,
		firstSeen: now,
		lastSeen:  now,
	}
}

func (m *MemoryStore) TouchDevice(_ context.Context, userID, deviceID string, position int64) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	a := m.ensure(userID)
	a.touchDevice(deviceID, position, m.now().UTC())
	return nil
}

func (m *MemoryStore) Devices(_ context.Context, userID string, limit int) ([]Device, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	a := m.accounts[userID]
	if a == nil {
		return nil, nil
	}
	out := make([]Device, 0, len(a.devices))
	for id, d := range a.devices {
		out = append(out, Device{
			DeviceID:  id,
			Alias:     d.alias,
			SyncedSeq: d.syncedSeq,
			LastSeen:  d.lastSeen,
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

func (m *MemoryStore) RenameDevice(_ context.Context, userID, deviceID, alias string) (Device, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	a := m.accounts[userID]
	if a == nil {
		return Device{}, ErrDeviceNotFound
	}
	d, ok := a.devices[deviceID]
	if !ok {
		return Device{}, ErrDeviceNotFound
	}
	d.alias = alias
	return Device{
		DeviceID:  deviceID,
		Alias:     d.alias,
		SyncedSeq: d.syncedSeq,
		LastSeen:  d.lastSeen,
	}, nil
}

var sha256Pattern = regexp.MustCompile(`[0-9a-f]{64}`)

// ReferencedHashesFromAccount 从活跃同步行提取被引用的附件 SHA-256 哈希集合。
func ReferencedHashesFromRows(rows map[RowKey]Row) map[string]bool {
	refs := map[string]bool{}
	for _, row := range rows {
		if row.DeletedAt != nil || len(row.Payload) == 0 {
			continue
		}
		switch row.TableName {
		case api.Material, api.MaterialPage, api.Question, api.Message:
			var obj map[string]any
			if err := json.Unmarshal(row.Payload, &obj); err != nil {
				continue
			}
			for _, field := range []string{"source_file_hash", "image_hash"} {
				if v, ok := obj[field].(string); ok && len(v) == 64 && sha256Pattern.MatchString(v) {
					refs[v] = true
				}
			}
			if v, ok := obj["image_hashes_json"].(string); ok && v != "" {
				for _, match := range sha256Pattern.FindAllString(v, -1) {
					refs[match] = true
				}
			}
		}
	}
	return refs
}

func (m *MemoryStore) UnreferencedAttachmentsBefore(_ context.Context, before time.Time, limit int) ([]OrphanedAttachment, error) {
	if m.blobTracker == nil {
		return nil, nil
	}
	m.mu.Lock()
	refsByUser := make(map[string]map[string]bool, len(m.accounts))
	for userID, a := range m.accounts {
		refsByUser[userID] = ReferencedHashesFromRows(a.rows)
	}
	m.mu.Unlock()

	items := m.blobTracker.UnreferencedBefore(before, refsByUser, limit)
	out := make([]OrphanedAttachment, 0, len(items))
	for _, item := range items {
		out = append(out, OrphanedAttachment{UserID: item.UserID, SHA256: item.SHA256})
	}
	return out, nil
}

func (m *MemoryStore) ReclaimUnreferencedAttachment(ctx context.Context, userID, sha string, before time.Time) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.blobTracker == nil || !m.blobTracker.Reclaimable(userID, sha, before) {
		return nil
	}
	if a := m.accounts[userID]; a != nil {
		if ReferencedHashesFromRows(a.rows)[sha] {
			return nil
		}
	}
	if m.orphanReclaimer != nil {
		if err := m.orphanReclaimer(userID, sha); err != nil {
			return err
		}
	}
	return m.blobTracker.ReclaimObject(ctx, userID, sha)
}

func (m *MemoryStore) DeleteUser(_ context.Context, userID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	delete(m.accounts, userID)
	return nil
}

// ValidateDeviceID 检查并裁剪可选设备标识；无效时返回空串。
func ValidateDeviceID(deviceID *string) (string, bool) {
	if deviceID == nil {
		return "", false
	}
	id := strings.TrimSpace(*deviceID)
	if id == "" || len(id) > maxDeviceIDBytes {
		return "", false
	}
	return id, true
}

func ValidateAlias(alias string) (string, bool) {
	alias = strings.TrimSpace(alias)
	return alias, utf8.RuneCountInString(alias) <= maxAliasRunes
}
