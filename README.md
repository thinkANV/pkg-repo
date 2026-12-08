# ThinkANV packages

The package repository for ThinkANV. `pkg` in the guest reads a plain-text
`index` and downloads one `.apv` container per package over HTTP or HTTPS;
nothing else is involved; no server code, no database, no signatures. This
repository is that directory, ready to serve.

```
index                 one line per package
hello-0.1.0.apv       one container per package
ink-0.1.0.apv
LICENSE               BSD 3-Clause
Makefile              make / make verify / make e2e
packages/             payload tree + metadata for each package
tools/mkpkg.py        builds one container and its index line
tools/build-repo.sh   repacks every package and regenerates index
tools/verify.py       checks every index line against its container
tools/e2e.sh          boots a ThinkANV image and installs from here
docs/FORMAT.md        the container and index format, exactly
docs/HOSTING.md       GitHub Pages, local serving, TLS and CA notes
```

## Use it from ThinkANV

This repository is published at **https://github.com/thinkANV/pkg-repo** and
served by GitHub Pages at **https://thinkanv.github.io/pkg-repo**. Point `pkg`
at it from a ThinkANV machine:

```
echo repo https://thinkanv.github.io/pkg-repo > /etc/pkg.conf
dhcp
pkg update
pkg search editor
pkg install ink
```

The URL has no trailing slash: `pkg` appends `/index` and `/<name>-<version>.apv`.

`/etc/pkg.conf` takes one `repo <url>` line. Without it `pkg` uses the published
repository above, so a machine with a route and a CA bundle installs from
GitHub Pages with no configuration at all. The QEMU suites do not rely on that
default: they write `repo http://10.0.2.2:8123` to `/etc/pkg.conf`, the host
loopback as QEMU's user-mode network exposes it, so a local
`python3 -m http.server 8123 --directory pkg-repo` is a working repository.

`pkg update` fetches `<repo>/index` into `/var/lib/pkg/index`, `pkg install`
downloads `<repo>/<name>-<version>.apv`, verifies its SHA-256 against the index
before unpacking anything, and installs the files under `/usr`. See ThinkANV's
`PACKAGES.md` for `pkg`'s own behaviour and `/var/lib/pkg` bookkeeping.

## First publish

The repository is already a git repository with one commit; to put it on GitHub:

```
git remote add origin https://github.com/thinkANV/pkg-repo
git push -u origin main
```

Then repository Settings → Pages → *Deploy from a branch*, branch `main`, folder
`/ (root)`. The `index` and `.apv` files are at the root, which is where Pages
serves them; `.nojekyll` keeps them byte-identical. `docs/HOSTING.md` has the
details, including TLS and caching.

Every later release is `make`, then commit `index` with the new `.apv`:

```
make            # repack all packages, rewrite index, verify
git add -A && git commit -m "Publish <name> <version>"
git push
```

## Publish a package

1. Put the files under `packages/<name>/payload/`, laid out as they should
   appear under `/usr`: `bin/foo`, `share/doc/foo/README`, …
2. Add `packages/<name>/package.conf`:

   ```sh
   name=foo
   version=0.1.0
   depends=-
   description="One line shown by pkg search"
   ```

   `depends` is `-` or a comma-separated list of package names; `pkg install`
   unpacks those first and refuses a missing name or a cycle.
3. Run `tools/build-repo.sh`. It repacks every package from its payload tree,
   rewrites `index`, and runs `tools/verify.py`.

Commit the payload, the `.apv` and the regenerated `index` together. Bump
`version` whenever the payload changes: the index is the only thing that names
a version, and `pkg install` fetches exactly `<name>-<version>.apv`.

Container paths install under `/usr` (`bin/ink` → `/usr/bin/ink`). Modes are
masked with `0777`, so a package cannot install a setuid binary. There are no
signatures: HTTPS protects the download in transit and the index checksum
protects it at rest, so serve this over TLS.

## The current packages

| Package | Version | Contents |
| --- | --- | --- |
| `hello` | 0.1.0 | `/usr/bin/hello`, the ring 3 hello program; prints one line and exits 42 |
| `ink` | 0.1.0 | `/usr/bin/ink`, the in-tree modal editor, with its README and command list under `/usr/share/doc/ink` |

Both binaries are the ones the ThinkANV build produces; `tools/build-repo.sh`
only repacks the payload trees, so this repository needs no kernel checkout to
rebuild its containers.

## Licensing

BSD 3-Clause. The full text is in `LICENSE`; it covers this repository's
tooling, documentation and published containers. The binaries inside the
containers are built from the ThinkANV source tree.
