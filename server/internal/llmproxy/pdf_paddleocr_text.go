package llmproxy

import (
	"regexp"
	"strings"

	"golang.org/x/net/html"
)

var (
	paddleOCRHTMLWrapper = regexp.MustCompile(`(?i)</?(?:div|html|body|p|span|center)(?:\s[^<>]*)?>`)
	paddleOCRHeading     = regexp.MustCompile(`^ {0,3}#{1,6}\s+(.*?)\s*#*\s*$`)
)

// paddleOCRReadableText 把官方 PaddleOCR-VL-1.8 的 Markdown 结果整理成材料页正文。
// 当前客户端材料页是带查找与引文高亮的纯文本阅读区，不解析 Markdown 或 HTML；
// 上游会把有线表格返回成 <table> HTML，直接显示会露出标签。这里只把表格转成
// 按行排列、单元格以 " | " 分隔的文本，并去掉标题标记和表格外层容器标签，
// 公式 LaTeX 与其余正文保持原样，避免改写识别结果。
func paddleOCRReadableText(text string) string {
	text = strings.ReplaceAll(text, "\r\n", "\n")
	text = strings.ReplaceAll(text, "\r", "\n")
	text = replacePaddleOCRTables(text)
	text = paddleOCRHTMLWrapper.ReplaceAllString(text, "")
	lines := strings.Split(text, "\n")
	for i, line := range lines {
		line = strings.TrimRight(line, " \t")
		if match := paddleOCRHeading.FindStringSubmatch(line); match != nil {
			line = match[1]
		}
		lines[i] = line
	}
	// 上游段落之间常带多行空白；阅读页只需要保留段落之间的一行空白。
	var out []string
	for _, line := range lines {
		if line == "" && len(out) > 0 && out[len(out)-1] == "" {
			continue
		}
		out = append(out, line)
	}
	return strings.TrimSpace(strings.Join(out, "\n"))
}

func replacePaddleOCRTables(text string) string {
	var out strings.Builder
	cursor := 0
	for {
		start := findHTMLTagInsensitive(text, cursor, "<table", true)
		if start < 0 {
			out.WriteString(text[cursor:])
			return out.String()
		}
		end := findMatchingTableEnd(text, start)
		if end < 0 {
			next := start + len("<table")
			if findHTMLTagInsensitive(text, next, "</table>", false) < 0 {
				out.WriteString(text[cursor:])
				return out.String()
			}
			out.WriteString(text[cursor:next])
			cursor = next
			continue
		}
		if rendered, ok := renderPaddleOCRHTMLTable(text[start:end]); ok {
			out.WriteString(text[cursor:start])
			out.WriteByte('\n')
			out.WriteString(rendered)
			out.WriteByte('\n')
		} else {
			out.WriteString(text[cursor:end])
		}
		cursor = end
	}
}

// findHTMLTagInsensitive 按 ASCII 大小写不敏感匹配标签前缀，直接返回原串的字节偏移，
// 避免经 strings.ToLower 后因 Unicode 字符长度变化导致切片错位或越界。
func findHTMLTagInsensitive(text string, from int, tag string, needBoundary bool) int {
	for i := from; i+len(tag) <= len(text); i++ {
		if text[i] != '<' {
			continue
		}
		if !asciiEqualFold(text[i:i+len(tag)], tag) {
			continue
		}
		if needBoundary && i+len(tag) < len(text) {
			next := text[i+len(tag)]
			if (next >= 'a' && next <= 'z') || (next >= 'A' && next <= 'Z') || (next >= '0' && next <= '9') {
				continue
			}
		}
		return i
	}
	return -1
}

func findMatchingTableEnd(text string, start int) int {
	depth := 1
	pos := start + len("<table")
	for pos < len(text) {
		nextOpen := findHTMLTagInsensitive(text, pos, "<table", true)
		nextClose := findHTMLTagInsensitive(text, pos, "</table>", false)
		if nextClose < 0 {
			return -1
		}
		if nextOpen >= 0 && nextOpen < nextClose {
			depth++
			pos = nextOpen + len("<table")
			continue
		}
		depth--
		pos = nextClose + len("</table>")
		if depth == 0 {
			return pos
		}
	}
	return -1
}

func asciiEqualFold(a, b string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := 0; i < len(a); i++ {
		ca, cb := a[i], b[i]
		if ca >= 'A' && ca <= 'Z' {
			ca += 'a' - 'A'
		}
		if cb >= 'A' && cb <= 'Z' {
			cb += 'a' - 'A'
		}
		if ca != cb {
			return false
		}
	}
	return true
}

func renderPaddleOCRHTMLTable(fragment string) (string, bool) {
	roots, err := html.ParseFragment(strings.NewReader(fragment), nil)
	if err != nil {
		return "", false
	}
	var rows [][]string
	var findTable func(*html.Node)
	findTable = func(node *html.Node) {
		if node.Type == html.ElementNode && node.Data == "table" {
			collectPaddleOCRRows(node, &rows)
			return
		}
		for child := node.FirstChild; child != nil; child = child.NextSibling {
			findTable(child)
		}
	}
	for _, root := range roots {
		findTable(root)
	}
	var lines []string
	for _, row := range rows {
		if len(row) == 0 {
			continue
		}
		allEmpty := true
		for _, cell := range row {
			if cell != "" {
				allEmpty = false
				break
			}
		}
		if allEmpty {
			continue
		}
		lines = append(lines, strings.Join(row, " | "))
	}
	if len(lines) == 0 {
		return "", false
	}
	return strings.Join(lines, "\n"), true
}

func collectPaddleOCRRows(node *html.Node, rows *[][]string) {
	for child := node.FirstChild; child != nil; child = child.NextSibling {
		if child.Type != html.ElementNode {
			continue
		}
		switch child.Data {
		case "tr":
			var row []string
			for cell := child.FirstChild; cell != nil; cell = cell.NextSibling {
				if cell.Type != html.ElementNode || (cell.Data != "td" && cell.Data != "th") {
					continue
				}
				row = append(row, paddleOCRNodeText(cell))
			}
			if len(row) > 0 {
				*rows = append(*rows, row)
			}
		case "thead", "tbody", "tfoot":
			collectPaddleOCRRows(child, rows)
		default:
			// 部分结果把行包在无关容器里，继续向下找到真正的 tr。
			collectPaddleOCRRows(child, rows)
		}
	}
}

func paddleOCRNodeText(node *html.Node) string {
	var out strings.Builder
	var walk func(*html.Node)
	walk = func(n *html.Node) {
		switch n.Type {
		case html.TextNode:
			out.WriteString(n.Data)
		case html.ElementNode:
			if n.Data == "script" || n.Data == "style" {
				return
			}
			if n.Data == "br" {
				out.WriteByte(' ')
				return
			}
		}
		for child := n.FirstChild; child != nil; child = child.NextSibling {
			walk(child)
		}
		if n.Type == html.ElementNode && (n.Data == "p" || n.Data == "div" || n.Data == "li") {
			out.WriteByte(' ')
		}
	}
	walk(node)
	return strings.Join(strings.Fields(out.String()), " ")
}
