#!/usr/bin/python3
"""Incremental encrypted object snapshots and isolated restore checks for PostgreSQL dumps."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import shutil
import subprocess
import sys
import tempfile
import time

OPS = Path(__file__).resolve().parent
ROOT = Path(os.getenv("ZHIXIN_BACKUP_DIR", "/opt/zhixin/backup"))
KEY = Path(os.getenv("ZHIXIN_BACKUP_KEY", "/etc/zhixin/backup.key"))
SOURCE = os.getenv("ZHIXIN_DB_NAME", "zhixin")
PREFIX = "db-backups/"
INDEX = ROOT / "objects-index.json.gcm"
# A weekly full refresh keeps every referenced object available until the next drill.
REUSE = 6 * 86400
ROWS = """SELECT 'attachments/'||user_id||'/'||sha256,size,sha256 FROM attachment WHERE ready
UNION ALL SELECT 'backups/'||user_id||'/'||id||'.zip',size,sha256 FROM backup ORDER BY 1"""
KEY_PATTERN = re.compile(r"(?:attachments/[a-zA-Z0-9_-]+/[a-f0-9]{64}|backups/[a-zA-Z0-9_-]+/[a-zA-Z0-9_-]+\.zip)")


class BackupError(Exception):
    pass


def require(ok, msg):
    if not ok:
        raise BackupError(msg)


def sha(path):
    with path.open("rb") as fp:
        digest = hashlib.sha256()
        for chunk in iter(lambda: fp.read(1024 * 1024), b""):
            digest.update(chunk)
        return digest.hexdigest()


def run(args, stdin=None, env=None):
    # Never print provider errors containing object keys, secrets or signed URLs.
    p = subprocess.run(args, stdin=stdin, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
    require(p.returncode == 0, Path(args[0]).name + " " + (args[1] if args[1] in ("ls", "cp", "api") else "operation") + " failed")
    return p.stdout.decode()


def pg(*args, stdin=None):
    user = os.getenv("ZHIXIN_PG_RUNAS", "postgres")
    return run((["runuser", "-u", user, "--"] if user else []) + list(args), stdin)


def crypt(source, target, decrypt=False):
    run([sys.executable, "-I", str(OPS / "backup_crypt.py"), "decrypt" if decrypt else "encrypt",
         str(KEY), str(source), str(target)])


class Bucket:
    def __init__(self, role):
        default = {"source": "api", "backup": "backup", "restore": "restore"}[role]
        file = Path(os.getenv(f"ZHIXIN_{role.upper()}_ENV", f"/etc/zhixin/{default}.env"))
        require(file.is_file() and not file.is_symlink() and not file.stat().st_mode & 0o077,
                f"{role} credentials missing or not private")
        cfg = {}
        for line in file.read_text().splitlines():
            if line.startswith("ZHIXIN_S3_") and "=" in line:
                k, v = line[10:].split("=", 1)
                if v:
                    cfg[k] = shlex.split(v)[0]
        self.endpoint = cfg["ENDPOINT"]
        self.region = cfg["REGION"]
        self.bucket = cfg["BUCKET"]
        self.env = dict(os.environ, OSS_ACCESS_KEY_ID=cfg["ACCESS_KEY"], OSS_ACCESS_KEY_SECRET=cfg["SECRET_KEY"])
        self.role = role

    def invoke(self, *args):
        return run([os.getenv("ZHIXIN_OSSUTIL", "/usr/local/bin/ossutil"), *args, "-e", self.endpoint,
                    "--region", self.region], env=self.env)

    def copy(self, name, path):
        url = "oss://" + self.bucket + "/" + name
        if self.role == "backup":
            require(name.startswith(PREFIX), "invalid destination")
            self.invoke("cp", str(path), url, "--part-size", "1100000000", "--force")
        else:
            require(name.startswith(PREFIX) if self.role == "restore" else KEY_PATTERN.fullmatch(name),
                    "invalid source")
            self.invoke("cp", url, str(path), "--force")


def load_file(src, work):
    path = work / "decoded.json"
    crypt(src, path, True)
    value = json.loads(path.read_bytes())
    path.unlink()
    return value


def load_rows(database):
    raw = pg("psql", "-XAt", "-v", "ON_ERROR_STOP=1", "-d", database, "-c", ROWS)
    data = {}
    for entry in raw.splitlines():
        key, size, digest = entry.split("|")
        require(KEY_PATTERN.fullmatch(key) and re.fullmatch("[0-9a-f]{64}", digest) and int(size) >= 0, "invalid inventory")
        data[key] = (int(size), digest)
    return data


def snapshot(work, stamp, dump, rows, source, writer):
    prior = load_file(INDEX, work) if INDEX.exists() else {}
    now = int(time.time())
    items, uploaded = {}, 0
    for key, (size, digest) in rows.items():
        record = prior.get("items", {}).get(key)
        if (record and record["sha"] == digest and record["size"] == size
                and 0 <= now - record["saved"] < REUSE and prior.get("destination") == writer.bucket):
            items[key] = record
            continue
        require(shutil.disk_usage(work).free > size * 3 + 128 * 1024**2, "low backup disk space")
        raw, enc, check = (work / n for n in ("raw", "encoded", "check"))
        source.copy(key, raw)
        require(raw.stat().st_size == size and sha(raw) == digest, "object length or hash mismatch")
        crypt(raw, enc)
        crypt(enc, check, True)
        require(sha(check) == digest, "object authentication failed")
        obj = "objects/" + secrets.token_hex(24) + ".gcm"
        writer.copy(PREFIX + obj, enc)
        items[key] = dict(sha=digest, size=size, saved=now, key=obj)
        uploaded += size
        for file in raw, enc, check:
            file.unlink()
    manifest = dict(stamp=stamp, dump=sha(dump), items=items, destination=writer.bucket)
    raw = work / "inventory.json"
    enc = work / "inventory.gcm"
    raw.write_text(json.dumps(manifest))
    crypt(raw, enc)
    require(load_file(enc, work) == manifest, "manifest authentication failed")
    writer.copy(PREFIX + f"inventory-{stamp}.gcm", enc)
    os.replace(enc, INDEX)
    print(f"encrypted snapshot {stamp}: {len(rows)} objects, {uploaded} new bytes", flush=True)


def verify(work, info, rows, reader):
    require(info["destination"] == reader.bucket, "wrong restore bucket")
    for key, (size, digest) in rows.items():
        rec = info["items"].get(key)
        require(rec and rec["size"] == size and rec["sha"] == digest and
                re.fullmatch(r"objects/[a-f0-9]{48}\.gcm", rec["key"]), "incomplete object manifest")
        require(shutil.disk_usage(work).free > size * 2 + 128 * 1024**2, "low restore disk space")
        enc, raw = work / "remote", work / "original"
        reader.copy(PREFIX + rec["key"], enc)
        crypt(enc, raw, True)
        require(raw.stat().st_size == size and sha(raw) == digest, "restore checksum failed")
        raw.unlink()
        enc.unlink()



def main(mode, stamp):
    os.umask(0o077)
    require(re.fullmatch("[0-9]{14}", stamp), "invalid backup stamp")
    with tempfile.TemporaryDirectory(dir=ROOT) as tmp:
        work = Path(tmp)
        name = f"zhixin-{stamp}.dump"
        if mode == "verify":
            reader = Bucket("restore")
            reader.copy(PREFIX + f"inventory-{stamp}.gcm", work / "manifest")
            info = load_file(work / "manifest", work)
            require(info["stamp"] == stamp, "wrong snapshot")
            reader.copy(PREFIX + name + ".gcm", work / "database.gcm")
            dump = work / name
            crypt(work / "database.gcm", dump, True)
            require(sha(dump) == info["dump"], "database hash mismatch")
        else:
            dump = ROOT / name
        tempdb = "zhixin_verify_" + stamp + "_" + secrets.token_hex(6)
        pg("createdb", "-T", "template0", tempdb)
        try:
            with dump.open("rb") as fp:
                pg("pg_restore", "--no-owner", "--no-privileges", "--exit-on-error", "-d", tempdb, stdin=fp)
            if mode == "verify":
                rows = load_rows(tempdb)
                require(rows.keys() == info["items"].keys(), "database and inventory differ")
                verify(work, info, rows, reader)
                run(["sh", str(OPS / "restore-filter.sh"), SOURCE, tempdb])
                require(pg("psql", "-XAt", "-d", tempdb, "-c", "select count(*) from server_install").strip() == "1",
                        "invalid install marker")
                print(f"verified {len(rows)} objects against isolated database", flush=True)
            else:
                snapshot(work, stamp, dump, load_rows(tempdb), Bucket("source"), Bucket("backup"))
        finally:
            pg("dropdb", tempdb)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["snapshot", "verify"])
    parser.add_argument("stamp")
    args = parser.parse_args()
    try:
        main(args.mode, args.stamp)
    except Exception as exc:
        # Only report whitelisted, application-generated messages.
        reason = str(exc) if isinstance(exc, BackupError) else type(exc).__name__
        print("object backup failed:", reason, file=sys.stderr)
        sys.exit(1)
