#!/usr/bin/env bash
# End-to-end check of this repository with a real ThinkANV image: serve it on
# the default repository port, boot the image in QEMU, and install with the
# guest's own pkg. Needs a ThinkANV build (build/esp.img) and OVMF.
#
#   THINKANV=/path/to/thinkANV tools/e2e.sh
#
# It asserts the index, both installs, that the installed hello runs from
# /usr/bin, that the installed file list names the ink documentation, and that
# the containers carry the exec bit for their programs.
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=$PWD
THINKANV=${THINKANV:-../thinkANV}
[[ -d $THINKANV ]] || THINKANV=../ThinkANV
[[ -d $THINKANV ]] || { echo "no ThinkANV checkout at $THINKANV (set THINKANV=)" >&2; exit 1; }
IMG=$THINKANV/build/esp.img
[[ -f $IMG ]] || { echo "missing $IMG (build ThinkANV first)" >&2; exit 1; }
LOG=$REPO/.e2e-serial.log
MON=$REPO/.e2e-monitor.sock
VARS=$REPO/.e2e-vars.fd
rm -f "$LOG" "$MON" "$VARS"

python3 -m http.server 8123 --bind 127.0.0.1 --directory "$REPO" >/dev/null 2>&1 &
HTTP_PID=$!

# OVMF discovery is the ThinkANV tree's own script.
. "$THINKANV/scripts/ovmf.sh"
[[ -f ${OVMF_CODE:-} && -f ${OVMF_VARS:-} ]] || { echo "OVMF not found" >&2; exit 1; }
cp -f "$OVMF_VARS" "$VARS"

qemu-system-x86_64 \
  -machine q35 -m 512 \
  -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
  -drive if=pflash,format=raw,file="$VARS" \
  -drive if=virtio,format=raw,readonly=on,file="$IMG" \
  -device virtio-net-pci,netdev=n0 -netdev user,id=n0 \
  -display none -serial "file:$LOG" \
  -monitor "unix:$MON,server,nowait" &
QPID=$!

cleanup() {
  kill "$QPID" 2>/dev/null || true
  wait "$QPID" 2>/dev/null || true
  kill "$HTTP_PID" 2>/dev/null || true
  wait "$HTTP_PID" 2>/dev/null || true
  rm -f "$VARS" "$MON"
}
trap cleanup EXIT

serial_text() { [[ -f $LOG ]] && tr -d '\000' < "$LOG" 2>/dev/null || true; }

wait_for() {
  local needle=$1 limit=${2:-900} i=0
  while (( i < limit )); do
    if serial_text | grep -qF -e "$needle"; then return 0; fi
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

send_text() {
  python3 - "$MON" "$1" <<'PY'
import socket, sys, time
sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
deadline = time.time() + 30
while True:
    try:
        sock.connect(sys.argv[1]); break
    except OSError:
        if time.time() > deadline: raise
        time.sleep(0.1)
NAMES = {' ': 'spc', '\n': 'ret', '/': 'slash', '.': 'dot', '-': 'minus',
         ':': 'shift-semicolon', '_': 'shift-minus', '>': 'shift-dot'}
for ch in sys.argv[2]:
    sock.sendall(f"sendkey {NAMES.get(ch, ch)}\n".encode())
    time.sleep(0.04)
PY
}

fail=0
check() {
  if serial_text | grep -qF -e "$2"; then echo "  ok: $1"; else echo "  FAIL: $1 (wanted '$2')" >&2; fail=1; fi
}

echo "--- boot and log in"
wait_for "ThinkANV login:" 1800 || { echo "FAIL: no login prompt" >&2; serial_text | tail -40 >&2; exit 1; }
send_text $'\n'
wait_for "root@thinkanv" 1800 || { echo "FAIL: no shell" >&2; serial_text | tail -40 >&2; exit 1; }

echo "--- install from this repository"
# pkg's built-in default is the published repository; this run installs
# from the checkout, so it names the local server explicitly.
send_text $'echo repo http://10.0.2.2:8123 > /etc/pkg.conf\n'
sleep 1
send_text $'/bin/dhcp\n'
wait_for "dhcp: 10.0.2.15" 500 || { echo "FAIL: no lease" >&2; serial_text | tail -30 >&2; exit 1; }
send_text $'/bin/pkg update\n'
wait_for "pkg: index updated" 600 || { echo "FAIL: pkg update" >&2; serial_text | tail -30 >&2; exit 1; }
send_text $'/bin/pkg install ink\n'
wait_for "pkg: installed ink 0.1.0" 600 || { echo "FAIL: install ink" >&2; serial_text | tail -30 >&2; exit 1; }
send_text $'/bin/pkg install hello\n'
wait_for "pkg: installed hello 0.1.0" 600 || { echo "FAIL: install hello" >&2; serial_text | tail -30 >&2; exit 1; }
send_text $'/usr/bin/hello\n'
wait_for "hello from ring 3, pid" 400 || { echo "FAIL: running the installed binary" >&2; serial_text | tail -30 >&2; exit 1; }
send_text $'cat /var/lib/pkg/ink.list\n'
sleep 1

check "index came from the served repository" "pkg: index updated from http://10.0.2.2:8123 (2 packages"
check "the installed hello binary runs from /usr/bin" "hello from ring 3, pid"
check "ink's file list includes its documentation" "/usr/share/doc/ink/README.md"

# The containers must carry the exec bit their payloads have on disk.
if python3 - "$REPO" <<'PY'
import pathlib, struct, sys
root = pathlib.Path(sys.argv[1])
want = {"hello-0.1.0.apv": "bin/hello", "ink-0.1.0.apv": "bin/ink"}
for name, path in want.items():
    blob = (root / name).read_bytes()
    (count,) = struct.unpack_from("<I", blob, 4)
    off = 8
    for _ in range(count):
        (plen,) = struct.unpack_from("<H", blob, off); off += 2
        rel = blob[off:off + plen].decode(); off += plen
        (mode,) = struct.unpack_from("<H", blob, off)
        (size,) = struct.unpack_from("<I", blob, off + 2); off += 6 + size
        if rel == path:
            assert mode == 0o755, "%s %s is %o" % (name, rel, mode)
            break
    else:
        raise SystemExit("%s: %s is missing" % (name, path))
print("  ok: containers mark their programs 0755")
PY
then :; else echo "  FAIL: container modes" >&2; fail=1; fi

if (( fail )); then
  echo "--- serial tail" >&2
  serial_text | tail -40 >&2
  echo "PKGREPO-E2E: FAIL" >&2
  exit 1
fi
echo "PKGREPO-E2E: PASS"
