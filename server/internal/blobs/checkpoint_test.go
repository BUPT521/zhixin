package blobs

import (
	"errors"
	"io"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestCheckpointResume(t *testing.T) {
	dir := t.TempDir()
	m, _ := smallUploads(t, 16)
	if err := m.Restore(dir); err != nil {
		t.Fatal(err)
	}
	i := startSmall(t, m, "a", "abcdef")
	_, _, err := m.Append(t.Context(), httptest.NewRecorder(), "a", i.ID, 0, io.NopCloser(strings.NewReader("abc")), 3, blobSHA([]byte("bad")))
	if !errors.Is(err, ErrChunkHash) {
		t.Fatal(err)
	}
	if _, _, err = sendPart(t, m, "a", i, "abc", 3); err != nil {
		t.Fatal(err)
	}
	m.shutdown()
	n, _ := smallUploads(t, 16)
	if err = n.Restore(dir); err != nil {
		t.Fatal(err)
	}
	j := startSmall(t, n, "a", "abcdef")
	if i.ID != j.ID || j.Offset != 3 {
		t.Fatal(j)
	}
	if _, ok, err := sendPart(t, n, "a", j, "def", 3); !ok || err != nil {
		t.Fatal(ok, err)
	}
}
