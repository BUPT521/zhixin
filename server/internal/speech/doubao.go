// Package speech transcribes short microphone sessions without storing audio.
package speech

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"time"

	"github.com/coder/websocket"
	"github.com/google/uuid"
)

const (
	endpoint    = "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async"
	maxResponse = 256 << 10
	// Only audio goes upstream. Omit user identifiers, draft and discussion history.
	settings = `{"audio":{"format":"pcm","codec":"raw","rate":16000,"bits":16,"channel":1},"request":{"model_name":"bigmodel","result_type":"full","enable_itn":true,"enable_punc":true}}`
)

func (h *Handler) connect(ctx context.Context) (*websocket.Conn, error) {
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	id := uuid.NewString()
	header := http.Header{}
	header.Set("X-Api-Key", h.key)
	header.Set("X-Api-Resource-Id", h.resource)
	header.Set("X-Api-Request-Id", id)
	header.Set("X-Api-Connect-Id", id)
	header.Set("X-Api-Sequence", "-1")
	conn, _, err := websocket.Dial(ctx, h.endpoint, &websocket.DialOptions{
		HTTPHeader: header,
		HTTPClient: &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }},
	})
	if err != nil {
		return nil, err
	}
	conn.SetReadLimit(maxResponse)
	if err = conn.Write(ctx, websocket.MessageBinary, packet(0x10, 0x10, []byte(settings))); err != nil {
		conn.CloseNow()
		return nil, err
	}
	return conn, nil
}

// Version 1, four-byte header, no optional sequence and no compression.
// 0x20 carries PCM, 0x22 marks the end of the audio stream.
func packet(kind, encoding byte, payload []byte) []byte {
	buf := make([]byte, 8+len(payload))
	buf[0], buf[1], buf[2] = 0x11, kind, encoding
	binary.BigEndian.PutUint32(buf[4:], uint32(len(payload)))
	copy(buf[8:], payload)
	return buf
}

var errResponse = errors.New("invalid recognition response")

func decode(buf []byte) (text string, final bool, err error) {
	// Reject error frames (0xf) without forwarding provider diagnostics.
	if len(buf) < 8 || buf[0] != 0x11 || buf[1]&0xfc != 0x90 || buf[2]>>4 != 1 {
		return "", false, errResponse
	}
	flags := buf[1] & 3
	data := buf[4:]
	if flags&1 != 0 {
		data = data[4:]
	}
	if len(data) < 4 || uint64(binary.BigEndian.Uint32(data)) != uint64(len(data)-4) {
		return "", false, errResponse
	}
	data = data[4:]
	switch buf[2] & 15 {
	case 0:
	case 1:
		zr, e := gzip.NewReader(bytes.NewReader(data))
		if e != nil {
			return "", false, errResponse
		}
		defer zr.Close()
		data, e = io.ReadAll(io.LimitReader(zr, maxResponse+1))
		if e != nil || len(data) > maxResponse {
			return "", false, errResponse
		}
	default:
		return "", false, errResponse
	}
	var response struct {
		Result json.RawMessage `json:"result"`
	}
	if json.Unmarshal(data, &response) != nil {
		return "", false, errResponse
	}
	// The protocol example uses an object, while the realtime API also
	// describes a list. A mono session has only one transcript.
	type transcript struct {
		Text string `json:"text"`
	}
	var result transcript
	raw := response.Result
	if len(raw) > 0 && raw[0] == '[' {
		var results []transcript
		if json.Unmarshal(raw, &results) != nil {
			return "", false, errResponse
		}
		if len(results) > 0 {
			result = results[0]
		}
	} else if len(raw) > 0 && json.Unmarshal(raw, &result) != nil {
		return "", false, errResponse
	}
	return result.Text, flags&2 != 0, nil
}
