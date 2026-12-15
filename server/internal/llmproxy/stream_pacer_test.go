package llmproxy

import (
	"bytes"
	"errors"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"
)

// newFakePacer 返回一个按虚拟时钟等待的 pacer 与时钟、等待记录，用例据此断言
// 每次等待的时长，不依赖真实时间。
func newFakePacer() (*streamPacer, *time.Time, *[]time.Duration) {
	clock := time.Unix(0, 0)
	sleeps := make([]time.Duration, 0, 4)
	pacer := newStreamPacer(
		func() time.Time { return clock },
		func(wait time.Duration) {
			sleeps = append(sleeps, wait)
			clock = clock.Add(wait)
		},
	)
	return pacer, &clock, &sleeps
}

func TestStreamPacerSpreadsBurst(t *testing.T) {
	pacer, _, sleeps := newFakePacer()
	pacer.wait(4)
	pacer.wait(4)
	pacer.wait(4)

	rate := streamTextRate
	want := time.Duration(float64(time.Second) * 4 / rate)
	if len(*sleeps) != 2 {
		t.Fatalf("三次连续增量应等待两次，实际 %d 次：%v", len(*sleeps), *sleeps)
	}
	for index, got := range *sleeps {
		if diff := got - want; diff < -time.Microsecond || diff > time.Microsecond {
			t.Fatalf("第 %d 次等待 %v，期望约 %v", index+1, got, want)
		}
	}
}

func TestStreamPacerWarpsAfterQuiet(t *testing.T) {
	pacer, clock, sleeps := newFakePacer()
	pacer.wait(4)
	*clock = clock.Add(time.Second)

	// 上游停顿超过按字数算出的间隔之后，下一次增量不再等待。
	pacer.wait(4)
	if len(*sleeps) != 0 {
		t.Fatalf("间隔已经自然过去，不应再等待：%v", *sleeps)
	}
}

func TestStreamPacerStopsAtBudget(t *testing.T) {
	pacer, _, sleeps := newFakePacer()
	pacer.budget = 10 * time.Millisecond

	pacer.wait(4)
	pacer.wait(4)
	pacer.wait(4)

	if len(*sleeps) != 1 {
		t.Fatalf("等待总时长用完之后不应再等，实际等待 %v", *sleeps)
	}
	if got := (*sleeps)[0]; got != pacer.budget {
		t.Fatalf("第一次等待应只补到总时长上限 %v，实际 %v", pacer.budget, got)
	}
	if !pacer.exhausted {
		t.Fatal("等待总时长用完之后应记下不再等待")
	}
}

func TestStreamPacerIgnoresEmptyDelta(t *testing.T) {
	pacer, _, sleeps := newFakePacer()
	pacer.wait(0)
	pacer.wait(4)
	pacer.wait(0)
	if len(*sleeps) != 0 {
		t.Fatalf("空增量不应产生节奏等待：%v", *sleeps)
	}
	if pacer.next.IsZero() {
		t.Fatal("非空增量之后应记下下次可写出的时刻")
	}
}

func TestStreamTextDeltaRunes(t *testing.T) {
	cases := []struct {
		name string
		data string
		want int
	}{
		{"中文正文", `{"type":"response.output_text.delta","delta":"你好"}`, 2},
		{"英文正文", `{"type":"response.output_text.delta","delta":"BST"}`, 3},
		{"空正文", `{"type":"response.output_text.delta","delta":""}`, 0},
		{"工具参数", `{"type":"response.function_call_arguments.delta","delta":"{}"}`, 0},
		{"思考增量", `{"type":"response.reasoning_text.delta","delta":"想想"}`, 0},
		{"结束事件", `{"type":"response.completed","response":{}}`, 0},
		{"结束标记", `[DONE]`, 0},
		{"坏事件", `{"type":`, 0},
		{"空事件", ``, 0},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := streamTextDeltaRunes([]byte(tc.data)); got != tc.want {
				t.Fatalf("streamTextDeltaRunes(%s) = %d，期望 %d", tc.data, got, tc.want)
			}
		})
	}
}

// flushRecorder 记下每次 Flush 的时刻，用来核对正文增量之间的写出间隔。
type flushRecorder struct {
	header  http.Header
	body    bytes.Buffer
	flushes []time.Time
}

func (w *flushRecorder) Header() http.Header         { return w.header }
func (w *flushRecorder) WriteHeader(int)             {}
func (w *flushRecorder) Write(p []byte) (int, error) { return w.body.Write(p) }
func (w *flushRecorder) Flush()                      { w.flushes = append(w.flushes, time.Now()) }

func TestCopyStreamPacesTextDeltas(t *testing.T) {
	input := "event: response.output_text.delta\n" +
		`data: {"type":"response.output_text.delta","delta":"一二三四五六七八九十甲乙"}` + "\n\n" +
		"event: response.output_text.delta\n" +
		`data: {"type":"response.output_text.delta","delta":"丙丁"}` + "\n\n" +
		"event: response.completed\n" +
		`data: {"type":"response.completed","response":{}}` + "\n\n"
	writer := &flushRecorder{header: make(http.Header)}
	p := &Proxy{}
	_, end, streamErr, failed := p.copyStream(writer, strings.NewReader(input))

	if failed || !errors.Is(streamErr, io.EOF) || end != responseCompleted {
		t.Fatalf("转发结果不正确：failed=%v err=%v end=%v", failed, streamErr, end)
	}
	if writer.body.String() != input {
		t.Fatalf("事件内容或顺序被改动：\n%s", writer.body.String())
	}
	if len(writer.flushes) != 4 {
		t.Fatalf("三个事件与结尾应各刷新一次，实际 %d 次", len(writer.flushes))
	}
	if gap := writer.flushes[1].Sub(writer.flushes[0]); gap < 35*time.Millisecond {
		t.Fatalf("两条正文增量之间只隔了 %v，应被摊开", gap)
	}
}
