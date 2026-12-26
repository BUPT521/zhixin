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

    def prepare_restore(self, data):
        self.save(1)
        dump = self.root / "1" / "db"
        dump.write_bytes(data)
        encrypted = self.root / "dump.gcm"
        ob.crypt(dump, encrypted)
        self.remote[ob.PREFIX + "zhixin-20260101030000.dump.gcm"] = encrypted.read_bytes()
        self.addCleanup(os.umask, os.umask(0o077))
        self.enterContext(patch.object(ob, "ROOT", self.root))
        self.enterContext(patch.object(ob, "Bucket", return_value=Bucket(self.remote)))

    def test_restore_rejects_mismatched_database_before_creating_temporary_db(self):
        self.prepare_restore(b"other snapshot")
        with patch.object(ob, "pg") as pg:
            with self.assertRaisesRegex(ob.BackupError, "database hash mismatch"):
                ob.main("verify", "20260101030000")
            pg.assert_not_called()

    def test_restore_removes_temporary_db_when_database_and_inventory_differ(self):
        self.prepare_restore(b"database")
        before = set(self.root.iterdir())
        with patch.object(ob, "pg") as pg, patch.object(ob, "load_rows", return_value={}):
            with self.assertRaisesRegex(ob.BackupError, "database and inventory differ"):
                ob.main("verify", "20260101030000")
            calls = pg.call_args_list
            self.assertEqual([c.args[0] for c in calls], ["createdb", "pg_restore", "dropdb"])
            db = calls[0].args[-1]
            self.assertTrue(db.startswith("zhixin_verify_"))
            self.assertEqual(calls[1].args[-1], db)
            self.assertEqual(calls[2].args, ("dropdb", db))
        self.assertEqual(set(self.root.iterdir()), before)
