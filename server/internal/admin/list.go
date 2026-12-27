package admin

import (
	"errors"
	"fmt"
	"strings"
	"unicode/utf8"
)

const (
	// DefaultLimit 是管理后台列表不传 limit 时返回的条数。
	DefaultLimit = 20
	// MaxLimit 是一页最多返回的条数。
	MaxLimit = 100
	// MaxOffset 是允许的最大偏移，避免翻页翻得太深把查询拖慢。
	MaxOffset = 100000
	// MaxQuery 是搜索词的最大字符数。
	MaxQuery = 254
)

var (
	ErrLimit  = fmt.Errorf("limit: 1 to %d", MaxLimit)
	ErrOffset = fmt.Errorf("offset: 0 to %d", MaxOffset)
	ErrQuery  = errors.New("query is too long")
)

// Limit 返回校验后的每页条数：缺省取 DefaultLimit，越界返回 ErrLimit。
func Limit(value *int) (int, error) {
	if value == nil {
		return DefaultLimit, nil
	}
	if *value < 1 || *value > MaxLimit {
		return 0, ErrLimit
	}
	return *value, nil
}

// Offset 返回校验后的偏移：缺省为零，越界返回 ErrOffset。
func Offset(value *int) (int, error) {
	if value == nil {
		return 0, nil
	}
	if *value < 0 || *value > MaxOffset {
		return 0, ErrOffset
	}
	return *value, nil
}

// Query 校验搜索词的长度，超过 MaxQuery 个字符时返回 ErrQuery；整理空白由调用方做。
func Query(value string) error {
	if !utf8.ValidString(value) || strings.IndexByte(value, 0) >= 0 {
		return errors.New("query contains invalid text")
	}
	if utf8.RuneCountInString(value) > MaxQuery {
		return ErrQuery
	}
	return nil
}

type listPage struct {
	query         string
	limit, offset int
}

// 账号和反馈共用搜索、分页规则。先去除两端空白，再按字符数校验，越界时明确拒绝。
func parseList(query *string, limit, offset *int) (listPage, error) {
	size, err := Limit(limit)
	if err != nil {
		return listPage{}, err
	}
	start, err := Offset(offset)
	if err != nil {
		return listPage{}, err
	}
	page := listPage{limit: size, offset: start}
	if query != nil {
		page.query = strings.TrimSpace(*query)
	}
	if err := Query(page.query); err != nil {
		return listPage{}, err
	}
	return page, nil
}
