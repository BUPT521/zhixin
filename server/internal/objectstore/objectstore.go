// Package objectstore 保存字节对象：整库备份与附件。
//
// 键是 bucket 内的相对路径，整库备份是 backups/<账号>/<id>.zip，附件是
// attachments/<账号>/<sha256>；S3 兼容存储、本地目录与内存三种实现共用这套键
// （ADR-0016、ADR-0037）。三种实现都在核对大小之后才把对象放到最终位置，读取方
// 不会看到写了一半的备份或附件。
package objectstore

import (
	"context"
	"errors"
	"io"
	"strings"
	"time"
)

// Info 描述一个对象的大小与内容类型。写入时 Size 必须等于 data 的字节数。
type Info struct {
	Size        int64
	ContentType string
	ModTime     time.Time
	VersionID   string
	ETag        string
}

// Object 是前缀下列出的一个对象：键与写入时间。列目录只服务于备份对账（按
// 前缀找出没有元数据的遗留对象）与排查遗留字节，不返回大小、内容类型这类只有
// 写入方关心的字段；ModTime 由备份对账用来判断对象是否超过宽限期，见 ADR-0037。
type Object struct {
	Key     string
	ModTime time.Time
	ETag    string
}

// ErrNotFound 表示键下没有对象。
var ErrNotFound = errors.New("objectstore: 对象不存在")

// 对象键的公共前缀只在这里定义：备份、附件的键、删除账号时的账号前缀，以及
// 后台对账扫描的前缀都从这几个常量拼出来，键规则因此只有一处（ADR-0037）。
const (
	// BackupObjectPrefix 是全部整库备份对象共用的键前缀。
	BackupObjectPrefix = "backups/"
	// AttachmentObjectPrefix 是全部附件对象共用的键前缀。
	AttachmentObjectPrefix = "attachments/"
	// UploadStagingPrefix 下的键只用于直传，任何正式附件查询均不能读到它们。
	UploadStagingPrefix = AttachmentObjectPrefix + ".upload-staging/"
	// QuarantinePrefix 是对象对账把待删遗留对象移入隔离区时使用的键前缀（Z10）。
	QuarantinePrefix = "quarantine/"
)

// BackupKey 是整库备份在对象存储里的键：backups/<账号>/<id>.zip。
func BackupKey(userID, id string) string {
	return BackupPrefix(userID) + id + ".zip"
}

// ParseBackupKey 解析整库备份的对象键，返回账号编号与备份编号；格式不符时返回 false。
func ParseBackupKey(key string) (userID, id string, ok bool) {
	rest, found := strings.CutPrefix(key, BackupObjectPrefix)
	if !found {
		return "", "", false
	}
	userID, file, found := strings.Cut(rest, "/")
	if !found || userID == "" || strings.Contains(file, "/") {
		return "", "", false
	}
	id, found = strings.CutSuffix(file, ".zip")
	if !found || id == "" {
		return "", "", false
	}
	return userID, id, true
}

// BackupPrefix 是一个账号全部备份的前缀，删除账号时按它清理。
func BackupPrefix(userID string) string { return BackupObjectPrefix + userID + "/" }

// AttachmentKey 是附件在对象存储里的键：attachments/<账号>/<sha256>。
func AttachmentKey(userID, sha string) string {
	return AttachmentPrefix(userID) + sha
}

// ParseAttachmentKey 解析附件的对象键，返回账号编号与内容哈希；格式不符时返回 false。
func ParseAttachmentKey(key string) (userID, sha string, ok bool) {
	rest, found := strings.CutPrefix(key, AttachmentObjectPrefix)
	if !found {
		return "", "", false
	}
	userID, sha, found = strings.Cut(rest, "/")
	if !found || userID == "" || sha == "" || strings.Contains(sha, "/") {
		return "", "", false
	}
	return userID, sha, true
}

// AttachmentPrefix 是一个账号全部附件的前缀。
func AttachmentPrefix(userID string) string {
	return AttachmentObjectPrefix + userID + "/"
}

// UserUploadStagingPrefix 是一个账号的直传暂存目录，与正式附件目录分开清理。
func UserUploadStagingPrefix(userID string) string { return UploadStagingPrefix + userID + "/" }

// QuarantineKey 返回遗留对象移入隔离区之后的对象键：quarantine/<日期>/<原键>。
func QuarantineKey(date, key string) string {
	return QuarantinePrefix + date + "/" + strings.TrimPrefix(key, "/")
}

// ParseQuarantineKey 解析隔离区对象键，返回隔离日期与原始对象键。
func ParseQuarantineKey(key string) (time.Time, string, bool) {
	rest, ok := strings.CutPrefix(key, QuarantinePrefix)
	if !ok {
		return time.Time{}, "", false
	}
	slash := strings.IndexByte(rest, '/')
	if slash <= 0 || slash+1 >= len(rest) {
		return time.Time{}, "", false
	}
	day, err := time.Parse("2006-01-02", rest[:slash])
	if err != nil {
		return time.Time{}, "", false
	}
	return day.UTC(), rest[slash+1:], true
}

// Store 是三种实现共用的接口。
type Store interface {
	// Put 写入一个对象，Info.Size 必须等于 data 的字节数。
	Put(ctx context.Context, key string, data io.Reader, info Info) error
	// Copy 把 src 指向的对象复制到 dst；src 不存在时返回 ErrNotFound。
	Copy(ctx context.Context, src, dst string) error
	// Open 返回对象内容与元数据；不存在时返回 ErrNotFound。
	Open(ctx context.Context, key string) (io.ReadCloser, Info, error)
	// Stat 只取元数据；不存在时返回 ErrNotFound。
	Stat(ctx context.Context, key string) (Info, error)
	// Remove 删除一个对象；不存在时不算错误。
	Remove(ctx context.Context, key string) error
	// RemovePrefix 删除以 prefix 开头的全部对象，删除账号时用。
	RemovePrefix(ctx context.Context, prefix string) error
	// List 返回以 prefix 开头的全部对象；没有对象时返回空切片而不是错误。
	// 备份对账要按前缀列出对象，所以三种实现都要能列目录。
	List(ctx context.Context, prefix string) ([]Object, error)
	// ListPage 返回 prefix 下键严格大于 after 的至多 limit 个对象，按键升序；
	// after 为空时从第一个对象开始。嵌入池的每周全量对账按页扫描，不把整个
	// 前缀的对象清单读进内存。
	ListPage(ctx context.Context, prefix, after string, limit int) ([]Object, error)
	// Ping 报告存储是否可用，供 /readyz 使用。
	Ping(ctx context.Context) error
}

// RangeReader 是可选的字节范围读取能力；start 与 end 都是 0-based 闭区间，
// end 为负数时读到对象末尾。Info.Size 返回对象完整字节数。
type RangeReader interface {
	OpenRange(ctx context.Context, key string, start, end int64) (io.ReadCloser, Info, error)
}

// Presigner 是可选的本地签名能力：为对象签发短时直连下载地址；ok 为 false
// 表示未启用直连下载（ADR-0176）。
type Presigner interface {
	PresignGet(ctx context.Context, key, contentType string) (url, referer string, ok bool, err error)
}

type UploadSigner interface {
	PresignUpload(ctx context.Context, key string, size int64) (url, referer string, err error)
}
