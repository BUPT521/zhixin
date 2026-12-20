// Command embedbatchprobe 是百炼异步嵌入批处理的隔离试验入口。
//
// 它不属于 zhixin-api 的对外接口，只使用独立的 DASHSCOPE_API_KEY，在
// .tmp 下保存不含凭据与正文的任务状态。默认只发送三条合成文本；不要把真实
// 学习记录作为试验输入。
package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/BUPT521/zhixin/server/internal/embedbatch"
)

const (
	stateVersion          = 1
	maxProbeInputBytes    = 1 << 20
	maxProbeDownloadBytes = 64 << 20
	maxSyncCompareInputs  = 20
)

var syntheticInputs = []string{
	"牛顿第二定律说明物体的加速度与所受合力成正比、与质量成反比。",
	"作用在物体上的力越大，它获得的加速度就越大。",
	"今天午饭吃了番茄炒蛋、米饭和一杯温水。",
}

type probeState struct {
	Version     int       `json:"version"`
	BaseURL     string    `json:"base_url"`
	Model       string    `json:"model"`
	Dimensions  int       `json:"dimensions"`
	InputSHA256 string    `json:"input_sha256"`
	BatchID     string    `json:"batch_id"`
	InputFileID string    `json:"input_file_id"`
	CreatedAt   time.Time `json:"created_at"`
}

func main() {
	os.Exit(run(os.Args[1:], os.Getenv, os.Stdout, os.Stderr))
}

func run(args []string, getenv func(string) string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("embedbatchprobe", flag.ContinueOnError)
	fs.SetOutput(stderr)
	baseURL := fs.String("base-url", embedbatch.DefaultBaseURL, "OpenAI 兼容的百炼地址，必须包含 /compatible-mode/v1")
	model := fs.String("model", embedbatch.DefaultModel, "上游模型名")
	dimensions := fs.Int("dimensions", embedbatch.DefaultDimensions, "要求的向量维度，应与知新配置一致")
	inputFile := fs.String("input-file", "", "UTF-8 文本文件，每行一条；默认使用三条合成文本，不要放真实记录")
	statePath := fs.String("state", filepath.Join(".tmp", "embedbatch-probe.json"), "保存任务编号的本地状态文件，不保存正文与凭据")
	resume := fs.Bool("resume", false, "按状态文件继续查询已有任务，不重新上传与创建")
	dryRun := fs.Bool("dry-run", false, "只校验参数并估算 JSONL，不读取 API Key、不联网")
	compareSync := fs.Bool("compare-sync", true, "用同一模型同步计算相同文本，对照两个通道的向量")
	poll := fs.Duration("poll", 10*time.Second, "状态查询间隔；提供方建议生产轮询间隔大于一分钟")
	timeout := fs.Duration("timeout", 10*time.Minute, "本次本地等待上限；到时保留状态文件可续查，不会取消远端任务")
	taskName := fs.String("name", "zhixin-embedding-probe", "提供方控制台显示的任务名，最长 100 字符")
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return 0
		}
		return 2
	}
	fail := func(format string, values ...any) int {
		fmt.Fprintf(stderr, "error: "+format+"\n", values...)
		return 1
	}
	if fs.NArg() != 0 {
		return fail("unexpected arguments: %s", strings.Join(fs.Args(), " "))
	}
	*baseURL = strings.TrimRight(strings.TrimSpace(*baseURL), "/")
	*model = strings.TrimSpace(*model)
	if *model == "" {
		return fail("model must not be empty")
	}
	if *dimensions <= 0 || *dimensions > 8192 {
		return fail("dimensions must be between 1 and 8192")
	}
	if *poll < time.Second || *poll > 5*time.Minute {
		return fail("poll must be between 1s and 5m")
	}
	if *timeout <= 0 || *timeout > 24*time.Hour {
		return fail("timeout must be positive and no longer than 24h")
	}
	if len([]rune(*taskName)) > 100 {
		return fail("name must not exceed 100 characters")
	}
	inputs, err := readInputs(*inputFile)
	if err != nil {
		return fail("%v", err)
	}
	jsonl, ids, err := embedbatch.BuildJSONL(inputs, *model, *dimensions)
	if err != nil {
		return fail("%v", err)
	}
	if *compareSync && *dimensions != embedbatch.DefaultDimensions {
		return fail("compare-sync is only meaningful with the model's 1024-dimension space; pass -compare-sync=false when trying another dimension")
	}
	if *compareSync && len(inputs) > maxSyncCompareInputs {
		return fail("compare-sync accepts at most %d inputs; pass -compare-sync=false to submit a larger batch", maxSyncCompareInputs)
	}
	inputHash := hashInputs(inputs)
	fmt.Fprintf(stdout, "probe: model=%s dimensions=%d inputs=%d jsonl_bytes=%d synthetic_only=%t\n",
		*model, *dimensions, len(inputs), len(jsonl), *inputFile == "")
	if *dryRun {
		fmt.Fprintf(stdout, "dry-run: ok; no API key read, no state written, no network request\n")
		return 0
	}

	var state probeState
	if *resume {
		state, err = loadState(*statePath)
		if err != nil {
			return fail("load state: %v", err)
		}
		if state.Version != stateVersion || state.BatchID == "" {
			return fail("state %s is not a usable version %d probe state", *statePath, stateVersion)
		}
		if state.BaseURL != *baseURL || state.Model != *model || state.Dimensions != *dimensions || state.InputSHA256 != inputHash {
			return fail("state belongs to different endpoint, model, dimensions or inputs; use the original inputs and flags to resume")
		}
		fmt.Fprintf(stdout, "resume: batch=%s input_file=%s\n", state.BatchID, state.InputFileID)
	} else if _, statErr := os.Stat(*statePath); statErr == nil {
		return fail("state file %s already exists; pass -resume to continue it or choose another -state path", *statePath)
	} else if !errors.Is(statErr, os.ErrNotExist) {
		return fail("inspect state file: %v", statErr)
	}

	apiKey := strings.TrimSpace(getenv("DASHSCOPE_API_KEY"))
	if apiKey == "" {
		return fail("DASHSCOPE_API_KEY is not set; no upload, batch task or network request was made")
	}
	httpClient := &http.Client{
		Timeout: 2 * time.Minute,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			// 不跟随重定向，避免把带凭据的请求交给另一个地址。
			return http.ErrUseLastResponse
		},
	}
	client, err := embedbatch.NewClient(*baseURL, apiKey, httpClient)
	if err != nil {
		return fail("%v", err)
	}
	ctx := context.Background()
	if !*resume {
		file, uploadErr := client.UploadFile(ctx, "zhixin-embedding-probe.jsonl", jsonl)
		if uploadErr != nil {
			return fail("upload input: %v", uploadErr)
		}
		fmt.Fprintf(stdout, "upload: file_id=%s bytes=%d purpose=batch\n", file.ID, len(jsonl))
		batch, createErr := client.CreateBatch(ctx, file.ID, *taskName)
		if createErr != nil {
			return fail("create batch (uploaded file %s was not submitted again): %v", file.ID, createErr)
		}
		state = probeState{
			Version: stateVersion, BaseURL: *baseURL, Model: *model, Dimensions: *dimensions,
			InputSHA256: inputHash, BatchID: batch.ID, InputFileID: file.ID, CreatedAt: time.Now().UTC(),
		}
		if saveErr := saveState(*statePath, state); saveErr != nil {
			return fail("created batch %s with input file %s, but could not save state: %v", batch.ID, file.ID, saveErr)
		}
		fmt.Fprintf(stdout, "batch: id=%s status=%s state=%s\n", batch.ID, batch.Status, *statePath)
	}

	batch, code := waitForBatch(ctx, client, state.BatchID, *poll, *timeout, stdout, stderr)
	if code != 0 {
		fmt.Fprintf(stderr, "hint: remote task was not cancelled; continue with the same inputs and flags plus -resume -state %s\n", *statePath)
		return code
	}
	fmt.Fprintf(stdout, "finished: status=%s completed=%d failed=%d total=%d\n",
		batch.Status, batch.RequestCounts.Completed, batch.RequestCounts.Failed, batch.RequestCounts.Total)
	if batch.Status != "completed" {
		if len(bytes.TrimSpace(batch.Errors)) > 0 && !bytes.Equal(bytes.TrimSpace(batch.Errors), []byte("null")) {
			fmt.Fprintf(stdout, "provider_errors: %s\n", summarizeJSON(batch.Errors))
		}
		_ = os.Remove(*statePath)
		return fail("batch ended with status %s", batch.Status)
	}
	if batch.OutputFileID == "" {
		return fail("batch completed without an output file (completed=%d failed=%d)", batch.RequestCounts.Completed, batch.RequestCounts.Failed)
	}
	output, err := client.DownloadFile(ctx, batch.OutputFileID, maxProbeDownloadBytes)
	if err != nil {
		return fail("download output: %v", err)
	}
	report, err := embedbatch.ParseOutput(output, ids, *dimensions)
	if err != nil {
		return fail("parse output: %v", err)
	}
	if batch.ErrorFileID != "" {
		errorFile, downloadErr := client.DownloadFile(ctx, batch.ErrorFileID, maxProbeDownloadBytes)
		if downloadErr != nil {
			fmt.Fprintf(stderr, "warning: error file %s could not be read: %v\n", batch.ErrorFileID, downloadErr)
		} else {
			fmt.Fprintf(stdout, "error_file: id=%s nonempty_lines=%d\n", batch.ErrorFileID, countNonemptyLines(errorFile))
		}
	}
	fmt.Fprintf(stdout, "vectors: ok=%d failed=%d missing=%d expected=%d prompt_tokens=%d total_tokens=%d\n",
		len(report.Embeddings), len(report.Failures), len(report.Missing), len(ids), report.PromptTokens, report.TotalTokens)
	for _, failure := range report.Failures {
		fmt.Fprintf(stdout, "item_failure: id=%s code=%s message=%q\n", failure.CustomID, failure.Code, failure.Message)
	}
	for _, missing := range report.Missing {
		fmt.Fprintf(stdout, "item_missing: id=%s\n", missing)
	}
	if len(report.Embeddings) != len(ids) || len(report.Failures) != 0 || len(report.Missing) != 0 {
		return fail("batch finished but did not return one valid vector for every input; state kept for inspection")
	}
	if *inputFile == "" {
		same, unrelated, cosineErr := syntheticSimilarity(report.Embeddings)
		if cosineErr != nil {
			return fail("synthetic cosine check: %v", cosineErr)
		}
		fmt.Fprintf(stdout, "semantic_probe: same_topic_cosine=%.6f unrelated_cosine=%.6f\n", same, unrelated)
	}
	if *compareSync {
		syncResult, syncErr := client.SyncEmbeddings(ctx, *model, *dimensions, inputs)
		if syncErr != nil {
			return fail("sync comparison failed after batch success; state kept: %v", syncErr)
		}
		minCosine, maxAbsDiff, compareErr := compareVectors(report.Embeddings, syncResult.Vectors)
		if compareErr != nil {
			return fail("compare batch and sync vectors: %v", compareErr)
		}
		compatible := minCosine >= 0.9999 && maxAbsDiff <= 1e-3
		fmt.Fprintf(stdout, "sync_compare: min_cosine=%.8f max_abs_diff=%.8g looks_compatible=%t sync_total_tokens=%d\n",
			minCosine, maxAbsDiff, compatible, syncResult.TotalTokens)
	}
	if err := os.Remove(*statePath); err != nil && !errors.Is(err, os.ErrNotExist) {
		fmt.Fprintf(stderr, "warning: could not clear state file %s: %v\n", *statePath, err)
	}
	fmt.Fprintf(stdout, "probe: ok; official batch input/output files remain in the provider account\n")
	return 0
}

func readInputs(path string) ([]string, error) {
	if path == "" {
		return append([]string(nil), syntheticInputs...), nil
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("read input file: %w", err)
	}
	if len(data) == 0 {
		return nil, errors.New("input file is empty")
	}
	if len(data) > maxProbeInputBytes {
		return nil, fmt.Errorf("probe input file is limited to %d bytes", maxProbeInputBytes)
	}
	if !utf8.Valid(data) {
		return nil, errors.New("input file must be valid UTF-8")
	}
	text := strings.TrimPrefix(string(data), "\ufeff")
	lines := strings.Split(text, "\n")
	if len(lines) > 0 && lines[len(lines)-1] == "" {
		lines = lines[:len(lines)-1]
	}
	inputs := make([]string, 0, len(lines))
	for i, line := range lines {
		line = strings.TrimSuffix(line, "\r")
		if line == "" {
			return nil, fmt.Errorf("input line %d is empty", i+1)
		}
		inputs = append(inputs, line)
	}
	if len(inputs) == 0 {
		return nil, errors.New("input file has no texts")
	}
	return inputs, nil
}

func hashInputs(inputs []string) string {
	h := sha256.New()
	for _, text := range inputs {
		fmt.Fprintf(h, "%d:", len(text))
		_, _ = io.WriteString(h, text)
	}
	return hex.EncodeToString(h.Sum(nil))
}

func saveState(path string, state probeState) error {
	raw, err := json.MarshalIndent(state, "", "  ")
	if err != nil {
		return err
	}
	if dir := filepath.Dir(path); dir != "." {
		if err := os.MkdirAll(dir, 0o700); err != nil {
			return err
		}
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, append(raw, '\n'), 0o600); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

func loadState(path string) (probeState, error) {
	var state probeState
	raw, err := os.ReadFile(path)
	if err != nil {
		return state, err
	}
	decoder := json.NewDecoder(bytes.NewReader(raw))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&state); err != nil {
		return state, err
	}
	var trailing any
	if err := decoder.Decode(&trailing); !errors.Is(err, io.EOF) {
		return state, errors.New("trailing data in state file")
	}
	return state, nil
}

func waitForBatch(ctx context.Context, client *embedbatch.Client, batchID string, poll, timeout time.Duration, stdout, stderr io.Writer) (embedbatch.Batch, int) {
	var last embedbatch.Batch
	started := time.Now()
	deadline := started.Add(timeout)
	for {
		batch, err := client.RetrieveBatch(ctx, batchID)
		if err != nil {
			var apiErr *embedbatch.APIError
			if errors.As(err, &apiErr) && apiErr.Status < 500 && apiErr.Status != http.StatusTooManyRequests {
				fmt.Fprintf(stderr, "error: retrieve batch: %v\n", err)
				return last, 1
			}
			fmt.Fprintf(stderr, "warning: retrieve batch failed, will retry: %v\n", err)
		} else {
			last = batch
			fmt.Fprintf(stdout, "status: %s completed=%d failed=%d total=%d elapsed=%s\n",
				batch.Status, batch.RequestCounts.Completed, batch.RequestCounts.Failed, batch.RequestCounts.Total,
				time.Since(started).Round(time.Second))
			if batch.Terminal() {
				return batch, 0
			}
		}
		remaining := time.Until(deadline)
		if remaining <= 0 {
			fmt.Fprintf(stderr, "error: local wait timed out after %s\n", timeout)
			return last, 1
		}
		wait := poll
		if remaining < wait {
			wait = remaining
		}
		timer := time.NewTimer(wait)
		select {
		case <-ctx.Done():
			timer.Stop()
			fmt.Fprintf(stderr, "error: wait cancelled: %v\n", ctx.Err())
			return last, 1
		case <-timer.C:
		}
		if !time.Now().Before(deadline) {
			fmt.Fprintf(stderr, "error: local wait timed out after %s\n", timeout)
			return last, 1
		}
	}
}

func syntheticSimilarity(items []embedbatch.Embedding) (same, unrelated float64, err error) {
	if len(items) != len(syntheticInputs) {
		return 0, 0, fmt.Errorf("expected %d synthetic vectors, got %d", len(syntheticInputs), len(items))
	}
	same, err = embedbatch.Cosine(items[0].Vector, items[1].Vector)
	if err != nil {
		return 0, 0, err
	}
	unrelated, err = embedbatch.Cosine(items[0].Vector, items[2].Vector)
	if err != nil {
		return 0, 0, err
	}
	return same, unrelated, nil
}

func compareVectors(batch []embedbatch.Embedding, sync [][]float32) (minCosine, maxAbsDiff float64, err error) {
	if len(batch) == 0 || len(batch) != len(sync) {
		return 0, 0, fmt.Errorf("vector counts differ: batch=%d sync=%d", len(batch), len(sync))
	}
	minCosine = math.Inf(1)
	for i := range batch {
		a, b := batch[i].Vector, sync[i]
		if len(a) != len(b) {
			return 0, 0, fmt.Errorf("vector %d dimensions differ: batch=%d sync=%d", i+1, len(a), len(b))
		}
		cosine, cosineErr := embedbatch.Cosine(a, b)
		if cosineErr != nil {
			return 0, 0, cosineErr
		}
		if cosine < minCosine {
			minCosine = cosine
		}
		for j := range a {
			if diff := math.Abs(float64(a[j] - b[j])); diff > maxAbsDiff {
				maxAbsDiff = diff
			}
		}
	}
	return minCosine, maxAbsDiff, nil
}

func summarizeJSON(raw []byte) string {
	compact := strings.Join(strings.Fields(string(raw)), " ")
	runes := []rune(compact)
	if len(runes) > 300 {
		return string(runes[:300]) + "..."
	}
	return compact
}

func countNonemptyLines(data []byte) int {
	count := 0
	scanner := bufio.NewScanner(bytes.NewReader(data))
	for scanner.Scan() {
		if len(bytes.TrimSpace(scanner.Bytes())) > 0 {
			count++
		}
	}
	return count
}
