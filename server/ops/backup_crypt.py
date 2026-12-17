#!/usr/bin/python3
"""Authenticated off-site PostgreSQL dumps. Requires python3-cryptography."""

import argparse
import base64
import os
import tempfile
from pathlib import Path

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

MAGIC = b"zhixin-dump-v2\0"
TAG_SIZE = 16
SALT_SIZE = 32
NONCE_SIZE = 12
HEADER_SIZE = len(MAGIC) + SALT_SIZE + NONCE_SIZE


def transform(source, output, key, decrypt):
    if decrypt:
        header = source.read(HEADER_SIZE)
        if len(header) != HEADER_SIZE or not header.startswith(MAGIC):
            raise ValueError("invalid dump header")
        remaining = os.fstat(source.fileno()).st_size - HEADER_SIZE - TAG_SIZE
        if remaining < 0:
            raise ValueError("truncated dump")
    else:
        header = MAGIC + os.urandom(SALT_SIZE + NONCE_SIZE)
        remaining = os.fstat(source.fileno()).st_size
        output.write(header)

    salt = header[len(MAGIC):-NONCE_SIZE]
    derived = HKDF(algorithm=hashes.SHA256(), length=32, salt=salt, info=MAGIC).derive(key)
    cipher = Cipher(algorithms.AES(derived), modes.GCM(header[-NONCE_SIZE:]))
    ctx = cipher.decryptor() if decrypt else cipher.encryptor()
    ctx.authenticate_additional_data(header)
    while remaining:
        chunk = source.read(min(remaining, 1024 * 1024))
        if not chunk:
            raise ValueError("unexpected end of dump")
        remaining -= len(chunk)
        output.write(ctx.update(chunk))
    if decrypt:
        output.write(ctx.finalize_with_tag(source.read(TAG_SIZE)))
    else:
        output.write(ctx.finalize())
        output.write(ctx.tag)
    if source.read(1):
        raise ValueError("dump changed during processing")


def process(key_file, src, dst, decrypt):
    key = base64.b64decode(key_file.read_bytes().strip(), validate=True)
    if len(key) != 32:
        raise ValueError("expected a base64-encoded 32-byte random key")
    # Publish only after authentication and fsync. Never replace an existing dump.
    with src.open("rb") as source, tempfile.NamedTemporaryFile(dir=dst.parent) as temp:
        transform(source, temp, key, decrypt)
        temp.flush()
        os.fsync(temp.fileno())
        os.link(temp.name, dst)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("encrypt", "decrypt"))
    parser.add_argument("key", type=Path)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    try:
        process(args.key, args.source, args.destination, args.mode == "decrypt")
    except (InvalidTag, ValueError, OSError) as exc:
        parser.exit(1, f"backup: {type(exc).__name__}: {exc}\n")
