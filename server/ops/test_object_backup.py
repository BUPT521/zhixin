"""Check incremental backup and restore with an isolated key and in-memory bucket."""
import base64
import hashlib
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import object_backup as ob


class Bucket:
    bucket = "test"

    def __init__(self, objects, write=False):
        self.objects = objects
        self.write = write

    def copy(self, name, path):
        if self.write:
            self.objects[name] = path.read_bytes()
        else:
            path.write_bytes(self.objects[name])


class ObjectBackupTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.index = self.root / "index.gcm"
        key = self.root / "key"
        key.write_bytes(base64.b64encode(os.urandom(32)))
        config = patch.multiple(ob, INDEX=self.index, KEY=key)
        config.start()
        self.addCleanup(config.stop)
        self.data = b"example"
        self.digest = hashlib.sha256(self.data).hexdigest()
        self.name = "attachments/example/" + self.digest
        self.source = {self.name: self.data}
        self.rows = {self.name: (len(self.data), self.digest)}
        self.remote = {}

    def save(self, day):
        work = self.root / str(day)
        work.mkdir()
        dump = work / "db"
        dump.write_bytes(b"database")
        with patch.object(ob.time, "time", return_value=day * 86400):
            ob.snapshot(work, f"202601{day:02}030000", dump, self.rows,
                        Bucket(self.source), Bucket(self.remote, True))
        return ob.load_file(self.index, work)

    def test_incremental_restore_and_refresh(self):
        first = self.save(1)
        self.source.clear()
        second = self.save(2)
        self.assertEqual(first["items"], second["items"])
        self.assertEqual(len(self.remote), 3)
        ob.verify(self.root, second, self.rows, Bucket(self.remote))
        self.source[self.name] = self.data
        self.assertNotEqual(self.save(7)["items"], first["items"])

    def test_missing_record_or_wrong_digest_rejected(self):
        saved = self.save(1)
        saved["items"].clear()
        with self.assertRaisesRegex(ob.BackupError, "incomplete"):
            ob.verify(self.root, saved, self.rows, Bucket(self.remote))
        previous = self.index.read_bytes()
        self.source[self.name] = b"invalid"
        with self.assertRaisesRegex(ob.BackupError, "hash"):
            self.save(7)
        self.assertEqual(self.index.read_bytes(), previous)

    def test_damaged_ciphertext_fails_restore(self):
        saved = self.save(1)
        name = ob.PREFIX + saved["items"][self.name]["key"]
        self.remote[name] = self.remote[name][:-1]
        with self.assertRaises(ob.BackupError):
            ob.verify(self.root, saved, self.rows, Bucket(self.remote))

    def test_dropped_object_not_carried_forward(self):
        self.save(1)
        self.rows.clear()
        self.assertEqual(self.save(2)["items"], {})
