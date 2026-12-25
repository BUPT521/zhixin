# ADR-0181 PaddleOCR 解析结果保留 Markdown 标题与 HTML 表格

## 状态

已采纳（2026-12-25；取代 [ADR-0172](0172-云端PDF精细解析模型切换为PaddleOCR-VL-1.8.md) 中沿用旧纯文本压平口径的部分，托管模型、`optionalPayload` 关闭图片回传与计费规则保持不变）

## 日期

2026-12-25

## 背景

此前客户端材料阅读页只能把 `material_page.content` 作为纯文本渲染，不支持 Markdown 与 HTML。为了避免在页面上直接露出标签，`paddleOCRReadableText` 在写回前会去掉 `#` 标题前缀，并把 HTML `<table>` 压平为以 ` | ` 分隔的文本行。

客户端材料阅读页现已复用项目既有的 Markdown 渲染能力（支持各级标题、公式、GFM 表格、`colspan`/`rowspan` HTML 表格与安全图片占位）。继续在服务端压平表格和去掉标题标记，会让新解析的 PDF 丢失标题层级、合并单元格与单元格内排版，两端能力不匹配。同时，`pdf_page_cache` 是长期共享表，如果直接改变输出格式而不隔离配置哈希，旧的压平结果会与新的富文本结果混在同一个 `profile_hash` 下。

## 决定

1. 服务端 `paddleOCRReadableText` 保留 Markdown 标题标记（`#` 至 `######`）、公式 LaTeX、GFM 表格以及其余非表格 Markdown 正文，不再剥离行首 `#` 标记。
2. 完整闭合的 HTML `<table>...</table>` 不再压平为 ` | ` 文本，而是经 `sanitizePaddleOCRHTMLTable` 清洗为规范化 HTML 表格：只保留 `table`、`caption`、`thead`、`tbody`、`tfoot`、`tr`、`th`、`td`、`br` 与安全行内格式标签（`b`、`strong`、`i`、`em`、`u`、`s`、`del`、`code`、`sup`、`sub`、`mark`）；属性仅允许 `colspan`、`rowspan`（限制在 1 至 100）、`align`（`left`/`center`/`right`）和仅含 `text-align` 的 `style`；移除 `script`、`style`、`iframe`、`object`、`embed`、`noscript`、`template` 及其内容；解包包裹 `tr` 的无关容器（如 `div`），防止客户端表格网格丢行；嵌套 `<table>` 展开为单元格内的空格分隔文本；文本节点仅转义 `&`、`<`、`>`，避免把公式里的撇号 `'` 改成数字实体。残缺或空表格保持原文不变，表格外继续剥离 `div`、`html`、`body`、`p`、`span`、`center` 容器标签。
3. 在 `pdfProfileSpec()` 中为 `paddleocr` 模式新增正文格式版本常量 `paddleOCRFormatVersion = "markdown-v2"` 并纳入哈希输入（启动与配置重载日志同步记录 `format` 字段）。即使环境变量 `ZHIXIN_PDF_PARSER_PROFILE` 仍为 `v1`，部署新版服务端后也会自动生成新的配置哈希 `ae344b30ec5073ad3b9e366808cb02cf356ac494ca43e76933209f1c43dafda5`，与旧压平结果哈希 `26910f8c1594e94ec3e6b734dac0efdc6b7730bbb6a7a56f3567e319a8009ca9` 自动隔离。
4. `optionalPayload` 继续保持 `"returnMarkdownImages": false`，不在本条改动中把 Base64 切图写入服务端数据库或对象存储。

## 代价与边界

格式版本变更后，旧配置哈希下的 `pdf_page_cache` 记录不再命中，相同 PDF 的页面会在首次重新解析时再次调用上游并按既有规则计费；旧记录需要运维按台账确认后清理。自托管 `http` 模式的哈希输入未变，不受影响。

正文保留 HTML 表格标签后，跨单元格的纯文本检索或逐字引文核对（例如把相邻两格拼成“甲 乙”）无法直接跳过 `</td><td>` 命中，单单元格内的查找与引用不受影响；语义切片向量化时也会包含少量表格标签字符。客户端已经在阅读字数评估（`assessPdfPageText`）中排除 HTML 标签，避免标签虚增字数。

本条不开启 `returnMarkdownImages`，因此 PaddleOCR 官方托管结果不会返回内联切图字节；若后续确需落盘并展示切图，需要另行评估对象存储拆分、配额、体积上限与配置哈希升级。

## 替代方案

- **只靠运维修改 `ZHIXIN_PDF_PARSER_PROFILE=v2` 隔离缓存，不在代码里记录格式版本。** 如果部署时遗漏修改环境变量或沿用默认值 `v1`，新旧格式结果会直接混入同一个哈希，因此把格式版本写进代码并纳入 `paddleocr` 哈希输入。
- **保留原始上游 HTML 表格不做清洗。** 上游偶尔会在 `<table>` 内包裹无关 `<div>` 或带有多余属性，客户端表格网格会跳过非 `tr` 子节点导致丢行；经过受控白名单清洗后，结构和安全性都更可控。
- **同时把 HTML 表格改为 GFM 管道表。** GFM 管道表无法表达 `colspan`、`rowspan` 和多行表头，因此继续保留受控 HTML `<table>`。

## 影响

- 服务端代码与测试：[pdf_paddleocr_text.go](../../server/internal/llmproxy/pdf_paddleocr_text.go)、[pdf_cache.go](../../server/internal/llmproxy/pdf_cache.go)、[proxy.go](../../server/internal/llmproxy/proxy.go)、[pdf_paddleocr_text_test.go](../../server/internal/llmproxy/pdf_paddleocr_text_test.go)、[pdf_paddleocr_edges_test.go](../../server/internal/llmproxy/pdf_paddleocr_edges_test.go) 与 [pdf_test.go](../../server/internal/llmproxy/pdf_test.go)。
- 文档与运维：[ADR-0172](0172-云端PDF精细解析模型切换为PaddleOCR-VL-1.8.md)、[ADR 索引](README.md)、[server/README](../../server/README.md) 与 [运维手册](../../server/运维手册.md) 同步更新整理口径与配置台账。
