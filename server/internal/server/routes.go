package server

import (
	"context"
	"net/http"

	openapi_types "github.com/oapi-codegen/runtime/types"

	"github.com/BUPT521/zhixin/server/internal/admin"
	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/backup"
	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/feedback"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/nowpay"
	"github.com/BUPT521/zhixin/server/internal/release"
	"github.com/BUPT521/zhixin/server/internal/retention"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

// routes 把生成代码里的路由接到各业务包的处理器上（ADR-0015 第 4 条）。
//
// 这里只做转发，不看请求内容、不写响应：解码、校验、problem+json 与状态码仍在
// 各处理器里，鉴权在 auth.Middleware。契约改了而这里没跟上时编译失败。
type routes struct {
	auth     *auth.Handler
	sync     *syncsvc.Handler
	backups  *backup.Handler
	blobs    *blobs.Handler
	llm      *llmproxy.Proxy
	speech   http.Handler
	payments *nowpay.Handler
	llmAdmin *llmproxy.Admin
	accounts *admin.AccountAdmin
	feedback *feedback.Handler
	// feedbackAdmin 是后台的反馈查看与删除，与公开的提交接口分开。
	feedbackAdmin *admin.FeedbackAdmin
	release       *release.Handler
	retention     *retention.Handler
	// retentionAdmin 是后台的留存视图，只读；与公开的上报接口分开。
	retentionAdmin *admin.RetentionAdmin
	// errorsAdmin 是管理后台访问 GlitchTip 的代理，令牌只在服务端使用。
	errorsAdmin     *admin.ErrorsAdmin
	settingsAdmin   *admin.SettingsAdmin
	serviceSettings *admin.ServiceSettings
	transferStats   *transferStats

	// cloud 清空账号的云端数据；build 装配时必定注入，routes 不再为它保留
	// “未装配”的降级分支。见 DeleteV1Cloud。
	cloud func(w http.ResponseWriter, r *http.Request)

	schemaVersion int
	ready         func(ctx context.Context) error
}

var _ api.ServerInterface = routes{}

func (rt routes) GetHealthz(w http.ResponseWriter, _ *http.Request) {
	httpx.WriteJSON(w, http.StatusOK, api.Health{Status: api.HealthStatusOk})
}

func (rt routes) GetReadyz(w http.ResponseWriter, r *http.Request) {
	if err := rt.ready(r.Context()); err != nil {
		httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, "a dependency is not reachable")
		return
	}
	httpx.WriteJSON(w, http.StatusOK, api.Ready{
		Status:              api.ReadyStatusReady,
		SchemaVersion:       rt.schemaVersion,
		SyncProtocolVersion: SyncProtocolVersion,
	})
}

func (rt routes) PostV1AuthRegister(w http.ResponseWriter, r *http.Request) { rt.auth.Register(w, r) }
func (rt routes) PostV1AuthRegisterVerification(w http.ResponseWriter, r *http.Request) {
	rt.auth.RequestRegisterVerification(w, r)
}
func (rt routes) PostV1AuthLogin(w http.ResponseWriter, r *http.Request) { rt.auth.Login(w, r) }
func (rt routes) PostV1AuthLoginVerification(w http.ResponseWriter, r *http.Request) {
	rt.auth.RequestLoginVerification(w, r)
}
func (rt routes) PostV1AuthLoginCode(w http.ResponseWriter, r *http.Request) {
	rt.auth.LoginWithCode(w, r)
}
func (rt routes) PostV1AuthRefresh(w http.ResponseWriter, r *http.Request) { rt.auth.Refresh(w, r) }
func (rt routes) PostV1AuthLogout(w http.ResponseWriter, r *http.Request)  { rt.auth.Logout(w, r) }
func (rt routes) PostV1AuthPasswordForgot(w http.ResponseWriter, r *http.Request) {
	rt.auth.ForgotPassword(w, r)
}
func (rt routes) PostV1AuthPasswordReset(w http.ResponseWriter, r *http.Request) {
	rt.auth.ResetPassword(w, r)
}
func (rt routes) GetV1Me(w http.ResponseWriter, r *http.Request)    { rt.auth.Me(w, r) }
func (rt routes) DeleteV1Me(w http.ResponseWriter, r *http.Request) { rt.auth.DeleteMe(w, r) }

// 模型代理的接入密钥（ADR-0063）：签发、列出与撤销都要求登录令牌，密钥本身
// 只能调用开放门 /v1/open/* 下的模型接口。
func (rt routes) GetV1MeApiKeys(w http.ResponseWriter, r *http.Request) {
	rt.auth.ListAPIKeys(w, r)
}
func (rt routes) PostV1MeApiKeys(w http.ResponseWriter, r *http.Request) {
	rt.auth.CreateAPIKey(w, r)
}
func (rt routes) DeleteV1MeApiKeysId(w http.ResponseWriter, r *http.Request, id string) {
	rt.auth.RevokeAPIKey(w, r, id)
}
func (rt routes) DeleteV1MeApiKeys(w http.ResponseWriter, r *http.Request) {
	rt.auth.RevokeAllAPIKeys(w, r)
}

// DeleteV1Cloud 清空账号的备份、提交序列、附件与遗留对象。清除入口由 build
// 装配时注入，是必填依赖；没有装配属于装配错误，不再回一个生产中到不了的 501。
func (rt routes) DeleteV1Cloud(w http.ResponseWriter, r *http.Request) {
	if rt.auth.ConfirmPassword(w, r) {
		rt.cloud(w, r)
	}
}

func (rt routes) GetV2SyncEvents(w http.ResponseWriter, r *http.Request, params api.GetV2SyncEventsParams) {
	rt.sync.Events(w, r, params.XSchemaVersion)
}
func (rt routes) GetV2SyncState(w http.ResponseWriter, r *http.Request, params api.GetV2SyncStateParams) {
	rt.sync.State(w, r, params)
}
func (rt routes) PostV2SyncPush(w http.ResponseWriter, r *http.Request, params api.PostV2SyncPushParams) {
	rt.sync.Push(w, r, params)
}
func (rt routes) GetV2SyncPull(w http.ResponseWriter, r *http.Request, params api.GetV2SyncPullParams) {
	rt.sync.Pull(w, r, params)
}
func (rt routes) PostV2SyncRebaseline(w http.ResponseWriter, r *http.Request, params api.PostV2SyncRebaselineParams) {
	rt.sync.Rebaseline(w, r, params)
}
func (rt routes) PostV2SyncRebaselineStart(w http.ResponseWriter, r *http.Request, params api.PostV2SyncRebaselineStartParams) {
	rt.sync.RebaselineStart(w, r, params)
}
func (rt routes) PostV2SyncRebaselineSessionIdChunk(w http.ResponseWriter, r *http.Request, sessionId openapi_types.UUID, params api.PostV2SyncRebaselineSessionIdChunkParams) {
	rt.sync.RebaselineChunk(w, r, sessionId, params)
}
func (rt routes) PostV2SyncRebaselineSessionIdCommit(w http.ResponseWriter, r *http.Request, sessionId openapi_types.UUID, params api.PostV2SyncRebaselineSessionIdCommitParams) {
	rt.sync.RebaselineCommit(w, r, sessionId, params)
}
func (rt routes) GetV1SyncDevices(w http.ResponseWriter, r *http.Request, params api.GetV1SyncDevicesParams) {
	rt.sync.Devices(w, r, params)
}
func (rt routes) PutV1SyncDevices(w http.ResponseWriter, r *http.Request) {
	rt.sync.RenameDevice(w, r)
}

func (rt routes) PostV1BlobsExists(w http.ResponseWriter, r *http.Request) {
	rt.blobs.Exists(w, r)
}
func (rt routes) PostV1BlobsDownloads(w http.ResponseWriter, r *http.Request) {
	rt.blobs.Downloads(w, r)
}
func (rt routes) PostV1BlobsUploads(w http.ResponseWriter, r *http.Request) {
	rt.blobs.StartUpload(w, r)
}
func (rt routes) GetV1BlobsUploadsUploadId(w http.ResponseWriter, r *http.Request, uploadId string) {
	rt.blobs.GetUpload(w, r, uploadId)
}
func (rt routes) PatchV1BlobsUploadsUploadId(w http.ResponseWriter, r *http.Request, uploadId string, params api.PatchV1BlobsUploadsUploadIdParams) {
	rt.blobs.PatchUpload(w, r, uploadId, params)
}
func (rt routes) DeleteV1BlobsUploadsUploadId(w http.ResponseWriter, r *http.Request, uploadId string) {
	rt.blobs.DeleteUpload(w, r, uploadId)
}
func (rt routes) GetV1BlobsSha256(w http.ResponseWriter, r *http.Request, sha256 string, params api.GetV1BlobsSha256Params) {
	rt.blobs.Get(w, r, sha256, params.Direct != nil && *params.Direct)
}
func (rt routes) HeadV1BlobsSha256(w http.ResponseWriter, r *http.Request, sha256 string) {
	rt.blobs.Head(w, r, sha256)
}
func (rt routes) PutV1BlobsSha256(w http.ResponseWriter, r *http.Request, sha256 string) {
	rt.blobs.Put(w, r, sha256)
}

func (rt routes) GetV1Backups(w http.ResponseWriter, r *http.Request) { rt.backups.List(w, r) }
func (rt routes) DeleteV1Backups(w http.ResponseWriter, r *http.Request) {
	if rt.auth.ConfirmPassword(w, r) && rt.blobs.PurgeBackupUploads(w, r) {
		rt.backups.DeleteAll(w, r)
	}
}
func (rt routes) PostV1Backups(w http.ResponseWriter, r *http.Request, params api.PostV1BackupsParams) {
	rt.backups.Upload(w, r, params)
}
func (rt routes) GetV1BackupsId(w http.ResponseWriter, r *http.Request, id string, _ api.GetV1BackupsIdParams) {
	rt.backups.Download(w, r, id)
}
func (rt routes) DeleteV1BackupsId(w http.ResponseWriter, r *http.Request, id string) {
	if rt.auth.ConfirmPassword(w, r) {
		rt.backups.Delete(w, r, id)
	}
}

func (rt routes) GetV1MeModelQuotaPurchases(w http.ResponseWriter, r *http.Request) {
	rt.payments.Overview(w, r)
}
func (rt routes) PostV1MeModelQuotaPurchases(w http.ResponseWriter, r *http.Request) {
	rt.payments.Purchase(w, r)
}
func (rt routes) GetV1MeModelQuotaPurchasesQuota(w http.ResponseWriter, r *http.Request) {
	rt.payments.Balance(w, r)
}

func (rt routes) GetV1LlmSpeech(w http.ResponseWriter, r *http.Request)  { rt.speech.ServeHTTP(w, r) }
func (rt routes) HeadV1LlmSpeech(w http.ResponseWriter, r *http.Request) { rt.speech.ServeHTTP(w, r) }
func (rt routes) GetV1LlmModels(w http.ResponseWriter, r *http.Request)  { rt.llm.Models(w, r) }
func (rt routes) GetV1LlmQuota(w http.ResponseWriter, r *http.Request)   { rt.llm.QuotaStatus(w, r) }
func (rt routes) PostV1LlmResponses(w http.ResponseWriter, r *http.Request, params api.PostV1LlmResponsesParams) {
	rt.llm.Responses(w, r, llmproxy.RequestOptions{
		RoundBudgetMs: params.XZhixinRoundBudgetMs,
		SessionID:     params.XZhixinSessionId,
	})
}

func (rt routes) PostV1LlmEmbeddings(w http.ResponseWriter, r *http.Request, params api.PostV1LlmEmbeddingsParams) {
	rt.llm.Embeddings(w, r, params)
}
func (rt routes) PostV1MaterialsImageParse(w http.ResponseWriter, r *http.Request) {
	rt.llm.ParseImage(w, r)
}
func (rt routes) PostV1MaterialsPdfParse(w http.ResponseWriter, r *http.Request) {
	rt.llm.ParsePDF(w, r)
}

// 开放门（ADR-0156 决定 3）：只接受模型代理密钥，与应用门共用同一台代理引擎。
func (rt routes) GetV1OpenModels(w http.ResponseWriter, r *http.Request) { rt.llm.Models(w, r) }
func (rt routes) PostV1OpenResponses(w http.ResponseWriter, r *http.Request) {
	rt.llm.OpenResponses(w, r)
}
func (rt routes) PostV1OpenEmbeddings(w http.ResponseWriter, r *http.Request) {
	rt.llm.OpenEmbeddings(w, r)
}

// 管理令牌由 internal/admin.Middleware 校验，登录检查不依赖数据库或模型目录。
func (rt routes) GetAdminV1Session(w http.ResponseWriter, r *http.Request) {
	w.WriteHeader(http.StatusNoContent)
}

func (rt routes) GetAdminV1Catalog(w http.ResponseWriter, r *http.Request) {
	rt.llmAdmin.Catalog(w, r)
}

func (rt routes) GetAdminV1Providers(w http.ResponseWriter, r *http.Request) {
	rt.llmAdmin.ListProviders(w, r)
}
func (rt routes) PostAdminV1Providers(w http.ResponseWriter, r *http.Request) {
	rt.llmAdmin.CreateProvider(w, r)
}
func (rt routes) PutAdminV1ProvidersId(w http.ResponseWriter, r *http.Request, id string, params api.PutAdminV1ProvidersIdParams) {
	rt.llmAdmin.PutProvider(w, r, id, params.ExpectedAt)
}
func (rt routes) DeleteAdminV1ProvidersId(w http.ResponseWriter, r *http.Request, id string, params api.DeleteAdminV1ProvidersIdParams) {
	rt.llmAdmin.DeleteProvider(w, r, id, params.ExpectedAt)
}
func (rt routes) PostAdminV1ProvidersIdTest(w http.ResponseWriter, r *http.Request, id string, params api.PostAdminV1ProvidersIdTestParams) {
	rt.llmAdmin.TestProvider(w, r, id, params)
}
func (rt routes) GetAdminV1Models(w http.ResponseWriter, r *http.Request) {
	rt.llmAdmin.ListModels(w, r)
}
func (rt routes) PostAdminV1Models(w http.ResponseWriter, r *http.Request) {
	rt.llmAdmin.CreateModel(w, r)
}
func (rt routes) GetAdminV1Retention(w http.ResponseWriter, r *http.Request, params api.GetAdminV1RetentionParams) {
	rt.retentionAdmin.Report(w, r, params)
}
func (rt routes) GetAdminV1ErrorsIssues(w http.ResponseWriter, r *http.Request, params api.GetAdminV1ErrorsIssuesParams) {
	rt.errorsAdmin.ListIssues(w, r, params)
}
func (rt routes) GetAdminV1ErrorsIssuesId(w http.ResponseWriter, r *http.Request, id string) {
	rt.errorsAdmin.GetIssue(w, r, id)
}
func (rt routes) PutAdminV1ErrorsIssuesId(w http.ResponseWriter, r *http.Request, id string) {
	rt.errorsAdmin.UpdateIssue(w, r, id)
}
func (rt routes) GetAdminV1ErrorsIssuesIdEvents(w http.ResponseWriter, r *http.Request, id string, params api.GetAdminV1ErrorsIssuesIdEventsParams) {
	rt.errorsAdmin.ListEvents(w, r, id, params)
}
func (rt routes) GetAdminV1ErrorsIssuesIdEventsEventId(w http.ResponseWriter, r *http.Request, id, eventID string) {
	rt.errorsAdmin.GetEvent(w, r, id, eventID)
}

func (rt routes) GetAdminV1Accounts(w http.ResponseWriter, r *http.Request, params api.GetAdminV1AccountsParams) {
	rt.accounts.List(w, r, params)
}
func (rt routes) GetAdminV1AccountsId(w http.ResponseWriter, r *http.Request, id string) {
	rt.accounts.Get(w, r, id)
}
func (rt routes) DeleteAdminV1AccountsId(w http.ResponseWriter, r *http.Request, id string) {
	rt.accounts.DeleteAccount(w, r, id)
}
func (rt routes) PutAdminV1AccountsIdQuota(w http.ResponseWriter, r *http.Request, id string) {
	rt.accounts.PutQuota(w, r, id)
}
func (rt routes) DeleteAdminV1AccountsIdQuota(w http.ResponseWriter, r *http.Request, id string) {
	rt.accounts.DeleteQuota(w, r, id)
}
func (rt routes) PostAdminV1AccountsIdPointsRefresh(w http.ResponseWriter, r *http.Request, id string) {
	rt.accounts.RefreshPoints(w, r, id)
}

func (rt routes) GetAdminV1KeyUsage(w http.ResponseWriter, r *http.Request, params api.GetAdminV1KeyUsageParams) {
	rt.llmAdmin.KeyUsage(w, r, params)
}
func (rt routes) GetAdminV1Feedback(w http.ResponseWriter, r *http.Request, params api.GetAdminV1FeedbackParams) {
	rt.feedbackAdmin.List(w, r, params)
}
func (rt routes) GetAdminV1FeedbackId(w http.ResponseWriter, r *http.Request, id string) {
	rt.feedbackAdmin.Get(w, r, id)
}
func (rt routes) DeleteAdminV1FeedbackId(w http.ResponseWriter, r *http.Request, id string) {
	rt.feedbackAdmin.Delete(w, r, id)
}
func (rt routes) PutAdminV1ModelsName(w http.ResponseWriter, r *http.Request, name string, params api.PutAdminV1ModelsNameParams) {
	rt.llmAdmin.PutModel(w, r, name, params.ExpectedAt)
}
func (rt routes) DeleteAdminV1ModelsName(w http.ResponseWriter, r *http.Request, name string, params api.DeleteAdminV1ModelsNameParams) {
	rt.llmAdmin.DeleteModel(w, r, name, params.ExpectedAt)
}
func (rt routes) PostAdminV1ModelsNameTest(w http.ResponseWriter, r *http.Request, name string, params api.PostAdminV1ModelsNameTestParams) {
	rt.llmAdmin.TestModel(w, r, name, params)
}
func (rt routes) GetAdminV1TransferStats(w http.ResponseWriter, r *http.Request) {
	rt.transferStats.serve(w)
}
func (rt routes) GetAdminV1Settings(w http.ResponseWriter, r *http.Request) {
	rt.settingsAdmin.Get(w, r)
}
func (rt routes) PutAdminV1Settings(w http.ResponseWriter, r *http.Request, _ api.PutAdminV1SettingsParams) {
	rt.settingsAdmin.Put(w, r)
}

func (rt routes) GetV1AppReleases(w http.ResponseWriter, r *http.Request) { rt.release.Releases(w, r) }
func (rt routes) PostV1Feedback(w http.ResponseWriter, r *http.Request)   { rt.feedback.Submit(w, r) }
func (rt routes) PostV1TelemetryActive(w http.ResponseWriter, r *http.Request) {
	rt.retention.Report(w, r)
}
func (rt routes) PostV1TelemetryDevice(w http.ResponseWriter, r *http.Request) {
	rt.retention.Device(w, r)
}
func (rt routes) PostV1TelemetryFeatures(w http.ResponseWriter, r *http.Request) {
	rt.retention.Features(w, r)
}

func (rt routes) GetAdminV1SettingsService(w http.ResponseWriter, r *http.Request) {
	rt.serviceSettings.ServeHTTP(w, r)
}
func (rt routes) PutAdminV1SettingsService(w http.ResponseWriter, r *http.Request, _ api.PutAdminV1SettingsServiceParams) {
	rt.serviceSettings.ServeHTTP(w, r)
}

func (rt routes) GetV1LlmUsage(w http.ResponseWriter, r *http.Request, params api.GetV1LlmUsageParams) {
	rt.llm.AccountUsage(w, r, params)
}
func (rt routes) PutV1LlmPolicy(w http.ResponseWriter, r *http.Request) { rt.llm.UpdatePolicy(w, r) }
func (rt routes) PostV1MaterialsPdfEstimate(w http.ResponseWriter, r *http.Request) {
	rt.llm.EstimatePDF(w, r)
}
func (rt routes) GetAdminV1Statistics(w http.ResponseWriter, r *http.Request, params api.GetAdminV1StatisticsParams) {
	rt.llmAdmin.Statistics(w, r, params)
}
func (rt routes) PutAdminV1Tariff(w http.ResponseWriter, r *http.Request) {
	rt.llmAdmin.PublishTariff(w, r)
}
