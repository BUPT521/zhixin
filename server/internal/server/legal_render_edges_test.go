package server

import (
	"strings"
	"testing"
)

// TestMarkdownToHTMLEdges 覆盖转换器在正文里少见但必须稳定处理的写法：不到三个
// 字符的横线、从非 1 开始的有序列表、与前一段之间没有空行的块首、看起来像表格
// 但分隔行不成立的两行，以及写错的链接。每一种都只按段落输出或保留文字，不会
// 丢字，也不会把写错的东西变成标签。
func TestMarkdownToHTMLEdges(t *testing.T) {
	tests := []struct {
		name     string
		markdown string
		wants    []string
		rejects  []string
	}{
		{
			name:     "短横线按段落",
			markdown: "-\n\n*",
			wants:    []string{"<p>-</p>", "<p>*</p>"},
			rejects:  []string{"<hr>"},
		},
		{
			name:     "有序列表从三开始",
			markdown: "3. 第三\n4. 第四",
			wants:    []string{`<ol start="3">`, "<li>第三</li>", "<li>第四</li>"},
			rejects:  []string{"<ol>"},
		},
		{
			name:     "段落紧跟标题",
			markdown: "一段话\n# 标题",
			wants:    []string{"<p>一段话</p>", "<h1>标题</h1>"},
		},
		{
			name:     "段落紧跟无序列表",
			markdown: "一段话\n- 项目",
			wants:    []string{"<p>一段话</p>", "<ul>", "<li>项目</li>"},
		},
		{
			name:     "段落紧跟有序列表",
			markdown: "一段话\n3. 第三",
			wants:    []string{"<p>一段话</p>", `<ol start="3">`},
		},
		{
			name:     "段落紧跟表格",
			markdown: "一段话\n| 列一 | 列二 |\n|---|---|\n| a | b |",
			wants:    []string{"<p>一段话</p>", "<table>", "<th>列一</th>"},
		},
		{
			name:     "段落紧跟横线",
			markdown: "一段话\n---\n后文",
			wants:    []string{"<p>一段话</p>", "<hr>", "<p>后文</p>"},
		},
		{
			name:     "段落紧跟引用",
			markdown: "一段话\n> 引用一段",
			wants:    []string{"<p>一段话</p>", "<blockquote>", "<p>引用一段</p>"},
		},
		{
			name:     "分隔行里有文字不算表格",
			markdown: "| 列一 | 列二 |\n| a | --- |\n| b | c |",
			wants:    []string{"<p>| 列一 | 列二 |"},
			rejects:  []string{"<table>", "<th>"},
		},
		{
			name:     "只有一个冒号的单元格不算分隔",
			markdown: "| 列一 | 列二 |\n| : | --- |\n| a | b |",
			wants:    []string{"<p>| 列一 | 列二 |"},
			rejects:  []string{"<table>"},
		},
		{
			name:     "没有右括号的链接按文字",
			markdown: "[说明](https://example.com",
			wants:    []string{"[说明](https://example.com"},
			rejects:  []string{"<a "},
		},
		{
			name:     "没有方括号结尾的链接按文字",
			markdown: "[说明 与后文",
			wants:    []string{"[说明 与后文"},
			rejects:  []string{"<a "},
		},
		{
			name:     "地址无法解析时只保留文字",
			markdown: "[坏地址](http://%zz)",
			wants:    []string{"坏地址"},
			rejects:  []string{"<a ", "href="},
		},
		{
			name:     "引用里的列表照常渲染",
			markdown: "> 引用\n> - 甲\n> - 乙",
			wants:    []string{"<blockquote>", "<ul>", "<li>甲</li>", "<li>乙</li>"},
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got := MarkdownToHTML(tc.markdown)
			for _, want := range tc.wants {
				if !strings.Contains(got, want) {
					t.Errorf("缺少 %q\n输出：\n%s", want, got)
				}
			}
			for _, reject := range tc.rejects {
				if strings.Contains(got, reject) {
					t.Errorf("不应出现 %q\n输出：\n%s", reject, got)
				}
			}
		})
	}
}

// TestMarkdownToHTMLKeepsUnclosedMarkup 守住转义兜底：没配对的加粗与代码标记
// 原样按文字输出，不吞掉后面的正文。
func TestMarkdownToHTMLKeepsUnclosedMarkup(t *testing.T) {
	got := MarkdownToHTML("开头 **没有收尾 与 `没有反引号")
	if !strings.Contains(got, "**没有收尾") || !strings.Contains(got, "`没有反引号") {
		t.Fatalf("没配对的标记应原样保留：%s", got)
	}
	if strings.Contains(got, "<strong>") || strings.Contains(got, "<code>") {
		t.Fatalf("没配对的标记不应变成标签：%s", got)
	}
}
