// Package glitchtip 是管理后台访问自建 GlitchTip 的 HTTP 客户端。
//
// 客户端读取问题和事件，写入仅限解决与重新打开问题。令牌只放在
// Authorization 头里，错误与日志都不带令牌、响应正文或上游请求头。
package glitchtip

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/netip"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const (
	// Organization 是知新客户端在 GlitchTip 里的组织 slug。
	Organization = "zhixin"
	// maxResponseBytes 限制一次上游响应的读取量，避免异常上游占满进程内存。
	maxResponseBytes int64 = 8 << 20
	defaultTimeout         = 5 * time.Second
)

var (
	// ErrNotFound 表示上游明确返回 404，由处理器决定是否映射为“不存在”。
	ErrNotFound = errors.New("glitchtip resource not found")
	// ErrInvalidResponse 表示上游返回了无法解析的响应。
	ErrInvalidResponse = errors.New("glitchtip returned an invalid response")
	// ErrResponseTooLarge 表示上游响应超过读取上限。
	ErrResponseTooLarge = errors.New("glitchtip response exceeds the size limit")
)

// StatusError 是上游返回的非 2xx、非 404 状态；正文不进入错误文本。
type StatusError struct {
	StatusCode int
}

func (e *StatusError) Error() string {
	return fmt.Sprintf("glitchtip returned status %d", e.StatusCode)
}

// ListQuery 是问题与事件列表共用的分页条件。
type ListQuery struct {
	Status string
	Limit  int
	Cursor string
}

// Issue 是管理后台需要的问题字段，不含原始事件或用户信息。
type Issue struct {
	ID         string
	Type       string
	Summary    string
	EventCount int64
	FirstSeen  time.Time
	LastSeen   time.Time
	Resolved   bool
	Muted      bool
}

// IssuePage 是一页问题以及 GlitchTip Link 头给出的下一页游标。
type IssuePage struct {
	Issues     []Issue
	NextCursor string
	Total      int64
}

// EventSummary 是问题详情里事件列表的一行。
type EventSummary struct {
	ID        string
	EventID   string
	CreatedAt time.Time
	Platform  string
	Type      string
	Summary   string
}

// EventPage 是一页事件以及下一页游标。
type EventPage struct {
	Events     []EventSummary
	NextCursor string
	Total      int64
}

// Frame 是堆栈帧里适合管理后台展示的字段；响应中的局部变量 vars 不会进入 DTO。
type Frame struct {
	Filename string
	Function string
	Module   string
	Package  string
	Line     int
	Column   int
	InApp    bool
}

// EventDetail 是单个事件的堆栈详情。
type EventDetail struct {
	ID        string
	EventID   string
	CreatedAt time.Time
	Platform  string
	Type      string
	Summary   string
	Frames    []Frame
}

// Client 是 GlitchTip 客户端。
type Client struct {
	base  string
	token string
	http  *http.Client
}

// ValidBaseURL 只允许回环地址通过明文 HTTP 传输管理凭据。
func ValidBaseURL(u *url.URL) bool {
	if u == nil || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return false
	}
	addr, _ := netip.ParseAddr(u.Hostname())
	return u.Scheme == "https" || u.Scheme == "http" && (addr.IsLoopback() || strings.EqualFold(u.Hostname(), "localhost"))
}

// New 校验基地址与令牌，构造带短超时的客户端。基地址可以带路径前缀。
func New(baseURL, token string, timeout time.Duration) (*Client, error) {
	baseURL = strings.TrimSpace(baseURL)
	token = strings.TrimSpace(token)
	if baseURL == "" || token == "" {
		return nil, errors.New("glitchtip URL and token are required")
	}
	u, err := url.Parse(baseURL)
	if err != nil || !ValidBaseURL(u) {
		return nil, errors.New("glitchtip URL must be an HTTPS or loopback HTTP base URL without query or fragment")
	}
	if strings.ContainsAny(token, " \t\r\n") {
		return nil, errors.New("glitchtip token contains whitespace")
	}
	u.Path = strings.TrimRight(u.Path, "/")
	u.RawPath = ""
	if timeout <= 0 {
		timeout = defaultTimeout
	}
	return &Client{
		base:  u.String(),
		token: token,
		http: &http.Client{
			Timeout: timeout,
			CheckRedirect: func(*http.Request, []*http.Request) error {
				return http.ErrUseLastResponse
			},
		},
	}, nil
}

func (c *Client) endpoint(parts ...string) string {
	all := append([]string{"api", "0", "organizations", Organization}, parts...)
	joined, err := url.JoinPath(c.base, all...)
	if err != nil {
		// base 已在 New 校验；这里保留一个不会把令牌写进错误的兜底值。
		return strings.TrimRight(c.base, "/") + "/api/0/organizations/" + Organization + "/"
	}
	return strings.TrimRight(joined, "/") + "/"
}

func (c *Client) get(ctx context.Context, endpoint string, query url.Values, dst any) (header http.Header, err error) {
	if len(query) > 0 {
		endpoint += "?" + query.Encode()
	}
	return c.request(ctx, http.MethodGet, endpoint, nil, dst)
}

func (c *Client) request(ctx context.Context, method, endpoint string, payload io.Reader, dst any) (http.Header, error) {
	req, err := http.NewRequestWithContext(ctx, method, endpoint, payload)
	if err != nil {
		return nil, errors.New("glitchtip request could not be created")
	}
	req.Header.Set("Authorization", "Bearer "+c.token)
	req.Header.Set("Accept", "application/json")
	if payload != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := c.http.Do(req)
	if err != nil {
		return nil, fmt.Errorf("glitchtip request failed: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound {
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		return nil, ErrNotFound
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		return nil, &StatusError{StatusCode: resp.StatusCode}
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxResponseBytes+1))
	if err != nil {
		return nil, errors.New("glitchtip response could not be read")
	}
	if int64(len(body)) > maxResponseBytes {
		return nil, ErrResponseTooLarge
	}
	if err := json.Unmarshal(body, dst); err != nil {
		return nil, ErrInvalidResponse
	}
	return resp.Header, nil
}

type pageMeta struct {
	NextCursor string
	Total      int64
}

var nextLinkPattern = regexp.MustCompile(`<([^>]+)>\s*;\s*rel="next"`)
var resultsFalsePattern = regexp.MustCompile(`;\s*results="false"(?:;|\s|,|$)`)

func metaFromHeader(header http.Header) pageMeta {
	meta := pageMeta{}
	for _, value := range header.Values("Link") {
		for _, segment := range strings.Split(value, ",") {
			match := nextLinkPattern.FindStringSubmatch(segment)
			if len(match) != 2 {
				continue
			}
			// GlitchTip/Sentry 末页仍会带 rel="next"，同时标 results="false"。
			if resultsFalsePattern.MatchString(segment) {
				break
			}
			next, err := url.Parse(match[1])
			if err != nil {
				continue
			}
			meta.NextCursor = next.Query().Get("cursor")
			break
		}
		if meta.NextCursor != "" {
			break
		}
	}
	if raw := header.Get("X-Hits"); raw != "" {
		if total, err := strconv.ParseInt(strings.TrimSpace(raw), 10, 64); err == nil {
			meta.Total = total
		}
	}
	return meta
}

func listValues(query ListQuery) url.Values {
	values := url.Values{}
	if query.Limit > 0 {
		values.Set("limit", strconv.Itoa(query.Limit))
	}
	if query.Cursor != "" {
		values.Set("cursor", query.Cursor)
	}
	if query.Status != "" && query.Status != "all" {
		values.Set("query", "is:"+query.Status)
	}
	return values
}

type issueMetadata struct {
	Type    string `json:"type"`
	Value   string `json:"value"`
	Title   string `json:"title"`
	Message string `json:"message"`
}

type issueWire struct {
	ID        flexibleString `json:"id"`
	Count     flexibleString `json:"count"`
	Type      string         `json:"type"`
	Status    string         `json:"status"`
	Title     string         `json:"title"`
	Message   string         `json:"message"`
	Metadata  issueMetadata  `json:"metadata"`
	FirstSeen time.Time      `json:"firstSeen"`
	LastSeen  time.Time      `json:"lastSeen"`
}

// flexibleString 兼容上游把编号或计数写成 JSON 字符串或数字的两种形态。
type flexibleString string

func (f *flexibleString) UnmarshalJSON(data []byte) error {
	if string(data) == "null" {
		*f = ""
		return nil
	}
	if len(data) > 0 && data[0] == '"' {
		var value string
		if err := json.Unmarshal(data, &value); err != nil {
			return err
		}
		*f = flexibleString(value)
		return nil
	}
	*f = flexibleString(strings.TrimSpace(string(data)))
	return nil
}

func issueFromWire(raw issueWire) (Issue, error) {
	count, err := strconv.ParseInt(string(raw.Count), 10, 64)
	if err != nil {
		return Issue{}, ErrInvalidResponse
	}
	typeName := raw.Metadata.Type
	if typeName == "" {
		typeName = raw.Type
	}
	summary := raw.Title
	if summary == "" {
		summary = raw.Message
	}
	if summary == "" {
		summary = raw.Metadata.Value
	}
	return Issue{
		ID:         string(raw.ID),
		Type:       typeName,
		Summary:    summary,
		EventCount: count,
		FirstSeen:  raw.FirstSeen,
		LastSeen:   raw.LastSeen,
		Resolved:   raw.Status == "resolved",
		Muted:      raw.Status == "ignored",
	}, nil
}

// ListIssues 读取组织下的问题列表，status 取 all、unresolved、resolved 或 ignored。
func (c *Client) ListIssues(ctx context.Context, query ListQuery) (IssuePage, error) {
	var raw []issueWire
	header, err := c.get(ctx, c.endpoint("issues"), listValues(query), &raw)
	if err != nil {
		return IssuePage{}, err
	}
	page := IssuePage{Issues: make([]Issue, 0, len(raw))}
	for _, item := range raw {
		issue, err := issueFromWire(item)
		if err != nil {
			return IssuePage{}, err
		}
		page.Issues = append(page.Issues, issue)
	}
	meta := metaFromHeader(header)
	page.NextCursor, page.Total = meta.NextCursor, meta.Total
	return page, nil
}

// GetIssue 读取单个问题；不存在的返回 ErrNotFound。
func (c *Client) GetIssue(ctx context.Context, issueID string) (Issue, error) {
	var raw issueWire
	if _, err := c.get(ctx, c.endpoint("issues", issueID), nil, &raw); err != nil {
		return Issue{}, err
	}
	return issueFromWire(raw)
}

// SetResolved 只构造两种状态，避免将浏览器提供的其他字段转发到上游。
func (c *Client) SetResolved(ctx context.Context, id string, resolved bool) (Issue, error) {
	status := "unresolved"
	if resolved {
		status = "resolved"
	}
	body := strings.NewReader(`{"status":"` + status + `"}`)
	var raw issueWire
	if _, err := c.request(ctx, http.MethodPut, c.endpoint("issues", id), body, &raw); err != nil {
		return Issue{}, err
	}
	if string(raw.ID) != id || raw.Status != status {
		return Issue{}, ErrInvalidResponse
	}
	return issueFromWire(raw)
}

type eventSummaryWire struct {
	ID          string        `json:"id"`
	EventID     string        `json:"event_id"`
	DateCreated time.Time     `json:"date_created"`
	Platform    string        `json:"platform"`
	Title       string        `json:"title"`
	Type        string        `json:"type"`
	Message     string        `json:"message"`
	Metadata    issueMetadata `json:"metadata"`
}

func eventSummaryFromWire(raw eventSummaryWire) EventSummary {
	typeName := raw.Metadata.Type
	if typeName == "" {
		typeName = raw.Type
	}
	summary := raw.Title
	if summary == "" {
		summary = raw.Message
	}
	if summary == "" {
		summary = raw.Metadata.Value
	}
	return EventSummary{
		ID: raw.ID, EventID: raw.EventID, CreatedAt: raw.DateCreated,
		Platform: raw.Platform, Type: typeName, Summary: summary,
	}
}

// ListEvents 读取一个问题下的事件列表。
func (c *Client) ListEvents(ctx context.Context, issueID string, query ListQuery) (EventPage, error) {
	var raw []eventSummaryWire
	header, err := c.get(ctx, c.endpoint("issues", issueID, "events"), listValues(query), &raw)
	if err != nil {
		return EventPage{}, err
	}
	page := EventPage{Events: make([]EventSummary, 0, len(raw))}
	for _, item := range raw {
		page.Events = append(page.Events, eventSummaryFromWire(item))
	}
	meta := metaFromHeader(header)
	page.NextCursor, page.Total = meta.NextCursor, meta.Total
	return page, nil
}

type frameWire struct {
	Filename    string `json:"filename"`
	Function    string `json:"function"`
	Module      string `json:"module"`
	Package     string `json:"package"`
	LineNo      int    `json:"lineNo"`
	ColNo       int    `json:"colNo"`
	LineNoSnake int    `json:"lineno"`
	ColNoSnake  int    `json:"colno"`
	InApp       bool   `json:"inApp"`
	InAppSnake  bool   `json:"in_app"`
}

func (f frameWire) frame() Frame {
	line := f.LineNo
	if line == 0 {
		line = f.LineNoSnake
	}
	column := f.ColNo
	if column == 0 {
		column = f.ColNoSnake
	}
	return Frame{
		Filename: f.Filename, Function: f.Function, Module: f.Module, Package: f.Package,
		Line: line, Column: column, InApp: f.InApp || f.InAppSnake,
	}
}

type exceptionWire struct {
	Type       string `json:"type"`
	Value      string `json:"value"`
	Stacktrace struct {
		Frames []frameWire `json:"frames"`
	} `json:"stacktrace"`
}

type entryWire struct {
	Type string `json:"type"`
	Data struct {
		Values []exceptionWire `json:"values"`
	} `json:"data"`
}

type eventDetailWire struct {
	ID          string        `json:"id"`
	EventID     string        `json:"eventID"`
	DateCreated time.Time     `json:"dateCreated"`
	Platform    string        `json:"platform"`
	Title       string        `json:"title"`
	Type        string        `json:"type"`
	Message     string        `json:"message"`
	Metadata    issueMetadata `json:"metadata"`
	Entries     []entryWire   `json:"entries"`
}

// GetEvent 读取单个事件的堆栈。frames 只保留文件名、函数、模块、包、行列与
// inApp，故意不包含响应里的 vars、请求头或其他原始字段。
func (c *Client) GetEvent(ctx context.Context, issueID, eventID string) (EventDetail, error) {
	var raw eventDetailWire
	if _, err := c.get(ctx, c.endpoint("issues", issueID, "events", eventID), nil, &raw); err != nil {
		return EventDetail{}, err
	}
	detail := EventDetail{
		ID: raw.ID, EventID: raw.EventID, CreatedAt: raw.DateCreated,
		Platform: raw.Platform, Frames: make([]Frame, 0),
	}
	var exceptionType, exceptionValue string
	for _, entry := range raw.Entries {
		if entry.Type != "exception" {
			continue
		}
		for _, value := range entry.Data.Values {
			if len(value.Stacktrace.Frames) == 0 {
				continue
			}
			if exceptionType == "" {
				exceptionType, exceptionValue = value.Type, value.Value
				detail.Frames = make([]Frame, 0, len(value.Stacktrace.Frames))
				for _, frame := range value.Stacktrace.Frames {
					detail.Frames = append(detail.Frames, frame.frame())
				}
			}
		}
		if len(detail.Frames) > 0 {
			break
		}
	}
	detail.Type = raw.Metadata.Type
	if detail.Type == "" {
		detail.Type = exceptionType
	}
	if detail.Type == "" {
		detail.Type = raw.Type
	}
	detail.Summary = raw.Title
	if detail.Summary == "" {
		detail.Summary = raw.Message
	}
	if detail.Summary == "" {
		detail.Summary = raw.Metadata.Value
	}
	if detail.Summary == "" {
		detail.Summary = exceptionValue
	}
	return detail, nil
}
