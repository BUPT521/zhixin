// Package blobs 保存附件的字节，按账号与内容的 SHA-256 寻址（/v1/blobs）。
//
// 服务端只核对哈希，不解析内容；同一个账号下相同内容只存一份。字节落在
// objectstore 里，键是 attachments/<账号>/<sha256>（ADR-0016）。账号总量配额
// 由 attachment 索引维护：存储层在写入字节之前先原子预留字节数，所以并发的
// 两次上传不会各自按旧的已用量通过检查。
package blobs

import (
	"context"
	"errors"
	"fmt"
	"io"
	"time"
)

// ErrNotFound 表示账号名下没有这个附件。
var ErrNotFound = errors.New("blobs: 附件不存在")

// ErrStorageFull 是账号附件总量超限的哨兵。存储层返回 *StorageFullError，
// 它同时满足 errors.Is(err, ErrStorageFull)；调用方要读已用量与上限时用
// errors.As 取具体类型。
var ErrStorageFull = errors.New("blobs: 账号附件总量超过上限")

// StorageFullError 报告一次预留会超过账号总量上限，带上当前已用量与上限：
// 处理器在 413 的 extra 里给出 used_bytes 与 limit_bytes（契约如此定义）。
type StorageFullError struct {
	Used  int64
	Limit int64
}

func (e *StorageFullError) Error() string {
	return fmt.Sprintf("blobs: 账号附件已用 %d 字节，上限 %d 字节", e.Used, e.Limit)
}

// Is 让 errors.Is(err, ErrStorageFull) 成立，调用方不必只认具体类型。
func (e *StorageFullError) Is(target error) bool { return target == ErrStorageFull }

// Store 保存并读取附件；附件按内容寻址，写入相同内容的结果相同。
type Store interface {
	// Stat 返回字节数；不存在时返回 ErrNotFound。
	Stat(ctx context.Context, userID, sha string) (int64, error)
	// ExistsBatch 返回请求里当前账号已存在的哈希子集，顺序不限。
	ExistsBatch(ctx context.Context, userID string, shas []string) ([]string, error)
	// Open 返回内容与字节数；不存在时返回 ErrNotFound。
	Open(ctx context.Context, userID, sha string) (io.ReadCloser, int64, error)
	// Save 写入 size 字节；调用方已经核对过内容与 sha 一致，并已用 Reserve
	// 预留过配额。保存失败时调用方会用 Release 回滚。
	Save(ctx context.Context, userID, sha string, size int64, data io.Reader) error
	// Reserve 原子预留 size 字节的账号配额，返回预留后的已用量。同一账号
	// 已有这个 sha 时不重复计数，直接返回当前已用量；超过 limit 时返回
	// *StorageFullError 且不改变任何状态。
	Reserve(ctx context.Context, userID, sha string, size, limit int64) (int64, error)
	// Release 撤销一次预留。字节已经在存储里时保留索引，因为同一内容的并发
	// 上传可能已经写成功；只有字节确实不存在时才删掉索引行。
	Release(ctx context.Context, userID, sha string, size int64) error
	// Used 返回账号已用的附件总字节数；空账号是 0。
	Used(ctx context.Context, userID string) (int64, error)
	// ListAllKeys 返回全部附件索引对应的对象键，保留给排查与测试；后台对账改用
	// HasAnyKeys 与 FilterLiveKeys 分页按批核对，不在内存里载入全库键集合。
	ListAllKeys(ctx context.Context) ([]string, error)
	// HasAnyKeys 报告附件索引表是否至少存在一行。
	HasAnyKeys(ctx context.Context) (bool, error)
	// FilterLiveKeys 返回给定对象键中仍存在对应附件索引行的集合，形状不符的键视为不存在。
	FilterLiveKeys(ctx context.Context, keys []string) (map[string]bool, error)
	// DeleteUser 删除账号名下的全部附件与索引。
	DeleteUser(ctx context.Context, userID string) error
}

// AttachmentRow 是一条附件索引行：账号与内容哈希。清理“索引行在、对象存储里
// 没有字节”的行时用它（见 Service.PruneMissingRows）。
type AttachmentRow struct {
	ProbeAt time.Time
	UserID  string
	SHA256  string
}

// RowPruner 是可选能力：领取最久未核对的一批索引行，按领取时间有条件地删除缺失行。
// PostgreSQL 实现提供。
type RowPruner interface {
	StaleAttachmentRows(ctx context.Context, before time.Time, limit int) ([]AttachmentRow, error)
	DropAttachmentRow(ctx context.Context, row AttachmentRow) (bool, error)
}

// ReservationStore 是可选能力：预留返回单调递增的代次，失败回滚按代次条件删除，
// 避免并发重传已经推进代次时误删新预留的索引行。PostgreSQL 实现提供。
type ReservationStore interface {
	ReserveWithGeneration(ctx context.Context, userID, sha string, size, limit int64) (used int64, gen int64, err error)
	ReleaseGeneration(ctx context.Context, userID, sha string, gen int64) error
}

// RangeOpener 是可选的字节范围读取能力，用于断点续传下载；返回完整字节数。
type RangeOpener interface {
	OpenRange(ctx context.Context, userID, sha string, start, end int64) (io.ReadCloser, int64, error)
}

// Presigner 是可选能力：为附件签发短时直连下载地址；ok 为 false 表示当前未启用直连。
type Presigner interface {
	PresignGet(ctx context.Context, userID, sha string) (url, referer string, ok bool, err error)
}
