# Repository and container format

This is the format both `pkg` and `tools/mkpkg.py` implement. Anything that
writes these two things correctly is a ThinkANV package repository.

## Directory layout

```
index                     one line per package
<name>-<version>.apv      one container per package
```

`pkg` fetches exactly `<repo>/index` and `<repo>/<name>-<version>.apv`. Other
files in the directory are ignored, so documentation and tooling can live
beside the packages (as they do here).

## `index`

Plain text, one package per line. `#` starts a comment line; the header line
`mkpkg.py` writes is one. Every other line is six fields separated by spaces:

```
name version depends size sha256 description
```

- `name` — lower case, no spaces, unique. `mkpkg.py` replaces an existing line
  for the same name, so a rebuild never leaves two entries for one package.
- `version` — `MAJOR.MINOR.PATCH` by convention; `pkg` compares it as a string
  and uses it verbatim in the file name.
- `depends` — `-` for none, otherwise a comma-separated list of names that must
  be unpacked before this package. `pkg install` resolves this depth-first from
  the index before it downloads anything, treats an already-installed package
  as satisfied, and stops on a missing name or a cycle with no files written.
- `size` — total file bytes in the container (the sum of the payload sizes, not
  the container size).
- `sha256` — SHA-256 of the whole `.apv` file, lower-case hex. `pkg install`
  verifies it before unpacking; a mismatch writes nothing.
- `description` — the rest of the line, shown by `pkg search`.

## `.apv` container

Little-endian, uncompressed:

```
offset  size  contents
0       4     "APV1"
4       4     u32 file count
        ...   repeated file records:
                u16  path length
                ...  path, '/' separated, relative to /usr, no ".."
                u16  mode (0o755 for programs, 0o644 for data)
                u32  size
                ...  contents
```

Details that matter:

- Paths are relative to `/usr`. `bin/ink` installs as `/usr/bin/ink`;
  `share/doc/ink/README` installs as `/usr/share/doc/ink/README`.
- Paths must have no `..` component, must not be absolute, and must fit in a
  `u16`; `mkpkg.py` refuses anything else.
- Modes are masked with `0777` on install, so the setuid and setgid bits are
  dropped even if a container carries them.
- No compression, no trailing metadata, no per-file checksum: the SHA-256 in
  `index` covers the whole file.
- Files are written in sorted path order, so a given payload tree always
  produces the same bytes and the same checksum.

## Building one container

```
python3 tools/mkpkg.py --repo . --name ink --version 0.1.0 \
    --depends - --description "ink, the in-tree modal text editor" \
    --dir packages/ink/payload
```

`--dir` is the payload root, laid out as it should appear under `/usr`. The
script appends the index line (or replaces the line for that name) and prints
the container's byte length and checksum. `tools/build-repo.sh` runs it for
every package under `packages/` and then verifies the result.
