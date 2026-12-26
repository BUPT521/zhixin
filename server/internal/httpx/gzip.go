package httpx

import (
	"bytes"
	"compress/gzip"
	"io"
	"net/http"
	"strconv"
	"strings"
	"sync"
)

const gzipMinBytes = 1024

var gzipWriterPool = sync.Pool{
	New: func() any {
		w, _ := gzip.NewWriterLevel(io.Discard, gzip.BestSpeed)
		return w
	},
}

// Gzip compresses JSON responses larger than gzipMinBytes when the client accepts gzip.
// Streaming responses (SSE or any response that calls Flush early), HEAD, 204/206/304,
// and non-JSON content types pass through untouched.
func Gzip(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodHead || !acceptsGzip(r.Header.Get("Accept-Encoding")) {
			next.ServeHTTP(w, r)
			return
		}
		gw := &gzipResponseWriter{ResponseWriter: w}
		defer gw.finish()
		next.ServeHTTP(gw, r)
	})
}

func acceptsGzip(header string) bool {
	if header == "" {
		return false
	}
	for _, part := range strings.Split(header, ",") {
		part = strings.TrimSpace(part)
		name, params, hasParams := strings.Cut(part, ";")
		if !strings.EqualFold(strings.TrimSpace(name), "gzip") {
			continue
		}
		if !hasParams {
			return true
		}
		q := 1.0
		for _, param := range strings.Split(params, ";") {
			k, v, ok := strings.Cut(strings.TrimSpace(param), "=")
			if ok && strings.EqualFold(strings.TrimSpace(k), "q") {
				parsed, err := strconv.ParseFloat(strings.TrimSpace(v), 64)
				if err != nil {
					q = 0
				} else {
					q = parsed
				}
			}
		}
		return q > 0
	}
	return false
}

func isJSONContentType(contentType string) bool {
	mediaType, _, _ := strings.Cut(contentType, ";")
	mediaType = strings.ToLower(strings.TrimSpace(mediaType))
	return mediaType == "application/json" || mediaType == "application/problem+json"
}

type gzipResponseWriter struct {
	http.ResponseWriter
	status      int
	wroteHeader bool
	decided     bool
	compress    bool
	buf         bytes.Buffer
	gz          *gzip.Writer
}

func (g *gzipResponseWriter) SetPattern(pattern string) {
	if rec, ok := g.ResponseWriter.(interface{ SetPattern(string) }); ok {
		rec.SetPattern(pattern)
	}
}

func (g *gzipResponseWriter) allowCache(seconds int) { Cacheable(g.ResponseWriter, seconds) }

func (g *gzipResponseWriter) HeaderWritten() bool { return g.decided }

// A panic before the first actual write must discard buffered success data.
func (g *gzipResponseWriter) discardPending() {
	if !g.decided {
		g.wroteHeader = false
		g.buf = bytes.Buffer{}
		g.Header().Del("Content-Length")
		g.Header().Del("Content-Encoding")
	}
}

func (g *gzipResponseWriter) Unwrap() http.ResponseWriter { return g.ResponseWriter }

func (g *gzipResponseWriter) WriteHeader(code int) {
	if g.wroteHeader {
		return
	}
	g.status = code
	g.wroteHeader = true
	if !g.eligibleStatus(code) || !isJSONContentType(g.Header().Get("Content-Type")) || g.Header().Get("Content-Encoding") != "" {
		g.decided = true
		g.compress = false
		g.ResponseWriter.WriteHeader(code)
		return
	}
	g.Header().Add("Vary", "Accept-Encoding")
	if declared, err := strconv.ParseInt(g.Header().Get("Content-Length"), 10, 64); err == nil && declared >= 0 && declared < gzipMinBytes {
		g.decided = true
		g.compress = false
		g.ResponseWriter.WriteHeader(code)
		return
	}
	// Defer writing headers until we know whether the payload crosses gzipMinBytes.
}

func (g *gzipResponseWriter) eligibleStatus(code int) bool {
	return code >= 200 && code != http.StatusNoContent && code != http.StatusPartialContent && code != http.StatusNotModified
}

func (g *gzipResponseWriter) Write(p []byte) (int, error) {
	if !g.wroteHeader {
		g.WriteHeader(http.StatusOK)
	}
	if g.decided {
		if g.compress {
			return g.gz.Write(p)
		}
		return g.ResponseWriter.Write(p)
	}
	if len(p) < gzipMinBytes-g.buf.Len() {
		return g.buf.Write(p)
	}
	if err := g.commitGzip(); err != nil {
		return 0, err
	}
	return g.gz.Write(p)
}

func (g *gzipResponseWriter) commitGzip() error {
	g.decided = true
	g.compress = true
	g.Header().Del("Content-Length")
	g.Header().Set("Content-Encoding", "gzip")
	g.ResponseWriter.WriteHeader(g.status)
	gz := gzipWriterPool.Get().(*gzip.Writer)
	gz.Reset(g.ResponseWriter)
	g.gz = gz
	if g.buf.Len() > 0 {
		if _, err := gz.Write(g.buf.Bytes()); err != nil {
			return err
		}
		g.buf.Reset()
	}
	return nil
}

func (g *gzipResponseWriter) commitRaw() error {
	if g.decided {
		return nil
	}
	g.decided = true
	g.compress = false
	if !g.wroteHeader {
		g.status = http.StatusOK
		g.wroteHeader = true
	}
	g.ResponseWriter.WriteHeader(g.status)
	if g.buf.Len() > 0 {
		_, err := g.ResponseWriter.Write(g.buf.Bytes())
		g.buf.Reset()
		return err
	}
	return nil
}

func (g *gzipResponseWriter) Flush() { _ = g.FlushError() }

// ResponseController 优先调用 FlushError，让通知流能在首次刷新失败时释放订阅。
func (g *gzipResponseWriter) FlushError() error {
	if !g.decided {
		if err := g.commitRaw(); err != nil {
			return err
		}
	} else if g.gz != nil {
		if err := g.gz.Flush(); err != nil {
			return err
		}
	}
	return http.NewResponseController(g.ResponseWriter).Flush()
}

func (g *gzipResponseWriter) finish() {
	if g.gz != nil {
		_ = g.gz.Close()
		g.gz.Reset(io.Discard)
		gzipWriterPool.Put(g.gz)
		g.gz = nil
		return
	}
	if g.wroteHeader && !g.decided {
		_ = g.commitRaw()
	}
}
