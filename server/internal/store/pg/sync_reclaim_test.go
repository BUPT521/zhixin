package pg

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

type cancelReclaimStore struct {
	objectstore.Store
	cancel  context.CancelFunc
	removed bool
}

func (s cancelReclaimStore) Remove(ctx context.Context, key string) error {
	// 停服可能发生在存储端确认删除之前，也可能发生在确认删除后、索引提交前。
	if !s.removed {
		s.cancel()
		return ctx.Err()
	}
	if err := s.Store.Remove(ctx, key); err != nil {
		return err
	}
	s.cancel()
	return nil
}

func TestReclaimCancellationKeepsIndexConsistent(t *testing.T) {
	for _, tc := range []struct {
		name      string
		removed   bool
		wantCount int
		wantBytes int64
	}{
		{"删除未完成", false, 0, 1},
		{"删除已完成", true, 1, 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx := t.Context()
			run, cancel := context.WithCancel(ctx)
			defer cancel()
			st := newTestStoreWith(t, cancelReclaimStore{objectstore.NewMemory(), cancel, tc.removed})
			const user = "reclaim-cancel"
			if err := createAccount(ctx, st, auth.User{ID: user, PasswordHash: "h"}, "reclaim@example.test"); err != nil {
				t.Fatal(err)
			}
			blobs := NewBlobStore(st)
			sha := strings.Repeat("a", 64)
			if _, err := blobs.Reserve(ctx, user, sha, 1, 0); err != nil {
				t.Fatal(err)
			}
			if err := blobs.Save(ctx, user, sha, 1, strings.NewReader("x")); err != nil {
				t.Fatal(err)
			}
			later := time.Now().Add(2 * syncsvc.DefaultAttachmentGrace)
			svc := syncsvc.NewService(st, 2, syncsvc.ClientSchemaVersion).SetClock(func() time.Time { return later })
			reclaimed, err := svc.ReclaimExpiredOrphans(run)
			if !errors.Is(err, context.Canceled) || reclaimed != tc.wantCount {
				t.Fatalf("应保留实际完成项数并停止本轮回收：%d %v", reclaimed, err)
			}
			if used, err := blobs.Used(ctx, user); err != nil || used != tc.wantBytes {
				t.Fatalf("占用额度与剩余原件不符：%d %v", used, err)
			}
			row := liveRow(api.Material, "book", time.Now().UTC(), `{"source_file_hash":"`+sha+`"}`)
			_, err = st.Push(ctx, user, 1, []syncsvc.RowInput{row}, "phone")
			if tc.removed && !errors.Is(err, syncsvc.ErrAttachmentNotReady) {
				t.Fatalf("缺少原件时不得提交材料：%v", err)
			}
			if !tc.removed && err != nil {
				t.Fatalf("保留的原件应能用于提交：%v", err)
			}
		})
	}
}
