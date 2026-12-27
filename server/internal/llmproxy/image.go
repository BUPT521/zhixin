package llmproxy

import (
	"bytes"
	"errors"
	"image"
	"image/draw"
	_ "image/gif"
	"image/jpeg"
	_ "image/png"
	"net/http"
	"time"

	"github.com/go-pdf/fpdf"
	_ "golang.org/x/image/webp"
)

func (p *Proxy) ParseImage(w http.ResponseWriter, r *http.Request) {
	p.pdfRequest(w, r, false, true)
}

// 每次只接受一张图片。重新编码去除元数据并将透明背景铺白，固定生成时间使相同页面复用文档解析结果。
func imagePDF(data []byte) ([]byte, error) {
	if len(data) == 0 || len(data) > 4<<20 {
		return nil, errors.New("invalid image size")
	}
	cfg, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || cfg.Width < 1 || cfg.Height < 1 || cfg.Width > 8192 || cfg.Height > 8192 || cfg.Width*cfg.Height > 4<<20 {
		return nil, errors.New("invalid image dimensions")
	}
	src, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, err
	}
	bounds := src.Bounds()
	rgb := image.NewRGBA(bounds)
	draw.Draw(rgb, bounds, image.White, image.Point{}, draw.Src)
	draw.Draw(rgb, bounds, src, bounds.Min, draw.Over)
	var photo, out bytes.Buffer
	if err := jpeg.Encode(&photo, rgb, &jpeg.Options{Quality: 96}); err != nil {
		return nil, err
	}
	w, h := float64(cfg.Width)/2, float64(cfg.Height)/2
	doc := fpdf.NewCustom(&fpdf.InitType{UnitStr: "pt", Size: fpdf.SizeType{Wd: w, Ht: h}})
	doc.SetCreationDate(time.Unix(0, 0).UTC())
	doc.SetModificationDate(time.Unix(0, 0).UTC())
	doc.AddPage()
	opts := fpdf.ImageOptions{ImageType: "JPG"}
	doc.RegisterImageOptionsReader("photo", opts, &photo)
	doc.ImageOptions("photo", 0, 0, w, h, false, opts, 0, "")
	if err := doc.Output(&out); err != nil {
		return nil, err
	}
	return out.Bytes(), nil
}
