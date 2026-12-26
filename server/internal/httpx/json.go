package httpx

import (
	"bufio"
	"compress/gzip"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strings"
)

// DecodeGzipJSON 仅供同步写接口调用。外层传输计量读取压缩正文，内层 DecodeJSON
// 限制解压后的字节数并读至 EOF，确保校验和与尾部数据在业务写入前已核对。
func DecodeGzipJSON(w http.ResponseWriter, r *http.Request, maxBytes int64, dst any) bool {
	encoding := strings.TrimSpace(strings.Join(r.Header.Values("Content-Encoding"), ","))
	if encoding == "" || strings.EqualFold(encoding, "identity") {
		return DecodeJSON(w, r, maxBytes, dst)
	}
	if !strings.EqualFold(encoding, "gzip") {
		WriteProblem(w, r, http.StatusBadRequest, CodeInvalidRequest, "unsupported content encoding")
		return false
	}
	raw := bufio.NewReader(http.MaxBytesReader(w, r.Body, maxBytes))
	gz, err := gzip.NewReader(raw)
	if err != nil {
		return invalidJSON(w, r, maxBytes, err)
	}
	defer gz.Close()
	gz.Multistream(false)
	decoded := r.WithContext(r.Context())
	decoded.Body = gz
	if !DecodeJSON(w, decoded, maxBytes, dst) {
		return false
	}
	if _, err = raw.Peek(1); err != io.EOF {
		return invalidJSON(w, r, maxBytes, err)
	}
	return true
}

// DecodeJSON reads one JSON object from the request body into dst. It rejects
// bodies over maxBytes, unknown fields and trailing data, and writes the
// problem response itself; callers just return when ok is false.
func DecodeJSON(w http.ResponseWriter, r *http.Request, maxBytes int64, dst any) (ok bool) {
	r.Body = http.MaxBytesReader(w, r.Body, maxBytes)
	dec := json.NewDecoder(r.Body)
	dec.DisallowUnknownFields()
	// Decode through the interface so a top-level null clears dst instead of
	// silently leaving a zero-valued request struct.
	err := dec.Decode(&dst)
	if err == nil && dst != nil {
		if _, err = dec.Token(); err == io.EOF {
			return true
		}
		if err == nil {
			WriteProblem(w, r, http.StatusBadRequest, CodeInvalidRequest, "body must contain exactly one JSON object")
			return false
		}
	}
	return invalidJSON(w, r, maxBytes, err)
}

func invalidJSON(w http.ResponseWriter, r *http.Request, maxBytes int64, err error) bool {
	var tooLarge *http.MaxBytesError
	if errors.As(err, &tooLarge) {
		var extra map[string]any
		// 客户端按 resource 区分同步记录和文件，解码与业务校验超限时应给出相同提示。
		if strings.HasPrefix(r.Pattern, "POST /v2/sync/") {
			extra = map[string]any{"resource": "sync"}
		}
		WriteProblemExtra(w, r, http.StatusRequestEntityTooLarge, CodePayloadTooLarge, fmt.Sprintf("body exceeds %d bytes", maxBytes), extra)
		return false
	}
	// 读超时发生在业务处理之前，客户端可以重试，不能按永久的格式错误处理。
	var netErr net.Error
	if errors.As(err, &netErr) && netErr.Timeout() {
		WriteProblem(w, r, http.StatusRequestTimeout, CodeUnavailable, "request body read timed out")
		return false
	}
	WriteProblem(w, r, http.StatusBadRequest, CodeInvalidRequest, "body is not a valid JSON object for this endpoint")
	return false
}

// WriteJSON writes v as a JSON response with the given status.
func WriteJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}
