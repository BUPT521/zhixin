"""Extract one contiguous OCR batch. Only the last original page goes to stdout."""
import io
import math
import os
import sys

import pypdfium2 as pdf


def flatten(doc, index, target):
    page = doc[index]
    width, height = page.get_size()
    scale = min(3, 6000 / max(width, height), math.sqrt(18_000_000 / (width * height)))
    bitmap = page.render(scale=scale)
    buffer = io.BytesIO()
    bitmap.to_pil().convert("RGB").save(buffer, format="JPEG", quality=88)
    buffer.seek(0)
    with pdf.PdfDocument.new() as output:
        sheet = output.new_page(width, height)
        image = pdf.PdfImage.new(output)
        image.load_jpeg(buffer, inline=True)
        image.set_matrix(pdf.PdfMatrix().scale(width, height))
        sheet.insert_obj(image)
        sheet.gen_content()
        output.save(target)


def extract(source, target, first, last, limit):
    with pdf.PdfDocument(source) as doc:
        if not 1 <= first <= last <= len(doc) <= 5000:
            raise ValueError("invalid page range")
        # Average size only guides the first attempt. Shared fonts and scans vary.
        estimate = max(1, 40_000_000 * len(doc) // os.stat(source).st_size)
        ceiling = min(last, first + 99)
        last = min(ceiling, first + estimate - 1)
        growing = True
        while True:
            with pdf.PdfDocument.new() as output:
                output.import_pages(doc, list(range(first - 1, last)))
                output.save(target)
            size = os.stat(target).st_size
            if size <= limit:
                if growing and last < ceiling and size < 20_000_000:
                    # A few large scans can skew the book-wide average. Probe a
                    # larger range, but never regrow after an oversized probe.
                    last = min(ceiling, first + (last - first + 1) * 2 - 1)
                    continue
                return last
            growing = False
            if last == first:
                flatten(doc, first - 1, target)
                if os.stat(target).st_size > limit:
                    raise ValueError("single page too large")
                return last
            last = (first + last) // 2


if __name__ == "__main__":
    if sys.platform.startswith("linux"):
        import resource
        resource.setrlimit(resource.RLIMIT_AS, (1536 << 20,) * 2)
        resource.setrlimit(resource.RLIMIT_FSIZE, (640 << 20,) * 2)
        resource.setrlimit(resource.RLIMIT_CPU, (60, 65))
    # The output contains private pages. Never follow an existing target in /tmp.
    os.close(os.open(sys.argv[2], os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600))
    print(extract(sys.argv[1], sys.argv[2], *map(int, sys.argv[3:])))
