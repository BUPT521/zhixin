// Package legal 保存用户须知与隐私政策的正文，并把正文渲染成页面用的 HTML。
//
// 正文随二进制一起发布，运行时不读文件、没有配置项：协议只在发版时变化，编进
// 可执行文件不会出现部署遗漏，也不会出现两份不一致的正文。
package legal

import (
	_ "embed"
	"html"
	"net/url"
	"regexp"
	"strconv"
	"strings"
)

//go:embed terms.md
var termsMarkdown string

//go:embed privacy.md
var privacyMarkdown string

// Document 是一份协议：标题给页面标题与 <title> 用，正文是 Markdown 原文。
type Document struct {
	Title    string
	Markdown string
}

// Terms 返回用户须知。
func Terms() Document {
	return Document{Title: "用户须知", Markdown: termsMarkdown}
}

// Privacy 返回隐私政策。
func Privacy() Document {
	return Document{Title: "隐私政策", Markdown: privacyMarkdown}
}

// HTML 返回正文渲染出的 HTML 片段。页面外壳（doctype、head、样式）由调用方
// 负责；客户端拿 Markdown 原文自己渲染，两边用的是同一份正文。
func (d Document) HTML() string {
	return MarkdownToHTML(d.Markdown)
}

// MarkdownToHTML 把正文转换成 HTML 片段，只覆盖这两份文档实际用到的语法：
// ATX 标题、段落、无序与有序列表、管道表格、引用、水平线，行内的加粗、反引号
// 代码与链接。其余写法按段落转义输出，不认识的标记不会让正文丢字。
//
// 转换器自己写而不引入 Markdown 依赖：正文由项目组维护、语法稳定，需要的子集
// 很小，而通用库会连 HTML 直通规则一起带进来，反而要额外收紧转义。这里的默认
// 行为是全部转义，链接只认 http 与 https。
func MarkdownToHTML(markdown string) string {
	var b strings.Builder
	renderBlocks(&b, splitLines(markdown))
	return b.String()
}

// splitLines 统一换行之后按行切分，渲染时只看行，不保留原始换行风格。
func splitLines(markdown string) []string {
	markdown = strings.ReplaceAll(markdown, "\r\n", "\n")
	markdown = strings.ReplaceAll(markdown, "\r", "\n")
	return strings.Split(markdown, "\n")
}

// renderBlocks 逐行处理块级语法：遇到空行跳过，遇到块首标记换行处理，剩下的
// 连续行合起来当一个段落。
func renderBlocks(b *strings.Builder, lines []string) {
	for i := 0; i < len(lines); {
		trimmed := strings.TrimSpace(lines[i])
		switch {
		case trimmed == "":
			i++
		case headingLevel(trimmed) > 0:
			i = renderHeading(b, lines, i)
		case isHorizontalRule(trimmed):
			b.WriteString("<hr>\n")
			i++
		case i+1 < len(lines) && isTableRow(lines[i]) && isTableSeparator(lines[i+1]):
			i = renderTable(b, lines, i)
		case isQuote(lines[i]):
			i = renderQuote(b, lines, i)
		case isUnorderedItem(lines[i]):
			i = renderList(b, lines, i, false)
		case isOrderedItem(lines[i]):
			i = renderList(b, lines, i, true)
		default:
			i = renderParagraph(b, lines, i)
		}
	}
}

// headingLevel 返回 ATX 标题的级别，不是标题时返回 0。与 Markdown 一样要求
// 井号后面是空格，因此“#标签”这类文字仍按段落处理。
func headingLevel(line string) int {
	level := 0
	for level < len(line) && line[level] == '#' {
		level++
	}
	if level == 0 || level > 6 || level == len(line) || line[level] != ' ' {
		return 0
	}
	return level
}

func renderHeading(b *strings.Builder, lines []string, start int) int {
	trimmed := strings.TrimSpace(lines[start])
	level := headingLevel(trimmed)
	open := "<h" + strconv.Itoa(level) + ">"
	closeTag := "</h" + strconv.Itoa(level) + ">"
	b.WriteString(open)
	writeInline(b, strings.TrimSpace(trimmed[level:]))
	b.WriteString(closeTag)
	b.WriteString("\n")
	return start + 1
}

// isHorizontalRule 认 ---、***、___ 以及中间夹空格的写法。表格分隔行以 | 开头，
// 不会走到这里。
func isHorizontalRule(line string) bool {
	compact := strings.Map(func(r rune) rune {
		if r == ' ' || r == '\t' {
			return -1
		}
		return r
	}, line)
	if len(compact) < 3 {
		return false
	}
	first := compact[0]
	if first != '-' && first != '*' && first != '_' {
		return false
	}
	return strings.Trim(compact, string(first)) == ""
}

// isTableRow 判断这一行像表格行：含竖线，去掉首尾竖线之后能切出单元格。
func isTableRow(line string) bool {
	return strings.Contains(line, "|")
}

// splitTableRow 把一行切成单元格：去掉首尾竖线，逐格去掉两端空白。
func splitTableRow(line string) []string {
	line = strings.TrimSpace(line)
	line = strings.TrimPrefix(line, "|")
	line = strings.TrimSuffix(line, "|")
	cells := strings.Split(line, "|")
	for i := range cells {
		cells[i] = strings.TrimSpace(cells[i])
	}
	return cells
}

// isTableSeparator 判断这一行是不是表格头与表体之间的分隔行，形如 |---|---|。
func isTableSeparator(line string) bool {
	if !isTableRow(line) {
		return false
	}
	cells := splitTableRow(line)
	for _, cell := range cells {
		if !isSeparatorCell(cell) {
			return false
		}
	}
	return true
}

func isSeparatorCell(cell string) bool {
	cell = strings.TrimPrefix(cell, ":")
	cell = strings.TrimSuffix(cell, ":")
	if cell == "" {
		return false
	}
	return strings.Trim(cell, "-") == ""
}

// renderTable 输出表头与表体。表体一直取到不再是表格行为止，空行与后续段落
// 原样留给外层循环。
func renderTable(b *strings.Builder, lines []string, start int) int {
	head := splitTableRow(lines[start])
	i := start + 2
	var rows [][]string
	for i < len(lines) && strings.TrimSpace(lines[i]) != "" && isTableRow(lines[i]) {
		rows = append(rows, splitTableRow(lines[i]))
		i++
	}
	b.WriteString("<table>\n<thead>\n<tr>")
	for _, cell := range head {
		b.WriteString("<th>")
		writeInline(b, cell)
		b.WriteString("</th>")
	}
	b.WriteString("</tr>\n</thead>\n")
	if len(rows) > 0 {
		b.WriteString("<tbody>\n")
		for _, row := range rows {
			b.WriteString("<tr>")
			for _, cell := range row {
				b.WriteString("<td>")
				writeInline(b, cell)
				b.WriteString("</td>")
			}
			b.WriteString("</tr>\n")
		}
		b.WriteString("</tbody>\n")
	}
	b.WriteString("</table>\n")
	return i
}

func isQuote(line string) bool {
	return strings.HasPrefix(strings.TrimSpace(line), ">")
}

// renderQuote 去掉每行开头的 > 之后按普通块递归渲染，引用里写段落或列表都按
// 同样的规则输出。
func renderQuote(b *strings.Builder, lines []string, start int) int {
	var inner []string
	i := start
	for i < len(lines) {
		trimmed := strings.TrimSpace(lines[i])
		if !strings.HasPrefix(trimmed, ">") {
			break
		}
		trimmed = strings.TrimPrefix(trimmed, ">")
		trimmed = strings.TrimPrefix(trimmed, " ")
		inner = append(inner, trimmed)
		i++
	}
	b.WriteString("<blockquote>\n")
	renderBlocks(b, inner)
	b.WriteString("</blockquote>\n")
	return i
}

func isUnorderedItem(line string) bool {
	trimmed := strings.TrimSpace(line)
	return strings.HasPrefix(trimmed, "- ") || strings.HasPrefix(trimmed, "* ") ||
		strings.HasPrefix(trimmed, "+ ")
}

// orderedItemPattern 只认“数字 + 点或右括号 + 空白”，所以“1.0.0 之前”这种
// 以数字开头的段落不会被当成有序列表。
var orderedItemPattern = regexp.MustCompile(`^(\d{1,9})[.)]\s+(.*)$`)

func orderedItem(line string) (number int, text string, ok bool) {
	match := orderedItemPattern.FindStringSubmatch(strings.TrimSpace(line))
	if match == nil {
		return 0, "", false
	}
	number, err := strconv.Atoi(match[1])
	if err != nil {
		return 0, "", false
	}
	return number, match[2], true
}

func isOrderedItem(line string) bool {
	_, _, ok := orderedItem(line)
	return ok
}

// renderList 输出一个连续的无序或有序列表。有序列表的第一项不是 1 时用 start
// 标出起点，编号不做重排，正文写几就是几。
func renderList(b *strings.Builder, lines []string, start int, ordered bool) int {
	var items []string
	firstNumber := 0
	i := start
	for i < len(lines) {
		if ordered {
			number, text, ok := orderedItem(lines[i])
			if !ok {
				break
			}
			if len(items) == 0 {
				firstNumber = number
			}
			items = append(items, text)
		} else {
			if !isUnorderedItem(lines[i]) {
				break
			}
			items = append(items, strings.TrimSpace(lines[i])[2:])
		}
		i++
	}
	tag := "ul"
	if ordered {
		tag = "ol"
	}
	b.WriteString("<" + tag)
	if ordered && firstNumber != 1 {
		b.WriteString(` start="` + strconv.Itoa(firstNumber) + `"`)
	}
	b.WriteString(">\n")
	for _, item := range items {
		b.WriteString("<li>")
		writeInline(b, strings.TrimSpace(item))
		b.WriteString("</li>\n")
	}
	b.WriteString("</" + tag + ">\n")
	return i
}

// renderParagraph 把连续的非块首行合成一个段落。段内换行在 HTML 里等同于
// 空白，按原样拼进去即可。
func renderParagraph(b *strings.Builder, lines []string, start int) int {
	var parts []string
	i := start
	for i < len(lines) {
		if strings.TrimSpace(lines[i]) == "" {
			break
		}
		if i > start && startsBlock(lines, i) {
			break
		}
		parts = append(parts, strings.TrimSpace(lines[i]))
		i++
	}
	b.WriteString("<p>")
	writeInline(b, strings.Join(parts, "\n"))
	b.WriteString("</p>\n")
	return i
}

// startsBlock 判断这一行是否开始一个新的块，用于决定段落在哪里断开。表格要看
// 下一行是不是分隔行，单独占一行判断不了。
func startsBlock(lines []string, i int) bool {
	trimmed := strings.TrimSpace(lines[i])
	if headingLevel(trimmed) > 0 || isHorizontalRule(trimmed) || isQuote(lines[i]) {
		return true
	}
	if isUnorderedItem(lines[i]) || isOrderedItem(lines[i]) {
		return true
	}
	return i+1 < len(lines) && isTableRow(lines[i]) && isTableSeparator(lines[i+1])
}

// writeInline 渲染行内语法。默认全部转义，只有认出反引号代码、**加粗** 与
// [文字](链接) 时才换成标签，正文里的尖括号、引号与 & 因此不会变成 HTML。
func writeInline(b *strings.Builder, s string) {
	for i := 0; i < len(s); {
		switch s[i] {
		case '`':
			if end := strings.IndexByte(s[i+1:], '`'); end >= 0 {
				b.WriteString("<code>")
				b.WriteString(html.EscapeString(s[i+1 : i+1+end]))
				b.WriteString("</code>")
				i += end + 2
				continue
			}
		case '*':
			if strings.HasPrefix(s[i:], "**") {
				if end := strings.Index(s[i+2:], "**"); end >= 0 {
					b.WriteString("<strong>")
					writeInline(b, s[i+2:i+2+end])
					b.WriteString("</strong>")
					i += end + 4
					continue
				}
			}
		case '[':
			if text, target, size, ok := parseLink(s[i:]); ok {
				writeLink(b, text, target)
				i += size
				continue
			}
		}
		// 没认出来的字符：连同后面到下一个标记之前的一整段普通文字一起转义，
		// 不逐字节输出。
		next := strings.IndexAny(s[i+1:], "`*[")
		if next < 0 {
			b.WriteString(html.EscapeString(s[i:]))
			return
		}
		b.WriteString(html.EscapeString(s[i : i+1+next]))
		i += 1 + next
	}
}

// parseLink 解析以 [ 开头的行内链接，返回显示文字、地址与消耗的字节数。
// 正文里的 [联系邮箱] 这类占位符后面没有圆括号，不算链接，按普通文字输出。
func parseLink(s string) (text, target string, size int, ok bool) {
	closeBracket := strings.IndexByte(s, ']')
	if closeBracket < 0 || closeBracket+1 >= len(s) || s[closeBracket+1] != '(' {
		return "", "", 0, false
	}
	closeParen := strings.IndexByte(s[closeBracket+2:], ')')
	if closeParen < 0 {
		return "", "", 0, false
	}
	text = s[1:closeBracket]
	target = s[closeBracket+2 : closeBracket+2+closeParen]
	size = closeBracket + 2 + closeParen + 1
	return text, target, size, true
}

// writeLink 输出链接。只认 http 与 https，其余协议与相对地址退化成普通文字：
// 正文链接由项目组填写，但把规则放在转换器里，写错协议时只是少一个链接，不会
// 变成 javascript: 之类的可执行地址。href 与显示文字都转义。
func writeLink(b *strings.Builder, text, target string) {
	if !isSafeLink(target) {
		writeInline(b, text)
		return
	}
	b.WriteString(`<a href="`)
	b.WriteString(html.EscapeString(strings.TrimSpace(target)))
	b.WriteString(`" rel="noopener noreferrer">`)
	writeInline(b, text)
	b.WriteString("</a>")
}

func isSafeLink(target string) bool {
	parsed, err := url.Parse(strings.TrimSpace(target))
	if err != nil {
		return false
	}
	scheme := strings.ToLower(parsed.Scheme)
	if scheme != "http" && scheme != "https" {
		return false
	}
	return parsed.Host != ""
}
