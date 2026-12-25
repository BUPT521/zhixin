package llmproxy

import (
	"regexp"
	"strconv"
	"strings"

	"golang.org/x/net/html"
)

var (
	paddleOCRHTMLWrapper = regexp.MustCompile(`(?i)</?(?:div|html|body|p|span|center)(?:\s[^<>]*)?>`)
	paddleOCRTextAlign   = regexp.MustCompile(`(?i)(?:^|;)\s*text-align\s*:\s*(left|center|right)\s*(?:;|$)`)
	paddleOCREscaper     = strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;")
)

const paddleOCRMaxTableSpan = 100

var paddleOCRDroppedElements = map[string]bool{
	"script":   true,
	"style":    true,
	"iframe":   true,
	"object":   true,
	"embed":    true,
	"noscript": true,
	"template": true,
}

var paddleOCRSafeInlineElements = map[string]bool{
	"b":      true,
	"strong": true,
	"i":      true,
	"em":     true,
	"u":      true,
	"s":      true,
	"del":    true,
	"code":   true,
	"sup":    true,
	"sub":    true,
	"mark":   true,
}

// paddleOCRReadableText 把官方 PaddleOCR-VL-1.8 的 Markdown 结果整理成材料页正文。
// 客户端材料页已复用 Markdown 渲染器并支持标题、公式与 HTML <table>（含合并单元格），
// 因此这里保留 Markdown 标题标记、公式 LaTeX 与清洗后的 HTML <table> 结构，只剥离
// 表格外的排版容器标签并规范化空行；残缺或空表格保持原文，避免丢内容（ADR-0180）。
func paddleOCRReadableText(text string) string {
	text = strings.ReplaceAll(text, "\r\n", "\n")
	text = strings.ReplaceAll(text, "\r", "\n")
	text = processPaddleOCRTables(text, true)
	lines := strings.Split(text, "\n")
	var out []string
	for _, line := range lines {
		line = strings.TrimRight(line, " \t")
		if line == "" && len(out) > 0 && out[len(out)-1] == "" {
			continue
		}
		out = append(out, line)
	}
	return strings.TrimSpace(strings.Join(out, "\n"))
}

func replacePaddleOCRTables(text string) string {
	return processPaddleOCRTables(text, false)
}

func processPaddleOCRTables(text string, stripOutsideWrappers bool) string {
	ends := paddleOCRTableEnds(text)
	if len(ends) == 0 {
		if stripOutsideWrappers {
			return paddleOCRHTMLWrapper.ReplaceAllString(text, "")
		}
		return text
	}
	cleanOutside := func(slice string) string {
		if stripOutsideWrappers {
			return paddleOCRHTMLWrapper.ReplaceAllString(slice, "")
		}
		return slice
	}
	var out strings.Builder
	cursor := 0
	for {
		start := findHTMLTagInsensitive(text, cursor, "<table", true)
		if start < 0 {
			out.WriteString(cleanOutside(text[cursor:]))
			return out.String()
		}
		end, closed := ends[start]
		if !closed {
			next := start + len("<table")
			out.WriteString(cleanOutside(text[cursor:next]))
			cursor = next
			continue
		}
		if sanitized, ok := sanitizePaddleOCRHTMLTable(text[start:end]); ok {
			out.WriteString(cleanOutside(text[cursor:start]))
			out.WriteString("\n\n")
			out.WriteString(sanitized)
			out.WriteString("\n\n")
		} else {
			out.WriteString(cleanOutside(text[cursor:start]))
			out.WriteString(text[start:end])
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

// 起止标签的搜索位置各自只向前移动。每个闭标签匹配最近的未闭合起始标签，
// 即使外层表格残缺，也能保留内层完整表格的范围，无需从每个起点重扫余文。
func paddleOCRTableEnds(text string) map[int]int {
	next := findHTMLTagInsensitive(text, 0, "<table", true)
	if next < 0 {
		return nil
	}
	ends := make(map[int]int)
	var starts []int
	for pos := next + len("<table"); ; {
		closeAt := findHTMLTagInsensitive(text, pos, "</table>", false)
		if closeAt < 0 {
			return ends
		}
		for next >= 0 && next < closeAt {
			starts = append(starts, next)
			next = findHTMLTagInsensitive(text, next+len("<table"), "<table", true)
		}
		pos = closeAt + len("</table>")
		if n := len(starts); n > 0 {
			ends[starts[n-1]] = pos
			starts = starts[:n-1]
		}
	}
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

// sanitizePaddleOCRHTMLTable 只保留客户端 HTML 表格渲染器支持的标签与安全属性，
// 解包包裹 tr 的无关容器（如 div）并丢弃 script/style 等危险节点；空表返回 false。
func sanitizePaddleOCRHTMLTable(fragment string) (string, bool) {
	roots, err := html.ParseFragment(strings.NewReader(fragment), nil)
	if err != nil {
		return "", false
	}
	var table *html.Node
	var findTable func(*html.Node)
	findTable = func(node *html.Node) {
		if table != nil {
			return
		}
		if node.Type == html.ElementNode && node.Data == "table" {
			table = node
			return
		}
		for child := node.FirstChild; child != nil; child = child.NextSibling {
			findTable(child)
		}
	}
	for _, root := range roots {
		findTable(root)
	}
	if table == nil {
		return "", false
	}
	var out strings.Builder
	var caption string
	var headRows, bodyRows, footRows []string
	var looseRows []string
	hasContent := false

	flushLoose := func() {
		if len(looseRows) == 0 {
			return
		}
		bodyRows = append(bodyRows, looseRows...)
		looseRows = nil
	}

	collectRows := func(parent *html.Node, dst *[]string) {
		var walk func(*html.Node)
		walk = func(n *html.Node) {
			for child := n.FirstChild; child != nil; child = child.NextSibling {
				if child.Type != html.ElementNode {
					continue
				}
				if paddleOCRDroppedElements[child.Data] {
					continue
				}
				if child.Data == "tr" {
					if rendered, nonEmpty := renderSanitizedRow(child); rendered != "" {
						*dst = append(*dst, rendered)
						if nonEmpty {
							hasContent = true
						}
					}
					continue
				}
				// 部分输出会把 tr 包在无关容器里，继续向下解包以免客户端丢行。
				walk(child)
			}
		}
		walk(parent)
	}

	var collectTableChildren func(*html.Node)
	collectTableChildren = func(parent *html.Node) {
		for child := parent.FirstChild; child != nil; child = child.NextSibling {
			if child.Type != html.ElementNode || paddleOCRDroppedElements[child.Data] {
				continue
			}
			switch child.Data {
			case "caption":
				if caption == "" {
					if text := renderSanitizedCellContent(child); text != "" {
						caption = text
						hasContent = true
					}
				}
			case "thead":
				flushLoose()
				collectRows(child, &headRows)
			case "tbody":
				flushLoose()
				collectRows(child, &bodyRows)
			case "tfoot":
				flushLoose()
				collectRows(child, &footRows)
			case "tr":
				if rendered, nonEmpty := renderSanitizedRow(child); rendered != "" {
					looseRows = append(looseRows, rendered)
					if nonEmpty {
						hasContent = true
					}
				}
			default:
				collectTableChildren(child)
			}
		}
	}
	collectTableChildren(table)
	flushLoose()

	if !hasContent {
		return "", false
	}
	out.WriteString("<table>")
	if caption != "" {
		out.WriteString("<caption>")
		out.WriteString(caption)
		out.WriteString("</caption>")
	}
	if len(headRows) > 0 {
		out.WriteString("<thead>")
		for _, row := range headRows {
			out.WriteString(row)
		}
		out.WriteString("</thead>")
	}
	if len(bodyRows) > 0 {
		out.WriteString("<tbody>")
		for _, row := range bodyRows {
			out.WriteString(row)
		}
		out.WriteString("</tbody>")
	}
	if len(footRows) > 0 {
		out.WriteString("<tfoot>")
		for _, row := range footRows {
			out.WriteString(row)
		}
		out.WriteString("</tfoot>")
	}
	out.WriteString("</table>")
	return out.String(), true
}

func renderSanitizedRow(tr *html.Node) (string, bool) {
	var cells strings.Builder
	count := 0
	nonEmpty := false
	for child := tr.FirstChild; child != nil; child = child.NextSibling {
		if child.Type != html.ElementNode || (child.Data != "td" && child.Data != "th") {
			continue
		}
		count++
		content := renderSanitizedCellContent(child)
		if strings.TrimSpace(stripTagsForEmptiness(content)) != "" {
			nonEmpty = true
		}
		cells.WriteByte('<')
		cells.WriteString(child.Data)
		writeSanitizedCellAttrs(&cells, child.Attr, true)
		cells.WriteByte('>')
		cells.WriteString(content)
		cells.WriteString("</")
		cells.WriteString(child.Data)
		cells.WriteByte('>')
	}
	if count == 0 {
		return "", false
	}
	var row strings.Builder
	row.WriteString("<tr")
	writeSanitizedCellAttrs(&row, tr.Attr, false)
	row.WriteByte('>')
	row.WriteString(cells.String())
	row.WriteString("</tr>")
	return row.String(), nonEmpty
}

func renderSanitizedCellContent(node *html.Node) string {
	var out strings.Builder
	var walk func(*html.Node)
	walk = func(n *html.Node) {
		switch n.Type {
		case html.TextNode:
			text := strings.ReplaceAll(n.Data, "\u00a0", " ")
			out.WriteString(paddleOCREscaper.Replace(text))
		case html.ElementNode:
			if paddleOCRDroppedElements[n.Data] {
				return
			}
			if n.Data == "br" {
				out.WriteString("<br>")
				return
			}
			if n.Data == "table" {
				// 客户端表格网格不支持嵌套 table，展开成空格分隔文字以保留内容。
				if nested := paddleOCRNodeText(n); nested != "" {
					out.WriteString(paddleOCREscaper.Replace(nested))
				}
				return
			}
			if paddleOCRSafeInlineElements[n.Data] {
				out.WriteByte('<')
				out.WriteString(n.Data)
				out.WriteByte('>')
				for child := n.FirstChild; child != nil; child = child.NextSibling {
					walk(child)
				}
				out.WriteString("</")
				out.WriteString(n.Data)
				out.WriteByte('>')
				return
			}
			for child := n.FirstChild; child != nil; child = child.NextSibling {
				walk(child)
			}
			if (n.Data == "p" || n.Data == "div" || n.Data == "li") && n.NextSibling != nil {
				out.WriteByte(' ')
			}
		}
	}
	for child := node.FirstChild; child != nil; child = child.NextSibling {
		walk(child)
	}
	return strings.TrimSpace(out.String())
}

func writeSanitizedCellAttrs(out *strings.Builder, attrs []html.Attribute, allowSpan bool) {
	var align, textAlign string
	var colspan, rowspan string
	for _, attr := range attrs {
		if attr.Namespace != "" {
			continue
		}
		key := strings.ToLower(attr.Key)
		val := strings.TrimSpace(attr.Val)
		switch key {
		case "colspan":
			if allowSpan {
				if n, err := strconv.Atoi(val); err == nil && n > 1 && n <= paddleOCRMaxTableSpan {
					colspan = strconv.Itoa(n)
				}
			}
		case "rowspan":
			if allowSpan {
				if n, err := strconv.Atoi(val); err == nil && n > 1 && n <= paddleOCRMaxTableSpan {
					rowspan = strconv.Itoa(n)
				}
			}
		case "align":
			lower := strings.ToLower(val)
			if lower == "left" || lower == "center" || lower == "right" {
				align = lower
			}
		case "style":
			if match := paddleOCRTextAlign.FindStringSubmatch(val); match != nil {
				textAlign = strings.ToLower(match[1])
			}
		}
	}
	if colspan != "" {
		out.WriteString(` colspan="`)
		out.WriteString(colspan)
		out.WriteByte('"')
	}
	if rowspan != "" {
		out.WriteString(` rowspan="`)
		out.WriteString(rowspan)
		out.WriteByte('"')
	}
	if align != "" {
		out.WriteString(` align="`)
		out.WriteString(align)
		out.WriteByte('"')
	} else if textAlign != "" {
		out.WriteString(` style="text-align:`)
		out.WriteString(textAlign)
		out.WriteByte('"')
	}
}

func stripTagsForEmptiness(s string) string {
	var out strings.Builder
	inTag := false
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '<':
			inTag = true
		case '>':
			inTag = false
		default:
			if !inTag {
				out.WriteByte(s[i])
			}
		}
	}
	return out.String()
}

func paddleOCRNodeText(node *html.Node) string {
	var out strings.Builder
	var walk func(*html.Node)
	walk = func(n *html.Node) {
		switch n.Type {
		case html.TextNode:
			out.WriteString(n.Data)
		case html.ElementNode:
			if paddleOCRDroppedElements[n.Data] {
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
		if n.Type == html.ElementNode && (n.Data == "p" || n.Data == "div" || n.Data == "li" || n.Data == "td" || n.Data == "th" || n.Data == "tr") {
			out.WriteByte(' ')
		}
	}
	walk(node)
	return strings.Join(strings.Fields(out.String()), " ")
}
