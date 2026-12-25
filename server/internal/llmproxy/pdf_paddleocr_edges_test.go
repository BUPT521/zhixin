package llmproxy

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"testing/iotest"
	"time"
)

func TestPaddleOCRValidationAndErrors(t *testing.T) {
	// nil client 与 0 timeout 使用默认值。
	p := newPaddleOCRHostedParser("  tok  ", nil, 0)
	if p.token != "tok" || p.downloadClient.Timeout != 5*time.Minute {
		t.Fatalf("默认值不符: token=%q timeout=%v", p.token, p.downloadClient.Timeout)
	}

	p.token = ""
	if _, err := p.ParsePDF(t.Context(), "u", "s", bytes.NewReader([]byte("x")), 1, 1, 1); err == nil {
		t.Fatal("空 token 应报错")
	}
	p.token = "tok"
	if _, err := p.ParsePDF(t.Context(), "u", "s", bytes.NewReader([]byte("x")), 1, 0, 1); err == nil {
		t.Fatal("pageFrom<1 应报错")
	}
	if _, err := p.ParsePDF(t.Context(), "u", "s", bytes.NewReader([]byte("x")), 1, 3, 2); err == nil {
		t.Fatal("pageTo<pageFrom 应报错")
	}
	if _, err := p.ParsePDF(t.Context(), "u", "s", bytes.NewReader(nil), paddleOCRMaxPDFBytes+1, 1, 1); err == nil {
		t.Fatal("声明大小超限应报错")
	}
	if _, err := p.ParsePDF(t.Context(), "u", "s", bytes.NewReader(nil), 0, 1, 1); err == nil {
		t.Fatal("空 bytes.Reader 应报错")
	}
	if _, err := p.ParsePDF(t.Context(), "u", "s", strings.NewReader(""), 0, 1, 1); err == nil {
		t.Fatal("空 Reader 应报错")
	}
	if _, err := p.ParsePDF(t.Context(), "u", "s", iotest.ErrReader(errors.New("boom")), 1, 1, 1); err == nil {
		t.Fatal("Reader 读取失败应报错")
	}

	// 占满上传槽位后上下文取消。
	for range paddleOCRUploadSlots {
		p.slots <- struct{}{}
	}
	cctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := p.ParsePDF(cctx, "u", "s", bytes.NewReader([]byte("x")), 1, 1, 1); !errors.Is(err, context.Canceled) {
		t.Fatalf("槽位满且取消应返回 Canceled，得到 %v", err)
	}
	for range paddleOCRUploadSlots {
		<-p.slots
	}
}

func TestPaddleOCRSubmitWaitFetchErrors(t *testing.T) {
	// 取消轮询后，服务端可能仍在写最后一次响应。各端点分别保存状态码和正文。
	type response struct {
		code int
		body string
	}
	var submitResp, statusResp, resultResp response
	var srvURL string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodPost:
			w.WriteHeader(submitResp.code)
			_, _ = w.Write([]byte(submitResp.body))
		case strings.HasPrefix(r.URL.Path, "/jobs/"):
			w.WriteHeader(statusResp.code)
			_, _ = w.Write([]byte(statusResp.body))
		case r.URL.Path == "/result":
			w.WriteHeader(resultResp.code)
			_, _ = w.Write([]byte(resultResp.body))
		}
	}))
	defer srv.Close()
	srvURL = srv.URL

	p := newPaddleOCRHostedParser("tok", srv.Client(), time.Second)
	p.jobsURL = srvURL + "/jobs"
	p.pollEvery = time.Millisecond

	// submit 错误分支。
	for _, tc := range []struct {
		name string
		code int
		body string
		want string
	}{
		{"非JSON", 502, "bad", "invalid response"},
		{"业务错误码", 200, `{"code":7,"msg":"quota bad"}`, "quota bad"},
		{"缺少jobId", 200, `{"code":0,"data":{}}`, "missing jobId"},
	} {
		submitResp.code, submitResp.body = tc.code, tc.body
		if _, err := p.submit(t.Context(), bytes.NewReader([]byte("x")), 1, 1); err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Errorf("submit %s: 期望包含 %q，得到 %v", tc.name, tc.want, err)
		}
	}

	// wait 错误分支。
	for _, tc := range []struct {
		name string
		code int
		body string
		want string
	}{
		{"非JSON", 500, "not-json", "invalid response"},
		{"业务错误码", 200, `{"code":9,"msg":"denied"}`, "denied"},
		{"done缺jsonUrl", 200, `{"code":0,"data":{"state":"done","resultUrl":{}}}`, "missing resultUrl.jsonUrl"},
		{"failed状态", 200, `{"code":0,"data":{"state":"failed","errorMsg":"ocr fail"}}`, "ocr fail"},
		{"未知状态", 200, `{"code":0,"data":{"state":"weird"}}`, "unknown state"},
	} {
		statusResp.code, statusResp.body = tc.code, tc.body
		if _, _, err := p.wait(t.Context(), "j1"); err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Errorf("wait %s: 期望包含 %q，得到 %v", tc.name, tc.want, err)
		}
	}

	// wait 在 pending 期间上下文取消。
	statusResp.code, statusResp.body = 200, `{"code":0,"data":{"state":"pending"}}`
	ctx, cancel := context.WithTimeout(t.Context(), 15*time.Millisecond)
	defer cancel()
	if _, _, err := p.wait(ctx, "j1"); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("pending 超时期望 DeadlineExceeded，得到 %v", err)
	}

	// fetch 错误分支。
	if _, _, err := p.fetch(t.Context(), "ftp://bad/result", 1); err == nil {
		t.Fatal("非 http(s) 地址应报错")
	}
	resultResp.code, resultResp.body = 404, "missing"
	if _, _, err := p.fetch(t.Context(), srvURL+"/result", 1); err == nil || !strings.Contains(err.Error(), "404") {
		t.Fatalf("fetch 非 200 应报错，得到 %v", err)
	}
	for _, tc := range []struct {
		name string
		body string
		want string
	}{
		{"非法JSONL", "oops", "malformed"},
		{"缺少layoutParsingResults", `{"result":{}}`, "missing layoutParsingResults"},
		{"layoutParsingResults非数组", `{"result":{"layoutParsingResults":{}}}`, "layoutParsingResults is malformed"},
		{"页数不匹配", `{"result":{"layoutParsingResults":[{"markdown":{"text":"p1"}}]}}`, "returned 1 pages for a 2-page range"},
	} {
		resultResp.code, resultResp.body = 200, tc.body
		if _, _, err := p.fetch(t.Context(), srvURL+"/result", 2); err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Errorf("fetch %s: 期望包含 %q，得到 %v", tc.name, tc.want, err)
		}
	}

	// readLimited 与 safePaddleMessage 边界。
	if _, err := readLimited(strings.NewReader("12345"), 4); err == nil {
		t.Fatal("超限应返回错误")
	}
	if _, err := readLimited(iotest.ErrReader(errors.New("io")), 10); err == nil {
		t.Fatal("读取错误应透传")
	}
	if got := safePaddleMessage("   \n\t  "); got != "upstream error" {
		t.Fatalf("空白消息期望 upstream error，得到 %q", got)
	}
	longMsg := strings.Repeat("中", 250)
	if got := safePaddleMessage(longMsg); len([]rune(got)) != 200 {
		t.Fatalf("超长消息应截断为 200 字符，得到 %d", len([]rune(got)))
	}

	// 多批 ParsePDF 成功路径（覆盖 submit/wait 退避/fetch/跳过空页/batch<=0 回落）。
	polls := 0
	var multiURL string
	multiSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodPost:
			_, _ = w.Write([]byte(`{"code":0,"data":{"jobId":"j-ok"}}`))
		case r.URL.Path == "/jobs/j-ok":
			polls++
			if polls%2 == 1 {
				_, _ = w.Write([]byte(`{"code":0,"data":{"state":"running"}}`))
				return
			}
			_, _ = w.Write([]byte(fmt.Sprintf(`{"code":0,"data":{"state":"done","resultUrl":{"jsonUrl":"%s/res"}}}`, multiURL)))
		case r.URL.Path == "/res":
			_, _ = w.Write([]byte(`{"result":{"layoutParsingResults":[{"markdown":{"text":"ok page"}}]}}` + "\n"))
		}
	}))
	defer multiSrv.Close()
	multiURL = multiSrv.URL
	mp := newPaddleOCRHostedParser("tok", multiSrv.Client(), time.Second)
	mp.jobsURL = multiURL + "/jobs"
	mp.pollEvery = time.Millisecond
	mp.pagesPerJob = 1
	out, err := mp.ParsePDF(t.Context(), "u", "s", bytes.NewReader([]byte("%PDF")), 4, 1, 2)
	if err != nil || len(out.Pages) != 2 || out.Pages[0].PageNo != 1 || out.Pages[1].PageNo != 2 {
		t.Fatalf("两批解析不符: out=%+v err=%v", out, err)
	}
	mp.pagesPerJob = 0
	if _, err := mp.ParsePDF(t.Context(), "u", "s", strings.NewReader("%PDF"), 4, 1, 1); err != nil {
		t.Fatalf("pagesPerJob<=0 回落默认批量不应失败: %v", err)
	}
}

func TestPaddleOCRTextEdges(t *testing.T) {
	// tag boundary: <tablet> 不是 <table>。
	if got := findHTMLTagInsensitive("<tablet>x</tablet>", 0, "<table", true); got != -1 {
		t.Fatalf("<tablet> 不应匹配 <table，得到 %d", got)
	}
	if asciiEqualFold("ab", "abc") {
		t.Fatal("不同长度应返回 false")
	}

	// 未闭合表格与空表格保留原文。
	unclosed := "before <table><tr><td>a</td></tr> after"
	if got := paddleOCRReadableText(unclosed); got != unclosed {
		t.Fatalf("未闭合表格应保留原文，得到 %q", got)
	}
	emptyTable := "<table><tr><td>  </td></tr></table>"
	if got := paddleOCRReadableText(emptyTable); got != emptyTable {
		t.Fatalf("空表格应保留原文，得到 %q", got)
	}

	// 嵌套表格、混合大小写、tbody/div 包装、br/script/style/p/li。
	input := fmt.Sprintf("# 标题\n\n<TABLE><tbody><div><tr><th>列A</th><th>列B</th></tr><tr><td>第一<br>行<script>bad()</script><style>x{}</style></td><td><p>一</p><li>二</li></td></tr></div></tbody></TABLE>\n\n\n结束")
	got := paddleOCRReadableText(input)
	want := "# 标题\n\n<table><tbody><tr><th>列A</th><th>列B</th></tr><tr><td>第一<br>行</td><td>一 二</td></tr></tbody></table>\n\n结束"
	if got != want {
		t.Fatalf("期望:\n%s\n得到:\n%s", want, got)
	}
}
