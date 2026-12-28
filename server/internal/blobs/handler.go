package blobs

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"strconv"
	"strings"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

const (
	existsMaxHashes    = 1000
	existsMaxBodyBytes = 128 << 10
)

// DownloadBudget reserves daily download bytes before issuing a direct object-store redirect.
// Unlike proxied streaming, signed URLs are billed upfront for the full object size without refund.
type DownloadBudget func(ctx context.Context, userID string, bytes int64) (retryAfter int64, ok bool, err error)

// Handler 提供 /v1/blobs/{sha256} 的上传、下载与存在检查，以及可选的分片续传。
// 附件按内容寻址，路径里的 sha256 就是内容的哈希；handler 核对哈希、协议与单附件
// 大小上限，读取直接走 Store，账号总量与写入规则由 Service 负责。
type Handler struct {
	store           Store
	svc             *Service
	uploads         *UploadManager
	presigner       Presigner
	reserveDownload DownloadBudget
	observer        func(string, int64)
	tickets         downloadTickets
	log             *slog.Logger
}

// NewHandler 组装附件接口。Stat 与 Open 只是取字节与大小，不经过 Service。
func NewHandler(store Store, svc *Service, log *slog.Logger) *Handler {
	return &Handler{store: store, svc: svc, log: log}
}

// SetUploads injects the resumable upload manager for /v1/blobs/uploads endpoints.
func (h *Handler) SetUploads(uploads *UploadManager) {
	h.uploads = uploads
	if uploads != nil {
		uploads.observer = h.observer
	}
}

// SetTransferObserver records counts and bytes only. The observer is installed before serving.
func (h *Handler) SetTransferObserver(observe func(string, int64)) {
	h.observer = observe
	if h.uploads != nil {
		h.uploads.observer = observe
	}
}

// SetDirectDownload configures optional presigned direct object-store downloads (ADR-0176).
func (h *Handler) SetDirectDownload(presigner Presigner, reserve DownloadBudget) {
	h.presigner = presigner
	h.reserveDownload = reserve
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
	w.Header().Set("Accept-Ranges", "bytes")
	w.Header().Set("ETag", `"`+sha+`"`)
	w.WriteHeader(http.StatusOK)
}

func (h *Handler) Get(w http.ResponseWriter, r *http.Request, sha string, direct ...bool) {
	if !httpx.ValidSHA256(sha) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "sha256 must be 64 lowercase hex characters")
		return
	}
	p := auth.MustPrincipal(r.Context())
	etag := `"` + sha + `"`
	rangeHeader := strings.TrimSpace(r.Header.Get("Range"))
	wantDirect := len(direct) > 0 && direct[0] && rangeHeader == "" && h.presigner != nil && h.reserveDownload != nil
	if wantDirect {
		size, err := h.store.Stat(r.Context(), p.UserID, sha)
		if errors.Is(err, ErrNotFound) {
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
			return
		}
		if err != nil {
			httpx.WriteInternal(w, r, h.log, err)
			return
		}
		signedURL, referer, ok, err := h.presigner.PresignGet(r.Context(), p.UserID, sha)
		if err != nil {
			httpx.WriteInternal(w, r, h.log, err)
			return
		}
		if ok {
			items := []api.BlobDownload{{Sha256: sha, Size: size, Ticket: r.Header.Get(ticketHeader)}}
			if !h.authorizeDownloads(w, r, p.UserID, items) {
				return
			}
			w.Header().Set(ticketHeader, items[0].Ticket)
			w.Header().Set("Location", signedURL)
			w.Header().Set("X-Zhixin-Direct-Download", "1")
			w.Header().Set("X-Content-SHA256", sha)
			w.Header().Set("X-Zhixin-Direct-Size", strconv.FormatInt(size, 10))
			if referer != "" {
				w.Header().Set("X-Zhixin-Direct-Referer", referer)
			}
			w.Header().Set("Content-Length", "0")
			w.WriteHeader(http.StatusTemporaryRedirect)
			return
		}
	}
	if rangeHeader != "" {
		if ro, ok := h.store.(RangeOpener); ok {
			ifRange := strings.TrimSpace(r.Header.Get("If-Range"))
			if ifRange == "" || ifRange == etag || ifRange == sha {
				total, err := h.store.Stat(r.Context(), p.UserID, sha)
				if errors.Is(err, ErrNotFound) {
					httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
					return
				}
				if err != nil {
					httpx.WriteInternal(w, r, h.log, err)
					return
				}
				rng, present, valid := httpx.ParseByteRange(rangeHeader, total)
				if present && !valid {
					w.Header().Set("Accept-Ranges", "bytes")
					w.Header().Set("ETag", etag)
					w.Header().Set("Content-Range", fmt.Sprintf("bytes */%d", total))
					w.WriteHeader(http.StatusRequestedRangeNotSatisfiable)
					return
				}
				if present && valid {
					rc, _, err := ro.OpenRange(r.Context(), p.UserID, sha, rng.Start, rng.End)
					if errors.Is(err, ErrNotFound) {
						httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
						return
					}
					if err != nil {
						httpx.WriteInternal(w, r, h.log, err)
						return
					}
					defer rc.Close()
					settle, allowed := h.proxyCredit(w, r, p.UserID, sha, total, rng.Length())
					if !allowed {
						return
					}
					w.Header().Set("Content-Type", "application/octet-stream")
					w.Header().Set("Accept-Ranges", "bytes")
					w.Header().Set("ETag", etag)
					w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", rng.Start, rng.End, total))
					w.Header().Set("Content-Length", strconv.FormatInt(rng.Length(), 10))
					w.Header().Set("X-Content-SHA256", sha)
					w.WriteHeader(http.StatusPartialContent)
					sent, _ := io.Copy(w, io.LimitReader(rc, rng.Length()))
					settle(sent)
					return
				}
			}
		}
	}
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
	settle, allowed := h.proxyCredit(w, r, p.UserID, sha, size, size)
	if !allowed {
		return
	}
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Accept-Ranges", "bytes")
	w.Header().Set("ETag", etag)
	w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
	w.Header().Set("X-Content-SHA256", sha)
	w.WriteHeader(http.StatusOK)
	sent, _ := io.Copy(w, io.LimitReader(rc, size))
	settle(sent)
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

// StartUpload opens or resumes a chunked attachment upload session.
func (h *Handler) StartUpload(w http.ResponseWriter, r *http.Request) {
	if h.uploads == nil {
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "resumable uploads are not enabled")
		return
	}
	p := auth.MustPrincipal(r.Context())
	var req api.BlobUploadStartRequest
	if !httpx.DecodeJSON(w, r, 4096, &req) {
		return
	}
	sha := strings.TrimSpace(req.Sha256)
	if !httpx.ValidSHA256(sha) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "sha256 must be 64 lowercase hex characters")
		return
	}
	if req.Size <= 0 {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "size must be positive")
		return
	}
	schema, device := 0, ""
	if req.BackupSchema != nil {
		schema = *req.BackupSchema
		if schema <= 0 || h.uploads.limit(schema) == 0 {
			httpx.WriteProblem(w, r, 400, httpx.CodeInvalidRequest, "backup schema mismatch")
			return
		}
		if req.DeviceName != nil {
			device = httpx.CleanDeviceName(*req.DeviceName)
		}
	}
	if req.Size > h.uploads.limit(schema) {
		httpx.WriteProblem(w, r, http.StatusRequestEntityTooLarge, httpx.CodePayloadTooLarge, "attachment is too large")
		return
	}
	opts := uploadOptions{direct: req.Direct != nil && *req.Direct}
	if req.Multipart != nil && *req.Multipart && opts.direct && schema == 0 {
		suggested := int64(UploadChunkBytes)
		if req.PartSize != nil {
			suggested = *req.PartSize
		}
		opts.partSize = max(suggested, minS3PartSize)
		if suggested < minPartSize || suggested > maxPartSize || (req.Size-1)/opts.partSize >= 10000 {
			httpx.WriteProblem(w, r, 400, httpx.CodeInvalidRequest, "invalid upload part size")
			return
		}
	}
	if req.FallbackUploadId != nil {
		opts.fallbackID = *req.FallbackUploadId
		if opts.direct || schema != 0 || !validUploadID(opts.fallbackID) {
			httpx.WriteProblem(w, r, 400, httpx.CodeInvalidRequest, "invalid fallback session")
			return
		}
	}
	exists, info, err := h.uploads.start(r.Context(), p.UserID, sha, req.Size, schema, device, opts)
	if err != nil {
		if writeTransferError(w, r, "upload", err) {
			return
		}
		var full *StorageFullError
		switch {
		case errors.Is(err, ErrUploadNotFound):
			httpx.WriteProblem(w, r, 404, httpx.CodeNotFound, "")
		case errors.As(err, &full):
			httpx.WriteProblemExtra(w, r, http.StatusRequestEntityTooLarge, httpx.CodeStorageFull,
				"account attachment storage is full",
				map[string]any{"used_bytes": full.Used, "limit_bytes": full.Limit})
		case errors.Is(err, ErrUploadBusy):
			httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, "temporary upload storage is busy")
		case errors.Is(err, ErrTooManyUploads):
			httpx.TooMany(w, r, 5)
		default:
			httpx.WriteInternal(w, r, h.log, err)
		}
		return
	}
	if exists {
		httpx.WriteJSON(w, http.StatusOK, api.BlobUploadState{
			Exists:    true,
			Sha256:    info.SHA256,
			Size:      info.Size,
			Offset:    info.Offset,
			ChunkSize: info.ChunkSize,
		})
		return
	}
	id := info.ID
	exp := info.ExpiresAt
	w.Header().Set("Cache-Control", "private, no-store")
	httpx.WriteJSON(w, http.StatusCreated, api.BlobUploadState{
		Parts:         info.parts,
		MoreParts:     info.moreParts,
		DirectUrl:     info.directURL,
		DirectReferer: info.directReferer,
		Exists:        false,
		UploadId:      &id,
		Sha256:        info.SHA256,
		Size:          info.Size,
		Offset:        info.Offset,
		ChunkSize:     info.ChunkSize,
		ExpiresAt:     &exp,
	})
}

// GetUpload returns the current offset and expiry for an active upload session.
func (h *Handler) GetUpload(w http.ResponseWriter, r *http.Request, uploadID string) {
	if h.uploads == nil {
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "resumable uploads are not enabled")
		return
	}
	p := auth.MustPrincipal(r.Context())
	info, err := h.uploads.Get(p.UserID, uploadID)
	if errors.Is(err, ErrUploadNotFound) {
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		return
	}
	if err != nil {
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	id := info.ID
	exp := info.ExpiresAt
	w.Header().Set("Upload-Offset", strconv.FormatInt(info.Offset, 10))
	httpx.WriteJSON(w, http.StatusOK, api.BlobUploadState{
		Exists:    false,
		UploadId:  &id,
		Sha256:    info.SHA256,
		Size:      info.Size,
		Offset:    info.Offset,
		ChunkSize: info.ChunkSize,
		ExpiresAt: &exp,
	})
}

// PatchUpload appends the next contiguous chunk to an active upload session.
func (h *Handler) PatchUpload(w http.ResponseWriter, r *http.Request, uploadID string, params api.PatchV1BlobsUploadsUploadIdParams) {
	if h.uploads == nil {
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "resumable uploads are not enabled")
		return
	}
	if params.UploadOffset < 0 {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "Upload-Offset must be non-negative")
		return
	}
	p := auth.MustPrincipal(r.Context())
	info, completed, err := h.uploads.Append(r.Context(), w, p.UserID, uploadID, params.UploadOffset, r.Body, r.ContentLength, r.Header.Values("X-Chunk-SHA256")...)
	if err != nil {
		var mismatch *OffsetMismatchError
		var full *StorageFullError
		switch {
		case errors.Is(err, ErrUploadNotFound):
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		case errors.As(err, &mismatch):
			w.Header().Set("Upload-Offset", strconv.FormatInt(mismatch.Actual, 10))
			httpx.WriteProblemExtra(w, r, http.StatusConflict, httpx.CodeConflict,
				"upload offset does not match server offset",
				map[string]any{"offset": mismatch.Actual})
		case errors.Is(err, ErrEmptyChunk):
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "upload chunk must not be empty")
		case errors.Is(err, ErrChunkTooLarge):
			httpx.WriteProblem(w, r, http.StatusRequestEntityTooLarge, httpx.CodePayloadTooLarge, "upload chunk exceeds limit")
		case errors.Is(err, ErrChunkHash):
			httpx.WriteProblem(w, r, 400, httpx.CodeInvalidRequest, "chunk checksum mismatch")
		case errors.Is(err, ErrHashMismatch):
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "body does not match the sha256")
		case errors.Is(err, httpx.ErrBodyRead):
			httpx.WriteBodyReadProblem(w, r, err, "could not read chunk")
		case errors.As(err, &full):
			httpx.WriteProblemExtra(w, r, http.StatusRequestEntityTooLarge, httpx.CodeStorageFull,
				"account attachment storage is full",
				map[string]any{"used_bytes": full.Used, "limit_bytes": full.Limit})
		case errors.Is(err, ErrUploadBusy):
			httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, "temporary upload storage is busy")
		default:
			httpx.WriteInternal(w, r, h.log, err)
		}
		return
	}
	w.Header().Set("Upload-Offset", strconv.FormatInt(info.Offset, 10))
	if completed {
		w.WriteHeader(http.StatusCreated)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// PurgeBackupUploads 在账号独占清空全部备份时调用，清理未完成时允许重试。
func (h *Handler) PurgeBackupUploads(w http.ResponseWriter, r *http.Request) bool {
	if h.uploads != nil {
		if err := h.uploads.purgeUser(auth.MustPrincipal(r.Context()).UserID, true); err != nil {
			httpx.WriteInternal(w, r, h.log, err)
			return false
		}
	}
	return true
}

// DeleteUpload cancels an active upload session and deletes its temporary file.
func (h *Handler) DeleteUpload(w http.ResponseWriter, r *http.Request, uploadID string) {
	if h.uploads == nil {
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "resumable uploads are not enabled")
		return
	}
	p := auth.MustPrincipal(r.Context())
	if err := h.uploads.Delete(p.UserID, uploadID); err != nil {
		if errors.Is(err, ErrUploadNotFound) {
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
			return
		}
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
