package pg

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

var _ llmproxy.Catalog = (*Store)(nil)

func providerFromRow(r db.LlmProvider) llmproxy.ProviderRecord {
	return llmproxy.ProviderRecord{
		Limits: llmproxy.Limits{LimitGroup: r.LimitGroup, MaxConcurrent: int(r.MaxConcurrent), RPM: int(r.Rpm), TPM: r.Tpm},
		ID:     r.ID, Name: r.Name, BaseURL: r.BaseUrl,
		Protocol:     llmproxy.ProviderProtocol(r.Protocol),
		APIKeySealed: r.ApiKeySealed, KeyHint: r.KeyHint,
		Enabled: r.Enabled, Note: r.Note, UpdatedAt: r.UpdatedAt.Time,
	}
}

// LoadCatalog 与路由器发布的快照范围一致。若在读取来源后恰好新增来源和模型，
// 本次读取不会将新路由与旧来源配对，下一次读取才会同时看到两者。
func (s *Store) LoadCatalog(ctx context.Context) ([]llmproxy.ProviderRecord, []llmproxy.ModelRecord, error) {
	tx, err := s.pool.BeginTx(ctx, pgx.TxOptions{IsoLevel: pgx.RepeatableRead, AccessMode: pgx.ReadOnly})
	if err != nil {
		return nil, nil, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)
	providers, err := readProviders(ctx, q)
	if err != nil {
		return nil, nil, err
	}
	models, err := readModels(ctx, q)
	if err != nil {
		return nil, nil, err
	}
	return providers, models, nil
}

// Providers 供来源密钥轮换命令单独读取来源，无需加载模型和路由。
func (s *Store) Providers(ctx context.Context) ([]llmproxy.ProviderRecord, error) {
	return readProviders(ctx, s.q)
}

func readProviders(ctx context.Context, q *db.Queries) ([]llmproxy.ProviderRecord, error) {
	rows, err := q.ListLLMProviders(ctx)
	if err != nil {
		return nil, err
	}
	providers := make([]llmproxy.ProviderRecord, 0, len(rows))
	for _, row := range rows {
		providers = append(providers, providerFromRow(row))
	}
	return providers, nil
}

// Provider 读取一个来源；不存在时返回 llmproxy.ErrNotFound。
func (s *Store) Provider(ctx context.Context, id string) (llmproxy.ProviderRecord, error) {
	r, err := s.q.GetLLMProvider(ctx, id)
	if errors.Is(err, pgx.ErrNoRows) {
		return llmproxy.ProviderRecord{}, llmproxy.ErrNotFound
	}
	if err != nil {
		return llmproxy.ProviderRecord{}, err
	}
	return providerFromRow(r), nil
}

// PutProvider 仅在来源版本与读取时相同的情况下修改。未传入原版本时只允许新建。
func (s *Store) PutProvider(ctx context.Context, p llmproxy.ProviderRecord, previous *time.Time) error {
	at, err := pgTime(p.UpdatedAt)
	if err != nil {
		return err
	}
	var n int64
	if previous == nil {
		n, err = s.q.InsertLLMProvider(ctx, db.InsertLLMProviderParams{
			ID: p.ID, Name: p.Name, BaseUrl: p.BaseURL, Protocol: string(normalizeProviderProtocol(p.Protocol)),
			ApiKeySealed: p.APIKeySealed, KeyHint: p.KeyHint, Enabled: p.Enabled, Note: p.Note, UpdatedAt: at,
			LimitGroup: p.LimitGroup, MaxConcurrent: int32(p.MaxConcurrent), Rpm: int32(p.RPM), Tpm: p.TPM,
		})
	} else {
		n, err = s.q.UpdateLLMProvider(ctx, db.UpdateLLMProviderParams{
			ID: p.ID, Name: p.Name, BaseUrl: p.BaseURL, Protocol: string(normalizeProviderProtocol(p.Protocol)),
			ApiKeySealed: p.APIKeySealed, KeyHint: p.KeyHint, Enabled: p.Enabled, Note: p.Note, UpdatedAt: at,
			LimitGroup: p.LimitGroup, MaxConcurrent: int32(p.MaxConcurrent), Rpm: int32(p.RPM), Tpm: p.TPM,
			ExpectedAt: catalogVersion(previous),
		})
	}
	return catalogResult(n, err)
}

func catalogVersion(t *time.Time) pgtype.Timestamptz {
	if t == nil {
		return pgtype.Timestamptz{}
	}
	return pgtype.Timestamptz{Time: *t, Valid: true}
}

func catalogResult(rows int64, err error) error {
	if err == nil && rows == 0 {
		return llmproxy.ErrCatalogConflict
	}
	return err
}

func normalizeProviderProtocol(protocol llmproxy.ProviderProtocol) llmproxy.ProviderProtocol {
	if protocol == "" {
		return llmproxy.ProviderProtocolOpenAI
	}
	return protocol
}

// DeleteProvider 删除一个来源；还有路由指向它时返回 llmproxy.ErrProviderInUse。
// 先数一遍是为了给出明确的错误，外键（不级联）兜住并发写入的情况。
func (s *Store) DeleteProvider(ctx context.Context, id string, previous *time.Time) error {
	n, err := s.q.CountRoutesForProvider(ctx, id)
	if err != nil {
		return err
	}
	if n > 0 {
		return llmproxy.ErrProviderInUse
	}
	deleted, err := s.q.DeleteLLMProvider(ctx, db.DeleteLLMProviderParams{ID: id, ExpectedAt: catalogVersion(previous)})
	if isForeignKeyViolation(err) {
		return llmproxy.ErrProviderInUse
	}
	if err != nil {
		return err
	}
	if deleted == 0 {
		if previous != nil {
			return llmproxy.ErrCatalogConflict
		}
		return llmproxy.ErrNotFound
	}
	return nil
}

// Models 列出对外模型与各自的路由，路由按管理后台里的顺序。两条查询放在
// 同一个只读快照事务里，不会读到改了一半的模型与路由。
func (s *Store) Models(ctx context.Context) ([]llmproxy.ModelRecord, error) {
	tx, err := s.pool.BeginTx(ctx, pgx.TxOptions{IsoLevel: pgx.RepeatableRead, AccessMode: pgx.ReadOnly})
	if err != nil {
		return nil, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	return readModels(ctx, s.q.WithTx(tx))
}

func readModels(ctx context.Context, q *db.Queries) ([]llmproxy.ModelRecord, error) {
	models, err := q.ListLLMModels(ctx)
	if err != nil {
		return nil, err
	}
	routes, err := q.ListLLMRoutes(ctx)
	if err != nil {
		return nil, err
	}
	byModel := map[string][]llmproxy.Route{}
	for _, r := range routes {
		byModel[r.Model] = append(byModel[r.Model], llmproxy.Route{
			Limits:        llmproxy.Limits{LimitGroup: r.LimitGroup, MaxConcurrent: int(r.MaxConcurrent), RPM: int(r.Rpm), TPM: r.Tpm},
			ContextWindow: int(r.ContextWindow),
			ProviderID:    r.ProviderID, UpstreamModel: r.UpstreamModel,
			Priority: int(r.Priority), Weight: int(r.Weight), MaxBatch: int(r.MaxBatch),
			Enabled: r.Enabled, SupportsTools: r.SupportsTools, SupportsImages: r.SupportsImages,
			CachedInputPrice: int8Ptr(r.CachedInputPrice),
			InputPrice:       int8Ptr(r.InputPrice),
			OutputPrice:      int8Ptr(r.OutputPrice),
		})
	}
	out := make([]llmproxy.ModelRecord, 0, len(models))
	for _, m := range models {
		out = append(out, llmproxy.ModelRecord{
			ModelVersion: m.ModelVersion,
			Name:         m.Name, Kind: llmproxy.Kind(m.Kind), Enabled: m.Enabled,
			Dimensions: int(m.Dimensions.Int32), Note: m.Note, UpdatedAt: m.UpdatedAt.Time,
			Routes: byModel[m.Name],
		})
	}
	return out, nil
}

// PutModel 在一个事务里写模型并整体替换它的路由。路由指向不存在的来源时
// 返回 llmproxy.ErrUnknownProvider。
func (s *Store) PutModel(ctx context.Context, m llmproxy.ModelRecord, previous *time.Time) error {
	at, err := pgTime(m.UpdatedAt)
	if err != nil {
		return err
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	var dims pgtype.Int4
	if m.Dimensions > 0 {
		dims = pgtype.Int4{Int32: int32(m.Dimensions), Valid: true}
	}
	var n int64
	if previous == nil {
		n, err = q.InsertLLMModel(ctx, db.InsertLLMModelParams{
			Name: m.Name, ModelVersion: m.ModelVersion, Kind: string(m.Kind), Enabled: m.Enabled,
			Dimensions: dims, Note: m.Note, UpdatedAt: at,
		})
	} else {
		n, err = q.UpdateLLMModel(ctx, db.UpdateLLMModelParams{
			Name: m.Name, ModelVersion: m.ModelVersion, Kind: string(m.Kind), Enabled: m.Enabled,
			Dimensions: dims, Note: m.Note, UpdatedAt: at, ExpectedAt: catalogVersion(previous),
		})
	}
	if err := catalogResult(n, err); err != nil {
		return err
	}
	if err := q.DeleteLLMRoutesForModel(ctx, m.Name); err != nil {
		return err
	}
	groups := make(map[int]llmproxy.Route)
	for i, r := range m.Routes {
		if first, ok := groups[r.Priority]; !ok {
			groups[r.Priority] = r
			if err := q.InsertLLMRouteGroup(ctx, db.InsertLLMRouteGroupParams{
				Model: m.Name, Priority: int32(r.Priority),
				CachedInputPrice: pgInt8(r.CachedInputPrice), InputPrice: pgInt8(r.InputPrice), OutputPrice: pgInt8(r.OutputPrice),
			}); err != nil {
				return err
			}
		} else if !first.SameProcurementPrice(r) {
			return errors.New("pg: 同一优先级的路由采购报价必须相同")
		}
		err := q.InsertLLMRoute(ctx, db.InsertLLMRouteParams{
			LimitGroup: r.LimitGroup, MaxConcurrent: int32(r.MaxConcurrent), Rpm: int32(r.RPM), Tpm: r.TPM, ContextWindow: int32(r.ContextWindow),
			Model: m.Name, ProviderID: r.ProviderID, UpstreamModel: r.UpstreamModel,
			Priority: int32(r.Priority), Weight: int32(r.Weight), MaxBatch: int32(r.MaxBatch),
			Enabled: r.Enabled, SupportsTools: r.SupportsTools, SupportsImages: r.SupportsImages,
			Position: int32(i),
		})
		if isForeignKeyViolation(err) {
			return llmproxy.ErrUnknownProvider
		}
		if err != nil {
			return err
		}
	}
	return tx.Commit(ctx)
}

// DeleteModel 删除一个对外模型，路由随外键级联删除。
func (s *Store) DeleteModel(ctx context.Context, name string, previous *time.Time) error {
	n, err := s.q.DeleteLLMModel(ctx, db.DeleteLLMModelParams{Name: name, ExpectedAt: catalogVersion(previous)})
	if err != nil {
		return err
	}
	if n == 0 {
		if previous != nil {
			return llmproxy.ErrCatalogConflict
		}
		return llmproxy.ErrNotFound
	}
	return nil
}

func isForeignKeyViolation(err error) bool {
	var pgErr *pgconn.PgError
	return errors.As(err, &pgErr) && pgErr.Code == "23503"
}

func int8Ptr(v pgtype.Int8) *int64 {
	if !v.Valid {
		return nil
	}
	n := v.Int64
	return &n
}

// ReencryptProviderKey 在库里仍是旧密文时把它替换成新密文，返回是否更新了一行。
// 0 行说明这个来源的密文在这次读取之后被后台改过，调用方应当重新读取再决定，
// 不能用旧明文覆盖刚保存的新 key。
func (s *Store) ReencryptProviderKey(ctx context.Context, id, oldSealed, newSealed string) (bool, error) {
	updated, err := s.q.ReencryptProviderKey(ctx, db.ReencryptProviderKeyParams{
		NewSealed: newSealed, ID: id, OldSealed: oldSealed,
	})
	if err != nil {
		return false, err
	}
	return updated > 0, nil
}
