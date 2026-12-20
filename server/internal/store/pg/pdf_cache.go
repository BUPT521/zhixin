package pg

import (
	"context"
	"encoding/json"
	"fmt"

	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

var _ llmproxy.PDFPageCache = (*BlobStore)(nil)

func (b *BlobStore) ReadPDFPages(ctx context.Context, sha, profile string, first, last int) ([]llmproxy.CachedPDFPage, error) {
	rows, err := b.store.q.ReadPDFPages(ctx, db.ReadPDFPagesParams{Sha256: sha, Profile: profile, FirstPage: int32(first), LastPage: int32(last)})
	if err != nil {
		return nil, err
	}
	pages := make([]llmproxy.CachedPDFPage, 0, len(rows))
	for _, row := range rows {
		if len(row.Payload) == 0 {
			return nil, llmproxy.ErrPDFRangeTooLarge
		}
		var page llmproxy.CachedPDFPage
		if err := json.Unmarshal(row.Payload, &page); err != nil {
			return nil, fmt.Errorf("decode cached PDF page: %w", err)
		}
		page.Number = int(row.PageNo)
		pages = append(pages, page)
	}
	return pages, nil
}

func (b *BlobStore) SavePDFPages(ctx context.Context, user, sha, profile string, pages []llmproxy.CachedPDFPage) error {
	tx, err := b.store.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	q := b.store.q.WithTx(tx)
	for _, page := range pages {
		payload, err := json.Marshal(page)
		if err != nil {
			return err
		}
		if err = q.SavePDFPage(ctx, db.SavePDFPageParams{OwnerID: user, Sha256: sha, Profile: profile, PageNo: int32(page.Number), Payload: payload}); err != nil {
			return err
		}
	}
	return tx.Commit(ctx)
}

func (b *BlobStore) PrunePDFPages(ctx context.Context) error {
	return b.store.q.PrunePDFPages(ctx)
}
