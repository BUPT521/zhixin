package llmproxy

import (
	"context"
	"errors"
	"regexp"
	"time"
)

// Kind 区分对外能力用途：聊天走 /responses，嵌入走 /embeddings，PDF 解析走 /v1/materials/pdf/parse。
type Kind string

const (
	KindChat      Kind = "chat"
	KindEmbedding Kind = "embedding"
	KindPDF       Kind = "pdf"
)

var (
	// ErrCatalogConflict 表示编号已被占用，或目标记录在读取后发生变化。
	ErrCatalogConflict = errors.New("llmproxy: catalog entry changed")
	// ErrNotFound 表示来源或模型不存在。
	ErrNotFound = errors.New("llmproxy: not found")
	// ErrProviderInUse 表示还有模型路由指向这个来源，不能删除。
	ErrProviderInUse = errors.New("llmproxy: provider is referenced by model routes")
	// ErrUnknownProvider 表示路由指向一个不存在的来源。
	ErrUnknownProvider = errors.New("llmproxy: route references an unknown provider")
)

// ProviderProtocol 是一个模型来源的调用协议。openai 走 OpenAI 兼容的 /responses
// 与 /embeddings；dashscope 走百炼原生的文本向量接口，供嵌入模型传递查询与文档
// 角色（ADR-0133）。
type ProviderProtocol string

const (
	ProviderProtocolOpenAI    ProviderProtocol = "openai"
	ProviderProtocolDashScope ProviderProtocol = "dashscope"
)

// validProviderProtocol 报告协议是否是当前支持的一种。
func validProviderProtocol(protocol ProviderProtocol) bool {
	return protocol == ProviderProtocolOpenAI || protocol == ProviderProtocolDashScope
}

// ProviderRecord 是存储里的一个模型来源：一个基础地址、调用协议与一把 key。
// key 只以密文保存（secretbox），明文只在路由快照里出现。
type ProviderRecord struct {
	Limits
	ID           string
	Name         string
	BaseURL      string
	Protocol     ProviderProtocol
	APIKeySealed string
	// KeyHint 是 key 的末四位，保存时算好，列表不需要解密。
	KeyHint   string
	Enabled   bool
	Note      string
	UpdatedAt time.Time
}

// Limits 的零值表示管理员没有设置上限。来源和路由分别检查，同层同名组共享。
type Limits struct {
	LimitGroup         string
	MaxConcurrent, RPM int
	TPM                int64
}

func (l Limits) valid() bool {
	return (l.LimitGroup == "" || ValidProviderID(l.LimitGroup)) &&
		l.MaxConcurrent >= 0 && l.MaxConcurrent <= 10000 &&
		l.RPM >= 0 && l.RPM <= 10_000_000 &&
		l.TPM >= 0 && l.TPM <= 1_000_000_000_000
}

func (l Limits) configured() bool {
	return l.MaxConcurrent > 0 || l.RPM > 0 || l.TPM > 0
}

// Route 把一个对外模型指到某个来源上的一个模型名。
type Route struct {
	Limits
	ContextWindow int
	ProviderID    string
	UpstreamModel string
	// Priority 小的先试；同一优先级内按 Weight 随机分流。
	Priority int
	Weight   int
	// MaxBatch 是嵌入时一次发给来源的最多条数，0 表示不拆分。
	MaxBatch int
	// SupportsTools 与 SupportsImages 是管理员按实际调用核对过的能力：请求声明了
	// tools 时只走支持函数调用的路由，输入里带图片时只走支持视觉的路由。未声明的能力默认关闭。
	SupportsTools  bool
	SupportsImages bool
	// 从优先级组读出的采购报价，单位微元每百万 Token，用户价目独立维护。
	CachedInputPrice *int64
	InputPrice       *int64
	OutputPrice      *int64
	Enabled          bool
}

// ModelRecord 是客户端看到的一个模型名与它的全部路由。
type ModelRecord struct {
	ModelVersion string
	Name         string
	Kind         Kind
	Enabled      bool
	Dimensions   int // 0 表示没有配置；只用于嵌入模型
	Note         string
	Routes       []Route
	UpdatedAt    time.Time
}

func (r Route) SameProcurementPrice(other Route) bool {
	equal := func(a, b *int64) bool { return a == b || (a != nil && b != nil && *a == *b) }
	return equal(r.InputPrice, other.InputPrice) && equal(r.CachedInputPrice, other.CachedInputPrice) && equal(r.OutputPrice, other.OutputPrice)
}

// Catalog 保存来源与对外模型。Put 接收读取时的更新时间，nil 表示只允许新建。
// Delete 收到版本时校验后删除，未指定时按编号删除。模型与路由作为整体写入。
type Catalog interface {
	// LoadCatalog 从同一个数据库快照读取来源、模型及路由。
	LoadCatalog(ctx context.Context) (providers []ProviderRecord, models []ModelRecord, err error)
	Provider(ctx context.Context, id string) (ProviderRecord, error)
	PutProvider(ctx context.Context, p ProviderRecord, previous *time.Time) error
	DeleteProvider(ctx context.Context, id string, previous *time.Time) error
	Models(ctx context.Context) ([]ModelRecord, error)
	PutModel(ctx context.Context, m ModelRecord, previous *time.Time) error
	DeleteModel(ctx context.Context, name string, previous *time.Time) error
}

var (
	providerIDPattern = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,31}$`)
	modelNamePattern  = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$`)
)

// KeyAAD 将密文绑定到来源编号和规范化后的完整上游地址。
func KeyAAD(id, baseURL string) string {
	return id + "\n" + baseURL
}

// ValidProviderID 报告来源编号是否合法。
func ValidProviderID(id string) bool {
	return providerIDPattern.MatchString(id)
}

// ValidModelName 报告对外模型名是否合法。不允许斜杠，因为它要出现在管理接口
// 的路径里；来源侧的模型名（例如 qwen3.7-text-embedding-flash）不受这个限制。
func ValidModelName(name string) bool { return modelNamePattern.MatchString(name) }

func cloneInt64(p *int64) *int64 {
	if p == nil {
		return nil
	}
	v := *p
	return &v
}

// ModelsUsingProvider 列出路由指向某个来源的模型名，供删除被拒时提示。
func ModelsUsingProvider(models []ModelRecord, providerID string) []string {
	var names []string
	for _, m := range models {
		for _, r := range m.Routes {
			if r.ProviderID == providerID {
				names = append(names, m.Name)
				break
			}
		}
	}
	return names
}
