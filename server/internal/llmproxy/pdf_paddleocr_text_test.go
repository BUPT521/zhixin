package llmproxy

import (
	"strconv"
	"strings"
	"testing"
)

func TestPaddleOCRReadableTextPreservesHeadingsAndHTMLTable(t *testing.T) {
	raw := "## PaddleOCR精细解析验收\n\n" +
		"函数$f\\left(x\\right)=x^{2}+1$在 x=2 处的导数为 4。\n\n" +
		`<div style="text-align: center;"><html><body><table border="1" onclick="evil()">` +
		"<thead><tr><th>函数</th><th colspan=\"2\" style=\"color:red; text-align: center;\">导数</th></tr></thead>" +
		"<tbody><tr><td rowspan=\"2\">$f\\left(x\\right)=x^{2}+1$</td><td>$f^{\\prime}(x)=2x$</td><td><b>常用</b></td></tr>" +
		"<tr><td>g(x)=sin&nbsp;x</td><td align=\"RIGHT\">cos<br>x</td></tr></tbody>" +
		"</table></body></html></div>\n"
	got := paddleOCRReadableText(raw)
	want := "## PaddleOCR精细解析验收\n\n" +
		"函数$f\\left(x\\right)=x^{2}+1$在 x=2 处的导数为 4。\n\n" +
		"<table><thead><tr><th>函数</th><th colspan=\"2\" style=\"text-align:center\">导数</th></tr></thead>" +
		"<tbody><tr><td rowspan=\"2\">$f\\left(x\\right)=x^{2}+1$</td><td>$f^{\\prime}(x)=2x$</td><td><b>常用</b></td></tr>" +
		"<tr><td>g(x)=sin x</td><td align=\"right\">cos<br>x</td></tr></tbody></table>"
	if got != want {
		t.Fatalf("readable text mismatch:\n got: %q\nwant: %q", got, want)
	}
}

func TestPaddleOCRReadableTextKeepsNonTableMarkdown(t *testing.T) {
	raw := "# 一级标题\r\n\r\n\r\n正文保留 **强调** 与 $\\int_0^1 x^2 dx = 1/3$。  \r\n\r\n| 甲 | 乙 |\r\n|---|---|\r\n| 1 | 2 |\r\n"
	got := paddleOCRReadableText(raw)
	want := "# 一级标题\n\n正文保留 **强调** 与 $\\int_0^1 x^2 dx = 1/3$。\n\n| 甲 | 乙 |\n|---|---|\n| 1 | 2 |"
	if got != want {
		t.Fatalf("readable text mismatch:\n got: %q\nwant: %q", got, want)
	}
}

func TestPaddleOCRReadableTextFallsBackOnMalformedTable(t *testing.T) {
	raw := "前文\n<table border=1><tr><td>未闭合"
	got := paddleOCRReadableText(raw)
	if got != raw {
		t.Fatalf("malformed table should stay unchanged, got %q", got)
	}
}

func TestPaddleOCRReadableTextHandlesMultipleTables(t *testing.T) {
	raw := strings.Join([]string{
		"<table><tr><td>甲</td><td>乙</td></tr></table>",
		"两个表之间的正文",
		"<table><tbody><tr><td>1</td><td>2</td></tr></tbody></table>",
	}, "\n")
	got := paddleOCRReadableText(raw)
	want := "<table><tbody><tr><td>甲</td><td>乙</td></tr></tbody></table>\n\n" +
		"两个表之间的正文\n\n" +
		"<table><tbody><tr><td>1</td><td>2</td></tr></tbody></table>"
	if got != want {
		t.Fatalf("multiple tables mismatch:\n got: %q\nwant: %q", got, want)
	}
}

func TestPaddleOCRReadableTextHandlesUnicodeAndNestedTables(t *testing.T) {
	raw := "İİİ <table><tr><td>外</td><td><table><tr><td>内</td></tr></table></td></tr></table>"
	got := paddleOCRReadableText(raw)
	want := "İİİ\n\n<table><tbody><tr><td>外</td><td>内</td></tr></tbody></table>"
	if got != want {
		t.Fatalf("unexpected output:\n got: %q\nwant: %q", got, want)
	}
}

func TestPaddleOCRReadableTextEscapesAnglesWithoutCorruptingQuotes(t *testing.T) {
	raw := "<table><tr><td>$a < b$ 且 $f'(x) = 2x$</td><td>x &amp; y</td></tr></table>"
	got := paddleOCRReadableText(raw)
	want := "<table><tbody><tr><td>$a &lt; b$ 且 $f'(x) = 2x$</td><td>x &amp; y</td></tr></tbody></table>"
	if got != want {
		t.Fatalf("unexpected escaping:\n got: %q\nwant: %q", got, want)
	}
}

func TestPaddleOCRReadableTextContinuesAfterUnclosedTable(t *testing.T) {
	raw := "前文\n<table border=1><tr><td>未闭合\n<table><tr><td>甲</td><td>乙</td></tr></table>"
	got := paddleOCRReadableText(raw)
	want := "前文\n<table border=1><tr><td>未闭合\n\n<table><tbody><tr><td>甲</td><td>乙</td></tr></tbody></table>"
	if got != want {
		t.Fatalf("unclosed table broke later table:\n got: %q\nwant: %q", got, want)
	}
}

func TestPaddleOCRManyUnclosedTablesKeepLaterSiblings(t *testing.T) {
	prefix := "İ</table>" + strings.Repeat("<TABLE class=x>正文", 256)
	raw := prefix + "<table><tr><td>甲</td></tr></TABLE>中间<table><tr><td>乙</td></tr></table><table>尾"
	want := prefix + "\n\n<table><tbody><tr><td>甲</td></tr></tbody></table>\n\n中间\n\n<table><tbody><tr><td>乙</td></tr></tbody></table>\n\n<table>尾"
	if got := replacePaddleOCRTables(raw); got != want {
		t.Fatalf("未闭合标签后的表格或正文丢失：%q", got)
	}
}

func BenchmarkPaddleOCRUnclosedTables(b *testing.B) {
	for _, n := range []int{64, 128, 256, 512} {
		b.Run(strconv.Itoa(n), func(b *testing.B) {
			raw := strings.Repeat("<table>", n) + "<table><tr><td>甲</td></tr></table>"
			b.SetBytes(int64(len(raw)))
			for b.Loop() {
				replacePaddleOCRTables(raw)
			}
		})
	}
}
