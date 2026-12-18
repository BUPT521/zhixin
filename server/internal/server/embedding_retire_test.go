package server

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

type retireCacheStub struct {
	llmproxy.EmbeddingCache
	deletes []string
	fail    error
}

func (s *retireCacheStub) DeleteModel(_ context.Context, model string) error {
	s.deletes = append(s.deletes, model)
	return s.fail
}

type retireSettingsStub struct {
	values map[string]string
}

func (s *retireSettingsStub) GetSetting(_ context.Context, key string) (string, bool, error) {
	value, ok := s.values[key]
	return value, ok, nil
}

func (s *retireSettingsStub) SetSetting(_ context.Context, key, value string) error {
	s.values[key] = value
	return nil
}

func TestRetireLegacyEmbeddingCacheRunsOnceAndRetriesOnFailure(t *testing.T) {
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	cache := &retireCacheStub{fail: errors.New("temporary")}
	settings := &retireSettingsStub{values: map[string]string{}}

	retireLegacyEmbeddingCache(context.Background(), cache, settings, log)
	if len(cache.deletes) != 1 || cache.deletes[0] != legacyEmbeddingModel {
		t.Fatalf("first attempt deletes = %v", cache.deletes)
	}
	if _, done, _ := settings.GetSetting(context.Background(), legacyEmbeddingRetiredSetting); done {
		t.Fatal("failed cleanup must not record completion")
	}

	cache.fail = nil
	retireLegacyEmbeddingCache(context.Background(), cache, settings, log)
	if len(cache.deletes) != 2 {
		t.Fatalf("retry should call DeleteModel again: %v", cache.deletes)
	}
	if _, done, _ := settings.GetSetting(context.Background(), legacyEmbeddingRetiredSetting); !done {
		t.Fatal("completed cleanup should record the marker")
	}

	retireLegacyEmbeddingCache(context.Background(), cache, settings, log)
	if len(cache.deletes) != 2 {
		t.Fatalf("completed cleanup should not run again: %v", cache.deletes)
	}
}
