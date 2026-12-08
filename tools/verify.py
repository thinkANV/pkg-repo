#!/usr/bin/env python3
"""Check every `index` line against the container it names.

Verifies the fields `pkg` relies on:

  - the container exists and its SHA-256 equals the index line;
  - the recorded size equals the sum of the container's payload sizes;
  - the container parses completely: `APV1`, the file count, every record, and
    no trailing bytes;
  - every path is relative, has no `..`, and no two records repeat;
  - every container in the directory is listed in the index.

Exits non-zero on the first batch of problems. Run from `tools/build-repo.sh`
or as `python3 tools/verify.py`.
"""
import hashlib
import pathlib
import struct
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
HEADER = "# thinkanv package index v1: name version depends size sha256 description"
problems = []


def parse_container(blob: bytes, label: str) -> int:
    if blob[:4] != b"APV1":
        problems.append("%s: not an APV1 container" % label)
        return 0
    if len(blob) < 8:
        problems.append("%s: truncated header" % label)
        return 0
    (count,) = struct.unpack_from("<I", blob, 4)
    off = 8
    total = 0
    seen = set()
    for _ in range(count):
        if off + 2 > len(blob):
            problems.append("%s: truncated path length" % label)
            return total
        (plen,) = struct.unpack_from("<H", blob, off)
        off += 2
        if off + plen > len(blob):
            problems.append("%s: truncated path" % label)
            return total
        path = blob[off:off + plen].decode("utf-8", "replace")
        off += plen
        if off + 6 > len(blob):
            problems.append("%s: truncated record for %s" % (label, path))
            return total
        (mode,) = struct.unpack_from("<H", blob, off)
        (size,) = struct.unpack_from("<I", blob, off + 2)
        off += 6
        if off + size > len(blob):
            problems.append("%s: %s runs past the container" % (label, path))
            return total
        off += size
        total += size
        if not path or path.startswith("/") or ".." in path.split("/"):
            problems.append("%s: bad path %r" % (label, path))
        if path in seen:
            problems.append("%s: duplicate path %r" % (label, path))
        seen.add(path)
        if mode & 0o6000:
            problems.append("%s: %s carries a setuid/setgid bit" % (label, path))
    if off != len(blob):
        problems.append("%s: %d trailing bytes" % (label, len(blob) - off))
    return total


def main() -> int:
    index = ROOT / "index"
    if not index.exists():
        print("verify: no index in %s" % ROOT)
        return 1
    lines = [ln for ln in index.read_text().splitlines()
             if ln.strip() and not ln.startswith("#")]
    if not lines:
        problems.append("index: no packages")
    listed = set()
    for line in lines:
        fields = line.split(None, 5)
        if len(fields) != 6:
            problems.append("index: expected 6 fields: %r" % line)
            continue
        name, version, depends, size, digest, description = fields
        label = "%s-%s" % (name, version)
        listed.add(label + ".apv")
        path = ROOT / (label + ".apv")
        if not path.exists():
            problems.append("index: %s is missing" % path.name)
            continue
        blob = path.read_bytes()
        actual = hashlib.sha256(blob).hexdigest()
        if actual != digest:
            problems.append("%s: sha256 %s, index says %s" % (path.name, actual, digest))
        payload = parse_container(blob, path.name)
        if payload != int(size):
            problems.append("%s: payload %d bytes, index says %s" % (path.name, payload, size))
        if not description.strip():
            problems.append("%s: empty description" % path.name)
        if depends != "-" and not all(depends.split(",")):
            problems.append("%s: malformed depends %r" % (path.name, depends))
        print("%-22s %7d bytes  %s" % (path.name, len(blob), actual[:16]))
    for path in sorted(ROOT.glob("*.apv")):
        if path.name not in listed:
            problems.append("%s: present but not in index" % path.name)
    if problems:
        for p in problems:
            print("verify: " + p, file=sys.stderr)
        return 1
    print("verify: %d package(s) OK" % len(lines))
    return 0


if __name__ == "__main__":
    sys.exit(main())
