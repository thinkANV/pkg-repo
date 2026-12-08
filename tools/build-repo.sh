#!/usr/bin/env bash
# Repack every package under packages/<name>/payload into <name>-<version>.apv
# at the repository root, regenerate index, then verify the result.
#
# Each package is described by packages/<name>/package.conf:
#
#   name=hello
#   version=0.1.0
#   depends=-
#   description="The ring 3 hello program"
#
# The container is built from the payload tree only, so this repository needs no
# ThinkANV checkout: drop a new binary under payload/bin and run this.
set -euo pipefail
cd "$(dirname "$0")/.."

python3 tools/mkpkg.py --help >/dev/null

# Start from an empty index: mkpkg.py appends, and a package removed here must
# disappear from the index rather than linger with a dead checksum.
find . -maxdepth 1 -name '*.apv' -delete
: > index

for conf in packages/*/package.conf; do
  name= version= depends=- description=
  # shellcheck disable=SC1090
  . "$conf"
  dir=${conf%/package.conf}/payload
  if [[ -z $name || -z $version ]]; then
    echo "build-repo: $conf needs name and version" >&2
    exit 1
  fi
  if [[ ! -d $dir ]]; then
    echo "build-repo: $dir is missing" >&2
    exit 1
  fi
  python3 tools/mkpkg.py --repo . --name "$name" --version "$version" \
    --depends "$depends" --description "$description" --dir "$dir"
done

python3 tools/verify.py
echo "build-repo: index and containers up to date"
