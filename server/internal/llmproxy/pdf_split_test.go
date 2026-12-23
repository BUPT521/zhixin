package llmproxy

import (
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

func TestPhysicalSubset(t *testing.T) {
	python := os.Getenv("ZHIXIN_PDF_PYTHON")
	if python == "" {
		t.Skip("set ZHIXIN_PDF_PYTHON to the PDF worker interpreter")
	}
	source := filepath.Join(t.TempDir(), "book.pdf")
	cmd := exec.Command(python, "-I", "-c", `import sys,pypdfium2 as pdf
with pdf.PdfDocument.new() as doc:
    for i in range(5):
        doc.new_page(300+i,400)
    doc.save(sys.argv[1])`, source)
	if data, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("%v %s", err, data)
	}
	up := newPaddleTestUpstream(t)
	up.pages = map[int]string{1: "three", 2: "four"}
	var out PdfParsedOutput
	var end int
	err := parsePDFRanges(t.Context(), up.parser(), "u", "hash", source, nil, []pdfRange{{3, 4}}, func(span pdfRange, result PdfParsedOutput) error { end = span.last; out = result; return nil })
	if err != nil || end != 4 || len(out.Pages) != 2 || out.Pages[0].PageNo != 3 || out.Pages[1].PageNo != 4 {
		t.Fatalf("%v %+v", err, out)
	}
	sub := up.submissionSnapshot()[0]
	if sub.pageRanges != "1-2" {
		t.Fatal(sub.pageRanges)
	}
	if err := os.WriteFile(source, sub.file, 0600); err != nil {
		t.Fatal(err)
	}
	cmd = exec.Command(python, "-I", "-c", `import sys,pypdfium2 as pdf
with pdf.PdfDocument(sys.argv[1]) as doc:
    assert [page.get_width() for page in doc]==[302,303]`, source)
	if data, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("%v %s", err, data)
	}
	if _, err := os.Stat(source + ".part-3"); !os.IsNotExist(err) {
		t.Fatal("temporary subset left behind")
	}
}
