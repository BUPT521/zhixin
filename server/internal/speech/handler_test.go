package speech

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/binary"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/coder/websocket/wsjson"
	"github.com/google/uuid"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

func TestDecode(t *testing.T) {
	body := []byte(`{"result":{"text":"片段"}}`)
	var zipped bytes.Buffer
	gz := gzip.NewWriter(&zipped)
	gz.Write(body)
	gz.Close()
	for _, tt := range []struct {
		data  []byte
		final bool
	}{
		{packet(0x90, 0x10, body), false},
		{packet(0x92, 0x11, zipped.Bytes()), true},
		{sequenced(0x93, body), true},
		{sequenced(0x91, body), false},
		{sequenced(0x93, []byte(`{"result":[{"text":"片段"}]}`)), true},
	} {
		text, last, err := decode(tt.data)
		if err != nil || text != "片段" || last != tt.final {
			t.Errorf("decode: %q %v %v", text, last, err)
		}
		for i := range tt.data {
			if _, _, err := decode(tt.data[:i]); err == nil {
				t.Fatalf("accepted %d-byte truncation", i)
			}
		}
	}
	for _, bad := range [][]byte{packet(0xf0, 0x10, body), packet(0x90, 0x10, []byte("invalid")), packet(0x90, 0x11, body), packet(0x90, 0x17, body)} {
		if _, _, err := decode(bad); err == nil {
			t.Fatal("accepted invalid provider frame")
		}
	}
}

func sequenced(flag byte, body []byte) []byte {
	data := packet(flag, 0x10, body)
	seq := uint32(1)
	if flag&2 != 0 {
		seq = 0xffffffff
	}
	return append(binary.BigEndian.AppendUint32(data[:4:4], seq), data[4:]...)
}

func TestStream(t *testing.T) {
	for _, tc := range []struct{ name, command, want, code string }{
		{"dictate", "finish", "final", ""},
		{"empty", "finish", "error", "no_speech"},
		{"invalid", "bad", "error", "invalid_audio"},
		{"failure", "finish", "error", "upstream_failed"},
		{"cancel", "", "", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
			defer cancel()
			ended := make(chan struct{})
			pcm := bytes.Repeat([]byte{4, 3}, frameBytes/2)
			provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				defer close(ended)
				id := r.Header.Get("X-Api-Connect-Id")
				if uuid.Validate(id) != nil || r.Header.Get("X-Api-Request-Id") != id || r.Header.Get("X-Api-Sequence") != "-1" || r.Header.Get("X-Api-Key") != "test-key" || r.Header.Get("Authorization") != "" || r.Header.Get("X-Api-Resource-Id") != "volc.seedasr.sauc.duration" {
					t.Error("incorrect provider headers")
				}
				c, err := websocket.Accept(w, r, nil)
				if err != nil {
					t.Error(err)
					return
				}
				defer c.CloseNow()
				_, config, err := c.Read(ctx)
				if err != nil || len(config) < 8 || !bytes.Equal(config[:4], []byte{0x11, 0x10, 0x10, 0}) || int(binary.BigEndian.Uint32(config[4:])) != len(config)-8 || !json.Valid(config[8:]) || !bytes.Contains(config[8:], []byte(`"rate":16000`)) {
					t.Error("bad startup packet")
					return
				}
				_, frame, err := c.Read(ctx)
				if err != nil || !bytes.Equal(frame, packet(0x20, 0, pcm)) {
					t.Error("bad audio")
					return
				}
				c.Write(ctx, websocket.MessageBinary, sequenced(0x91, []byte(`{"result":{"text":"问"}}`)))
				_, last, err := c.Read(ctx)
				if tc.command != "finish" {
					if err == nil {
						t.Error("cancel or invalid command must stop recognition")
					}
					return
				}
				if err != nil || !bytes.Equal(last, []byte{0x11, 0x22, 0, 0, 0, 0, 0, 0}) {
					t.Error("missing last packet")
					return
				}
				result := sequenced(0x93, []byte(`{"result":{"text":"问题。"}}`))
				if tc.name == "empty" {
					result = sequenced(0x93, []byte(`{"result":[]}`))
				}
				if tc.name == "failure" {
					result = packet(0xf0, 0x10, []byte("private provider details"))
				}
				c.Write(ctx, websocket.MessageBinary, result)
			}))
			defer provider.Close()
			h := New(ctx, "test-key", "volc.seedasr.sauc.duration", true, 10)
			h.endpoint = "ws" + strings.TrimPrefix(provider.URL, "http")
			app := httptest.NewServer(httpx.Gzip(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				h.ServeHTTP(w, r.WithContext(auth.WithPrincipal(r.Context(), auth.Principal{UserID: "user", ContactVerified: true})))
			})))
			defer app.Close()
			url := "ws" + strings.TrimPrefix(app.URL, "http")
			client, _, err := websocket.Dial(ctx, url, nil)
			if err != nil {
				t.Fatal(err)
			}
			defer client.CloseNow()
			read := func(want event) {
				t.Helper()
				var got event
				if err := wsjson.Read(ctx, client, &got); err != nil || got != want {
					t.Fatalf("want %+v, got %+v %v", want, got, err)
				}
			}
			read(event{Type: "ready"})
			if _, res, err := websocket.Dial(ctx, url, nil); err == nil || res == nil || res.StatusCode != 429 {
				t.Fatal("second simultaneous session accepted")
			}
			if err := client.Write(ctx, websocket.MessageBinary, pcm); err != nil {
				t.Fatal(err)
			}
			read(event{Type: "partial", Text: "问"})
			if tc.command == "" {
				client.CloseNow()
			} else {
				if err := wsjson.Write(ctx, client, event{Type: tc.command}); err != nil {
					t.Fatal(err)
				}
				expected := event{Type: tc.want, Code: tc.code}
				if tc.want == "final" {
					expected.Text = "问题。"
				}
				read(expected)
			}
			select {
			case <-ended:
			case <-ctx.Done():
				t.Error("provider left open")
			}
		})
	}
}

func TestGate(t *testing.T) {
	h := New(t.Context(), "test-key", "volc.seedasr.sauc.duration", true, 10)
	req := httptest.NewRequest("GET", "/v1/llm/speech", nil)
	for _, tc := range []struct {
		verified bool
		status   int
	}{{false, 403}, {true, 400}} {
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req.WithContext(auth.WithPrincipal(req.Context(), auth.Principal{UserID: "test", ContactVerified: tc.verified})))
		if rec.Code != tc.status {
			t.Fatalf("got %d, want %d", rec.Code, tc.status)
		}
	}
}

func TestCancelDuringHandshake(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	started, stopped := make(chan struct{}), make(chan struct{})
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(started)
		select {
		case <-r.Context().Done():
			close(stopped)
		case <-ctx.Done():
		}
	}))
	defer provider.Close()
	h := New(ctx, "test-key", "volc.seedasr.sauc.duration", true, 10)
	h.endpoint = "ws" + strings.TrimPrefix(provider.URL, "http")
	app := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h.ServeHTTP(w, r.WithContext(auth.WithPrincipal(r.Context(), auth.Principal{UserID: "user", ContactVerified: true})))
	}))
	defer app.Close()
	client, _, err := websocket.Dial(ctx, "ws"+strings.TrimPrefix(app.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer client.CloseNow()
	select {
	case <-started:
	case <-ctx.Done():
		t.Fatal("no handshake")
	}
	client.CloseNow()
	select {
	case <-stopped:
	case <-ctx.Done():
		t.Fatal("upstream handshake outlived the recording")
	}
}
