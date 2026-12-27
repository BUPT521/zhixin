package blobs

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding"
	"encoding/hex"
	"errors"
	"fmt"
	"hash"
	"io"
	"log/slog"
	"net/http"
	"os"
	"sync"
	"time"

	"golang.org/x/sync/semaphore"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/backup"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

const (
	// UploadChunkBytes caps each PATCH chunk for resumable attachment uploads (8 MiB).
	UploadChunkBytes  = 8 << 20
	uploadSessionTTL  = 30 * time.Minute
	maxUploadsPerUser = 2
	maxUploadSessions = 128
	uploadMaxLifetime = 2 * time.Hour
	uploadSweepEvery  = time.Minute
)

var (
	ErrUploadNotFound  = errors.New("blobs: upload session not found")
	ErrTooManyUploads  = errors.New("blobs: too many concurrent upload sessions")
	ErrUploadBusy      = errors.New("blobs: temporary upload storage is busy")
	ErrHashMismatch    = errors.New("blobs: uploaded body does not match sha256")
	ErrEmptyChunk      = errors.New("blobs: upload chunk is empty")
	ErrChunkTooLarge   = errors.New("blobs: upload chunk exceeds limit")
	ErrInvalidUploadID = errors.New("blobs: invalid upload id")
)

// OffsetMismatchError reports that the client's Upload-Offset differs from the server's.
type OffsetMismatchError struct{ Actual int64 }

func (e *OffsetMismatchError) Error() string {
	return fmt.Sprintf("blobs: upload offset mismatch, server offset is %d", e.Actual)
}

// UploadInfo describes an active resumable upload session.
type UploadInfo struct {
	ID            string    `json:"upload_id"`
	SHA256        string    `json:"sha256"`
	Size          int64     `json:"size"`
	Offset        int64     `json:"offset"`
	ChunkSize     int64     `json:"chunk_size"`
	ExpiresAt     time.Time `json:"expires_at"`
	parts         *[]api.BlobUploadPart
	moreParts     *bool
	directURL     *string
	directReferer *string
}

type uploadSession struct {
	mu          sync.Mutex
	id          string
	userID      string
	sha256      string
	size        int64
	offset      int64
	file        *os.File
	hash        hash.Hash
	expiresAt   time.Time
	deadline    time.Time
	closed      bool
	direct      bool
	charged     bool
	multipartID string
	merged      bool
	partSize    int64
	prepaid     int64
	schema      int
	device      string
}

// UploadManager coordinates disk-backed resumable attachment uploads in a single instance.
// Ordinary uploads and staged chunks reserve from the same byte budget.
type UploadManager struct {
	store         Store
	svc           *Service
	tempBudget    *semaphore.Weighted
	budgetBytes   int64
	removeFile    func(string) error
	log           *slog.Logger
	now           func() time.Time
	observer      func(string, int64)
	multipart     objectstore.MultipartStore
	signer        objectstore.UploadSigner
	reserveUpload DownloadBudget
	backups       *backup.Service
	dir           string

	mu             sync.Mutex
	sessions       map[string]*uploadSession
	restoreOverage int64 // 重启时已占用且超过新上限的暂存字节，受 mu 保护。
}

// NewUploadManager builds a resumable upload manager bounded by budgetBytes of staged disk data.
func NewUploadManager(store Store, svc *Service, budgetBytes int64, log *slog.Logger) *UploadManager {
	if budgetBytes <= 0 {
		budgetBytes = max(svc.MaxBytes(), 1<<30)
	}
	if log == nil {
		log = slog.Default()
	}
	return &UploadManager{
		store:       store,
		svc:         svc,
		tempBudget:  semaphore.NewWeighted(budgetBytes),
		budgetBytes: budgetBytes,
		removeFile:  os.Remove,
		log:         log,
		now:         time.Now,
		sessions:    map[string]*uploadSession{},
	}
}

func validUploadID(id string) bool {
	if len(id) != 32 {
		return false
	}
	for _, c := range id {
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

func newUploadID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}

func (m *UploadManager) nowTime() time.Time {
	if m.now == nil {
		return time.Now()
	}
	return m.now()
}

func (s *uploadSession) info() UploadInfo {
	size := int64(UploadChunkBytes)
	if s.direct && s.partSize > 0 {
		size = s.partSize
	}
	return UploadInfo{
		ID:        s.id,
		SHA256:    s.sha256,
		Size:      s.size,
		Offset:    s.offset,
		ChunkSize: size,
		ExpiresAt: s.expiresAt.UTC(),
	}
}

// TempBudget also bounds the regular backup and attachment upload middleware.
func (m *UploadManager) TempBudget() *semaphore.Weighted { return m.tempBudget }

// Start either confirms the attachment already exists, resumes an active session
// for the same (userID, sha, size), or creates a new session.
func (m *UploadManager) Start(ctx context.Context, userID, sha string, size int64) (exists bool, info UploadInfo, err error) {
	return m.start(ctx, userID, sha, size, 0, "", uploadOptions{})
}

func (m *UploadManager) SetBackups(b *backup.Service) { m.backups = b }

func (m *UploadManager) start(ctx context.Context, userID, sha string, size int64, schema int, device string, opts uploadOptions) (bool, UploadInfo, error) {
	if !httpx.ValidSHA256(sha) || size <= 0 || size > m.limit(schema) {
		return false, UploadInfo{}, errors.New("invalid sha256 or size")
	}
	opts.direct = schema == 0 && opts.direct && m.signer != nil && m.reserveUpload != nil
	if !opts.direct || m.multipart == nil {
		opts.partSize = 0
	}
	m.sweep()
	for attempt := 0; attempt < 3; attempt++ {
		session, storedSize, err := m.findOrCreate(ctx, userID, sha, size, schema, device, opts)
		if err != nil {
			return false, UploadInfo{}, err
		}
		if session == nil {
			m.releaseCompleted(userID, sha, storedSize, schema)
			if m.observer != nil && schema == 0 {
				m.observer("dedup", storedSize)
			}
			return true, UploadInfo{SHA256: sha, Size: storedSize, Offset: storedSize, ChunkSize: UploadChunkBytes}, nil
		}

		// Append holds the session lock while committing under the object key.
		// Release the key in findOrCreate before waiting for the session here.
		session.mu.Lock()
		if !session.closed && m.nowTime().Before(session.expiresAt) {
			if session.direct && (!opts.direct || (session.partSize > 0 && opts.partSize == 0)) {
				if err := m.fallback(session); err != nil {
					session.mu.Unlock()
					return false, UploadInfo{}, err
				}
			}
			info := session.info()
			if session.direct {
				if err := m.prepareDirect(ctx, session, &info); err != nil {
					if !session.charged {
						m.removeSessionLocked(session)
					}
					session.mu.Unlock()
					return false, UploadInfo{}, err
				}
			}
			session.mu.Unlock()
			if m.observer != nil && info.Offset > 0 {
				m.observer("resume_upload", info.Offset)
			}
			return false, info, nil
		}
		err = m.removeSessionLocked(session)
		session.mu.Unlock()
		if err != nil {
			return false, UploadInfo{}, err
		}
	}
	return false, UploadInfo{}, ErrUploadBusy
}

// 对象或备份已保存但提交回执丢失时，客户端收到 exists=true 就停止请求。
// findOrCreate 已释放对象锁，这里也要先释放管理器锁再等会话锁，与 PATCH 的顺序一致。
func (m *UploadManager) releaseCompleted(userID, sha string, size int64, schema int) {
	m.mu.Lock()
	var match *uploadSession
	for _, s := range m.sessions {
		if s.userID == userID && s.sha256 == sha && s.size == size && s.schema == schema {
			match = s
			break
		}
	}
	m.mu.Unlock()
	if match == nil {
		return
	}
	match.mu.Lock()
	defer match.mu.Unlock()
	if match.offset == match.size {
		// 删除失败时仍保留磁盘预留，交给定时清理重试。
		m.removeSessionLocked(match)
	}
}

// findOrCreate shares Service.Put's key lock so a completed upload cannot disappear
// from the registry between a negative Stat and the creation of a new session.
func (m *UploadManager) findOrCreate(ctx context.Context, userID, sha string, size int64, schema int, device string, opts uploadOptions) (*uploadSession, int64, error) {
	unlock, err := objectstore.LockKey(ctx, objectstore.AttachmentKey(userID, sha))
	if err != nil {
		return nil, 0, err
	}
	defer unlock()
	if schema != 0 {
		exists, err := m.backups.HasSnapshot(ctx, userID, sha, size, schema)
		if err != nil {
			return nil, 0, err
		}
		if exists {
			return nil, size, nil
		}
	} else {
		existingSize, err := m.store.Stat(ctx, userID, sha)
		if err == nil {
			return nil, existingSize, nil
		}
		if !errors.Is(err, ErrNotFound) {
			return nil, 0, err
		}
		if m.svc.accountBytes > 0 {
			used, err := m.store.Used(ctx, userID)
			if err != nil {
				return nil, 0, err
			}
			if used+size > m.svc.accountBytes {
				return nil, 0, &StorageFullError{Used: used, Limit: m.svc.accountBytes}
			}
		}

	}
	now := m.nowTime()
	m.mu.Lock()
	defer m.mu.Unlock()
	var userCount int
	for _, s := range m.sessions {
		if s.userID != userID {
			continue
		}
		userCount++
		if s.sha256 == sha && s.size == size && s.schema == schema && (opts.fallbackID == "" || s.id == opts.fallbackID) {
			return s, 0, nil
		}
	}
	if opts.fallbackID != "" {
		return nil, 0, ErrUploadNotFound
	}
	if userCount >= maxUploadsPerUser {
		return nil, 0, ErrTooManyUploads
	}
	if len(m.sessions) >= maxUploadSessions {
		return nil, 0, ErrUploadBusy
	}
	var file *os.File
	if !opts.direct {
		file, err = os.CreateTemp(m.dir, "zhixin-upload-*")
		if err != nil {
			return nil, 0, err
		}
	}
	session := &uploadSession{
		id:        newUploadID(),
		direct:    opts.direct,
		partSize:  opts.partSize,
		schema:    schema,
		device:    device,
		userID:    userID,
		sha256:    sha,
		size:      size,
		file:      file,
		hash:      sha256.New(),
		expiresAt: now.Add(uploadSessionTTL),
		deadline:  now.Add(uploadMaxLifetime),
	}
	m.sessions[session.id] = session
	return session, 0, nil
}

// Get returns the current state of an owned upload session.
func (m *UploadManager) Get(userID, id string) (UploadInfo, error) {
	if !validUploadID(id) {
		return UploadInfo{}, ErrUploadNotFound
	}
	m.sweep()
	m.mu.Lock()
	s := m.sessions[id]
	m.mu.Unlock()
	if s == nil || s.userID != userID {
		return UploadInfo{}, ErrUploadNotFound
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed || !m.nowTime().Before(s.expiresAt) {
		return UploadInfo{}, ErrUploadNotFound
	}
	return s.info(), nil
}

// Append writes the next contiguous chunk at offset and commits the attachment once offset == size.
// Returns (info, completed, err). When completed is true, the session and staged file are removed.
func (m *UploadManager) Append(ctx context.Context, w http.ResponseWriter, userID, id string, offset int64, body io.ReadCloser, declaredLen int64, checksum ...string) (UploadInfo, bool, error) {
	if !validUploadID(id) {
		return UploadInfo{}, false, ErrUploadNotFound
	}
	m.sweep()
	m.mu.Lock()
	s := m.sessions[id]
	m.mu.Unlock()
	if s == nil || s.userID != userID {
		return UploadInfo{}, false, ErrUploadNotFound
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed || !m.nowTime().Before(s.expiresAt) {
		return UploadInfo{}, false, ErrUploadNotFound
	}
	if s.direct {
		if m.signer == nil || (s.partSize > 0 && m.multipart == nil) {
			return s.info(), false, ErrUploadBusy
		}
		if offset != s.size {
			return s.info(), false, &OffsetMismatchError{Actual: s.offset}
		}
		if err := checkEmptyUploadBody(body, declaredLen); err != nil {
			return s.info(), false, err
		}
		return m.commitDirect(ctx, s)
	}
	if offset != s.offset {
		return s.info(), false, &OffsetMismatchError{Actual: s.offset}
	}
	remaining := s.size - s.offset
	if declaredLen > UploadChunkBytes || (declaredLen > 0 && declaredLen > remaining) {
		return s.info(), false, ErrChunkTooLarge
	}

	if remaining == 0 {
		if err := checkEmptyUploadBody(body, declaredLen); err != nil {
			return s.info(), false, err
		}
		return m.commitStaged(ctx, s, true)
	}
	if declaredLen == 0 {
		return s.info(), false, ErrEmptyChunk
	}
	if err := m.appendChunk(w, s, body, declaredLen, checksum); err != nil {
		if s.closed {
			return UploadInfo{}, false, err
		}
		return s.info(), false, err
	}
	if s.offset < s.size {
		return s.info(), false, nil
	}
	return m.commitStaged(ctx, s, false)
}

// 直传转为中转后，已经抵扣的额度不能在进程重启后再次使用。
func (m *UploadManager) usePrepaid(s *uploadSession, body io.Reader, n int64) error {
	paid, ok := body.(interface{ UsePrepaid(int64) })
	if !ok || n <= 0 || s.prepaid < n {
		return nil
	}
	s.prepaid -= n
	if err := m.saveMetadata(s); err != nil {
		s.prepaid += n
		return err
	}
	paid.UsePrepaid(n)
	return nil
}

// 调用方持有会话锁。文件、摘要和断点都写入成功后才能确认新偏移。
func (m *UploadManager) appendChunk(w http.ResponseWriter, s *uploadSession, body io.ReadCloser, declaredLen int64, checksum []string) error {
	reserve := min(int64(UploadChunkBytes), s.size-s.offset)
	if declaredLen > 0 {
		reserve = declaredLen
	}
	if !m.tempBudget.TryAcquire(reserve) {
		return ErrUploadBusy
	}
	// 会话接管实际留下的字节，其他预留在任何返回路径上都归还。
	var held int64
	defer func() {
		if held < reserve {
			m.tempBudget.Release(reserve - held)
		}
	}()
	hashState, err := s.hash.(encoding.BinaryMarshaler).MarshalBinary()
	if err != nil {
		return err
	}
	if _, err := s.file.Seek(s.offset, io.SeekStart); err != nil {
		return err
	}
	if err := m.usePrepaid(s, body, declaredLen); err != nil {
		return err
	}
	offset, prepaid, expires := s.offset, s.prepaid, s.expiresAt
	rollback := func() {
		s.offset, s.prepaid, s.expiresAt = offset, prepaid, expires
		if err := s.file.Truncate(offset); err != nil {
			// 清理完成前保留无法截断的分片所占的整份预留。
			s.offset += reserve
			held = reserve
			m.removeSessionLocked(s)
			return
		}
		if err := s.hash.(encoding.BinaryUnmarshaler).UnmarshalBinary(hashState); err != nil {
			m.removeSessionLocked(s)
		}
	}
	limited := http.MaxBytesReader(w, body, reserve)
	chunk := sha256.New()
	n, err := httpx.CopyToSpool(io.MultiWriter(s.file, chunk), s.hash, limited)
	if errors.Is(err, httpx.ErrBodyTooLarge) {
		err = ErrChunkTooLarge
	}
	if err == nil && len(checksum) > 0 && checksum[0] != hex.EncodeToString(chunk.Sum(nil)) {
		err = ErrChunkHash
	}
	if err != nil {
		rollback()
		return err
	}
	if n == 0 {
		return ErrEmptyChunk
	}
	s.offset += n
	s.prepaid = min(s.prepaid, s.size-s.offset)
	now := m.nowTime()
	if !now.Before(s.expiresAt) {
		held = n
		m.removeSessionLocked(s)
		return ErrUploadNotFound
	}
	s.expiresAt = now.Add(uploadSessionTTL)
	if s.expiresAt.After(s.deadline) {
		s.expiresAt = s.deadline
	}
	if err := m.save(s); err != nil {
		rollback()
		return err
	}
	held = n
	return nil
}

func (m *UploadManager) commitStaged(ctx context.Context, s *uploadSession, retry bool) (UploadInfo, bool, error) {
	// All bytes received: verify SHA-256 and commit to attachment storage.
	sum := hex.EncodeToString(s.hash.Sum(nil))
	if sum != s.sha256 {
		m.removeSessionLocked(s)
		return UploadInfo{}, false, ErrHashMismatch
	}
	if _, err := s.file.Seek(0, io.SeekStart); err != nil {
		return s.info(), false, err
	}
	var err error
	if s.schema != 0 {
		// 空 PATCH 可能是提交回执丢失或进程重启后的重试，避免重复写入和裁剪旧备份。
		var exists bool
		if retry {
			exists, err = m.backups.HasSnapshot(ctx, s.userID, s.sha256, s.size, s.schema)
		}
		if err == nil && !exists {
			_, err = m.backups.Upload(ctx, s.userID, s.sha256, s.schema, s.device, s.size, s.file)
		}
	} else {
		err = m.svc.Put(ctx, s.userID, s.sha256, s.size, s.file)
	}
	if err != nil {
		// 暂存已完整，临时故障后从文件头重新提交即可。配额不足或保留数无效时
		// 释放占用，其余错误沿用原到期时间，空请求不能续期。
		if errors.Is(err, ErrStorageFull) || errors.Is(err, backup.ErrKeep) {
			m.removeSessionLocked(s)
		}
		return s.info(), false, err
	}
	done := s.info()
	m.removeSessionLocked(s)
	return done, true, nil
}

// 提交确认只接受空正文。长度未知时，读超时不能当成多传了一个字节。
func checkEmptyUploadBody(body io.Reader, declaredLen int64) error {
	if declaredLen > 0 {
		return ErrChunkTooLarge
	}
	if declaredLen == 0 {
		return nil
	}
	var one [1]byte
	n, err := io.ReadFull(body, one[:])
	if n > 0 {
		return ErrChunkTooLarge
	}
	if errors.Is(err, io.EOF) {
		return nil
	}
	return fmt.Errorf("%w: %w", httpx.ErrBodyRead, err)
}

// Delete removes an owned upload session immediately.
func (m *UploadManager) Delete(userID, id string) error {
	if !validUploadID(id) {
		return ErrUploadNotFound
	}
	m.mu.Lock()
	s := m.sessions[id]
	m.mu.Unlock()
	if s == nil || s.userID != userID {
		return ErrUploadNotFound
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return ErrUploadNotFound
	}
	return m.removeSessionLocked(s)
}

// PurgeUser removes every staged upload owned by userID.
func (m *UploadManager) PurgeUser(userID string) error {
	return m.purgeUser(userID, false)
}

// 清空备份只撤销有结构版本的会话。附件的直传、中转和降级续传均不带版本。
func (m *UploadManager) purgeUser(userID string, backupsOnly bool) error {
	m.mu.Lock()
	var targets []*uploadSession
	for _, s := range m.sessions {
		if s.userID == userID && (!backupsOnly || s.schema != 0) {
			targets = append(targets, s)
		}
	}
	m.mu.Unlock()
	var err error
	for _, s := range targets {
		s.mu.Lock()
		if removeErr := m.removeSessionLocked(s); removeErr != nil {
			err = removeErr
		}
		s.mu.Unlock()
	}
	return err
}

// CloseAll removes every active staged file on shutdown.
func (m *UploadManager) CloseAll() {
	m.mu.Lock()
	targets := make([]*uploadSession, 0, len(m.sessions))
	for _, s := range m.sessions {
		targets = append(targets, s)
	}
	m.mu.Unlock()
	for _, s := range targets {
		s.mu.Lock()
		m.removeSessionLocked(s)
		s.mu.Unlock()
	}
}

// SweepLoop removes expired upload sessions until ctx is cancelled, then cleans up all remaining files.
func (m *UploadManager) SweepLoop(ctx context.Context) {
	ticker := time.NewTicker(uploadSweepEvery)
	defer ticker.Stop()
	defer m.shutdown()
	var nextScan time.Time
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			m.sweep()
			if m.signer != nil && !m.nowTime().Before(nextScan) {
				nextScan = m.nowTime().Add(30 * time.Minute)
				m.sweepDirect(ctx)
			}
		}
	}
}

func (m *UploadManager) removeSessionLocked(s *uploadSession) error {
	if s.direct {
		if s.closed {
			return nil
		}
		if s.charged || s.multipartID != "" {
			if err := m.removeDirect(s); err != nil {
				// 保留过期会话供下一轮清理重试，客户端不能继续上传。
				s.expiresAt = time.Time{}
				return err
			}
		}
		s.closed = true
		m.mu.Lock()
		delete(m.sessions, s.id)
		m.mu.Unlock()
		return nil
	}
	if s.file == nil {
		return nil
	}
	if !s.closed {
		s.closed = true
		_ = s.file.Close()
	}
	// 先撤销恢复记录。即使暂存文件正被占用，服务重启也不能恢复已取消的会话。
	if m.dir != "" {
		if err := os.Remove(s.file.Name() + ".json"); err != nil && !errors.Is(err, os.ErrNotExist) {
			m.log.Warn("could not remove upload checkpoint")
		}
	}
	if err := m.removeFile(s.file.Name()); err != nil && !errors.Is(err, os.ErrNotExist) {
		// Keep the slot and the byte reservation until cleanup succeeds.
		m.log.Warn("could not remove staged upload; will retry")
		return ErrUploadBusy
	}
	s.file = nil
	m.mu.Lock()
	delete(m.sessions, s.id)
	over := min(m.restoreOverage, s.offset)
	m.restoreOverage -= over
	m.mu.Unlock()
	m.tempBudget.Release(s.offset - over)
	return nil
}

func (m *UploadManager) sweep() {
	now := m.nowTime()
	m.mu.Lock()
	candidates := make([]*uploadSession, 0, len(m.sessions))
	for _, s := range m.sessions {
		candidates = append(candidates, s)
	}
	m.mu.Unlock()
	for _, s := range candidates {
		if !s.mu.TryLock() {
			continue
		}
		if s.closed || !now.Before(s.expiresAt) {
			m.removeSessionLocked(s)
		}
		s.mu.Unlock()
	}
}
