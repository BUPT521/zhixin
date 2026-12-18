package pg

import (
	"context"
	"fmt"

	"github.com/BUPT521/zhixin/server/internal/retention"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

// MarkInstallActive 保存一次匿名活跃；同一安装标识同一天重复上报由主键冲突
// 忽略，客户端重试是幂等的。
func (s *Store) MarkInstallActive(ctx context.Context, hash, day string) error {
	date, err := pgDate(day)
	if err != nil {
		return err
	}
	return s.q.MarkInstallActive(ctx, db.MarkInstallActiveParams{
		InstallHash: hash,
		Day:         date,
	})
}

// RecordInstallActive 在同一事务里写入匿名活跃、全设备日活（含可选的版本与
// 平台）与功能位；同一个安装同一天重复上报只更新缺失的版本平台，功能位由主键
// 忽略冲突。
func (s *Store) RecordInstallActive(ctx context.Context, hash, day, appVersion, platform string, features []string) error {
	return s.recordActive(ctx, hash, day, appVersion, platform, features, true)
}

// RecordDeviceActive 在同一事务里写入登录设备的全设备日活（含可选的版本与
// 平台）与功能位，不写匿名安装活跃或登录账号活跃。
func (s *Store) RecordDeviceActive(ctx context.Context, hash, day, appVersion, platform string, features []string) error {
	return s.recordActive(ctx, hash, day, appVersion, platform, features, false)
}

func (s *Store) recordActive(ctx context.Context, hash, day, appVersion, platform string, features []string, anonymous bool) error {
	date, err := pgDate(day)
	if err != nil {
		return err
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return fmt.Errorf("pg: begin telemetry transaction: %w", err)
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)
	if anonymous {
		if err := q.MarkInstallActive(ctx, db.MarkInstallActiveParams{
			InstallHash: hash, Day: date,
		}); err != nil {
			return fmt.Errorf("pg: mark install active: %w", err)
		}
	}
	if err := q.MarkDeviceActive(ctx, db.MarkDeviceActiveParams{
		InstallHash: hash, Day: date,
		AppVersion: nullableText(appVersion), Platform: nullableText(platform),
	}); err != nil {
		return fmt.Errorf("pg: mark device active: %w", err)
	}
	for _, feature := range features {
		if err := q.MarkInstallFeatureActive(ctx, db.MarkInstallFeatureActiveParams{
			InstallHash: hash, Day: date, Feature: feature,
		}); err != nil {
			return fmt.Errorf("pg: mark install feature: %w", err)
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return fmt.Errorf("pg: commit telemetry transaction: %w", err)
	}
	return nil
}

// MarkInstallFeatures 只写功能表，不写活跃表；当天稍后新增功能位的补报走这里，
// 也不会把没有每日活跃记录的安装补进分母。
func (s *Store) MarkInstallFeatures(ctx context.Context, hash, day string, features []string) error {
	if len(features) == 0 {
		return nil
	}
	date, err := pgDate(day)
	if err != nil {
		return err
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return fmt.Errorf("pg: begin telemetry features transaction: %w", err)
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)
	for _, feature := range features {
		if err := q.MarkInstallFeatureActive(ctx, db.MarkInstallFeatureActiveParams{
			InstallHash: hash, Day: date, Feature: feature,
		}); err != nil {
			return fmt.Errorf("pg: mark install feature: %w", err)
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return fmt.Errorf("pg: commit telemetry features transaction: %w", err)
	}
	return nil
}

// MarkUserActive 保存一次登录账号的活跃，一个账号一天一行。
func (s *Store) MarkUserActive(ctx context.Context, userID, day string) error {
	date, err := pgDate(day)
	if err != nil {
		return err
	}
	return s.q.MarkUserActive(ctx, db.MarkUserActiveParams{
		UserID: userID,
		Day:    date,
	})
}

// PruneInstallsBefore 删除保留期之外的匿名活跃。
func (s *Store) PruneInstallsBefore(ctx context.Context, before string) error {
	date, err := pgDate(before)
	if err != nil {
		return err
	}
	return s.q.PruneInstallActiveBefore(ctx, date)
}

// PruneDeviceActiveBefore 删除保留期之外的全设备日活。
func (s *Store) PruneDeviceActiveBefore(ctx context.Context, before string) error {
	date, err := pgDate(before)
	if err != nil {
		return err
	}
	return s.q.PruneDeviceActiveBefore(ctx, date)
}

// PruneInstallFeaturesBefore 删除保留期之外的功能使用位。
func (s *Store) PruneInstallFeaturesBefore(ctx context.Context, before string) error {
	date, err := pgDate(before)
	if err != nil {
		return err
	}
	return s.q.PruneInstallFeatureActiveBefore(ctx, date)
}

// PruneUsersBefore 删除保留期之外的登录账号活跃。
func (s *Store) PruneUsersBefore(ctx context.Context, before string) error {
	date, err := pgDate(before)
	if err != nil {
		return err
	}
	return s.q.PruneUserActiveBefore(ctx, date)
}

// DailyInstallActive 按自然日汇总匿名安装数。区间只影响读取，判断自然日的时区
// 在写入时已经定下，这里不再换算。
func (s *Store) DailyInstallActive(ctx context.Context, since string) ([]retention.DayCount, error) {
	date, err := pgDate(since)
	if err != nil {
		return nil, err
	}
	rows, err := s.q.DailyInstallActive(ctx, date)
	if err != nil {
		return nil, err
	}
	out := make([]retention.DayCount, 0, len(rows))
	for _, row := range rows {
		out = append(out, retention.DayCount{Day: row.Day.Time, Count: row.Installs})
	}
	return out, nil
}

// DailyUserActive 按自然日汇总登录账号数。
func (s *Store) DailyUserActive(ctx context.Context, since string) ([]retention.DayCount, error) {
	date, err := pgDate(since)
	if err != nil {
		return nil, err
	}
	rows, err := s.q.DailyUserActive(ctx, date)
	if err != nil {
		return nil, err
	}
	out := make([]retention.DayCount, 0, len(rows))
	for _, row := range rows {
		out = append(out, retention.DayCount{Day: row.Day.Time, Count: row.Users})
	}
	return out, nil
}

// DailyDeviceActive 按自然日汇总登录与未登录设备的全设备日活。
func (s *Store) DailyDeviceActive(ctx context.Context, since string) ([]retention.DayCount, error) {
	date, err := pgDate(since)
	if err != nil {
		return nil, err
	}
	rows, err := s.q.DailyDeviceActive(ctx, date)
	if err != nil {
		return nil, err
	}
	out := make([]retention.DayCount, 0, len(rows))
	for _, row := range rows {
		out = append(out, retention.DayCount{Day: row.Day.Time, Count: row.Devices})
	}
	return out, nil
}

// InstallRetentionCohorts 按首次出现日汇总匿名安装的一周与四周回访。
func (s *Store) InstallRetentionCohorts(ctx context.Context, since string) ([]retention.Cohort, error) {
	date, err := pgDate(since)
	if err != nil {
		return nil, err
	}
	rows, err := s.q.InstallRetentionCohorts(ctx, date)
	if err != nil {
		return nil, err
	}
	out := make([]retention.Cohort, 0, len(rows))
	for _, row := range rows {
		out = append(out, retention.Cohort{
			FirstDay: row.FirstDay.Time, Installs: row.Installs,
			Returned7d: row.Returned7d, Returned28d: row.Returned28d,
		})
	}
	return out, nil
}

func (s *Store) DeviceVersionSharesSince(ctx context.Context, since string) ([]retention.ValueCount, error) {
	date, err := pgDate(since)
	if err != nil {
		return nil, err
	}
	rows, err := s.q.DeviceVersionSharesSince(ctx, date)
	if err != nil {
		return nil, err
	}
	out := make([]retention.ValueCount, 0, len(rows))
	for _, row := range rows {
		out = append(out, retention.ValueCount{Label: row.Label.String, Installs: row.Installs})
	}
	return out, nil
}

func (s *Store) DevicePlatformSharesSince(ctx context.Context, since string) ([]retention.ValueCount, error) {
	date, err := pgDate(since)
	if err != nil {
		return nil, err
	}
	rows, err := s.q.DevicePlatformSharesSince(ctx, date)
	if err != nil {
		return nil, err
	}
	out := make([]retention.ValueCount, 0, len(rows))
	for _, row := range rows {
		out = append(out, retention.ValueCount{Label: row.Label.String, Installs: row.Installs})
	}
	return out, nil
}

func (s *Store) DistinctInstallActiveSince(ctx context.Context, since string) (int64, error) {
	date, err := pgDate(since)
	if err != nil {
		return 0, err
	}
	return s.q.DistinctInstallActiveSince(ctx, date)
}

func (s *Store) DistinctDeviceActiveSince(ctx context.Context, since string) (int64, error) {
	date, err := pgDate(since)
	if err != nil {
		return 0, err
	}
	return s.q.DistinctDeviceActiveSince(ctx, date)
}

func (s *Store) DistinctUserActiveSince(ctx context.Context, since string) (int64, error) {
	date, err := pgDate(since)
	if err != nil {
		return 0, err
	}
	return s.q.DistinctUserActiveSince(ctx, date)
}

func (s *Store) FeatureActiveInstallsSince(ctx context.Context, since string) (int64, error) {
	date, err := pgDate(since)
	if err != nil {
		return 0, err
	}
	return s.q.FeatureActiveInstallsSince(ctx, date)
}

func (s *Store) FeatureUsedInstallsSince(ctx context.Context, since string) ([]retention.FeatureCount, error) {
	date, err := pgDate(since)
	if err != nil {
		return nil, err
	}
	rows, err := s.q.FeatureUsedInstallsSince(ctx, date)
	if err != nil {
		return nil, err
	}
	out := make([]retention.FeatureCount, 0, len(rows))
	for _, row := range rows {
		out = append(out, retention.FeatureCount{Feature: row.Feature, Installs: row.Installs})
	}
	return out, nil
}

func (s *Store) FeatureActiveDailySince(ctx context.Context, since string) ([]retention.DayCount, error) {
	date, err := pgDate(since)
	if err != nil {
		return nil, err
	}
	rows, err := s.q.FeatureActiveDailySince(ctx, date)
	if err != nil {
		return nil, err
	}
	out := make([]retention.DayCount, 0, len(rows))
	for _, row := range rows {
		out = append(out, retention.DayCount{Day: row.Day.Time, Count: row.Installs})
	}
	return out, nil
}

func (s *Store) FeatureUsedDailySince(ctx context.Context, since string) ([]retention.DayFeatureCount, error) {
	date, err := pgDate(since)
	if err != nil {
		return nil, err
	}
	rows, err := s.q.FeatureUsedDailySince(ctx, date)
	if err != nil {
		return nil, err
	}
	out := make([]retention.DayFeatureCount, 0, len(rows))
	for _, row := range rows {
		out = append(out, retention.DayFeatureCount{Day: row.Day.Time, Feature: row.Feature, Installs: row.Installs})
	}
	return out, nil
}
