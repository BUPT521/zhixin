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
	"sort"
	"sync"
	"time"

	"github.com/BUPT521/zhixin/server/internal/objectstore"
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
	// ListAllKeys 返回全部附件索引对应的对象键，供后台对账比对 attachments/
	// 下的对象：库里查不到的键是遗留字节，见 ADR-0037。
	ListAllKeys(ctx context.Context) ([]string, error)
	// DeleteUser 删除账号名下的全部附件与索引。
	DeleteUser(ctx context.Context, userID string) error
}

// AttachmentRow 是一条附件索引行：账号与内容哈希。清理“索引行在、对象存储里
// 没有字节”的行时用它（见 Service.PruneMissingRows）。
type AttachmentRow struct {
	UserID string
	SHA256 string
}

// RowPruner 是可选能力：按创建时间列出一批附件索引行，并删掉其中一条。
// PostgreSQL 实现提供；内存实现的索引随进程消失，重启之后本来就没有这些行。
type RowPruner interface {
	StaleAttachmentRows(ctx context.Context, before time.Time, limit int) ([]AttachmentRow, error)
	DropAttachmentRow(ctx context.Context, userID, sha256 string) error
}

// ObjectStore 是生产实现：附件键放在共享的对象存储里，配额索引留在进程内存。
//
// 索引只在内存里的代价是重启之后配额从 0 重新算起；PostgreSQL 装配下改用
// pg.Store 的 attachment 表，索引与账号一起持久化。
type ObjectStore struct {
	objects objectstore.Store

	// mu 保护 index 与 orphaned。键是账号，值是 sha256 到字节数 / 让位时刻；只记
	// 配额与回收需要的索引，字节本身在 objects 里。
	mu       sync.Mutex
	index    map[string]map[string]int64
	orphaned map[string]map[string]time.Time
}

// NewStore 用给定的对象存储实现附件存储。
func NewStore(objects objectstore.Store) *ObjectStore {
	return &ObjectStore{
		objects:  objects,
		index:    map[string]map[string]int64{},
		orphaned: map[string]map[string]time.Time{},
	}
}

func (o *ObjectStore) Stat(ctx context.Context, userID, sha string) (int64, error) {
	info, err := o.objects.Stat(ctx, objectstore.AttachmentKey(userID, sha))
	if err != nil {
		return 0, mapErr(err)
	}
	return info.Size, nil
}

func (o *ObjectStore) ExistsBatch(ctx context.Context, userID string, shas []string) ([]string, error) {
	existing := make([]string, 0, len(shas))
	for _, sha := range shas {
		if _, err := o.objects.Stat(ctx, objectstore.AttachmentKey(userID, sha)); err == nil {
			existing = append(existing, sha)
		} else if !errors.Is(err, objectstore.ErrNotFound) {
			return nil, err
		}
	}
	return existing, nil
}

func (o *ObjectStore) Open(ctx context.Context, userID, sha string) (io.ReadCloser, int64, error) {
	rc, info, err := o.objects.Open(ctx, objectstore.AttachmentKey(userID, sha))
	if err != nil {
		return nil, 0, mapErr(err)
	}
	return rc, info.Size, nil
}

func (o *ObjectStore) Save(ctx context.Context, userID, sha string, size int64, data io.Reader) error {
	return o.objects.Put(ctx, objectstore.AttachmentKey(userID, sha), data, objectstore.Info{
		Size:        size,
		ContentType: "application/octet-stream",
	})
}

// Reserve 在锁内完成“查重、求和、写入”，同一账号的两次预留因此排队；limit
// 小于等于 0 表示不设上限（只有测试与本地联调会这样配）。
func (o *ObjectStore) Reserve(_ context.Context, userID, sha string, size, limit int64) (int64, error) {
	o.mu.Lock()
	defer o.mu.Unlock()
	files := o.index[userID]
	if _, ok := files[sha]; ok {
		if marks := o.orphaned[userID]; marks != nil {
			delete(marks, sha)
		}
		return sumSizes(files), nil
	}
	used := sumSizes(files)
	if limit > 0 && used+size > limit {
		return used, &StorageFullError{Used: used, Limit: limit}
	}
	if files == nil {
		files = map[string]int64{}
		o.index[userID] = files
	}
	files[sha] = size
	return used + size, nil
}

// Release 先看字节是否还在：还在说明这次保存失败的是本次写入，同一内容的并发
// 上传可能已经成功并把索引建好，删掉索引会让配额少算；只有字节确实不存在时才
// 撤销索引。
func (o *ObjectStore) Release(ctx context.Context, userID, sha string, _ int64) error {
	if _, err := o.objects.Stat(ctx, objectstore.AttachmentKey(userID, sha)); err == nil {
		return nil
	} else if !errors.Is(err, objectstore.ErrNotFound) {
		return err
	}
	o.mu.Lock()
	defer o.mu.Unlock()
	if files := o.index[userID]; files != nil {
		delete(files, sha)
		if len(files) == 0 {
			delete(o.index, userID)
		}
	}
	return nil
}

func (o *ObjectStore) Used(_ context.Context, userID string) (int64, error) {
	o.mu.Lock()
	defer o.mu.Unlock()
	return sumSizes(o.index[userID]), nil
}

// ListAllKeys 按内存索引拼出对象键；重建进程之后索引为空，这与内存对象存储
// 一起丢失字节的语义一致（进程内实现只用于开发与测试）。
func (o *ObjectStore) ListAllKeys(_ context.Context) ([]string, error) {
	o.mu.Lock()
	defer o.mu.Unlock()
	var out []string
	for userID, files := range o.index {
		for sha := range files {
			out = append(out, objectstore.AttachmentKey(userID, sha))
		}
	}
	return out, nil
}

func (o *ObjectStore) DeleteUser(ctx context.Context, userID string) error {
	o.mu.Lock()
	delete(o.index, userID)
	delete(o.orphaned, userID)
	o.mu.Unlock()
	return o.objects.RemovePrefix(ctx, objectstore.AttachmentPrefix(userID))
}

// ClearOrphaned 清除一个账号指定哈希（或当 hashes 为 nil 时全部哈希）上的待回收标记（Z11）。
func (o *ObjectStore) ClearOrphaned(userID string, hashes []string) {
	o.mu.Lock()
	defer o.mu.Unlock()
	marks := o.orphaned[userID]
	if marks == nil {
		return
	}
	if hashes == nil {
		delete(o.orphaned, userID)
		return
	}
	for _, h := range hashes {
		delete(marks, h)
	}
}

// ReconcileRefs 按仍被引用的集合（live）标记未被引用的附件并保留最早的 orphaned_at，
// 仍在集合里的清除标记；reclaim 为假时只清除标记、不新增，因为服务端日志还没压缩，
// 旧提交引用的附件仍然要能下载（Z11）。仅用于内存测试后端同步回收行为。
func (o *ObjectStore) ReconcileRefs(userID string, live map[string]bool, now time.Time, reclaim bool) {
	o.mu.Lock()
	defer o.mu.Unlock()
	files := o.index[userID]
	if len(files) == 0 {
		return
	}
	marks := o.orphaned[userID]
	if marks == nil {
		marks = map[string]time.Time{}
		o.orphaned[userID] = marks
	}
	for sha := range files {
		if live[sha] {
			delete(marks, sha)
			continue
		}
		if !reclaim {
			continue
		}
		if _, ok := marks[sha]; !ok {
			marks[sha] = now
		}
	}
}

// OrphanedBefore 返回待回收时间早于 before 且不在 exclude 中的哈希列表（Z11）。
func (o *ObjectStore) OrphanedBefore(userID string, before time.Time, exclude map[string]bool) []string {
	o.mu.Lock()
	defer o.mu.Unlock()
	marks := o.orphaned[userID]
	if len(marks) == 0 {
		return nil
	}
	out := make([]string, 0, len(marks))
	for sha, at := range marks {
		if !at.Before(before) || exclude[sha] {
			continue
		}
		out = append(out, sha)
	}
	sort.Strings(out)
	return out
}

// AllOrphanedBefore 返回所有账号中待回收时间早于 before 的 (userID, sha256) 对，供定期回收（Z11）。
func (o *ObjectStore) AllOrphanedBefore(before time.Time, excludeByUser map[string]map[string]bool, limit int) []struct{ UserID, SHA256 string } {
	o.mu.Lock()
	defer o.mu.Unlock()
	var out []struct{ UserID, SHA256 string }
	for userID, marks := range o.orphaned {
		excl := excludeByUser[userID]
		for sha, at := range marks {
			if !at.Before(before) || excl[sha] {
				continue
			}
			out = append(out, struct{ UserID, SHA256 string }{UserID: userID, SHA256: sha})
			if limit > 0 && len(out) >= limit {
				return out
			}
		}
	}
	return out
}

// Reclaimable 报告这个哈希是否仍然待回收；回收前复核，避免删掉已经重新引用的附件。
func (o *ObjectStore) Reclaimable(userID, sha string) bool {
	o.mu.Lock()
	defer o.mu.Unlock()
	_, ok := o.orphaned[userID][sha]
	return ok
}

// ReclaimObject 从内存对象存储与配额索引里删除指定附件，释放账号配额（Z11）。
func (o *ObjectStore) ReclaimObject(ctx context.Context, userID, sha string) error {
	if err := o.objects.Remove(ctx, objectstore.AttachmentKey(userID, sha)); err != nil {
		return err
	}
	o.mu.Lock()
	defer o.mu.Unlock()
	if files := o.index[userID]; files != nil {
		delete(files, sha)
		if len(files) == 0 {
			delete(o.index, userID)
		}
	}
	if marks := o.orphaned[userID]; marks != nil {
		delete(marks, sha)
		if len(marks) == 0 {
			delete(o.orphaned, userID)
		}
	}
	return nil
}

func sumSizes(files map[string]int64) int64 {
	var total int64
	for _, size := range files {
		total += size
	}
	return total
}

func mapErr(err error) error {
	if errors.Is(err, objectstore.ErrNotFound) {
		return ErrNotFound
	}
	return err
}
