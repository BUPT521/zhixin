# ADR-0151 云端 PDF 精细解析改由 PaddleOCR 官方托管 API 承接

## 状态

已实施（2026-12-20 服务端接入并在生产实例启用；配置与验收记录见 [运维手册](../../server/运维手册.md#3-配置)；决定第 2 条中的模型与识别参数已于 2026-12-24 由 [ADR-0172](0172-云端PDF精细解析模型切换为PaddleOCR-VL-1.8.md) 切换为 `PaddleOCR-VL-1.8`）

## 日期

2026-12-20

## 背景

[ADR-0132](0132-材料轻量解析改用端侧PDFium并保留云端PaddleOCR精细解析.md) 把 PDF 首次导入改为端侧轻量解析，只在用户确认后对指定页范围调用云端精细解析，并确定精细解析使用 PaddleOCR 的版面与公式识别能力。服务端已经有 `/v1/materials/pdf/parse` 入口、按页预留与成功页结算、页图入库和附件存储，但仓库只提供接受 PDF 原始字节的 HTTP 适配器，`ZHIXIN_PDF_PARSER_URL` 在生产环境仍为空，用户主动精细解析会得到 503，该功能无法实际使用。

自托管 PP-StructureV3 在当前生产实例上不可行。实例只有 2 个逻辑处理器、1.6 GiB 内存和 2 GiB 交换空间，同时运行 PostgreSQL、`zhixin-api`、GlitchTip、nginx 与其他常驻服务，可用物理内存不足 1 GiB；PaddleOCR 公开的 CPU 基准中，PP-StructureV3 的峰值主机内存为 11 GiB 以上。Docker 守护进程没有启用，也没有第二台可承载 PaddleOCR 的服务器。PaddleOCR 官方托管 API 提供 PP-StructureV3 文档解析，支持表格与公式识别，免费额度为每个模型每天 3,000 页，正好覆盖内测初期与当前实例免费预算对应的规模。代价是用户主动提交的 PDF 会由百度智能云处理，不再只经过自建服务。

## 决定

1. 服务端在 `ZHIXIN_PDF_PARSER_PROVIDER=paddleocr` 时直接调用 PaddleOCR 官方托管 API：用访问令牌提交带页范围的 PDF，轮询任务状态，完成后下载逐页 JSONL 并把 `markdown.text` 写回原有 `pages` 结构。写回前按材料页的纯文本阅读口径整理：HTML 表格转成按行排列、单元格以 ` | ` 分隔的文本，去掉标题标记与表格外层容器标签，公式 LaTeX 与其余正文原样保留。官方 API 地址固定为 `https://paddleocr.aistudio-app.com`，接入不引入 Python 运行时或常驻代理进程；HTML 表格整理复用 go.mod 已有的 `golang.org/x/net/html`。
2. 模型固定为 `PP-StructureV3`，请求打开表格与公式识别，关闭可视化与 Markdown 图片回传。每 100 页拆成一个任务，用 1-based 的 `pageRanges` 只请求用户选择的范围；返回页数必须和请求页数一致，否则整次请求失败。托管结果不包含页标签与页图，接口继续接受缺省的可选页图，客户端保留原始 PDF 后在本地阅读。
3. 原有的 `http` 适配器保留给自托管的 PaddleOCR 服务；两种模式只能选择一种。`ZHIXIN_PDF_PARSER_PROVIDER` 为空时，填写 `ZHIXIN_PDF_PARSER_URL` 推断为 `http`，只填写 `ZHIXIN_PADDLEOCR_ACCESS_TOKEN` 推断为 `paddleocr`，两者同时存在会拒绝启动。令牌只放在 `/etc/zhixin/api.env`，只随官方 API 的提交和状态查询发送，不发送给结果文件的签名地址，也不写日志。
4. 计费口径不变：按请求页数乘每页单价预留，按返回范围内正文非空的不同页数结算，失败和超时结算 0；官方 API 的成本数字不参与结算。官方免费额度之外由上游返回 429，服务端按上游失败返回 502 并退回预留，不自动重试。一次解析的总时限继续由 `ZHIXIN_PDF_PARSER_TIMEOUT` 控制，单次上传最多等待 2 分钟。
5. 生产实例按 [server/README](../../server/README.md#云端-pdf-解析) 与 [运维手册](../../server/运维手册.md#3-配置) 配置 `paddleocr`、访问令牌与 10 分钟总超时；未配置令牌时仍返回 503 且不扣分。2026-12-20 运维直接在数据库中写入带已验证邮箱身份的临时测试账号，用该账号上传一页含中文、公式与有线表格的 PDF，经生产 `POST /v1/materials/pdf/parse` 返回 200 并按 1 个成功页结算 1 分，随后删除测试账号；接口、计费与清理记录见[运维手册 §4.5](../../server/运维手册.md#45-新增配置部署前核对清单)。客户端 PLK110 上的按钮、范围任务与正文回填仍待真机复验，不以服务端实测替代真机验收。

## 代价与边界

托管模式会把用户主动选择精细解析的 PDF 与页范围发送到百度智能云。服务端正式发布的用户须知、隐私政策与[用户须知与隐私政策草稿](../用户须知与隐私政策草稿.md)已写明这项第三方处理，客户端 `kTermsVersion` 已从 5 提升到 6，使已同意旧版的用户重新阅读并选择；正式发版前仍由负责人完成法务核对。不希望内容离开自建服务的实例可改用 `http` 模式并自备 PaddleOCR 主机。

官方 API 每天每个模型 3,000 页的免费额度是实例级共享上限，服务端没有单独预占这份额度，超出后上游拒绝并使本次请求按失败结算。官方配额页对单文件的建议页数上限为 100 页，服务用每任务 100 页规避；更大的范围会被拆成多个任务并按顺序等待，在总超时内未完成的部分按失败返回，客户端可缩小范围后重试。官方接口没有稳定承诺这套协议与限额，升级 PaddleOCR 或接口变化时需要重跑协议测试并修订适配器。

托管结果只返回 Markdown 正文，不返回页标签，也不下载页图。当前材料页是支持查找与引文高亮的纯文本阅读区，不解析 Markdown 或 HTML；适配器因此把 HTML 表格整理成可读的按行文本，公式以 LaTeX 源码保存并显示，不重建合并单元格或复杂嵌套的表格布局。缺少可选页图不影响正文保存与计费。服务端保护上传内存的并发槽位是本进程内的，当前仍为单实例部署，多实例后需要按实例重算并发与内存占用。

## 替代方案

- **在当前实例自托管 PP-StructureV3。** 峰值内存超过实例可用内存数倍，会与数据库和 API 争抢内存导致整体不可用，没有采纳。
- **在服务器上另起 Python HTTP 服务包装 PaddleOCR。** 官方托管 API 仍要外发请求，本地多一个进程并不会减少内存占用，反而增加 Python 依赖、HTTPS 反向代理与部署步骤；自托管场景已有通用 `http` 模式承接，因此没有采纳内置 Python 包装。
- **引入 PaddleOCR 官方 Go SDK。** SDK 只接受本地文件路径或 URL，会把整份 JSONL 读入内存，并把 `markdown.text` 为空的页当作解析失败；它也不返回原始页序。服务端需要直接接收附件流、处理空页并按范围核对页数，增加一个实验版依赖的收益不足，因此采用小范围的内置适配器。
- **改用 PaddleOCR-VL 或其他 OCR 服务。** PP-StructureV3 已覆盖当前需要的表格与公式识别，PaddleOCR-VL 的 VLM 部署要求和成本更高；其他服务改变 ADR-0132 已确认的能力来源，均未采纳。
- **把精细解析继续关着，等有富余主机再自托管。** 这样用户主动精细解析持续返回 503，完整功能缺口留到发布前，与 1.0.0 的目标相反，没有采纳。

## 影响

- 服务端：`internal/config` 增加解析后端选择与访问令牌，`internal/llmproxy/pdf_paddleocr.go` 实现托管 API 适配器，`pdf_paddleocr_text.go` 把上游 HTML 表格整理为纯文本阅读行，`pdf.go` 与 `proxy.go` 选择后端；[服务端说明](../../server/README.md#云端-pdf-解析)与[运维手册](../../server/运维手册.md#3-配置)同步补充配置、配额、排障与验收步骤。
- 配置：新增 `ZHIXIN_PDF_PARSER_PROVIDER` 与 `ZHIXIN_PADDLEOCR_ACCESS_TOKEN`；`ZHIXIN_PDF_PARSER_URL`、`ZHIXIN_PDF_PARSER_KEY` 只在 `http` 模式使用；`ZHIXIN_PDF_PARSER_PAGE_MICRO_YUAN` 与 `ZHIXIN_PDF_PARSER_TIMEOUT` 的口径不变。
- 合规：2026-12-20 已由主开发在 `server/internal/server/terms.md`、`privacy.md` 与 [用户须知与隐私政策草稿](../用户须知与隐私政策草稿.md) 中写明百度智能云与 PaddleOCR 官方托管 API 的第三方处理，补充用户须知中的共享积分范围，并把客户端 `kTermsVersion` 从 5 提升到 6；本文不替代法务定稿。
- 既有决定：不改变 [ADR-0132](0132-材料轻量解析改用端侧PDFium并保留云端PaddleOCR精细解析.md)、[ADR-0125](0125-行级游标同步v2与云端PDF解析计费边界.md) 与 [ADR-0142](0142-教材分段解析与成功页结算.md) 的客户端交互、计费与成功页口径。
