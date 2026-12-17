import base64
import os
import tempfile
import unittest
from pathlib import Path

from cryptography.exceptions import InvalidTag

from backup_crypt import process


class BackupTest(unittest.TestCase):
    def test_authentication_before_publication(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            key, src, enc, dst = [root / n for n in ("key", "src", "enc", "dst")]
            key.write_bytes(base64.b64encode(os.urandom(32)) + b"\n")
            src.write_bytes(os.urandom(1024 * 1024 + 3))
            process(key, src, enc, False)
            process(key, enc, dst, True)
            self.assertEqual(dst.read_bytes(), src.read_bytes())
            with self.assertRaises(FileExistsError):
                process(key, enc, dst, True)
            dst.unlink()
            raw = enc.read_bytes()
            for bad in (raw[:10], raw[:-1], raw + b"x", raw[:100] + bytes([raw[100] ^ 1]) + raw[101:]):
                enc.write_bytes(bad)
                with self.assertRaises((InvalidTag, ValueError)):
                    process(key, enc, dst, True)
                self.assertFalse(dst.exists())
            enc.write_bytes(raw)
            key.write_bytes(base64.b64encode(os.urandom(32)))
            with self.assertRaises(InvalidTag):
                process(key, enc, dst, True)
            self.assertFalse(dst.exists())


if __name__ == "__main__":
    unittest.main()
