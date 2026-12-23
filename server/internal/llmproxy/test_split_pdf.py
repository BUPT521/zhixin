import tempfile
import unittest
from pathlib import Path

import pypdfium2 as pdf

from split_pdf import extract


class SplitPDFTest(unittest.TestCase):
    def test_shrink_and_resume_at_the_next_original_page(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "source.pdf"
            part = Path(directory) / "part.pdf"
            with pdf.PdfDocument.new() as doc:
                for number in range(1, 11):
                    doc.new_page(300 + number, 400).close()
                doc.save(source)
            original = source.read_bytes()
            # Use the actual size of a two-page subset, independent of PDFium version.
            extract(source, part, 2, 3, 48_000_000)
            budget = part.stat().st_size
            start = 2
            widths = []
            while start <= 9:
                end = extract(source, part, start, 9, budget)
                self.assertLessEqual(part.stat().st_size, budget)
                self.assertLessEqual(end - start + 1, 2)
                with pdf.PdfDocument(part) as result:
                    widths.extend(page.get_width() for page in result)
                start = end + 1
            self.assertEqual(widths, list(range(302, 310)))
            self.assertEqual(source.read_bytes(), original)
            with self.assertRaises(ValueError):
                extract(source, part, 10, 11, budget)

    def test_single_scan_is_rendered_only_in_the_subset(self):
        import io
        from random import Random
        from PIL import Image

        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "scan.pdf"
            part = Path(directory) / "part.pdf"
            data = io.BytesIO()
            pixels = Random(1).randbytes(1024 * 1024 * 3)
            Image.frombytes("RGB", (1024, 1024), pixels).save(data, "JPEG", quality=100)
            data.seek(0)
            with pdf.PdfDocument.new() as doc:
                page = doc.new_page(200, 200)
                image = pdf.PdfImage.new(doc)
                image.load_jpeg(data, inline=True)
                image.set_matrix(pdf.PdfMatrix().scale(200, 200))
                page.insert_obj(image)
                page.gen_content()
                doc.save(source)
            self.assertGreater(source.stat().st_size, 500_000)
            self.assertEqual(extract(source, part, 1, 1, 500_000), 1)
            self.assertLessEqual(part.stat().st_size, 500_000)
            with pdf.PdfDocument(part) as doc:
                self.assertEqual(doc[0].get_size(), (200, 200))
            with self.assertRaises(ValueError):
                extract(source, part, 1, 1, 10)
