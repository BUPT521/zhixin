package embedbatch

import (
	"strings"
	"testing"
)

func TestParseOutputMatchesExpectedOrderAndFailures(t *testing.T) {
	data := []byte(strings.Join([]string{
		`{"custom_id":"c","response":{"status_code":200,"body":{"data":[{"index":0,"embedding":[0,0,1]}],"usage":{"prompt_tokens":3,"total_tokens":5}}},"error":null}`,
		`{"custom_id":"a","response":{"status_code":200,"body":{"data":[{"index":0,"embedding":[1,0,0]}],"usage":{"prompt_tokens":1,"total_tokens":2}}},"error":null}`,
		`{"custom_id":"b","error":{"code":"InvalidParameter","message":"输入过长"}}`,
		`{"custom_id":"d","response":{"status_code":200,"body":{"data":[{"index":0,"embedding":[1,2]}],"usage":{"prompt_tokens":9,"total_tokens":9}}},"error":null}`,
	}, "\n") + "\n")
	report, err := ParseOutput(data, []string{"a", "b", "c", "d", "e"}, 3)
	if err != nil {
		t.Fatalf("ParseOutput: %v", err)
	}
	if len(report.Embeddings) != 2 || report.Embeddings[0].CustomID != "a" || report.Embeddings[1].CustomID != "c" {
		t.Fatalf("embeddings = %+v", report.Embeddings)
	}
	if report.Embeddings[0].Vector[0] != 1 || report.Embeddings[1].Vector[2] != 1 {
		t.Fatalf("vectors = %+v", report.Embeddings)
	}
	if report.PromptTokens != 4 || report.TotalTokens != 7 {
		t.Fatalf("usage = %d/%d, failed item must not add usage", report.PromptTokens, report.TotalTokens)
	}
	if len(report.Failures) != 2 {
		t.Fatalf("failures = %+v", report.Failures)
	}
	if report.Failures[0].CustomID != "b" || report.Failures[0].Code != "InvalidParameter" || report.Failures[0].Message != "输入过长" {
		t.Fatalf("provider failure = %+v", report.Failures[0])
	}
	if report.Failures[1].CustomID != "d" || report.Failures[1].Code != "invalid_result" || !strings.Contains(report.Failures[1].Message, "2 dimensions") {
		t.Fatalf("dimension failure = %+v", report.Failures[1])
	}
	if len(report.Missing) != 1 || report.Missing[0] != "e" {
		t.Fatalf("missing = %v", report.Missing)
	}
}

func TestParseOutputDoesNotFabricateUsageOrMissing(t *testing.T) {
	data := []byte(`{"custom_id":"only","response":{"status_code":200,"body":{"data":[{"index":0,"embedding":[0.25,0.5]}]}},"error":null}` + "\n")
	report, err := ParseOutput(data, []string{"only", "absent"}, 2)
	if err != nil {
		t.Fatal(err)
	}
	if len(report.Embeddings) != 1 || report.PromptTokens != 0 || report.TotalTokens != 0 {
		t.Fatalf("report = %+v", report)
	}
	if len(report.Missing) != 1 || report.Missing[0] != "absent" {
		t.Fatalf("missing = %v", report.Missing)
	}
}

func TestParseOutputHTTPStatusFailure(t *testing.T) {
	data := []byte(strings.Join([]string{
		`{"custom_id":"a","response":{"status_code":429,"body":{"error":{"code":"Throttling","message":"rate limited"}}},"error":null}`,
		`{"custom_id":"b","response":{"status_code":500,"body":"not-json"},"error":null}`,
		`{"custom_id":"c","response":null,"error":"provider error text"}`,
	}, "\n"))
	report, err := ParseOutput(data, []string{"a", "b", "c"}, 2)
	if err != nil {
		t.Fatal(err)
	}
	if len(report.Embeddings) != 0 || len(report.Failures) != 3 {
		t.Fatalf("report = %+v", report)
	}
	if report.Failures[0].Code != "Throttling" || report.Failures[0].Message != "rate limited" {
		t.Fatalf("429 failure = %+v", report.Failures[0])
	}
	if report.Failures[1].Code != "http_500" || !strings.Contains(report.Failures[1].Message, "non-200") {
		t.Fatalf("500 failure = %+v", report.Failures[1])
	}
	if report.Failures[2].Code != "provider_error" || report.Failures[2].Message != "provider error text" {
		t.Fatalf("top-level failure = %+v", report.Failures[2])
	}
}

func TestParseOutputRejectsAmbiguousOrMalformedFiles(t *testing.T) {
	for _, tc := range []struct {
		name string
		data string
		ids  []string
	}{
		{"no expected ids", ``, nil},
		{"duplicate expected", ``, []string{"a", "a"}},
		{"empty expected id", ``, []string{""}},
		{"malformed json", `{`, []string{"a"}},
		{"missing custom id", `{"response":{"status_code":200,"body":{}}}`, []string{"a"}},
		{"unknown custom id", `{"custom_id":"x","response":{"status_code":200,"body":{}}}`, []string{"a"}},
		{"duplicate result", "{\"custom_id\":\"a\",\"error\":{\"code\":\"x\",\"message\":\"bad\"}}\n{\"custom_id\":\"a\",\"error\":{\"code\":\"x\",\"message\":\"bad\"}}", []string{"a"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := ParseOutput([]byte(tc.data), tc.ids, 2); err == nil {
				t.Fatal("expected file-level error")
			}
		})
	}
}

func TestParseOutputRejectsInvalidVectors(t *testing.T) {
	data := []byte(strings.Join([]string{
		`{"custom_id":"empty","response":{"status_code":200,"body":{"data":[{"index":0,"embedding":[]}]}}}`,
		`{"custom_id":"index","response":{"status_code":200,"body":{"data":[{"index":1,"embedding":[1,2]}]}}}`,
		`{"custom_id":"string","response":{"status_code":200,"body":{"data":[{"index":0,"embedding":"AAAA"}]}}}`,
		`{"custom_id":"bodyerror","response":{"status_code":200,"body":{"error":{"code":"InvalidInput","message":"bad body"}}}}`,
		`{"custom_id":"two","response":{"status_code":200,"body":{"data":[{"index":0,"embedding":[1,2]},{"index":1,"embedding":[3,4]}]}}}`,
	}, "\n"))
	report, err := ParseOutput(data, []string{"empty", "index", "string", "bodyerror", "two"}, 2)
	if err != nil {
		t.Fatalf("item failures should not abort other lines: %v", err)
	}
	if len(report.Embeddings) != 0 || len(report.Failures) != 5 {
		t.Fatalf("report = %+v", report)
	}
	for i, failure := range report.Failures {
		if failure.Code == "" || failure.Message == "" {
			t.Fatalf("failure %d lacks detail: %+v", i, failure)
		}
	}
	if report.Failures[3].Code != "InvalidInput" {
		t.Fatalf("body error = %+v", report.Failures[3])
	}
}
