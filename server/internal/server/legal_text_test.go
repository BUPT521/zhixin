package server

import (
	"strings"
	"testing"
)

// TestEmbeddedDocuments 守住正文本身：两份文档都编进了可执行文件，标题与开头
// 一级标题一致，更新日期是写死的日期而不是 Dart 里的变量。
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
	if !strings.Contains(terms.Markdown, "最后更新：2026-12-20") {
		t.Fatal("用户须知里缺少写死的更新日期")
	}
	if !strings.Contains(terms.Markdown, "账号是可选的") {
		t.Fatal("用户须知的正文没有提到账号是可选的")
	}
	if !strings.Contains(terms.Markdown, "百度智能云") || !strings.Contains(terms.Markdown, "PaddleOCR 官方托管 API") {
		t.Fatal("用户须知没有写明 PaddleOCR 托管 API 的第三方处理")
	}

	privacy := Privacy()
	if privacy.Title != "隐私政策" {
		t.Fatalf("隐私政策的标题 = %q", privacy.Title)
	}
	if !strings.HasPrefix(privacy.Markdown, "# 隐私政策\n") {
		t.Fatalf("隐私政策的正文开头不是一级标题：%q", legalFirstLine(privacy.Markdown))
	}
	if strings.Contains(privacy.Markdown, "'''") || strings.Contains(privacy.Markdown, "$legalUpdatedAt") {
		t.Fatal("隐私政策里残留 Dart 的字符串包裹或变量")
	}
	if !strings.Contains(privacy.Markdown, "最后更新：2026-12-20") {
		t.Fatal("隐私政策里缺少写死的更新日期")
	}
	// 管道表格是两份正文里唯一需要按列解析的结构。
	if !strings.Contains(privacy.Markdown, "| 场景 | 收集的信息 | 用途 | 是否必需 |") {
		t.Fatal("隐私政策里的收集信息表格不见了")
	}
	if !strings.Contains(privacy.Markdown, "| 云端 PDF 精细解析 |") ||
		!strings.Contains(privacy.Markdown, "百度智能云（PaddleOCR 官方托管 API）") ||
		!strings.Contains(privacy.Markdown, "PP-StructureV3") {
		t.Fatal("隐私政策没有写明云端 PDF 精细解析与百度智能云的第三方处理")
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
		// [联系邮箱] 是待填占位符，不是链接。
		"[联系邮箱]",
	} {
		if !strings.Contains(termsHTML, want) {
			t.Errorf("用户须知的 HTML 里缺少 %q", want)
		}
	}
	if strings.Contains(termsHTML, "<a ") {
		t.Error("用户须知里不应有链接，方括号占位符不能变成 <a>")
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
		t.Error("隐私政策里不应有链接，方括号占位符不能变成 <a>")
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
