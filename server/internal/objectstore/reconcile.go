package objectstore

import (
	"context"
	"errors"
	"log/slog"
	"strings"
	"time"
)

const (
	// ReconcileMaxObjects 是单次对账允许移入隔离区的最大对象数（Z10）。
	ReconcileMaxObjects = 100
	// ReconcileMaxPercent 是单次对账允许移入隔离区的最大比例（占当前列出对象数的百分比）。
	ReconcileMaxPercent = 5
	// ReconcileQuarantineKeep 是隔离区对象等待人工核对的保留时间（7 天）。
	ReconcileQuarantineKeep = 7 * 24 * time.Hour
	// ReconcileGrace 是遗留对象要超过多久才会被对账处理。写入在对象与元数据之间
	// 有一段窗口：备份先写对象、后写元数据行，附件先写索引行、后写对象。宽限期把
	// 这段窗口排除在外，避免对账删掉一次还没写完的上传。一小时与 ADR-0037 决定的
	// 一致。
	ReconcileGrace       = time.Hour
	reconcileSampleLimit = 5
)

// QuarantineOrphans 把 prefix 下不在 live 里且写入时间早于 cutoff 的对象移入隔离前缀
// quarantine/<YYYY-MM-DD>/<原键>，写入时间缺失时不动。超过单次数量或比例上限时只
// 写日志等待人工确认，不移动任何对象。
func QuarantineOrphans(
	ctx context.Context,
	store Store,
	prefix string,
	live map[string]bool,
	cutoff, now time.Time,
	log *slog.Logger,
) (int, error) {
	if log == nil {
		log = slog.Default()
	}
	objects, err := store.List(ctx, prefix)
	if err != nil {
		return 0, err
	}
	candidates := make([]string, 0)
	for _, obj := range objects {
		if live[obj.Key] {
			continue
		}
		if obj.ModTime.IsZero() || !obj.ModTime.Before(cutoff) {
			continue
		}
		candidates = append(candidates, obj.Key)
	}
	if len(candidates) == 0 {
		return 0, nil
	}
	if len(candidates) > ReconcileMaxObjects || len(candidates)*100 > len(objects)*ReconcileMaxPercent {
		log.Warn("object reconcile exceeded cap; waiting for manual confirmation",
			slog.String("prefix", prefix),
			slog.Int("listed", len(objects)),
			slog.Int("orphans", len(candidates)),
			slog.Int("max_count", ReconcileMaxObjects),
			slog.Int("max_percent", ReconcileMaxPercent),
			slog.Any("sample_keys", sampleKeys(candidates, reconcileSampleLimit)),
		)
		return 0, nil
	}
	date := now.UTC().Format("2006-01-02")
	moved := 0
	movedKeys := make([]string, 0, len(candidates))
	for _, key := range candidates {
		dst := QuarantineKey(date, key)
		if err := store.Copy(ctx, key, dst); err != nil {
			if errors.Is(err, ErrNotFound) {
				continue
			}
			return moved, err
		}
		if err := store.Remove(ctx, key); err != nil {
			return moved, err
		}
		moved++
		movedKeys = append(movedKeys, key)
	}
	if moved > 0 {
		log.Info("quarantined orphan objects",
			slog.String("prefix", prefix),
			slog.Int("count", moved),
			slog.Any("sample_keys", sampleKeys(movedKeys, reconcileSampleLimit)),
		)
	}
	return moved, nil
}

// QuarantineOrphansPaged 与 QuarantineOrphans 同一口径，但按 ListPage 分页扫描：
// 内存只保留当前一页与不超过上限的候选键，live 由调用方按键判断。数量与比例
// 超过上限时只写日志，不移动任何对象。
func QuarantineOrphansPaged(
	ctx context.Context,
	store Store,
	prefix string,
	live func(string) bool,
	cutoff, now time.Time,
	log *slog.Logger,
	pageSize int,
) (int, error) {
	return QuarantineOrphansByPage(ctx, store, prefix, func(_ context.Context, keys []string) (map[string]bool, error) {
		found := make(map[string]bool, len(keys))
		for _, key := range keys {
			if live(key) {
				found[key] = true
			}
		}
		return found, nil
	}, cutoff, now, log, pageSize)
}

// QuarantineOrphansByPage 按 ListPage 分页扫描对象前缀，只把超过宽限期的对象键
// 批量交给 liveCheck 判定，不在内存里缓存全库键集合。liveCheck 返回这批键中仍存在
// 元数据行的集合；任一页查询失败时在移动任何对象之前返回错误。超过单次数量或比例
// 上限时只写警告日志，不移动任何对象。
func QuarantineOrphansByPage(
	ctx context.Context,
	store Store,
	prefix string,
	liveCheck func(context.Context, []string) (map[string]bool, error),
	cutoff, now time.Time,
	log *slog.Logger,
	pageSize int,
) (int, error) {
	if log == nil {
		log = slog.Default()
	}
	if pageSize <= 0 {
		pageSize = 1000
	}
	total := 0
	orphanCount := 0
	candidates := make([]string, 0, ReconcileMaxObjects+1)
	versions := make(map[string]Object)
	after := ""
	for {
		page, err := store.ListPage(ctx, prefix, after, pageSize)
		if err != nil {
			return 0, err
		}
		if len(page) == 0 {
			break
		}
		stale := make([]string, 0, len(page))
		for _, obj := range page {
			// 直传会话有独立的有效期和清理任务，不能按正式附件的宽限期隔离。
			if strings.HasPrefix(obj.Key, UploadStagingPrefix) {
				continue
			}
			total++
			if obj.ModTime.IsZero() || !obj.ModTime.Before(cutoff) {
				continue
			}
			stale = append(stale, obj.Key)
		}
		if len(stale) > 0 {
			live, err := liveCheck(ctx, stale)
			if err != nil {
				return 0, err
			}
			for _, obj := range page {
				key := obj.Key
				if strings.HasPrefix(key, UploadStagingPrefix) || obj.ModTime.IsZero() || !obj.ModTime.Before(cutoff) || live[key] {
					continue
				}
				// 超过上限之后不再收集键名，但准确累计孤儿总数用于告警日志与比例判断。
				orphanCount++
				if len(candidates) <= ReconcileMaxObjects {
					candidates = append(candidates, key)
					versions[key] = obj
				}
			}
		}
		after = page[len(page)-1].Key
		if len(page) < pageSize {
			break
		}
	}
	if orphanCount == 0 {
		return 0, nil
	}
	if orphanCount > ReconcileMaxObjects || orphanCount*100 > total*ReconcileMaxPercent {
		log.Warn("object reconcile exceeded cap; waiting for manual confirmation",
			slog.String("prefix", prefix),
			slog.Int("listed", total),
			slog.Int("orphans", orphanCount),
			slog.Int("max_count", ReconcileMaxObjects),
			slog.Int("max_percent", ReconcileMaxPercent),
			slog.Any("sample_keys", sampleKeys(candidates, reconcileSampleLimit)),
		)
		return 0, nil
	}
	date := now.UTC().Format("2006-01-02")
	moved := 0
	movedKeys := make([]string, 0, len(candidates))
	for _, key := range candidates {
		ok, err := quarantineCurrent(ctx, store, versions[key], date, liveCheck)
		if err != nil {
			return moved, err
		}
		if !ok {
			continue
		}
		moved++
		movedKeys = append(movedKeys, key)
	}
	if moved > 0 {
		log.Info("quarantined orphan objects",
			slog.String("prefix", prefix),
			slog.Int("count", moved),
			slog.Any("sample_keys", sampleKeys(movedKeys, reconcileSampleLimit)),
		)
	}
	return moved, nil
}

// PurgeQuarantine 分页扫描隔离区，删除原始键落在 prefixes 中且已满 7 天的对象，
// 并写结构化日志。内存只保留当前一页；单个对象删除失败时记录警告并继续处理后续对象。
func PurgeQuarantine(
	ctx context.Context,
	store Store,
	prefixes []string,
	now time.Time,
	log *slog.Logger,
) (int, error) {
	if log == nil {
		log = slog.Default()
	}
	const pageSize = 1000
	nowUTC := now.UTC()
	purged := 0
	purgedKeys := make([]string, 0, reconcileSampleLimit)
	var firstErr error
	after := ""
	for {
		page, err := store.ListPage(ctx, QuarantinePrefix, after, pageSize)
		if err != nil {
			if firstErr != nil {
				return purged, errors.Join(firstErr, err)
			}
			return purged, err
		}
		if len(page) == 0 {
			break
		}
		for _, obj := range page {
			qDate, original, ok := ParseQuarantineKey(obj.Key)
			if !ok || !hasAnyPrefix(original, prefixes) {
				continue
			}
			// 按隔离日期当天结束再加 7 天判断是否满 7 天，真实时钟与测试时钟都一致。
			if nowUTC.Before(qDate.Add(24*time.Hour + ReconcileQuarantineKeep)) {
				continue
			}
			if err := store.Remove(ctx, obj.Key); err != nil {
				if firstErr == nil {
					firstErr = err
				}
				log.Warn("purge expired quarantined object failed",
					slog.String("key", obj.Key),
					slog.String("error", err.Error()),
				)
				continue
			}
			purged++
			if len(purgedKeys) < reconcileSampleLimit {
				purgedKeys = append(purgedKeys, obj.Key)
			}
		}
		after = page[len(page)-1].Key
		if len(page) < pageSize {
			break
		}
	}
	if purged > 0 {
		log.Info("purged expired quarantined objects",
			slog.String("prefix", strings.Join(prefixes, ",")),
			slog.Int("count", purged),
			slog.Any("sample_keys", purgedKeys),
		)
	}
	return purged, firstErr
}

func hasAnyPrefix(key string, prefixes []string) bool {
	for _, p := range prefixes {
		if strings.HasPrefix(key, p) {
			return true
		}
	}
	return false
}

func sampleKeys(keys []string, limit int) []string {
	if len(keys) <= limit {
		return append([]string(nil), keys...)
	}
	return append([]string(nil), keys[:limit]...)
}

// 从扫描到移动期间上传可能已经完成。持同一把键锁复查索引和版本，
// 对启用版本控制的 S3 只删除刚才复制的版本。
func quarantineCurrent(ctx context.Context, store Store, obj Object, date string, liveCheck func(context.Context, []string) (map[string]bool, error)) (bool, error) {
	key := obj.Key
	unlock, err := LockKey(ctx, key)
	if err != nil {
		return false, err
	}
	defer unlock()
	current, err := liveCheck(ctx, []string{key})
	if err != nil || current[key] {
		return false, err
	}
	before, err := store.Stat(ctx, key)
	if errors.Is(err, ErrNotFound) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if !before.ModTime.Equal(obj.ModTime) || before.ETag != obj.ETag {
		return false, nil
	}
	if err := store.Copy(ctx, key, QuarantineKey(date, key)); err != nil {
		if errors.Is(err, ErrNotFound) {
			return false, nil
		}
		return false, err
	}
	after, err := store.Stat(ctx, key)
	if errors.Is(err, ErrNotFound) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if after != before {
		return false, nil
	}
	if s3, ok := store.(*S3); ok && before.VersionID != "" {
		err = s3.removeVersion(ctx, key, before.VersionID)
	} else {
		err = store.Remove(ctx, key)
	}
	return err == nil, err
}
