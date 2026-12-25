# ADR-0172 云端 PDF 精细解析模型切换为 PaddleOCR-VL-1.8

## 状态

已采纳（2026-12-24；取代 [ADR-0151](0151-云端PDF精细解析改由PaddleOCR官方托管API承接.md) 决定第 2 条中的模型与识别参数选择；正文整理保留 Markdown 标题与 HTML 表格及格式哈希变更见 [ADR-0181](0181-PaddleOCR解析结果保留Markdown标题与HTML表格.md)）

## 日期

2026-12-24

## 背景

2026-12-24 上线排查中，一次单页（第 126 页，原件 79.60 MiB）精细解析请求先在 `120.1` 秒时被线上 nginx 的旧 `proxy_read_timeout 120s` 截断为 `504`，随后重试虽然返回 `200`，仍耗时 `84.8` 秒。此前 [运维手册](../../server/运维手册.md#45-新增配置部署前核对清单) 在 2026-12-20 接入 `PP-StructureV3` 时也已实测到单页首轮耗时 `83.1` 秒。同时线上服务端在调用托管解析时未记录分阶段耗时，无法从日志区分耗时落在切页、上传、上游排队轮询还是下载阶段。

在 `2026-12-24` 对 PaddleOCR 官方托管 API 的合成样张实测中，`PaddleOCR-VL-1.8` 兼容既有 `POST /api/v2/ocr/jobs`、`pageRanges` 范围提交、`state` 轮询与 `resultUrl.jsonUrl` 逐页 JSONL 返回结构（`result.layoutParsingResults[].markdown.text`）。单页合成 PDF 全链路耗时 `1.40` 秒，两页含公式与有线表格的合成 PDF 返回 `2` 页且表格仍以 HTML `<table>` 返回，可由既有 `paddleOCRReadableText` 转为按行分隔文本。

## 决定

1. 官方托管 API 模型由 `PP-StructureV3` 切换为 `PaddleOCR-VL-1.8`。`optionalPayload` 改为关闭文档方向分类、畸变矫正、图表识别、可视化与 Markdown 图片回传，仅保留 `prettifyMarkdown: true`（`useDocOrientationClassify`、`useDocUnwarping`、`useChartRecognition`、`visualize`、`returnMarkdownImages` 均为 `false`）。
2. `pdfProfileSpec()` 已将 `model` 纳入共享解析配置哈希，因此切换模型后自动生成新的 `profile_hash`（`26910f8c1594e94ec3e6b734dac0efdc6b7730bbb6a7a56f3567e319a8009ca9`，原 `PP-StructureV3` 哈希 `3ba3c5642730e8f29708f543e31583c356ecf0a305e2b358687c62210af7453f` 停用并保留在运维手册台账中），避免不同模型的结果混用。
3. 服务端在 PDF 精细解析路径补齐阶段耗时与失败阶段日志：整体记录 `prepare_ms`、`parse_ms`、`total_ms` 与安全阶段标签 `stage`（`split`、`submit`、`wait`、`fetch`、`result_too_large`、`blob_missing` 或 `upstream`），切页子进程记录 `pdf split completed`/`pdf split failed`（`split_ms`、`subset_bytes`），托管任务记录 `paddleocr job completed`/`paddleocr job failed`（`submit_ms`、`wait_ms`、`fetch_ms`、`polls`、`pdf_bytes`、`result_bytes`）。日志不记录令牌、签名下载地址或文档正文。
4. 线上 nginx `/etc/nginx/sites-available/zhixin-api.conf` 已于 2026-12-24 备份并更新为与运维手册一致的 `client_max_body_size 1024m`、`proxy_read_timeout 780s` 与 `proxy_send_timeout 1800s`，避免上游任务超过 120 秒时被反代提前截断。

## 代价与边界

`PaddleOCR-VL-1.8` 的 `optionalPayload` 与 `PP-StructureV3` 不同，关闭方向分类与畸变矫正适用于常规教材与文档 PDF；如果后续遇到大量倒置或严重畸变的扫描页，需要根据真机效果决定是否重新打开对应开关并同步更换 `ZHIXIN_PDF_PARSER_PROFILE`。

模型切换后旧的 `PP-StructureV3` 共享解析结果不再命中，符合 [ADR-0167](0167-PDF解析结果作为长期共享资源.md) 按配置哈希隔离的规则；线上旧结果需按台账由运维在确认不再需要后清理。同时，第三方提供方仍为百度智能云 PaddleOCR 官方托管 API，双端隐私政策中的模型名称已同步更新为 `PaddleOCR-VL-1.8`；是否因模型版本名称变更而提升法律文本版本号（`legalTextVersion`/`kTermsVersion`）由发版前负责人确认。

官方托管 API 的合成样张耗时不能替代真实扫描教材或高峰期排队的耗时承诺；补齐的分阶段日志用于在后续真实请求中持续核对切页、上传与上游等待占比。

## 替代方案

- **继续保留 `PP-StructureV3` 仅调大 nginx 超时。** 调大超时可以避免 `120s` 处被截断，但无法缩短上游本身约 80 秒以上的处理与排队等待，因此未采用。
- **通过环境变量让模型名任意可变。** 现阶段团队统一使用官方推荐的 `PaddleOCR-VL-1.8`，暂不需要增加配置维度与额外组合校验，因此保持代码内常量并在变更时通过 ADR 与配置台账留痕。

## 影响

- 服务端：`server/internal/llmproxy/pdf_paddleocr.go`、`pdf_paddleocr_text.go`、`pdf_split.go`、`pdf.go`、`proxy.go` 与对应测试；`server/internal/server/privacy.md` 与 `legal_text_test.go`。
- 客户端：`app/assets/legal/privacy.md` 与服务端保持一致；`app/lib/application/account_service.dart`、`material_service.dart`、`sync_service.dart` 同时补齐同账号同哈希附件上传的进程内串行化，避免同步与精细解析并发分片上传碰撞 `409`/`404`。
- 文档与运维：[ADR-0151](0151-云端PDF精细解析改由PaddleOCR官方托管API承接.md)、[ADR 索引](README.md)、[server/README](../../server/README.md) 与[运维手册](../../server/运维手册.md) 同步更新模型名称、配置台账与分阶段日志口径。
