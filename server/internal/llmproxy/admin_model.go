package llmproxy

import (
	"errors"
	"log/slog"
	"net/http"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// CreateModel 新建一个对外模型。名称已经存在时返回 409，不覆盖原模型的路由：
// 在新增表单里误填一个已有名称会整体替换它的配置，修改已有模型请用 PutModel。
func (a *Admin) CreateModel(w http.ResponseWriter, r *http.Request) {
	var in api.AdminModelInput
	if !httpx.DecodeJSON(w, r, a.maxJSON, &in) {
		return
	}
	name := strings.TrimSpace(httpx.Deref(in.Name, ""))
	if !ValidModelName(name) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "name: letters, digits, . _ : -, at most 64, no slash")
		return
	}
	snap, ok := a.fresh(w, r)
	if !ok {
		return
	}
	if _, exists := snap.model(name); exists {
		httpx.WriteProblem(w, r, http.StatusConflict, httpx.CodeConflict, "model already exists; edit it instead")
		return
	}
	a.saveModel(w, r, name, snap, in, true)
}

// PutModel 修改一个已有的对外模型，名称不存在时返回 404。新建模型请用
// CreateModel。
func (a *Admin) PutModel(w http.ResponseWriter, r *http.Request, name string, expected *time.Time) {
	if !ValidModelName(name) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "name: letters, digits, . _ : -, at most 64, no slash")
		return
	}
	var in api.AdminModelInput
	if !httpx.DecodeJSON(w, r, a.maxJSON, &in) {
		return
	}
	if in.Name != nil && strings.TrimSpace(*in.Name) != name {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "name must match the path")
		return
	}
	snap, ok := a.fresh(w, r)
	if !ok {
		return
	}
	prev, exists := snap.model(name)
	if expected != nil && (!exists || !expected.Equal(prev.UpdatedAt)) {
		catalogConflict(w, r)
		return
	}
	if !exists {
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		return
	}
	a.saveModel(w, r, name, snap, in, false)
}

func (a *Admin) saveModel(w http.ResponseWriter, r *http.Request, name string, snap *snapshot, in api.AdminModelInput, created bool) {
	rec, detail := modelRecord(name, in, a.now().UTC())
	if detail != "" {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, detail)
		return
	}
	if detail := checkModelProviderProtocols(snap, rec); detail != "" {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, detail)
		return
	}
	for i, rt := range rec.Routes {
		version := strings.TrimSpace(httpx.Deref(in.Routes[i].VerifiedVersion, rt.UpstreamModel))
		if version != rec.ModelVersion {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "来源别名须逐条核对为同一模型版本，verified_version 必须与 model_version 一致")
			return
		}
	}
	var previous *time.Time
	if prev, ok := snap.model(name); ok {
		previous = &prev.UpdatedAt
		if prev.Kind == KindEmbedding &&
			(rec.Kind != prev.Kind || prev.Dimensions != rec.Dimensions || prev.ModelVersion != "" && prev.ModelVersion != rec.ModelVersion) {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "切换向量空间或维度须新建对外模型并重建索引")
			return
		}
	}
	if err := a.catalog.PutModel(r.Context(), rec, previous); err != nil {
		if errors.Is(err, ErrCatalogConflict) {
			catalogConflict(w, r)
			return
		}
		if errors.Is(err, ErrUnknownProvider) {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "routes: provider_id does not exist")
			return
		}
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	action := "llm.model.update"
	if created {
		action = "llm.model.create"
	}
	snap, ok := a.publishCatalog(w, r, action,
		slog.String("model", rec.Name),
		slog.String("kind", string(rec.Kind)),
		slog.Bool("enabled", rec.Enabled),
		slog.Int("routes", len(rec.Routes)))
	if !ok {
		return
	}
	saved, found := snap.model(name)
	if !found {
		a.unconfirmedCatalog(w, r, errors.New("saved model missing from the reloaded routes"))
		return
	}
	status := http.StatusOK
	if created {
		status = http.StatusCreated
	}
	httpx.WriteJSON(w, status, a.modelView(snap, saved))
}

// checkModelProviderProtocols 核对模型的路由与来源协议是否相容。百炼原生协议只
// 用于嵌入模型；同一个嵌入模型的全部路由必须使用同一种协议，否则查询与文档
// 角色在备用路由上的处理不同，向量空间也会不一致。
func checkModelProviderProtocols(snap *snapshot, rec ModelRecord) string {
	var protocol ProviderProtocol
	for _, rt := range rec.Routes {
		p, ok := snap.byID[rt.ProviderID]
		if !ok {
			return "routes: provider_id does not exist"
		}
		got := p.Protocol
		if rec.Kind != KindEmbedding && got != ProviderProtocolOpenAI {
			return "routes: dashscope protocol only applies to embedding models"
		}
		if rec.Kind != KindEmbedding {
			continue
		}
		if protocol == "" {
			protocol = got
		} else if protocol != got {
			return "routes: embedding routes must use the same provider protocol"
		}
	}
	return ""
}

// modelRecord 校验请求体并组装保存用的模型记录；第二个返回值是错误说明，为空
// 表示通过。
func modelRecord(name string, in api.AdminModelInput, now time.Time) (ModelRecord, string) {
	rec := ModelRecord{
		Name: name, Kind: Kind(in.Kind), Enabled: httpx.Deref(in.Enabled, true),
		Note: strings.TrimSpace(httpx.Deref(in.Note, "")), UpdatedAt: now,
	}
	switch rec.Kind {
	case KindChat:
		if in.Dimensions != nil {
			return rec, "dimensions only applies to embedding models"
		}
	case KindEmbedding:
		if in.Dimensions != nil {
			if *in.Dimensions < 1 || *in.Dimensions > 8192 {
				return rec, "dimensions: 1 to 8192"
			}
			rec.Dimensions = *in.Dimensions
		}
	default:
		return rec, "kind: chat or embedding"
	}
	if utf8.RuneCountInString(rec.Note) > 200 {
		return rec, "note is too long"
	}
	if len(in.Routes) == 0 || len(in.Routes) > 16 {
		return rec, "routes: 1 to 16"
	}
	const maxRoutePriceMicroYuan int64 = 1_000_000_000
	rec.ModelVersion = strings.TrimSpace(httpx.Deref(in.ModelVersion, in.Routes[0].UpstreamModel))
	if strings.ContainsFunc(rec.ModelVersion, unicode.IsControl) || in.ModelVersion != nil && (rec.ModelVersion == "" || utf8.RuneCountInString(rec.ModelVersion) > 128) {
		return rec, "model_version: 1 to 128 characters"
	}
	groups := map[int]Route{}
	seen := map[[2]string]bool{}
	for _, ri := range in.Routes {
		rt := Route{
			Limits:           Limits{LimitGroup: strings.TrimSpace(httpx.Deref(ri.LimitGroup, "")), MaxConcurrent: httpx.Deref(ri.MaxConcurrent, 0), RPM: httpx.Deref(ri.Rpm, 0), TPM: httpx.Deref(ri.Tpm, 0)},
			ContextWindow:    httpx.Deref(ri.ContextWindow, 0),
			ProviderID:       strings.TrimSpace(ri.ProviderId),
			UpstreamModel:    strings.TrimSpace(ri.UpstreamModel),
			Priority:         httpx.Deref(ri.Priority, 0),
			Weight:           httpx.Deref(ri.Weight, 1),
			MaxBatch:         httpx.Deref(ri.MaxBatch, 0),
			Enabled:          httpx.Deref(ri.Enabled, true),
			SupportsTools:    httpx.Deref(ri.SupportsTools, false),
			SupportsImages:   httpx.Deref(ri.SupportsImages, false),
			CachedInputPrice: cloneInt64(ri.CachedInputPrice),
			InputPrice:       cloneInt64(ri.InputPrice),
			OutputPrice:      cloneInt64(ri.OutputPrice),
		}
		switch {
		case !rt.Limits.valid() || rt.ContextWindow < 0 || rt.ContextWindow > 100_000_000:
			return rec, "路由的共享限额组、并发、RPM、TPM 或上下文上限无效"
		case rt.UpstreamModel == "" || utf8.RuneCountInString(rt.UpstreamModel) > 128:
			return rec, "routes: upstream_model is required, at most 128 characters"
		case rt.Priority < 0 || rt.Priority > 100:
			return rec, "routes: priority 0 to 100"
		case rt.Weight < 1 || rt.Weight > 1000:
			return rec, "routes: weight 1 to 1000"
		case rt.MaxBatch < 0 || rt.MaxBatch > 2048:
			return rec, "routes: max_batch 0 to 2048"
		case rt.InputPrice != nil && (*rt.InputPrice < 0 || *rt.InputPrice > maxRoutePriceMicroYuan):
			return rec, "routes: input_price 0 to 1000000000"
		case rec.Kind == KindEmbedding && (rt.CachedInputPrice != nil || rt.OutputPrice != nil):
			return rec, "routes: cached_input_price and output_price only apply to chat models"
		case rt.CachedInputPrice != nil && (*rt.CachedInputPrice < 0 || *rt.CachedInputPrice > maxRoutePriceMicroYuan):
			return rec, "routes: cached_input_price 0 to 1000000000"
		case rt.OutputPrice != nil && (*rt.OutputPrice < 0 || *rt.OutputPrice > maxRoutePriceMicroYuan):
			return rec, "routes: output_price 0 to 1000000000"
		case rec.Kind == KindChat && (rt.InputPrice != nil || rt.CachedInputPrice != nil || rt.OutputPrice != nil) &&
			(rt.InputPrice == nil || rt.CachedInputPrice == nil || rt.OutputPrice == nil):
			return rec, "routes: provide input_price, cached_input_price and output_price together"
		case rec.Enabled && rt.Enabled && !hasPrices(rec.Kind, rt):
			if rec.Kind == KindChat {
				return rec, "routes: input_price, cached_input_price and output_price are required for enabled chat routes"
			}
			return rec, "routes: input_price is required for enabled embedding routes"
		case seen[[2]string{rt.ProviderID, rt.UpstreamModel}]:
			return rec, "routes: duplicate provider_id and upstream_model"
		}
		seen[[2]string{rt.ProviderID, rt.UpstreamModel}] = true
		if peer, ok := groups[rt.Priority]; ok && !rt.SameProcurementPrice(peer) {
			return rec, "同一优先级的路由采购报价必须相同"
		}
		groups[rt.Priority] = rt
		rec.Routes = append(rec.Routes, rt)
	}
	return rec, ""
}

func (a *Admin) DeleteModel(w http.ResponseWriter, r *http.Request, name string, expected *time.Time) {
	models, err := a.catalog.Models(r.Context())
	if err != nil {
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	found := false
	for _, m := range models {
		if m.Name == name {
			found = true
			break
		}
	}
	if !found {
		if expected != nil {
			catalogConflict(w, r)
		} else {
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		}
		return
	}
	if err := a.catalog.DeleteModel(r.Context(), name, expected); err != nil {
		if errors.Is(err, ErrCatalogConflict) {
			catalogConflict(w, r)
			return
		}
		if errors.Is(err, ErrNotFound) {
			// 另一个管理请求已经先删掉了：回 404 让调用方知道模型不在。
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
			return
		}
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	if _, ok := a.publishCatalog(w, r, "llm.model.delete",
		slog.String("model", name)); !ok {
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
