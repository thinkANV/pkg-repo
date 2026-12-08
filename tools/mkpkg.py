#!/usr/bin/env python3
"""Build a ThinkANV package repository entry.

A package is one .apv file:

    "APV1"                  magic
    u32                     file count
    repeated:
        u16                 path length
        path                relative path, '/'-separated, no '..'
        u16                 mode (0o755 for programs, 0o644 for data)
        u32                 size
        bytes               contents

and one line in `index`:

    name version depends size sha256 description

`depends` is '-' or a comma-separated list. Paths install under /usr, so the
container's "bin/ink" becomes /usr/bin/ink.

Usage:
    mkpkg.py --repo build/pkgrepo --name demo --version 0.1.0 \
             --description "A demo package" --dir build/pkgsrc
"""
import argparse
import hashlib
import pathlib
import struct
import sys


def build(root: pathlib.Path) -> tuple[bytes, int]:
    files = []
    for path in sorted(root.rglob("*")):
        if path.is_file():
            rel = path.relative_to(root).as_posix()
            executable = bool(path.stat().st_mode & 0o111) or rel.startswith("bin/")
            files.append((rel, 0o755 if executable else 0o644, path.read_bytes()))
    if not files:
        sys.exit("mkpkg.py: no files under %s" % root)

    out = bytearray(b"APV1")
    out += struct.pack("<I", len(files))
    total = 0
    for rel, mode, data in files:
        raw = rel.encode()
        if len(raw) > 0xFFFF:
            sys.exit("mkpkg.py: path too long: %s" % rel)
        if ".." in rel.split("/"):
            sys.exit("mkpkg.py: refusing a path with '..': %s" % rel)
        out += struct.pack("<H", len(raw))
        out += raw
        out += struct.pack("<H", mode)
        out += struct.pack("<I", len(data))
        out += data
        total += len(data)
    return bytes(out), total


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", required=True)
    ap.add_argument("--name", required=True)
    ap.add_argument("--version", default="0.1.0")
    ap.add_argument("--depends", default="-")
    ap.add_argument("--description", default="")
    ap.add_argument("--dir", required=True)
    args = ap.parse_args()

    blob, total = build(pathlib.Path(args.dir))
    repo = pathlib.Path(args.repo)
    repo.mkdir(parents=True, exist_ok=True)
    pkg_name = "%s-%s.apv" % (args.name, args.version)
    (repo / pkg_name).write_bytes(blob)

    digest = hashlib.sha256(blob).hexdigest()
    line = "%s %s %s %d %s %s\n" % (
        args.name, args.version, args.depends, total, digest, args.description)
    index = repo / "index"
    existing = []
    if index.exists():
        existing = [ln for ln in index.read_text().splitlines()
                    if ln.strip() and not ln.startswith("#")
                    and not ln.startswith(args.name + " ")]
    header = "# thinkanv package index v1: name version depends size sha256 description\n"
    index.write_text(header + "".join(ln + "\n" for ln in existing) + line)
    print("%s %d bytes, sha256 %s" % (pkg_name, len(blob), digest))


if __name__ == "__main__":
    main()
