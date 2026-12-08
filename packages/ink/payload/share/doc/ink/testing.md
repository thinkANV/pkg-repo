# Testing

The editor is tested the way a user uses it: a real QEMU machine boots the real image, the test types
through the PS/2 keyboard path with QEMU's monitor, and assertions read the serial log — which is a
byte-exact record of everything the editor drew.

```sh
make check-ink
```

## What the test does

[`tests/qemu/ink-test.sh`](https://github.com/viztini/thinkANV/blob/main/tests/qemu/ink-test.sh):

1. Copies the OVMF variable store, boots `build/esp.img` as a virtio disk on `-machine q35` with
   `-display none`, `-serial file:build/serial-ink.log` and a monitor socket.
2. Waits for `ThinkANV login:`, presses Enter (an empty user name is root), waits for the
   `root@thinkanv` prompt.
3. Runs `ink /tmp/ink.txt`, `i`, types `hello from ink`, `Esc`.
4. **Measures the repaint**: records the serial log size, sends `0`, waits 0.8 s, records it again.
5. **Replays the screen** from the serial bytes and records what is on every row.
6. `:wq`, then `cat /tmp/ink.txt`.
7. Re-opens the file, types ` more`, `Esc`, `:q` (must be refused), `:q!`.
8. Re-opens it again, `dd`, `:wq`, `cat`.
9. Asserts on the serial text, on the replayed screen and on the byte count.

### Typing without a keyboard

`send_text` drives the QEMU monitor over its unix socket:

```
sendkey h
sendkey e
...
```

Each `sendkey` is a scancode injected into the emulated PS/2 controller, so the bytes take the same
path a human's keystrokes take: IRQ 1 → `ps2.c` → the tty ring → `read`. Nothing is faked at the
editor's API. Characters that need a shift or a name use the monitor's syntax (`shift-semicolon` for
`:`, `spc`, `ret`, `slash`, `dot`, `minus`), mapped in the script's `NAMES` table; each key is sent
60 ms apart so the console's serial mirror can keep up.

The consequence to remember when adding a test: **you type through a 115200-baud mirror**, so a
sequence of a hundred keystrokes with a full repaint each would take over a minute of wall clock.
The diffed repaint is what makes the current test fast enough to run on every change.

### Reading the screen

```bash
serial_text() { [[ -f $LOG ]] || return 0; tr -d '\000' < "$LOG" || true; }
wait_for() { ... grep -qF -e "$needle" ... }
```

The serial log contains NUL bytes (QEMU pads the file) and every escape sequence the editor
emitted, so `serial_text` strips NULs and the assertions grep for plain substrings that survive the
escapes: file contents on screen (`hello from ink`), message text (`unsaved changes`,
`ink: wrote the file`), the shell's `cat` output, and the exit notice (`ink: left the editor`).

Because the log is literally the byte stream, an assertion like "the text appears" also proves the
editor *drew* the text — there is no way to pass it by writing to a file.

## The assertions

| Check | Proves |
|---|---|
| `one cursor move repaints only part of the screen (N bytes)` | the frame after `0` is under 700 bytes — the flicker fix is alive |
| `the screen shows the typed line at column 1` | the frame stream, replayed into a grid, really contains `hello from ink` at row 1 |
| `the status bar names the file` | the bar is on the last row and holds `/tmp/ink.txt` |
| `ink saved the inserted text` | insert mode, line editing, and `:wq` all reached the file |
| `ink refused to quit with unsaved changes` | `dirty` tracking and the `:q` guard |
| `dd and :wq completed` | normal-mode line deletion and the save message |
| `ink left the editor cleanly` | termios restored and `sys_exit` reached |

### The screen replay

Before quitting, the test replays the byte stream from the editor's last `ESC[2J` into a grid — CSI H
addresses, `ESC[K` erases, printable bytes at the addressed cell — and asserts what is *on the
screen*, not what is in the buffer. This exists because a repaint bug is invisible to text
assertions: the first version of the diff wrote its changed span at column 1 regardless of where the
span started, which garbled every insertion past column 0 while the buffer, the file and every
grep-based check stayed perfectly correct. The replay caught it in one run.

It is also the closest thing to a pixel test the harness can do without a framebuffer dump: it checks
every cell the editor claims to have drawn, in the order it drew them.

### The 700-byte bound

The measured value on the test console (200×56) is **221 bytes**: the status bar (row address, SGR 7,
200 cells, SGR 0) plus the cursor address. 700 is the bound that:

* cannot be met by a full repaint — that is ~11,300 bytes;
* leaves room for a wider screen (a 240-cell bar costs 261) and for an extra row touch;
* fails loudly if a future change starts diffing the bar into more pieces than it needs to.

If the bound fails, the message prints the actual count, which is enough to tell "the diff broke"
(≈11,000) from "the bar is being written twice" (≈440).

## Running it

Requirements:

* `qemu-system-x86_64` with `q35` and virtio,
* `OVMF_CODE`/`OVMF_VARS` (the Makefile defaults to `/usr/share/edk2/ovmf/...`; on distros that ship
  the 4 MB split images, export `OVMF_CODE=/usr/share/edk2/x64/OVMF_CODE.4m.fd` and the matching
  `OVMF_VARS`),
* `python3` for the monitor client, `mtools` for the image (already needed by `make`),
* a built image: `make` first.

The log and monitor socket are left behind for inspection:

```bash
tr -d '\000' < build/serial-ink.log | less -R
```

`less -R` shows the escape sequences as they were written, which is the fastest way to see a frame
boundary.

> If the repository lives on a Windows filesystem through WSL, run QEMU against a copy on a native
> Linux filesystem (`rsync -a --exclude=build --exclude=.git <repo>/ ~/anv-local/`): QEMU on Windows
> cannot use the disk image while the Windows side holds it open.

## What the test does not cover

* **The flicker itself.** Flicker is a property of the framebuffer over time; the test asserts the
  *cause* (draw volume) and the resulting cell grid, not the pixels over time. A frame-to-frame pixel
  comparison would need a framebuffer dump, which the harness does not have (see
  [roadmap](roadmap.md)).
* **Scrolling.** The test file is one line; vertical scrolling and the `dd`-rewrites-the-screen case
  are not exercised.
* **The limits.** 512 lines, 120 columns, 64 KiB files and long names are untested; each is a
  message path, and each would need a generated fixture in the image.
* **`:e`, `:w <file>`, `:x`, `:quit`.** Only `:wq`, `:q`, `:q!` and `dd` are exercised.
* **Insert-mode edge cases.** Backspace at column 0 (join), Tab, and Enter-splitting are not typed.
* **Virtual consoles.** Switching away and back mid-edit.
* **The serial terminal.** `ink` over COM1 is documented but not tested.

## Manual checklist

For the visual half, on `make run`:

1. Open a 30-line file, hold a movement key: the screen must not flash, and the status bar must not
   blink.
2. Type in the middle of a long line: only that line and the bar change.
3. `dd` in the middle of the file: the rows below shift up in one frame.
4. `:w` on a clean buffer: `ink: wrote the file` appears on the bar and disappears on the next key.
5. Resize is not supported: the geometry is read once at startup, so do not expect the editor to
   reflow after a mode change.
6. `Ctrl+Alt+F2`, then `Ctrl+Alt+F1`: the editor's screen comes back intact and typing continues.

## Adding an assertion

Two patterns:

* **Text**: `send_text $'...'; sleep; check "what it proves" "expected substring"`. Keep the
  substring free of characters the console might split across a frame boundary — messages and file
  content are safe because they are written in one span; escape sequences are not.
* **Cost**: bracket a single key with `wc -c < "$LOG"` as the `0` measurement does, and assert a
  bound that is comfortably above the expected value but far below a full repaint. A single-key
  measurement must be followed by at least half a second of sleep, or the UART will still be
  draining.
