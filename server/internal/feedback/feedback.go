// Package feedback 接收应用内反馈：用户填写的正文与可选的诊断摘要。
//
// 反馈登录与否都能提交，服务端不把反馈绑定到账号，也不解析正文与诊断摘要的
// 内容；保存范围与阅读方式见 ADR-0025 与 server/README。反馈与管理 Issues 是
// 两条路：Issues 留给团队成员按缺陷模板登记，反馈接口收的是用户从应用里发出的
// 原话，两者不自动同步。
package feedback

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"time"
)

// Item 是一条已经通过校验、等待保存的反馈。
type Item struct {
	// ID 由服务端生成，用来回复与排查，不是客户端的标识。
	ID string
	// Content 是用户填写的正文。
	Content string
	// Contact 是可选的联系邮箱，留空表示用户不要求回复。
	Contact string
	// AppVersion 是客户端版本名，例如 0.2.0-dev+3。
	AppVersion string
	// Platform 是平台，例如 android。
	Platform string
	// Diagnostics 是客户端在本地说明之后附带的诊断摘要，可为空。
	Diagnostics string
	CreatedAt   time.Time
}

// ErrInvalidInput 表示正文为空或某个字段超出长度、联系邮箱不是普通地址。
// 客户端按这个错误提示修改，不需要知道具体是哪一项。
var ErrInvalidInput = errors.New("feedback: invalid input")

var ErrCapacity = errors.New("feedback: retained feedback limit reached")

// ErrNotFound 表示按编号找不到这条反馈，管理后台据此返回 404。
var ErrNotFound = errors.New("feedback: not found")

const MaxRetainedItems = 10_000

// ListItem 是管理后台列表里的一条反馈。诊断摘要至多 64 KiB，列表不返回它，
// 只标出有没有；读取单条时再取全文。
type ListItem struct {
	ID             string
	Content        string
	Contact        string
	AppVersion     string
	Platform       string
	HasDiagnostics bool
	CreatedAt      time.Time
}

// Store 保存反馈。生产实现写 PostgreSQL；反馈不关联账号，删号不影响它。
type Store interface {
	CreateFeedback(ctx context.Context, item Item) error
	// DeleteBefore 删除创建时间早于 before 的反馈，返回删除的行数。保留期清理
	// 每天调用一次，见 Service.PruneLoop。
	DeleteBefore(ctx context.Context, before time.Time) (int64, error)
}

// AdminStore 是管理后台查看与删除反馈需要的存储子集。读取按提交时间倒序，
// query 匹配编号、正文、联系邮箱、版本与平台；删除一条不存在的反馈返回
// ErrNotFound，让管理接口回 404 而不是悄悄成功。
type AdminStore interface {
	ListFeedback(ctx context.Context, query string, limit, offset int) ([]ListItem, int, error)
	FeedbackByID(ctx context.Context, id string) (Item, error)
	DeleteFeedback(ctx context.Context, id string) error
}

// Repository 是反馈的完整存储：公开提交与保留期清理用 Store，管理后台用
// AdminStore。
type Repository interface {
	Store
	AdminStore
}

func newID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}
