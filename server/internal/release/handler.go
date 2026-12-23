package release

import (
	"log/slog"
	"net/http"
	"sync"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// Handler 提供 /v1/app/releases。清单在启动时读入并验证，发布新版本之后改文件
// 并重启服务，与其他部署步骤相同；接口本身没有写入口，也不接受任何参数。
type Handler struct {
	document   *Document
	warnExpiry sync.Once
}

// NewHandler 用启动时读好的清单装配接口；没有清单时返回空数组。
func NewHandler(document *Document) *Handler {
	return &Handler{document: document}
}

func (h *Handler) Releases(w http.ResponseWriter, r *http.Request) {
	if h.document != nil && h.document.Manifest != nil {
		until, err := ParseValidUntil(h.document.Manifest.ValidUntil)
		left := int(time.Until(until) / time.Second)
		if err != nil || left < 1 {
			httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, "release manifest expired")
			return
		}
		if left < 7*24*3600 {
			h.warnExpiry.Do(func() { slog.Warn("release manifest expires within seven days", "valid_until", until) })
		}
		if left < 60 {
			httpx.Cacheable(w, left)
		}
	}
	var entries []Entry
	if h.document != nil {
		entries = h.document.Releases
	}
	out := make([]api.Release, 0, len(entries))
	for _, e := range entries {
		out = append(out, entryJSON(e))
	}
	body := api.ReleaseList{Releases: out}
	if h.document != nil && h.document.Manifest != nil {
		m := manifestJSON(*h.document.Manifest)
		body.Manifest = &m
	}
	httpx.WriteJSON(w, http.StatusOK, body)
}

// manifestJSON 把清单外层签名转成契约类型。旧客户端忽略这个字段，新客户端可
// 用它核对清单来自哪一代密钥。
func manifestJSON(m Manifest) api.ReleaseManifest {
	return api.ReleaseManifest{
		KeyId:          m.KeyID,
		Sequence:       m.Sequence,
		ValidUntil:     m.ValidUntil,
		Signature:      m.Signature,
		MlDsaSignature: m.MLDSASignature,
	}
}

// entryJSON 把清单里的一条转成契约类型，可选字段只在写了的时候出现，客户端
// 按字段是否存在决定显示什么，不显示空串。
func entryJSON(e Entry) api.Release {
	out := api.Release{
		Platform:  e.Platform,
		Version:   e.Version,
		Build:     e.Build,
		Url:       e.URL,
		Sha256:    e.SHA256,
		Signature: e.Signature,
	}
	out.MlDsaSignature = e.MLDSASignature
	if e.PublishedAt != "" {
		v := e.PublishedAt
		out.PublishedAt = &v
	}
	if e.Size > 0 {
		v := e.Size
		out.Size = &v
	}
	if e.MinVersion != "" {
		v := e.MinVersion
		out.MinVersion = &v
	}
	if e.Notes != "" {
		v := e.Notes
		out.Notes = &v
	}
	if e.KeyID != "" {
		v := e.KeyID
		out.KeyId = &v
	}
	return out
}
