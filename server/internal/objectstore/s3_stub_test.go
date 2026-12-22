package objectstore

import (
	"bytes"
	"encoding/xml"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"sort"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

const stubBucket = "zhixin"

// stubS3 是够用的 S3 兼容端点：对象存在内存里，按 SDK 的请求格式应答状态码、
// 响应头与 XML。它只服务于本包读写链路的用例，不追求协议完整；真实 bucket 的
// 用例仍然是 objectstore_test.go 里那条按环境变量开关的用例。
type stubS3 struct {
	mu      sync.Mutex
	objects map[string]stubObject
}

type stubObject struct {
	data    []byte
	modTime time.Time
}

// newStubS3 起一个本地 S3 兼容端点并返回指向它的实现。
func newStubS3(t *testing.T) *S3 {
	t.Helper()
	stub := &stubS3{objects: map[string]stubObject{}}
	srv := httptest.NewServer(stub)
	t.Cleanup(srv.Close)
	endpoint, err := url.Parse(srv.URL)
	if err != nil {
		t.Fatalf("解析测试端点: %v", err)
	}
	client, err := NewS3(S3Config{
		Endpoint:  endpoint.Host,
		Bucket:    stubBucket,
		AccessKey: "access",
		SecretKey: "secret",
	})
	if err != nil {
		t.Fatalf("NewS3: %v", err)
	}
	return client
}

func (s *stubS3) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	path := strings.TrimPrefix(r.URL.Path, "/")
	bucket, object, _ := strings.Cut(path, "/")
	if bucket != stubBucket {
		writeStubError(w, http.StatusNotFound, "NoSuchBucket")
		return
	}
	q := r.URL.Query()
	switch {
	case r.Method == http.MethodHead && object == "":
		w.WriteHeader(http.StatusOK)
	case r.Method == http.MethodHead:
		s.writeObject(w, object, false)
	case r.Method == http.MethodGet && object == "":
		s.writeList(w, q)
	case r.Method == http.MethodGet:
		s.writeObject(w, object, true)
	case r.Method == http.MethodPut && r.Header.Get("X-Amz-Copy-Source") != "":
		s.copyObject(w, r)
	case r.Method == http.MethodPut:
		s.putObject(w, r, object)
	case r.Method == http.MethodDelete && object != "":
		s.mu.Lock()
		delete(s.objects, object)
		s.mu.Unlock()
		w.WriteHeader(http.StatusNoContent)
	case r.Method == http.MethodPost && q.Has("delete"):
		s.deleteObjects(w, r)
	default:
		writeStubError(w, http.StatusNotImplemented, "NotImplemented")
	}
}

func (s *stubS3) putObject(w http.ResponseWriter, r *http.Request, key string) {
	data, err := readStubBody(r)
	if err != nil {
		writeStubError(w, http.StatusBadRequest, "IncompleteBody")
		return
	}
	s.mu.Lock()
	s.objects[key] = stubObject{data: data, modTime: time.Now().UTC()}
	s.mu.Unlock()
	w.Header().Set("ETag", `"stub-etag"`)
	w.WriteHeader(http.StatusOK)
}

func (s *stubS3) copyObject(w http.ResponseWriter, r *http.Request) {
	source := r.Header.Get("X-Amz-Copy-Source")
	if decoded, err := url.QueryUnescape(source); err == nil {
		source = decoded
	}
	source = strings.Trim(strings.TrimPrefix(source, "/"), " ")
	if bucket, key, found := strings.Cut(source, "/"); found && bucket == stubBucket {
		source = key
	}
	s.mu.Lock()
	obj, ok := s.objects[source]
	if ok {
		s.objects[strings.TrimPrefix(r.URL.Path, "/"+stubBucket+"/")] = obj
	}
	s.mu.Unlock()
	if !ok {
		writeStubError(w, http.StatusNotFound, "NoSuchKey")
		return
	}
	w.Header().Set("Content-Type", "application/xml")
	w.WriteHeader(http.StatusOK)
	_, _ = io.WriteString(w, `<CopyObjectResult><ETag>"stub-etag"</ETag><LastModified>`+
		time.Now().UTC().Format("2006-01-02T15:04:05.000Z")+`</LastModified></CopyObjectResult>`)
}

func (s *stubS3) deleteObjects(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Objects []struct {
			Key string `xml:"Key"`
		} `xml:"Object"`
	}
	body, _ := readStubBody(r)
	_ = xml.Unmarshal(body, &req)
	var out strings.Builder
	out.WriteString(`<DeleteResult>`)
	s.mu.Lock()
	for _, item := range req.Objects {
		delete(s.objects, item.Key)
		out.WriteString(`<Deleted><Key>` + item.Key + `</Key></Deleted>`)
	}
	s.mu.Unlock()
	out.WriteString(`</DeleteResult>`)
	w.Header().Set("Content-Type", "application/xml")
	w.WriteHeader(http.StatusOK)
	_, _ = io.WriteString(w, out.String())
}

func (s *stubS3) writeObject(w http.ResponseWriter, key string, body bool) {
	s.mu.Lock()
	obj, ok := s.objects[key]
	s.mu.Unlock()
	if !ok {
		writeStubError(w, http.StatusNotFound, "NoSuchKey")
		return
	}
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Content-Length", strconv.Itoa(len(obj.data)))
	w.Header().Set("ETag", `"stub-etag"`)
	w.Header().Set("Last-Modified", obj.modTime.Format(http.TimeFormat))
	w.WriteHeader(http.StatusOK)
	if body {
		_, _ = w.Write(obj.data)
	}
}

func (s *stubS3) writeList(w http.ResponseWriter, q url.Values) {
	prefix := q.Get("prefix")
	after := q.Get("start-after")
	maxKeys := 1000
	if v := q.Get("max-keys"); v != "" {
		if n, err := strconv.Atoi(v); err == nil {
			maxKeys = n
		}
	}
	s.mu.Lock()
	keys := make([]string, 0, len(s.objects))
	for key := range s.objects {
		if strings.HasPrefix(key, prefix) && key > after {
			keys = append(keys, key)
		}
	}
	sort.Strings(keys)
	if len(keys) > maxKeys {
		keys = keys[:maxKeys]
	}
	entries := make([]stubObject, 0, len(keys))
	for _, key := range keys {
		entries = append(entries, s.objects[key])
	}
	s.mu.Unlock()

	var out strings.Builder
	out.WriteString(`<ListBucketResult><Name>` + stubBucket + `</Name><Prefix>` + prefix + `</Prefix>`)
	out.WriteString(`<MaxKeys>` + strconv.Itoa(maxKeys) + `</MaxKeys><IsTruncated>false</IsTruncated>`)
	for i, key := range keys {
		fmt.Fprintf(&out, `<Contents><Key>%s</Key><LastModified>%s</LastModified><ETag>"stub-etag"</ETag><Size>%d</Size></Contents>`,
			key, entries[i].modTime.Format("2006-01-02T15:04:05.000Z"), len(entries[i].data))
	}
	out.WriteString(`</ListBucketResult>`)
	w.Header().Set("Content-Type", "application/xml")
	w.WriteHeader(http.StatusOK)
	_, _ = io.WriteString(w, out.String())
}

func writeStubError(w http.ResponseWriter, status int, code string) {
	w.Header().Set("Content-Type", "application/xml")
	w.WriteHeader(status)
	_, _ = io.WriteString(w, `<?xml version="1.0" encoding="UTF-8"?><Error><Code>`+code+
		`</Code><Message>stub</Message></Error>`)
}

// readStubBody 读出请求体，并按需解掉 SDK 的 aws-chunked 分块封装：非 TLS 端点
// 上 minio-go 用流式签名发送请求体，每一块前面带长度与签名行。
func readStubBody(r *http.Request) ([]byte, error) {
	body, err := io.ReadAll(r.Body)
	if err != nil {
		return nil, err
	}
	if !strings.HasPrefix(r.Header.Get("X-Amz-Content-Sha256"), "STREAMING-") {
		return body, nil
	}
	var out bytes.Buffer
	for {
		lineEnd := bytes.Index(body, []byte("\r\n"))
		if lineEnd < 0 {
			break
		}
		sizeHex, _, _ := strings.Cut(string(body[:lineEnd]), ";")
		size, err := strconv.ParseInt(strings.TrimSpace(sizeHex), 16, 64)
		if err != nil || size <= 0 || int(size) > len(body)-lineEnd-2 {
			break
		}
		out.Write(body[lineEnd+2 : lineEnd+2+int(size)])
		body = body[lineEnd+2+int(size):]
		if bytes.HasPrefix(body, []byte("\r\n")) {
			body = body[2:]
		}
	}
	return out.Bytes(), nil
}
