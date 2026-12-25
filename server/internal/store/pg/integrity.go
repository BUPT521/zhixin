package pg

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"

	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/jackc/pgx/v5"
)

// CheckObjectSample reads one bounded sample per type. Avoid ORDER BY random()
// over the entire index. Never delete bytes or metadata on a read failure.
func (s *Store) CheckObjectSample(ctx context.Context) error {
	var problems []error
	for _, backup := range []bool{false, true} {
		var seed [16]byte
		rand.Read(seed[:])
		pivot := hex.EncodeToString(seed[:])
		table, field, idField := "attachment", "user_id", "sha256"
		if backup {
			table, field, idField = "backup", "id", "id"
		}
		// Both branches use a bounded index scan, including on small installations.
		query := "SELECT user_id," + idField + ",sha256,size FROM " + table + " WHERE created_at < now()-interval '1 hour' AND " + field
		q := "(" + query + ">=$1 ORDER BY " + field + " LIMIT 1) UNION ALL (" + query + "<$1 ORDER BY " + field + " LIMIT 1) LIMIT 1"
		var user, id, want string
		var size int64
		err := s.pool.QueryRow(ctx, q, pivot).Scan(&user, &id, &want, &size)
		if errors.Is(err, pgx.ErrNoRows) {
			continue
		}
		if err != nil {
			problems = append(problems, err)
			continue
		}
		key := objectstore.AttachmentKey(user, id)
		kind := "attachment"
		if backup {
			key = objectstore.BackupKey(user, id)
			kind = "backup"
		}
		r, _, err := s.objects.Open(ctx, key)
		if err != nil {
			problems = append(problems, fmt.Errorf("%s sample unavailable", kind))
			continue
		}
		h := sha256.New()
		n, err := io.Copy(h, io.LimitReader(r, size+1))
		_ = r.Close()
		if err != nil || n != size || hex.EncodeToString(h.Sum(nil)) != want {
			problems = append(problems, fmt.Errorf("%s sample failed integrity check (object digest %x)", kind, sha256.Sum256([]byte(key))))
		}
	}
	return errors.Join(problems...)
}
