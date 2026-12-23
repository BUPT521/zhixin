// Package backup stores whole-database snapshots per account (ADR-0008 step 1).
//
// A snapshot is the client's "版本库备份" zip exactly as exported; the server
// checks its size and SHA-256 but never opens it. Restoring re-runs the
// client's existing pre-checks, so this package adds no new restore path.
package backup

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"io"
	"time"
)

// Meta describes one stored snapshot.
type Meta struct {
	ID            string    `json:"id"`
	SHA256        string    `json:"sha256"`
	Size          int64     `json:"size"`
	SchemaVersion int       `json:"schema_version"`
	DeviceName    string    `json:"device_name"`
	CreatedAt     time.Time `json:"created_at"`
}

var (
	ErrNotFound = errors.New("backup: not found")
	// ErrKeep 表示保留份数小于 1。存储层拒绝这个值，不把它解释成“清空”或
	// “不裁剪”；配置在启动时已经要求正整数，这里是存储层的最后一道校验。
	ErrKeep = errors.New("backup: keep must be at least 1")
)

// Store keeps snapshot metadata and bytes. The production implementation
// keeps metadata in PostgreSQL and bytes in S3-compatible object storage.
type Store interface {
	// Put stores a snapshot and keeps at most `keep` newest per account. A keep
	// below 1 returns ErrKeep and stores nothing; both implementations treat it
	// the same way.
	Put(ctx context.Context, userID string, m Meta, data io.Reader, keep int) error
	List(ctx context.Context, userID string) ([]Meta, error)
	Open(ctx context.Context, userID, id string) (Meta, io.ReadCloser, error)
	// Delete removes one snapshot of the account. It must return ErrNotFound
	// without touching object storage when the (user_id, id) row is missing,
	// so a guessed id cannot delete another account's bytes.
	Delete(ctx context.Context, userID, id string) error
	// DeleteAll removes every snapshot of the account, metadata and bytes, and
	// then clears leftover objects under the account prefix. An empty account
	// is not an error; a failure anywhere is returned.
	DeleteAll(ctx context.Context, userID string) error
	// ListAllKeys returns the object key of every stored snapshot metadata row,
	// across all accounts. Kept for diagnostics and tests; reconciliation uses
	// HasAnyKeys and FilterLiveKeys to avoid loading the full key set into memory.
	ListAllKeys(ctx context.Context) ([]string, error)
	// HasAnyKeys reports whether at least one snapshot metadata row exists.
	HasAnyKeys(ctx context.Context) (bool, error)
	// FilterLiveKeys returns the subset of object keys that have a matching
	// snapshot metadata row in storage. Keys with an invalid shape are omitted.
	FilterLiveKeys(ctx context.Context, keys []string) (map[string]bool, error)
}

func newID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}

// RangeReader 只能读取经过归属核验的当前快照，结束位置为 -1 时读到文件尾。
type RangeReader func(start, end int64) (io.ReadCloser, error)

type RangeOpener interface {
	PrepareRange(ctx context.Context, userID, id string) (Meta, RangeReader, error)
}
