# The terminal

`ink` talks to the kernel through three things: a termios on the console, a byte stream in each
direction, and one `ioctl` that asks how big the screen is. Everything you see in the editor is ANSI
text on that stream. This document is the contract between the editor and the console, in both
directions, plus the two properties of the console that shaped the design: it mirrors every byte to a
slow serial port, and it does not support a scrolling region.

## Raw mode

```c
struct anv_termios t = saved_tio;
t.lflag &= ~(ANV_ICANON | ANV_ECHO | ANV_ISIG);
t.c_cc[5] = 0;   /* VTIME */
t.c_cc[6] = 1;   /* VMIN  */
ioctl(0, TCSETS, &t);
```

| Flag | Cleared because |
|---|---|
| `ICANON` | the editor needs every keystroke immediately: no line buffering, no waiting for Enter, no tty-side line editing |
| `ECHO` | the editor draws its own cursor and its own text; a tty echo would print the characters a second time, unformatted |
| `ISIG` | `Ctrl+C` must not kill the editor mid-buffer. Raw mode turns the byte into an ordinary `0x03` that the editor ignores |

`VMIN = 1, VTIME = 0` means a blocking read returns as soon as one byte is available. `ink` never
relies on the block: `read_byte()` loops on `-EAGAIN` (`-11`) and `-EINTR` (`-4`) with
`sys_yield()`, so the same code works whether the tty blocks or not.

The saved termios is restored on every exit path, including a read error, and the screen is cleared
and homed first so the shell starts at the top of a blank console. If `TCGETS` fails (not a tty),
`raw_mode` returns without saving and `cooked_mode` restores zeros — a degenerate case that cannot
happen for a console-attached process, but which keeps the code branch-free of error paths it cannot
test.

## Geometry

```c
unsigned short ws[4];
ioctl(1, TIOCGWINSZ, ws);   /* ws[0] = rows, ws[1] = cols */
```

`TIOCGWINSZ` is answered from the framebuffer console's own geometry: `fb.width / 8` by
`fb.height / 16`, computed from the GOP mode the loader selected, capped by the kernel at
**240 columns × 68 rows**.

| Environment | GOP mode | Cells |
|---|---|---|
| QEMU + OVMF (the test harness and `make run`) | 1600×900 | **200 × 56** |
| 1280×800 panel | 1280×800 | 160 × 50 |
| 640×480 fallback | 640×480 | 80 × 30 |

`ink` accepts `rows > 2` and `cols > 8`, falls back to 24×80 otherwise (a pipe, a serial-only
console that never answers), and then clamps to its own maxima (`SCREEN_ROWS_MAX 200`,
`SCREEN_COLS_MAX 240`). The clamps exist because the screen shadow is a static array; they are never
reached on a real display.

## Output: the ANSI subset

`ink` emits five escape sequences in total, and nothing else:

| Sequence | Meaning | Used for |
|---|---|---|
| `ESC [ r ; c H` | absolute cursor address (1-based) | one per changed row, one for the status bar, one final cursor placement |
| `ESC [ 7 m` | reverse video on | the status bar |
| `ESC [ 0 m` | reset attributes | end of the status bar |
| `ESC [ 2 J` | clear the screen | the first frame and the exit path only |
| `ESC [ K` | erase from the cursor to the right margin | blanking the tail of a shortened row, and the command prompt |

No line feed is ever emitted, no carriage return, no backspace, no tab, no private modes
(`ESC [ ? 25 l` would be ignored by this console anyway), no colours, no scrolling region, and no
`ESC [ J` with any argument other than 2.

The console's interpreter (`fbcon_putc`) implements exactly `m`, `J`, `H`/`f`, `K` for CSI, and
`\n`, `\r`, `\b`, `\t` plus printable glyphs otherwise. Anything else after `ESC [` is discarded, and
an `ESC` followed by something that is not `[` is discarded entirely. That is why the editor can be
sure its escape sequences have the effect it expects — the list of things the console does is shorter
than the list of things it ignores.

SGR values the console understands, for reference: `0` reset, `1` bold, `7` inverse, `30`–`37` and
`90`–`97` foreground, `40`–`47` and `100`–`107` background. `ink` uses `7` and `0`.

## The serial mirror, and why it governs the design

`tty_write_vt` sends **every byte** the program writes to `fbcon_putc` and, when that VT is the active
one, also to `serial_putc(COM1)`:

```c
for (size_t i = 0; i < n; i++) {
    fbcon_putc(s[i]);
    if (!off) serial_putc(s[i]);
}
```

COM1 is programmed by `serial_init` with divisor 1 — **115200 baud, 8N1, 86.8 µs per byte** — and
`serial_putc` spins until the transmitter is empty before writing the next byte. Output is therefore
synchronous with the UART on the active console: a 1,000-byte frame delays the editor by 87 ms even
before the framebuffer has anything to say about it.

Two consequences the documentation and the tests both depend on:

1. **Drawing volume is latency.** [rendering.md](rendering.md) treats bytes as time. The old
   full repaint was ~11.3 KiB, almost a second per key; the diffed repaint is tens to hundreds.
2. **The serial log is a byte-exact recording of the screen.** `tests/qemu/ink-test.sh` reads it as
   text to check what the editor did, and counts it in bytes to check how much it drew.

The mirror is also why the editor works over a serial terminal: `tty_poll_sources` reads COM1 into the
active console and `tty_input_char` feeds the same ring the PS/2 keyboard feeds, so a VT100-compatible
terminal at 115200 8N1 is a full-fidelity `ink` display — arrows included, because the console's
sequences are the standard ones. On such a terminal the byte budget matters even more, which is why
the diff is not an optimization but the default.

## Virtual consoles

There are four VTs (`ANV_VT_COUNT`), switched with **Ctrl+Alt+F1 … F4**. The PS/2 decoder consumes
the key before the line discipline ever sees it, then `vt_switch` swaps the cell grid, cursor, SGR and
pending-escape state, repaints the target screen from its cells, and prints `vt: ttyN active`.

What this means for the editor:

* `ink` keeps running on its own VT while another is displayed, but its `read` blocks — the keyboard
  is fed to the *active* console — so no frames are produced and nothing changes behind its back.
* Writes to an inactive VT are painted into its cells with the framebuffer switched off
  (`fbcon_offscreen_enter` / `_leave`) and are **not** mirrored to serial, so a background console
  cannot interleave with the active one in the harness log.
* Switching back repaints the screen from the cells, which are the cells `ink` last wrote, and
  restores the saved console cursor. The shadow in the editor therefore still describes the screen:
  no invalidation is needed.
* A VT switch does not send a byte to the editor, and there is no resize event: `ink` reads the
  geometry once at startup and never again.

## Signals and interrupts

`ink` installs no handlers and expects none. Raw mode clears `ISIG`, so the keyboard cannot generate
`SIGINT` or `SIGTSTP`; the editor is single-threaded and preemption only ever happens while it is
inside a syscall, never while it is mutating `lines` or the shadow. The only interrupt that touches
the editor's data structures is the PS/2 one, and it writes to a ring the tty owns, not to anything
`ink` holds.
