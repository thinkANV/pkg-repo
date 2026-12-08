# Serving the repository

`pkg` only needs a URL that returns `index` and the `.apv` files byte for byte.
Static hosting is enough; nothing here executes.

## GitHub Pages over HTTPS

1. Push this directory to `https://github.com/thinkANV/pkg-repo`, with `index`
   and the `.apv` files at the repository root (that is where Pages serves from
   by default).
2. Repository Settings → Pages → Source: *Deploy from a branch*, branch `main`,
   folder `/ (root)`.
3. The site is `https://thinkanv.github.io/pkg-repo/`. The guest's configuration
   line is the same URL without the trailing slash:

   ```
   repo https://thinkanv.github.io/pkg-repo
   ```

`pkg` appends `/index` and `/<name>-<version>.apv`, so a trailing slash would
produce `//index`.

`pkg` speaks HTTP/1.0 and TLS 1.3 when the URL is `https://`. GitHub Pages
serves a certificate that chains to a public CA, which the ThinkANV image has
in `/etc/ssl/certs.pem` because the image build copies the host's CA bundle
there. If you serve from a private CA instead, either add that CA to the image
(`CA_BUNDLE_FILE=<pem> make`) or point the guest at a PEM file with
`SSL_CERT_FILE=/path/to/ca.pem`.

Pages caches aggressively and serves `index` with a generic content type. That
is fine for `pkg` — it reads the bytes — but after publishing a change, allow a
minute, and bump `version` rather than reusing a version for different content:
a stale cached `.apv` behind a new index would fail its checksum, which is the
safe outcome but a confusing one.

## Locally, for tests

The tests never use the built-in default (the Pages URL above). They write
`repo http://10.0.2.2:8123` to `/etc/pkg.conf`, the host loopback as QEMU's
user-mode network exposes it:

```
python3 -m http.server 8123 --bind 127.0.0.1 --directory pkg-repo
```

That is exactly what `make check-pkg` does with a generated repository. Any
static server works; there is no directory listing requirement and no
Content-Type requirement.

## What HTTPS does and does not buy

- HTTPS authenticates the server and protects the transfer.
- The SHA-256 in `index` protects the container at rest: `pkg install` verifies
  it before writing any file, so a truncated or corrupted download installs
  nothing.
- There is no package signature and no signed index. Whoever can replace
  `index` can point at any container of their choosing, and the guest will
  accept it. Treat write access to the hosting account as root on every
  installed machine, and keep the repository's history public so changes are
  visible.
