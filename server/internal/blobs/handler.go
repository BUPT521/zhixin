package blobs

import (
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"strconv"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

const (
	existsMaxHashes    = 1000
	existsMaxBodyBytes = 128 << 10
)

// Handler 提供 /v1/blobs/{sha256} 的上传、下载与存在检查。附件按内容寻址，
// 路径里的 sha256 就是内容的哈希；handler 核对哈希、协议与单附件大小上限，
// 读取直接走 Store，账号总量与写入规则由 Service 负责。
type Handler struct {
	store Store
	svc   *Service
	log   *slog.Logger
}

// NewHandler 组装附件接口。Stat 与 Open 只是取字节与大小，不经过 Service。
func NewHandler(store Store, svc *Service, log *slog.Logger) *Handler {
	return &Handler{store: store, svc: svc, log: log}
}

// Exists 批量查询一组附件哈希是否已经存在于当前账号下，供客户端在上传前
// 一次查清缺失的附件（Z8）。单次最多 1000 个哈希、请求体最多 128 KiB。
func (h *Handler) Exists(w http.ResponseWriter, r *http.Request) {
	p := auth.MustPrincipal(r.Context())
	var req api.BlobExistsRequest
	if !httpx.DecodeJSON(w, r, existsMaxBodyBytes, &req) {
		return
	}
	unique, err := validateExistsHashes(req.Hashes)
	if err != nil {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, err.Error())
		return
	}
	existing, err := h.store.ExistsBatch(r.Context(), p.UserID, unique)
	if err != nil {
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	if existing == nil {
		existing = []string{}
	}
	httpx.WriteJSON(w, http.StatusOK, api.BlobExistsResult{Existing: existing})
}

func validateExistsHashes(hashes []string) ([]string, error) {
	if len(hashes) == 0 {
		return nil, errors.New("hashes must not be empty")
	}
	if len(hashes) > existsMaxHashes {
		return nil, fmt.Errorf("at most %d hashes per request", existsMaxHashes)
	}
	unique := make([]string, 0, len(hashes))
	seen := make(map[string]bool, len(hashes))
	for _, sha := range hashes {
		if !httpx.ValidSHA256(sha) {
			return nil, errors.New("hashes must be 64 lowercase hex characters")
		}
		if !seen[sha] {
			seen[sha] = true
			unique = append(unique, sha)
		}
	}
	return unique, nil
}

// Head 只回答存在与否。HEAD 不返回响应体，所以错误也只给状态码，客户端按
// 200 与 404 分支即可。
func (h *Handler) Head(w http.ResponseWriter, r *http.Request, sha string) {
	if !httpx.ValidSHA256(sha) {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	p := auth.MustPrincipal(r.Context())
	size, err := h.store.Stat(r.Context(), p.UserID, sha)
	if errors.Is(err, ErrNotFound) {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	if err != nil {
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
	w.WriteHeader(http.StatusOK)
}

func (h *Handler) Get(w http.ResponseWriter, r *http.Request, sha string) {
	if !httpx.ValidSHA256(sha) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "sha256 must be 64 lowercase hex characters")
		return
	}
	p := auth.MustPrincipal(r.Context())
	rc, size, err := h.store.Open(r.Context(), p.UserID, sha)
	if errors.Is(err, ErrNotFound) {
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		return
	}
	if err != nil {
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	defer rc.Close()
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
	w.Header().Set("X-Content-SHA256", sha)
	w.WriteHeader(http.StatusOK)
	_, _ = io.Copy(w, rc)
}

func (h *Handler) Put(w http.ResponseWriter, r *http.Request, sha string) {
	if !httpx.ValidSHA256(sha) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "sha256 must be 64 lowercase hex characters")
		return
	}
	p := auth.MustPrincipal(r.Context())
	spool, ok := httpx.SpoolVerified(w, r, h.log, httpx.SpoolCheck{
		Limit:    h.svc.MaxBytes(),
		SHA256:   sha,
		TooLarge: "attachment is too large",
		Mismatch: "body does not match the sha256 in the path",
	})
	if !ok {
		return
	}
	defer spool.Close()

	data, err := spool.Reader()
	if err != nil {
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	if err := h.svc.Put(r.Context(), p.UserID, sha, spool.Size, data); err != nil {
		// 账号总量超限时给出已用量与上限：客户端据此提示用户先删附件，而不是
		// 反复重试同一个请求（契约的 extra 字段）。
		var full *StorageFullError
		if errors.As(err, &full) {
			httpx.WriteProblemExtra(w, r, http.StatusRequestEntityTooLarge, httpx.CodeStorageFull,
				"account attachment storage is full",
				map[string]any{"used_bytes": full.Used, "limit_bytes": full.Limit})
			return
		}
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	w.WriteHeader(http.StatusCreated)
}
