// Package syncsvc 实现知新 Sync v2 行级最后写入胜出（LWW）游标增量同步与云端重基线（ADR-0120、ADR-0125）。
package syncsvc

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"regexp"
	"strings"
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
	// MaxRebaselineChunkRows 与 MaxRebaselineChunkBytes 约束一次分块上传的块大小；
	// 总量仍受 MaxRebaselineRows 与 MaxRebaselineBytes 约束。
	MaxRebaselineChunkRows  = 2000
	MaxRebaselineChunkBytes = 16 << 20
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

	// RebaselineSessionTTL 是暂存会话从建立到必须提交的最长时间。
	RebaselineSessionTTL = time.Hour

	DefaultAttachmentGrace = 24 * time.Hour
	maxFutureSkew          = 24 * time.Hour

	deviceListLimit  = 50
	maxDeviceIDBytes = 64
	maxAliasRunes    = 64
	maxRowIDBytes    = 128
)

var (
	ErrInvalid            = errors.New("sync: invalid request")
	ErrLegacyBaseline     = errors.New("sync: legacy baseline requires confirmed replacement")
	ErrBaselineChanged    = errors.New("sync: baseline changed")
	ErrGenerationMismatch = errors.New("sync: cloud generation mismatch")
	ErrPushTooLarge       = errors.New("sync: push exceeds size limit")
	ErrPullTooLarge       = errors.New("sync: next row exceeds pull page budget")
	ErrStorageFull        = errors.New("sync: account sync storage limit reached")
	ErrDeviceNotFound     = errors.New("sync: device is not in the roster")
	// ErrRebaselineSessionNotFound 与 ErrRebaselineSessionExpired 表示暂存会话不存在、
	// 已过期或已经提交；两者都映射成 404 not_found。
	ErrRebaselineSessionNotFound = errors.New("sync: rebaseline session not found")
	ErrRebaselineSessionExpired  = errors.New("sync: rebaseline session expired")
	// ErrRebaselineChunkTooLarge 表示单块超过行数或字节上限，ErrRebaselineTooLarge
	// 表示累计超过 50000 行或 32 MiB；两者都映射成 413 payload_too_large。
	ErrRebaselineChunkTooLarge = errors.New("sync: rebaseline chunk exceeds size limit")
	ErrRebaselineTooLarge      = errors.New("sync: rebaseline exceeds total size limit")
	// ErrSchemaVersionOutOfRange 表示请求上报的客户端库结构版本不在服务端接受
	// 的区间内（ADR-0159）。下限高于请求版本时客户端应升级应用，上限低于请求
	// 版本时客户端应暂停同步并等待服务端更新。
	ErrSchemaVersionOutOfRange = errors.New("sync: client schema version out of range")
)

// LegacySchemaVersion 是旧客户端没有上报 X-Schema-Version 时按此版本处理
// （ADR-0159）。43 之前发出的客户端不带这个请求头；服务端下限仍接受 42 时
// 它们照常同步。
const LegacySchemaVersion = 42

// SchemaRange 是服务端接受的客户端库结构版本区间，两端都含。
type SchemaRange struct {
	Min int
	Max int
}

// Accepts 报告版本是否落在区间内。
func (r SchemaRange) Accepts(version int) bool {
	return version >= r.Min && version <= r.Max
}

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

// RebaselineSession 是两阶段重建的暂存会话；Generation 与 Head 是建立会话时账号
// 的当前值，开始请求核对失败时也带回当前值供客户端重新对齐。
type RebaselineSession struct {
	SessionID  string
	ExpiresAt  time.Time
	Generation int64
	Head       int64
	MaxRows    int64
	MaxBytes   int64
}

// RebaselineChunk 是分块上传后截至本块的累计值。
type RebaselineChunk struct {
	ReceivedRows  int64
	ReceivedBytes int64
}

type Device struct {
	DeviceID  string
	Alias     string
	SyncedSeq int64
	// SchemaVersion 是这台设备最近上报的客户端库结构版本；0 表示还没有上报过，
	// 服务端据此判断能否提高 min_client_schema_version（ADR-0159）。
	SchemaVersion int
	LastSeen      time.Time
}

type OrphanedAttachment struct {
	UserID string
	SHA256 string
}

// Store 是 Sync v2 持久层契约，世代与 LWW 判定由 PostgreSQL 事务保证。
type Store interface {
	State(ctx context.Context, userID string) (State, error)
	Push(ctx context.Context, userID string, clientGen int64, rows []RowInput, deviceID string) (PushResult, error)
	PullPage(ctx context.Context, userID string, afterSeq, clientGen int64, limit int, maxBytes int64) (PullPage, error)
	Rebaseline(ctx context.Context, userID string, expected State, rows []RowInput, deviceID string) (RebaselineResult, error)
	RebaselineStart(ctx context.Context, userID string, expected State, expiresAt time.Time) (RebaselineSession, error)
	RebaselineChunk(ctx context.Context, userID, sessionID string, rows []RowInput, now time.Time) (RebaselineChunk, error)
	RebaselineCommit(ctx context.Context, userID, sessionID, deviceID string, now time.Time) (RebaselineResult, error)
	DeleteExpiredRebaselineSessions(ctx context.Context, now time.Time) (int64, error)
	Reset(ctx context.Context, userID string) error
	TouchDevice(ctx context.Context, userID, deviceID string, position int64, schemaVersion int) error
	Devices(ctx context.Context, userID string, limit int) ([]Device, error)
	RenameDevice(ctx context.Context, userID, deviceID, alias string) (Device, error)
	UnreferencedAttachmentsBefore(ctx context.Context, before time.Time, limit int) ([]OrphanedAttachment, error)
	ReclaimUnreferencedAttachment(ctx context.Context, userID, sha string, before time.Time) error
	DeleteUser(ctx context.Context, userID string) error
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
//
// 服务端只校验传输层必需字段：表名必须是已知同步表，主键非空且不超过长度上限，
// 更新时间非零，非墓碑行必须带一个 JSON 对象载荷。载荷按不透明 JSONB 存储，不按
// 各表列集合校验键，因此未知键原样保留（供更新版本客户端读取）、缺少可选列允许、
// 只带部分列的旧客户端也能写入；列级的“必需列存在”宽容读取由客户端负责
// （ADR-0154 决定 5）。墓碑语义优先：删除标记非空时载荷一律丢弃，既不校验也不合并。
func ValidateRowInput(in api.SyncRowInput) (RowInput, error) {
	return validateRowInputAt(in, time.Now())
}

func validateRowInputAt(in api.SyncRowInput, now time.Time) (RowInput, error) {
	if !in.TableName.Valid() {
		return RowInput{}, ErrInvalid
	}
	// 在截断到微秒之前检查原始时间，避免错误的设备时钟长期阻止其他设备更新这一行。
	latest := now.Add(maxFutureSkew)
	if in.UpdatedAt.After(latest) || (in.DeletedAt != nil && in.DeletedAt.After(latest)) {
		return RowInput{}, ErrInvalid
	}
	rowID := strings.TrimSpace(in.RowId)
	if rowID == "" || len(rowID) > maxRowIDBytes || strings.ContainsRune(rowID, 0) || in.UpdatedAt.IsZero() {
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
		if len(trimmed) == 0 || trimmed[0] != '{' || !json.Valid(trimmed) || containsUnescapedNullEscape(trimmed) {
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

var sha256Pattern = regexp.MustCompile(`^[0-9a-f]{64}$`)

// ReferencedHashesFromRows 从活跃同步行提取被引用的附件 SHA-256 哈希集合。
func ReferencedHashesFromRows(rows map[RowKey]Row) map[string]bool {
	refs := map[string]bool{}
	for _, row := range rows {
		if row.DeletedAt != nil || len(row.Payload) == 0 {
			continue
		}
		var obj map[string]any
		if json.Unmarshal(row.Payload, &obj) != nil {
			continue
		}
		for key, value := range obj {
			switch {
			case strings.HasSuffix(key, "_hash"):
				if hash, ok := value.(string); ok && sha256Pattern.MatchString(hash) {
					refs[hash] = true
				}
			case strings.HasSuffix(key, "_hashes_json"):
				if encoded, ok := value.(string); ok {
					if json.Unmarshal([]byte(encoded), &value) != nil {
						continue
					}
				}
				items, _ := value.([]any)
				for _, item := range items {
					if hash, ok := item.(string); ok && sha256Pattern.MatchString(hash) {
						refs[hash] = true
					}
				}
			}
		}
	}
	return refs
}

// containsUnescapedNullEscape 报告 JSON 载荷里是否含 PostgreSQL JSONB 拒绝的
// \u0000 转义序列（跳过被反斜杠转义的字面量 \\u0000）。
func containsUnescapedNullEscape(data []byte) bool {
	for i := 0; i+6 <= len(data); i++ {
		if data[i] != '\\' {
			continue
		}
		if data[i+1] == '\\' {
			i++
			continue
		}
		if (data[i+1] == 'u' || data[i+1] == 'U') &&
			data[i+2] == '0' && data[i+3] == '0' && data[i+4] == '0' && data[i+5] == '0' {
			return true
		}
	}
	return false
}

// ValidateDeviceID 检查并裁剪可选设备标识；无效时返回空串。
func ValidateDeviceID(deviceID *string) (string, bool) {
	if deviceID == nil {
		return "", false
	}
	id := strings.TrimSpace(*deviceID)
	if id == "" || len(id) > maxDeviceIDBytes || strings.ContainsRune(id, 0) {
		return "", false
	}
	return id, true
}

func ValidateAlias(alias string) (string, bool) {
	alias = strings.TrimSpace(alias)
	return alias, !strings.ContainsRune(alias, 0) && utf8.RuneCountInString(alias) <= maxAliasRunes
}
