package blobs

import (
	"context"
	"io"
)

// faultyBlobStore 是 Store 的测试替身：每个方法都可以指定返回值或错误，用来构造
// 处理器与服务层需要处理的失败分支，不必为每个 500 建一次库。没有指定的方法给出
// 空值或“没有这个附件”。
type faultyBlobStore struct {
	statFn    func(ctx context.Context, userID, sha string) (int64, error)
	existsFn  func(ctx context.Context, userID string, shas []string) ([]string, error)
	openFn    func(ctx context.Context, userID, sha string) (io.ReadCloser, int64, error)
	saveFn    func(ctx context.Context, userID, sha string, size int64, data io.Reader) error
	reserveFn func(ctx context.Context, userID, sha string, size, limit int64) (int64, error)
	releaseFn func(ctx context.Context, userID, sha string, size int64) error
	usedFn    func(ctx context.Context, userID string) (int64, error)

	reserveCalls int
	saveCalls    int
	releaseCalls int
}

func (s *faultyBlobStore) Stat(ctx context.Context, userID, sha string) (int64, error) {
	if s.statFn != nil {
		return s.statFn(ctx, userID, sha)
	}
	return 0, ErrNotFound
}

func (s *faultyBlobStore) ExistsBatch(ctx context.Context, userID string, shas []string) ([]string, error) {
	if s.existsFn != nil {
		return s.existsFn(ctx, userID, shas)
	}
	return nil, nil
}

func (s *faultyBlobStore) Open(ctx context.Context, userID, sha string) (io.ReadCloser, int64, error) {
	if s.openFn != nil {
		return s.openFn(ctx, userID, sha)
	}
	return nil, 0, ErrNotFound
}

func (s *faultyBlobStore) Save(ctx context.Context, userID, sha string, size int64, data io.Reader) error {
	s.saveCalls++
	if s.saveFn != nil {
		return s.saveFn(ctx, userID, sha, size, data)
	}
	return nil
}

func (s *faultyBlobStore) Reserve(ctx context.Context, userID, sha string, size, limit int64) (int64, error) {
	s.reserveCalls++
	if s.reserveFn != nil {
		return s.reserveFn(ctx, userID, sha, size, limit)
	}
	return size, nil
}

func (s *faultyBlobStore) Release(ctx context.Context, userID, sha string, size int64) error {
	s.releaseCalls++
	if s.releaseFn != nil {
		return s.releaseFn(ctx, userID, sha, size)
	}
	return nil
}

func (s *faultyBlobStore) Used(ctx context.Context, userID string) (int64, error) {
	if s.usedFn != nil {
		return s.usedFn(ctx, userID)
	}
	return 0, nil
}

func (s *faultyBlobStore) ListAllKeys(context.Context) ([]string, error) { return nil, nil }

func (s *faultyBlobStore) HasAnyKeys(context.Context) (bool, error) { return false, nil }

func (s *faultyBlobStore) FilterLiveKeys(context.Context, []string) (map[string]bool, error) {
	return map[string]bool{}, nil
}

func (s *faultyBlobStore) DeleteUser(context.Context, string) error { return nil }

// reservationBlobStore 在 faultyBlobStore 之上补 ReservationStore 的两项能力，
// 用来核对“先预留、按代次回滚”的 PostgreSQL 写入路径。
type reservationBlobStore struct {
	faultyBlobStore
	reserveGenFn       func(ctx context.Context, userID, sha string, size, limit int64) (int64, int64, error)
	releaseGenFn       func(ctx context.Context, userID, sha string, gen int64) error
	releasedGens       []int64
	releaseCtxErr      error
	releaseHasDeadline bool
}

func (s *reservationBlobStore) ReserveWithGeneration(ctx context.Context, userID, sha string, size, limit int64) (int64, int64, error) {
	s.reserveCalls++
	if s.reserveGenFn != nil {
		return s.reserveGenFn(ctx, userID, sha, size, limit)
	}
	return size, 1, nil
}

func (s *reservationBlobStore) ReleaseGeneration(ctx context.Context, userID, sha string, gen int64) error {
	s.releaseCalls++
	s.releasedGens = append(s.releasedGens, gen)
	s.releaseCtxErr = ctx.Err()
	_, s.releaseHasDeadline = ctx.Deadline()
	if s.releaseGenFn != nil {
		return s.releaseGenFn(ctx, userID, sha, gen)
	}
	return nil
}
