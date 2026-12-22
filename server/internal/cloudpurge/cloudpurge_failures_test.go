package cloudpurge

import (
	"context"
	"errors"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

// failingPrefixObjects 包装内存对象存储，可在指定前缀的 RemovePrefix 上注入错误。
type failingPrefixObjects struct {
	objectstore.Store
	failPrefix string
	failErr    error
	calls      []string
}

func (f *failingPrefixObjects) RemovePrefix(ctx context.Context, prefix string) error {
	f.calls = append(f.calls, prefix)
	if f.failPrefix != "" && prefix == f.failPrefix {
		err := f.failErr
		f.failErr = nil
		f.failPrefix = ""
		if err != nil {
			return err
		}
	}
	return f.Store.RemovePrefix(ctx, prefix)
}

func TestPurgeStopsAndPropagatesErrorsAtEveryStep(t *testing.T) {
	boom := errors.New("step failed")

	cases := []struct {
		name            string
		setup           func() (*fakeBackups, *fakeSync, *fakeBlobs, *failingPrefixObjects)
		wantBackups     int
		wantSync        int
		wantBlobs       int
		wantRemoveCalls []string
	}{
		{
			name: "syncLog.Reset 失败时停止且不执行后续步骤",
			setup: func() (*fakeBackups, *fakeSync, *fakeBlobs, *failingPrefixObjects) {
				return &fakeBackups{}, &fakeSync{errs: []error{boom}}, &fakeBlobs{}, &failingPrefixObjects{Store: objectstore.NewMemory()}
			},
			wantBackups: 1,
			wantSync:    1,
			wantBlobs:   0,
		},
		{
			name: "blobs.DeleteUser 失败时停止且不清对象前缀",
			setup: func() (*fakeBackups, *fakeSync, *fakeBlobs, *failingPrefixObjects) {
				return &fakeBackups{}, &fakeSync{}, &fakeBlobs{errs: []error{boom}}, &failingPrefixObjects{Store: objectstore.NewMemory()}
			},
			wantBackups: 1,
			wantSync:    1,
			wantBlobs:   1,
		},
		{
			name: "备份前缀 RemovePrefix 失败时不继续清附件前缀",
			setup: func() (*fakeBackups, *fakeSync, *fakeBlobs, *failingPrefixObjects) {
				return &fakeBackups{}, &fakeSync{}, &fakeBlobs{}, &failingPrefixObjects{
					Store:      objectstore.NewMemory(),
					failPrefix: objectstore.BackupPrefix("u1"),
					failErr:    boom,
				}
			},
			wantBackups:     1,
			wantSync:        1,
			wantBlobs:       1,
			wantRemoveCalls: []string{objectstore.BackupPrefix("u1")},
		},
		{
			name: "附件前缀 RemovePrefix 失败时原样返回错误",
			setup: func() (*fakeBackups, *fakeSync, *fakeBlobs, *failingPrefixObjects) {
				return &fakeBackups{}, &fakeSync{}, &fakeBlobs{}, &failingPrefixObjects{
					Store:      objectstore.NewMemory(),
					failPrefix: objectstore.AttachmentPrefix("u1"),
					failErr:    boom,
				}
			},
			wantBackups:     1,
			wantSync:        1,
			wantBlobs:       1,
			wantRemoveCalls: []string{objectstore.BackupPrefix("u1"), objectstore.AttachmentPrefix("u1")},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			ctx := t.Context()
			backups, syncLog, blobs, objects := tc.setup()
			seedAccountObjects(t, objects.Store, "u1", shaFor("a"))
			svc := New(backups, syncLog, blobs, objects)

			err := svc.Purge(ctx, "u1")
			if !errors.Is(err, boom) {
				t.Fatalf("got err=%v, want %v", err, boom)
			}
			if backups.calls != tc.wantBackups || syncLog.calls != tc.wantSync || blobs.calls != tc.wantBlobs {
				t.Fatalf("calls backups=%d sync=%d blobs=%d, want %d/%d/%d",
					backups.calls, syncLog.calls, blobs.calls, tc.wantBackups, tc.wantSync, tc.wantBlobs)
			}
			if len(objects.calls) != len(tc.wantRemoveCalls) {
				t.Fatalf("remove calls=%v, want %v", objects.calls, tc.wantRemoveCalls)
			}
			for i, want := range tc.wantRemoveCalls {
				if objects.calls[i] != want {
					t.Fatalf("remove call %d=%q, want %q", i, objects.calls[i], want)
				}
			}

			// Retry after partial failure runs cleanly from the beginning and removes leftovers.
			if err := svc.Purge(ctx, "u1"); err != nil {
				t.Fatalf("retry purge failed: %v", err)
			}
			for _, key := range []string{
				objectstore.BackupKey("u1", "b1"),
				objectstore.AttachmentKey("u1", shaFor("a")),
			} {
				if _, err := objects.Stat(ctx, key); !errors.Is(err, objectstore.ErrNotFound) {
					t.Fatalf("leftover %s after retry: %v", key, err)
				}
			}
		})
	}
}

func TestPurgePropagatesContextCancellation(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	backups := &fakeBackups{errs: []error{ctx.Err()}}
	syncLog := &fakeSync{}
	blobs := &fakeBlobs{}
	svc := New(backups, syncLog, blobs, objectstore.NewMemory())

	if err := svc.Purge(ctx, "u1"); !errors.Is(err, context.Canceled) {
		t.Fatalf("got %v, want context.Canceled", err)
	}
	if syncLog.calls != 0 || blobs.calls != 0 {
		t.Fatalf("expected cancellation to stop subsequent steps, got sync=%d blobs=%d", syncLog.calls, blobs.calls)
	}
}
