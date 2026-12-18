package server

import (
	"context"
	"log/slog"
	"time"

	"github.com/BUPT521/zhixin/server/internal/admin"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

const (
	// legacyEmbeddingModel 是 ADR-0133 更换向量空间前的对外模型名。
	legacyEmbeddingModel = "zhixin-embedding"
	// legacyEmbeddingRetiredSetting 记录旧模型的共享池已经清空，避免每次启动都
	// 重复删除；它只是内部清理标记，不通过管理后台的设置接口暴露。
	legacyEmbeddingRetiredSetting = "embedding_cache_retired_zhixin_embedding"
)

// retireLegacyEmbeddingCache 在升级到 ADR-0133 后清空旧对外模型名的共享池。模型
// 改名已经让旧向量无法命中，这里再释放元数据、链接与对象；清理返回错误时不记录
// 完成标记，下一次启动再次执行，不阻塞服务启动。提交之后删除对象失败留下的遗留
// 字节仍由嵌入池的日常对账回收。
func retireLegacyEmbeddingCache(ctx context.Context, cache llmproxy.EmbeddingCache, settings admin.SettingStore, log *slog.Logger) {
	if cache == nil || settings == nil {
		return
	}
	if _, done, err := settings.GetSetting(ctx, legacyEmbeddingRetiredSetting); err != nil {
		log.Error("read legacy embedding cache retirement marker", slog.String("error", err.Error()))
		return
	} else if done {
		return
	}
	cleanupCtx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	if err := cache.DeleteModel(cleanupCtx, legacyEmbeddingModel); err != nil {
		log.Error("clear legacy embedding cache", slog.String("model", legacyEmbeddingModel), slog.String("error", err.Error()))
		return
	}
	if err := settings.SetSetting(cleanupCtx, legacyEmbeddingRetiredSetting, time.Now().UTC().Format(time.RFC3339)); err != nil {
		log.Error("record legacy embedding cache retirement", slog.String("error", err.Error()))
		return
	}
	log.Info("cleared legacy embedding cache", slog.String("model", legacyEmbeddingModel))
}
