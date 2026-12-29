package server

import (
	"fmt"
	"strings"
	"testing"
)

// legalTextVersion 是两份法律正文的版本号。正文里写死的“第 N 版”由下面的用例核对，
// 客户端 app/lib/platform/onboarding_store.dart 的 kTermsVersion 必须与它同版提升。
const legalTextVersion = 19

// legalUpdatedAt 是两份正文“最后更新”的日期，也是同一次修订里写死的值。
const legalUpdatedAt = "2026-12-29"

// TestEmbeddedDocuments 守住正文本身：两份文档都编进了可执行文件，标题与开头
// 一级标题一致，更新日期与版本号是写死的值而不是 Dart 里的变量。
func TestEmbeddedDocuments(t *testing.T) {
	terms := Terms()
	if terms.Title != "用户须知" {
		t.Fatalf("用户须知的标题 = %q", terms.Title)
	}
	if !strings.HasPrefix(terms.Markdown, "# 用户须知\n") {
		t.Fatalf("用户须知的正文开头不是一级标题：%q", legalFirstLine(terms.Markdown))
	}
	if strings.Contains(terms.Markdown, "'''") || strings.Contains(terms.Markdown, "$legalUpdatedAt") {
		t.Fatal("用户须知里残留 Dart 的字符串包裹或变量")
	}
	if !strings.Contains(terms.Markdown, "最后更新："+legalUpdatedAt) {
		t.Fatal("用户须知里缺少写死的更新日期")
	}
	if !strings.Contains(terms.Markdown, "账号是可选的") {
		t.Fatal("用户须知的正文没有提到账号是可选的")
	}
	if !strings.Contains(terms.Markdown, "百度智能云") || !strings.Contains(terms.Markdown, "PaddleOCR 官方托管 API") {
		t.Fatal("用户须知没有写明 PaddleOCR 托管 API 的第三方处理")
	}
	// 1.0.0 起移除口令加密的备份包，正文必须如实写明单一 .zhixin.zip 不加密。
	if !strings.Contains(terms.Markdown, "单一的 .zhixin.zip 文件，不提供口令加密") {
		t.Fatal("用户须知没有写明 .zhixin.zip 备份包不加密")
	}
	// 两扇门的扣费口径：应用门先免费后购买，开放门只用购买积分。
	if !strings.Contains(terms.Markdown, "同一功能更换服务来源或重试不另加价") ||
		!strings.Contains(terms.Markdown, "应用门的请求先用当天的免费额度") ||
		!strings.Contains(terms.Markdown, "开放门只接受个人 API 密钥，只从你购买的积分中扣减，不占用每日免费额度") {
		t.Fatal("用户须知没有写明应用门与开放门的扣费口径")
	}
	// 批次 5 的拍照作答与转存笔记口径要写进服务说明。
	if !strings.Contains(terms.Markdown, "新建笔记或追加到已有笔记") ||
		!strings.Contains(terms.Markdown, "拍照或选图作答") {
		t.Fatal("用户须知没有写明转存笔记与拍照作答")
	}

	privacy := Privacy()
	for _, doc := range []string{terms.Markdown, privacy.Markdown} {
		if !strings.Contains(doc, "火山引擎") || !strings.Contains(doc, "麦克风") || !strings.Contains(doc, "不保存录音") {
			t.Error("两份正文都应说明语音输入的权限、服务商和存储范围")
		}
	}
	if privacy.Title != "隐私政策" {
		t.Fatalf("隐私政策的标题 = %q", privacy.Title)
	}
	if !strings.HasPrefix(privacy.Markdown, "# 隐私政策\n") {
		t.Fatalf("隐私政策的正文开头不是一级标题：%q", legalFirstLine(privacy.Markdown))
	}
	if strings.Contains(privacy.Markdown, "'''") || strings.Contains(privacy.Markdown, "$legalUpdatedAt") {
		t.Fatal("隐私政策里残留 Dart 的字符串包裹或变量")
	}
	if !strings.Contains(privacy.Markdown, "最后更新："+legalUpdatedAt) {
		t.Fatal("隐私政策里缺少写死的更新日期")
	}
	if !strings.Contains(terms.Markdown, "一张图计一页") || !strings.Contains(privacy.Markdown, "| 图片文字识别 |") {
		t.Fatal("缺少图片自动识别的使用范围或计费说明")
	}
	// 管道表格是两份正文里唯一需要按列解析的结构。
	if !strings.Contains(privacy.Markdown, "| 场景 | 收集的信息 | 用途 | 是否必需 |") {
		t.Fatal("隐私政策里的收集信息表格不见了")
	}
	if !strings.Contains(privacy.Markdown, "| 云端 PDF 精细解析 |") ||
		!strings.Contains(privacy.Markdown, "百度智能云（PaddleOCR 官方托管 API）") ||
		!strings.Contains(privacy.Markdown, "PaddleOCR-VL-1.8") {
		t.Fatal("隐私政策没有写明云端 PDF 精细解析与百度智能云的第三方处理")
	}
	// ADR-0156 决定 1：取消共享嵌入池后，服务端不再保存向量。
	if !strings.Contains(privacy.Markdown, "不保存向量") {
		t.Fatal("隐私政策没有写明服务端不保存向量")
	}
	// ADR-0154 决定 4：统计与崩溃诊断合并为一个默认关闭的开关。
	if !strings.Contains(privacy.Markdown, "统计与崩溃诊断") ||
		!strings.Contains(privacy.Markdown, "默认关闭") {
		t.Fatal("隐私政策没有写明统计与崩溃诊断开关默认关闭")
	}
	// 功能位改名后与 install_feature_active 的枚举一致。
	for _, want := range []string{"library", "todo", "search", "ai_chat", "materials", "memory", "sync_backup", "import_export"} {
		if !strings.Contains(privacy.Markdown, want) {
			t.Errorf("隐私政策的功能名称里缺少 %q", want)
		}
	}
	// 回收站与撤销回执的保留期。
	if !strings.Contains(privacy.Markdown, "回收站保留 14 天") ||
		!strings.Contains(privacy.Markdown, "撤销回执保存 72 小时") {
		t.Fatal("隐私政策没有写明回收站 14 天与撤销回执 72 小时")
	}
	if !strings.Contains(privacy.Markdown, "配置生命周期与存储容量") ||
		!strings.Contains(privacy.Markdown, "不能按账号追溯") {
		t.Fatal("隐私政策没有写明共享解析结果的长期保留依据与不可按账号追溯")
	}
	if !strings.Contains(terms.Markdown, "不会随来源账号删除") {
		t.Fatal("用户须知没有写明共享解析结果不会随来源账号删除")
	}
	// 批次 5 之后作答图片随同步上传，对象关联由 link 表达。
	if !strings.Contains(privacy.Markdown, "作答图片") ||
		!strings.Contains(privacy.Markdown, "对象之间的关联（`link`）") {
		t.Fatal("隐私政策没有写明同步行包含作答图片与 link 关联")
	}
	// 撤销回执按写入前后的快照记录受影响的行与列。
	if !strings.Contains(privacy.Markdown, "回执按写入前后的快照记录受影响的行与列") {
		t.Fatal("隐私政策没有写明撤销回执按写入前后的快照记录受影响的行与列")
	}

	for _, want := range []string{"离站加密副本保留 14 天", "每周数据库备份保留 90 天", "每月数据库备份保留 365 天", "隔离满 7 天", "核对删除记录"} {
		if !strings.Contains(privacy.Markdown, want) {
			t.Errorf("隐私政策缺少 %q", want)
		}
	}
	if !strings.Contains(terms.Markdown, "后台生成检索向量默认只用免费额度") ||
		!strings.Contains(terms.Markdown, "服务中断而未能完成的回答和无有效判定的批改不扣分") ||
		!strings.Contains(privacy.Markdown, "不保存问题、材料或回答的正文") ||
		!strings.Contains(privacy.Markdown, "采购明细会解除账号关联") {
		t.Fatal("缺少消费授权、未完成任务或计量记录的处理说明")
	}
	for _, doc := range []string{terms.Markdown, privacy.Markdown} {
		for _, want := range []string{"同步或云端备份可以上传整份原件", "临时 PDF", "自建解析服务", "普通查找在本机完成", "导出本地备份", "index.html", "作答草稿", "未加密"} {
			if !strings.Contains(doc, want) {
				t.Errorf("缺少数据传输范围说明 %q", want)
			}
		}
		if strings.Contains(doc, "未发起精细解析时，端侧首次导入的 PDF 不会上传") {
			t.Error("混淆原件同步与精细解析")
		}
	}

	if !strings.Contains(privacy.Markdown, "自动下载原件") ||
		!strings.Contains(privacy.Markdown, "网络和流量限制") ||
		!strings.Contains(terms.Markdown, "从当前账号自动补齐") {
		t.Fatal("缺少本地备份自动补齐原件的范围与限制")
	}
	if !strings.Contains(terms.Markdown, "在知新中选择原压缩包") ||
		!strings.Contains(terms.Markdown, "备份格式和数据结构") ||
		strings.Contains(terms.Markdown, "长期向后兼容期") {
		t.Fatal("用户须知须说明原包恢复与版本要求")
	}
	// 两份正文的版本号一致，且与 legalTextVersion 同版。
	wantVersion := fmt.Sprintf("第 %d 版", legalTextVersion)
	if got := strings.Count(terms.Markdown, wantVersion); got < 2 {
		t.Fatalf("用户须知里的“%s”出现 %d 次，协议正文与积分说明各要一次", wantVersion, got)
	}
	if !strings.Contains(privacy.Markdown, wantVersion) {
		t.Fatalf("隐私政策里没有写明“%s”", wantVersion)
	}
}

// TestLegalTextDropsRemovedConcepts 核对已移除概念的旧称与占位符都清干净了：
// 正文里不再有方括号占位符、“提交历史”“安排”等旧概念、“向量缓存”等与现行
// 行为不符的说法，以及内测包里默认开启的旧开关口径。
func TestLegalTextDropsRemovedConcepts(t *testing.T) {
	for _, doc := range []Document{Terms(), Privacy()} {
		for _, banned := range []string{
			"[", "]",
			"提交历史",
			"安排",
			"向量缓存",
			"按账号缓存",
			"缓存在服务端",
			"复习计划",
			"records",
			"内测包默认开启",
			"匿名使用统计",
			"发送崩溃报告",
			"学习时长",
			"专注计时",
			"第 7 版",
			"第 8 版",
			"第 9 版",
			"第 10 版",
			"第 11 版",
			"第 18 版",
			"7 天内",
			"级联删除缓存",
			"PDF 精细解析缓存",
			"DeepSeek 等",
			".zhixin.enc",
		} {
			if strings.Contains(doc.Markdown, banned) {
				t.Errorf("%s 里仍残留旧说法或占位符 %q", doc.Title, banned)
			}
		}
	}
}

// TestRenderedHTMLHasNoMarkdownLeftovers 核对块级语法都换成了标签：HTML 里不再
// 有以 # 开头的标题行，也没有表格行或分隔行。
func TestRenderedHTMLHasNoMarkdownLeftovers(t *testing.T) {
	for _, doc := range []Document{Terms(), Privacy()} {
		got := doc.HTML()
		if strings.TrimSpace(got) == "" {
			t.Fatalf("%s 渲染出空 HTML", doc.Title)
		}
		if !strings.HasPrefix(got, "<h1>"+doc.Title+"</h1>") {
			t.Fatalf("%s 的 HTML 没有以一级标题开头：%q", doc.Title, legalFirstLine(got))
		}
		for number, line := range strings.Split(got, "\n") {
			trimmed := strings.TrimSpace(line)
			if strings.HasPrefix(trimmed, "#") {
				t.Errorf("%s 第 %d 行仍是标题标记：%q", doc.Title, number+1, trimmed)
			}
			if strings.HasPrefix(trimmed, "|") {
				t.Errorf("%s 第 %d 行仍是表格行：%q", doc.Title, number+1, trimmed)
			}
		}
		if strings.Contains(got, "|---") {
			t.Errorf("%s 的 HTML 里残留表格分隔行", doc.Title)
		}
	}
}

// TestRenderedHTMLKeepsContent 核对关键句子与结构都出现在 HTML 里：段落、列表、
// 表格与标题一项不少，正文也没有被当成链接或 HTML。
func TestRenderedHTMLKeepsContent(t *testing.T) {
	termsHTML := Terms().HTML()
	for _, want := range []string{
		"<h2>一、协议双方与适用范围</h2>",
		"<h2>附：积分购买说明</h2>",
		"账号是可选的",
		"开源许可：知新的源代码以 MIT 许可公开",
		"<ul>",
		"<ol>",
		"<li>购买条件：已登录且已确认邮箱的账号，在开通收款的实例上可以购买。</li>",
	} {
		if !strings.Contains(termsHTML, want) {
			t.Errorf("用户须知的 HTML 里缺少 %q", want)
		}
	}
	if strings.Contains(termsHTML, "<a ") {
		t.Error("用户须知里不应有链接")
	}

	privacyHTML := Privacy().HTML()
	for _, want := range []string{
		"<h2>二、我们收集的信息</h2>",
		"知新本地优先",
		"<table>",
		"<th>场景</th>",
		"<td>注册与登录</td>",
		"<td>云端 PDF 精细解析</td>",
		"<li>百度智能云（PaddleOCR 官方托管 API）",
		"<td>更新检查</td>",
		"<li>阿里云：提供服务器与对象存储，并通过百炼平台计算文本向量（模型为 qwen3.7-text-embedding-flash）。</li>",
	} {
		if !strings.Contains(privacyHTML, want) {
			t.Errorf("隐私政策的 HTML 里缺少 %q", want)
		}
	}
	if strings.Contains(privacyHTML, "<a ") {
		t.Error("隐私政策里不应有链接")
	}
}

// TestMarkdownToHTMLSubset 用一种输入覆盖转换器支持的每种子集语法。
func TestMarkdownToHTMLSubset(t *testing.T) {
	markdown := "# 一级标题\n\n" +
		"###### 六级标题\n\n" +
		"段落里有 **加粗**、`代码` 与 [官网](https://example.com/a?x=1&y=2)。\n\n" +
		"- 甲\n- 乙\n\n" +
		"1. 丙\n2. 丁\n\n" +
		"| 列一 | 列二 |\n|---|---|\n| a | b |\n\n" +
		"> 引用一段\n\n" +
		"---\n"
	got := MarkdownToHTML(markdown)
	for _, want := range []string{
		"<h1>一级标题</h1>",
		"<h6>六级标题</h6>",
		`<p>段落里有 <strong>加粗</strong>、<code>代码</code> 与 <a href="https://example.com/a?x=1&amp;y=2" rel="noopener noreferrer">官网</a>。</p>`,
		"<ul>\n<li>甲</li>\n<li>乙</li>\n</ul>",
		"<ol>\n<li>丙</li>\n<li>丁</li>\n</ol>",
		"<table>\n<thead>\n<tr><th>列一</th><th>列二</th></tr>\n</thead>\n<tbody>\n<tr><td>a</td><td>b</td></tr>\n</tbody>\n</table>",
		"<blockquote>\n<p>引用一段</p>\n</blockquote>",
		"<hr>",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("缺少 %q\n完整输出：\n%s", want, got)
		}
	}
}

// TestMarkdownToHTMLEscapes 核对默认转义与链接白名单：尖括号与引号按文字输出，
// 非 http/https 地址只保留显示文字，离 a 与 href 里的引号都转义。
func TestMarkdownToHTMLEscapes(t *testing.T) {
	markdown := "文字 <script>alert(\"x\")</script> & 引号 \"双\"\n\n" +
		"[危险](javascript:alert) [相对](docs/a.md) [协议相对](//example.com/x) " +
		"[带引号](https://example.com/\"x\")"
	got := MarkdownToHTML(markdown)

	if strings.Contains(got, "<script>") {
		t.Fatalf("HTML 标签没有被转义：%s", got)
	}
	for _, want := range []string{
		"&lt;script&gt;",
		"&amp;",
		"&#34;双&#34;",
		"危险",
		"相对",
		"协议相对",
		`<a href="https://example.com/&#34;x&#34;" rel="noopener noreferrer">带引号</a>`,
	} {
		if !strings.Contains(got, want) {
			t.Errorf("缺少 %q\n完整输出：\n%s", want, got)
		}
	}
	if strings.Contains(got, "javascript:") {
		t.Errorf("javascript: 地址不应出现在输出里：%s", got)
	}
	if strings.Contains(got, `href="docs/a.md"`) || strings.Contains(got, `href="//example.com/x"`) {
		t.Errorf("相对地址不应变成链接：%s", got)
	}
}

func legalFirstLine(text string) string {
	if i := strings.IndexByte(text, '\n'); i >= 0 {
		return text[:i]
	}
	return text
}
