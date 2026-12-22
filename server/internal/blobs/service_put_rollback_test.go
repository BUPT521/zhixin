package blobs

import (
	"bytes"
	"context"
	"errors"
	"io"
	"strings"
	"testing"
)

// TestServicePutReservesWithGeneration 核对 PostgreSQL 写入路径：预留返回代次之后
// 才保存字节，成功时不回滚，预留与保存都用调用方给的账号、哈希与大小。
func TestServicePutReservesWithGeneration(t *testing.T) {
	store := &reservationBlobStore{}
	store.reserveGenFn = func(_ context.Context, userID, sha string, size, limit int64) (int64, int64, error) {
		if userID != "u1" || sha != shaA || size != 6 || limit != 1024 {
			t.Errorf("预留参数 = %q %q %d %d", userID, sha, size, limit)
		}
		return size, 7, nil
	}
	svc := NewService(store, 1<<20).SetAccountBytes(1024)

	if err := svc.Put(t.Context(), "u1", shaA, 6, bytes.NewReader([]byte("abcdef"))); err != nil {
		t.Fatalf("Put: %v", err)
	}
	if store.saveCalls != 1 || store.releaseCalls != 0 {
		t.Fatalf("成功写入不应回滚: save=%d release=%d", store.saveCalls, store.releaseCalls)
	}
}

// TestServicePutReleasesGenerationOnSaveFailure 守住 Z14 第一项：请求上下文被取消
// 导致保存失败时，按本次预留的代次回滚，回滚上下文不继承取消且带独立超时。
func TestServicePutReleasesGenerationOnSaveFailure(t *testing.T) {
	saveErr := errors.New("client disconnected")
	reqCtx, cancel := context.WithCancel(context.Background())
	defer cancel()
	store := &reservationBlobStore{}
	store.reserveGenFn = func(context.Context, string, string, int64, int64) (int64, int64, error) {
		return 6, 42, nil
	}
	store.saveFn = func(context.Context, string, string, int64, io.Reader) error {
		cancel()
		return saveErr
	}
	svc := NewService(store, 1<<20).SetAccountBytes(1024)

	err := svc.Put(reqCtx, "u1", shaA, 6, bytes.NewReader(bytes.Repeat([]byte("a"), 6)))
	if !errors.Is(err, saveErr) {
		t.Fatalf("保存失败应原样返回: %v", err)
	}
	if len(store.releasedGens) != 1 || store.releasedGens[0] != 42 {
		t.Fatalf("应按代次 42 回滚，实际 %v", store.releasedGens)
	}
	if store.releaseCtxErr != nil {
		t.Fatalf("回滚上下文不能继承请求取消: %v", store.releaseCtxErr)
	}
	if !store.releaseHasDeadline {
		t.Fatal("回滚上下文应带独立超时")
	}
}

// TestServicePutJoinsGenerationRollbackFailure 核对保存与回滚同时失败时两个错误都
// 上报：调用方看到 500，日志里能看出配额可能多算了一点。
func TestServicePutJoinsGenerationRollbackFailure(t *testing.T) {
	saveErr := errors.New("write failed")
	releaseErr := errors.New("delete reserved row failed")
	store := &reservationBlobStore{}
	store.reserveGenFn = func(context.Context, string, string, int64, int64) (int64, int64, error) {
		return 6, 9, nil
	}
	store.saveFn = func(context.Context, string, string, int64, io.Reader) error { return saveErr }
	store.releaseGenFn = func(context.Context, string, string, int64) error { return releaseErr }
	svc := NewService(store, 1<<20).SetAccountBytes(1024)

	err := svc.Put(t.Context(), "u1", shaA, 6, bytes.NewReader(bytes.Repeat([]byte("a"), 6)))
	if !errors.Is(err, saveErr) || !errors.Is(err, releaseErr) {
		t.Fatalf("两个错误都应上报: %v", err)
	}
	if !strings.Contains(err.Error(), "回滚附件配额失败") {
		t.Fatalf("错误应说明回滚失败: %v", err)
	}
}

// TestServicePutReturnsReserveErrors 核对预留失败直接返回，且不再写字节：账号行
// 锁不上时保存也不该发生，否则字节与索引会各写一半。
func TestServicePutReturnsReserveErrors(t *testing.T) {
	t.Run("plain_store", func(t *testing.T) {
		reserveErr := errors.New("lock timeout")
		store := &faultyBlobStore{reserveFn: func(context.Context, string, string, int64, int64) (int64, error) {
			return 0, reserveErr
		}}
		svc := NewService(store, 1<<20)
		if err := svc.Put(t.Context(), "u1", shaA, 6, bytes.NewReader([]byte("abcdef"))); !errors.Is(err, reserveErr) {
			t.Fatalf("预留失败应原样返回: %v", err)
		}
		if store.saveCalls != 0 {
			t.Fatalf("预留失败不应保存字节，保存了 %d 次", store.saveCalls)
		}
	})

	t.Run("generation_store", func(t *testing.T) {
		reserveErr := errors.New("account row missing")
		store := &reservationBlobStore{}
		store.reserveGenFn = func(context.Context, string, string, int64, int64) (int64, int64, error) {
			return 0, 0, reserveErr
		}
		svc := NewService(store, 1<<20)
		if err := svc.Put(t.Context(), "u1", shaA, 6, bytes.NewReader([]byte("abcdef"))); !errors.Is(err, reserveErr) {
			t.Fatalf("预留失败应原样返回: %v", err)
		}
		if store.saveCalls != 0 || store.releaseCalls != 0 {
			t.Fatalf("预留失败不应保存或回滚: save=%d release=%d", store.saveCalls, store.releaseCalls)
		}
	})
}

// TestServicePutJoinsReleaseFailure 核对不带代次的写入路径：保存失败且回滚也失败
// 时两个错误一起上报，不能只报保存失败。
func TestServicePutJoinsReleaseFailure(t *testing.T) {
	saveErr := errors.New("write failed")
	releaseErr := errors.New("delete index row failed")
	store := &faultyBlobStore{
		saveFn:    func(context.Context, string, string, int64, io.Reader) error { return saveErr },
		releaseFn: func(context.Context, string, string, int64) error { return releaseErr },
	}
	svc := NewService(store, 1<<20)
	err := svc.Put(t.Context(), "u1", shaA, 6, bytes.NewReader(bytes.Repeat([]byte("a"), 6)))
	if !errors.Is(err, saveErr) || !errors.Is(err, releaseErr) {
		t.Fatalf("两个错误都应上报: %v", err)
	}
	if !strings.Contains(err.Error(), "回滚附件配额失败") {
		t.Fatalf("错误应说明回滚失败: %v", err)
	}
}

// TestStorageFullErrorTextAndSentinel 核对超限错误的两条对外口径：处理器用
// errors.As 取已用量与上限写进 413 的 extra，日志与其他调用方用 errors.Is 判断。
func TestStorageFullErrorTextAndSentinel(t *testing.T) {
	full := &StorageFullError{Used: 6, Limit: 10}
	if got := full.Error(); !strings.Contains(got, "6") || !strings.Contains(got, "10") {
		t.Fatalf("错误文案应带上已用量与上限: %q", got)
	}
	if !errors.Is(full, ErrStorageFull) {
		t.Fatal("StorageFullError 应满足 errors.Is(err, ErrStorageFull)")
	}
}
