package llmproxy

import (
	"context"
	"errors"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

type catalogAfterModelWrite struct {
	Catalog
	after func()
}

func (c catalogAfterModelWrite) PutModel(ctx context.Context, rec ModelRecord, previous *time.Time) error {
	if err := c.Catalog.PutModel(ctx, rec, previous); err != nil {
		return err
	}
	c.after()
	return nil
}

func TestModelCatalogAfterCommit(t *testing.T) {
	env := adminModelFixture(t)
	input := api.AdminModelInput{
		Name: strPtr("new-model"), Kind: api.Chat, Routes: []api.AdminRouteInput{adminChatRoute("up", "r1")},
	}
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	env.useCatalog(catalogAfterModelWrite{Catalog: env.catalog, after: cancel})
	adminResponse[api.AdminModel](t, adminCall(t, input, func(w http.ResponseWriter, r *http.Request) {
		env.admin.CreateModel(w, r.WithContext(ctx))
	}), http.StatusCreated)
	if env.proxy.router.ModelCount() != 1 || ctx.Err() == nil {
		t.Fatal("数据库写入后关闭页面，当前实例也应完成路由更新")
	}

	// 数据库写入已成功，随后读取新配置时出错。旧路由仍可用，重读后新路由生效。
	input.Name = strPtr("second-model")
	unavailable := errors.New("private database details")
	env.useCatalog(catalogAfterModelWrite{Catalog: env.catalog, after: func() {
		env.useCatalog(adminFailingCatalog{Catalog: env.catalog, errModels: unavailable})
	}})
	rec := adminCall(t, input, env.admin.CreateModel)
	problem := adminProblem(t, rec, http.StatusInternalServerError, httpx.CodeInternal)
	if problem.Extra == nil || (*problem.Extra)["catalog_committed"] != true ||
		strings.Contains(rec.Body.String(), unavailable.Error()) || env.proxy.router.ModelCount() != 1 {
		t.Fatalf("重载失败后应说明变更已提交并保留旧目录：%s", rec.Body.String())
	}
	env.useCatalog(env.catalog)
	adminResponse[api.AdminCatalog](t, adminCall(t, nil, env.admin.Catalog), http.StatusOK)
	if env.proxy.router.ModelCount() != 2 {
		t.Fatal("重新读取目录后应能看到两个已保存的模型")
	}

	input.Name = strPtr("unsaved")
	env.useCatalog(adminFailingCatalog{Catalog: env.catalog, errPutModel: unavailable})
	rec = adminCall(t, input, env.admin.CreateModel)
	problem = adminProblem(t, rec, http.StatusInternalServerError, httpx.CodeInternal)
	if problem.Extra != nil {
		t.Fatal("写入未成功时不能告知管理员已保存")
	}
}
