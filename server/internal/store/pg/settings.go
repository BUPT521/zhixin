package pg

import (
	"context"
	"errors"

	"github.com/jackc/pgx/v5"

	"github.com/BUPT521/zhixin/server/internal/admin"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

var _ admin.SettingStore = (*Store)(nil)

func (s *Store) GetSetting(ctx context.Context, key string) (string, bool, error) {
	row, err := s.q.GetAppSetting(ctx, key)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", false, nil
	}
	if err != nil {
		return "", false, err
	}
	return row.Value, true, nil
}

func (s *Store) SetSetting(ctx context.Context, key, value string) error {
	return s.q.UpsertAppSetting(ctx, db.UpsertAppSettingParams{
		Key:   key,
		Value: value,
	})
}

func (s *Store) ReencryptServiceSetting(ctx context.Context, oldValue, newValue string) (bool, error) {
	n, err := s.q.ReencryptServiceSetting(ctx, db.ReencryptServiceSettingParams{Key: admin.SettingServiceOverrides, OldValue: oldValue, NewValue: newValue})
	return n == 1, err
}
