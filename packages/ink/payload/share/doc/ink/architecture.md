# Architecture

`ink` is one C file with four sections — terminal, output, buffer, drawing — wrapped in a mode
dispatcher. This document follows a keystroke from the keyboard interrupt to the pixel, then lists the
state that survives between keystrokes and the invariants that state has to satisfy.

## The path of a keystroke

```mermaid
flowchart LR
  K["PS/2 keyboard<br/>IRQ 1"] --> R["ps2 ring buffer<br/>arrows become ESC [ A..D"]
  R --> T["tty line discipline<br/>raw: no canonical buffering, no echo"]
  T -->|"sys_read(0, &c, 1)"| G["get_key()<br/>ESC vs ESC-sequence"]
  G --> D{"insert_mode?"}
  D -->|"yes"| IK["insert_key()"]
  D -->|"no"| NK["normal_key()"]
  NK -->|": key"| CM["command_mode()<br/>own read loop"]
  IK --> B[("lines[512][121]")]
  NK --> B
  CM --> B
  B --> DR["draw()<br/>diff against shown[][]"]
  DR --> O["outbuf[4096]"]
  O -->|"sys_write(1, ...)"| E["tty echo()"]
  E -->|"int 10h"| F["fbcon_putc()<br/>cells, draw_cell, cursor_refresh"]
  E -->|"every byte"| S["serial_putc(COM1)<br/>115200 8N1, ~87 us/byte"]
```

### 1. Keyboard (`kernel/drivers/input/ps2.c`)

The PS/2 driver runs from IRQ 1, translates scancodes with a shift-aware table, and pushes bytes into
a ring buffer. Non-printing keys are turned into the ANSI sequences a terminal would send:

| Key | Bytes pushed |
|---|---|
| Up / Down / Right / Left | `ESC [ A` / `B` / `C` / `D` |
| Delete | `ESC [ 3 ~` |
| Home | `ESC [ H` |
| End | `ESC [ F` |

The whole sequence is pushed at once, so a reader that sees `ESC` can find the rest already waiting.

### 2. Line discipline (`kernel/drivers/console/tty.c`)

Each terminal owns an input ring (`in_buf`, `TTY_BUF` bytes) and a termios. In **canonical** mode the
tty edits a line, echoes it, and only hands it to `read` on Enter. `ink` puts the console in **raw**
mode (`ICANON`, `ECHO`, `ISIG` cleared, `VMIN = 1`, `VTIME = 0`), so:

* every byte is delivered as soon as it arrives — no line editing, no waiting for Enter,
* nothing is echoed by the tty (the editor draws what it wants, when it wants),
* `Ctrl+C` is the byte `0x03`, not a signal, and cannot kill the editor.

`read` from the tty pops one byte from the ring; with an empty ring it returns `-EAGAIN`, which `ink`
turns into `sys_yield()` and a retry.

### 3. The editor

`ink_main` loops: `get_key()` → dispatch on `insert_mode` → `draw()`. `get_key()` is where the
interesting translation happens:

```
read a byte
  not ESC        -> that byte
  ESC, poll(0) says nothing waiting -> ESC            (leave insert mode now)
  ESC '[' A/B/C/D -> 0x10 / 0x13 / 0x12 / 0x11        (private arrow codes)
  anything else   -> ESC
```

The poll is `syscall3(7, &pfd, 1, 0)` — a zero-timeout `poll` — so a lone Esc is recognized
immediately instead of after a timeout, which is what makes insert mode feel responsive.

### 4. Output

Everything the editor paints is appended to `outbuf[4096]` (with `oput`/`oputn`/`onum`) and flushed
once per frame by `oflush()`, which loops over short writes and yields on `-EAGAIN`. One `sys_write`
per frame means the serial mirror sees a frame, and the 4 KiB buffer is larger than any single
repaint the diff can produce (a full 200×56 paint is ~11 KiB only because that was the old,
whole-screen path; spans are per row).

### 5. The console (`kernel/drivers/console/fbcon.c`)

`fbcon_putc` is a small ANSI interpreter over a cell grid, 8×16 CP437 glyphs, 16 colours:

| Input | Effect |
|---|---|
| printable `0x20`–`0x7E` | draw the glyph in the current attribute at the cursor, advance |
| `\n` | column 0, next row; at the last row, `scroll()` (repaints every cell) |
| `\r` | column 0 |
| `\b` | back one cell, wrapping to the previous row |
| `\t` | advance to the next 8-column stop, filling with spaces |
| `ESC [ <rows> ; <cols> H` / `f` | absolute cursor address, clamped to the screen |
| `ESC [ <n> J` | `0` = erase to end of screen, anything else = clear the screen |
| `ESC [ <n> K` | erase from the cursor to the right margin |
| `ESC [ <n> m` | SGR: `0` reset, `7` inverse, `1` bold, 30–37/90–97 foreground, 40–47/100–107 background |

Anything else after `ESC [` is swallowed. There is no scrolling region, no cursor hide/show, and no
`ESC [ ? ...` private mode — which is why `ink` never uses them.

Every glyph is drawn twice over the cell: once as `draw_cell`, and once more by `cursor_refresh`
if the cell is under the block cursor (inverse video). Drawing a cell is an 8×16 pixel blit, so a
200×56 repaint is 11,200 cell blits (1.43 million pixel writes). That is the pixel cost the diff
eliminates.

### 6. Serial mirror (`kernel/drivers/serial.c`)

`echo` in the tty layer writes every console byte to COM1 as well, but only while the console is the
active VT. `serial_init` programs divisor 1 (`0x01, 0x00`), 8N1 — 115200 baud, 10 bits per byte,
**86.8 µs per byte**, and `serial_putc` spins on the transmitter-empty bit. The mirror is why the
editor's output budget is a latency budget, and why the tests can assert on draw volume.

### 7. Virtual consoles (`kernel/drivers/console/vt.c`)

There are four VTs; each keeps its own cell grid, cursor, SGR state and escape state. Switching
saves the state, repaints the target from its cells and resumes. The serial mirror follows the active
VT only, so switching away and back does not change the byte stream that the tests read. `ink` does
not know about VTs and does not need to: a switch repaints the cells, and the shadow still describes
them.

## Global state

Everything is `static`, single-threaded, and lives in `.bss`.

| Name | Type | Size | Meaning |
|---|---|---|---|
| `lines` | `char[512][121]` | 61,952 B | the buffer: NUL-terminated lines |
| `nlines` | `int` | | lines in use, always ≥ 1 |
| `row`, `col` | `int` | | cursor, 0-based, `col` may equal the line length |
| `top` | `int` | | first buffer line shown on screen |
| `dirty` | `int` | | buffer differs from the file |
| `insert_mode` | `int` | | mode flag (normal vs insert) |
| `filename` | `char[96]` | 96 B | name shown and written |
| `message` | `char[128]` | 128 B | one-shot status message |
| `rows`, `cols` | `int` | | screen size from `TIOCGWINSZ`, clamped |
| `saved_tio` | `anv_termios` | | the console state to restore on the way out |
| `outbuf`, `outlen` | `char[4096]` | 4,096 B | frame buffer |
| `shown` | `char[200][240]` | 48,000 B | shadow of the text rows |
| `shown_status` | `char[240]` | 240 B | shadow of the status row |
| `shown_valid`, `need_clear` | `int` | | shadow/clear flags |
| `scroll_col` | `int` | | first buffer column shown on the cursor's line |
| `yank`, `yank_valid` | `char[121]`, `int` | 121 B | the one yank register |

Plus `static char data[65536 + 1]` inside `open_file` — the file is read into one static buffer and
split into `lines` from there, which is the largest single object in the program.

`size build/user/ink.elf` reports 17,265 bytes of text, 12 of data and 180,285 of bss.

## Invariants

These hold at every point where `draw()` is called, and each one is depended on by something else:

1. **`1 ≤ nlines ≤ 512`, and every `lines[i]` is NUL-terminated within 121 bytes.**
   `line_len` needs no bounds check beyond `MAX_COLS`, and the loader guarantees the tail.
2. **`0 ≤ row < nlines`, `0 ≤ col ≤ line_len(row)`.** Normal mode lets the cursor sit one past the
   last character (as vim does); insert mode keeps it within the line.
3. **`top ≤ row < top + rows - 1`.** `draw()` corrects `top` before painting, so the cursor is always
   in a text row.
4. **`shown[r]` equals the cells of text row `r`, `shown_status` equals the cells of the status row** —
   except for the columns that no repaint has had a reason to touch, which are spaces on both sides.
5. **`shown_valid == 0` means "the shadow describes nothing"; `need_clear == 1` means the console must
   be sent `ESC [ 2 J` first.** Both are set on startup; only `need_clear` is set again (on no other
   path — the editor never re-clears while running).
6. **The editor is the only writer on its screen.** A `kprintf` to the same VT from another process
   would move the console cursor behind the shadow's back; nothing in the OS does that while the
   editor owns the console.

## Startup and shutdown

```
ink_main:
  filename[0] = 0; lines[0][0] = 0
  if argc > 1: copy argv[1] to filename; open_file(filename)
  get_size()            ioctl(1, TIOCGWINSZ) -> rows, cols, clamped
  raw_mode()            ioctl(0, TCGETS) then TCSETS with ICANON|ECHO|ISIG cleared
  need_clear = 1; draw()  first frame: clear, paint every non-blank cell, place cursor
  loop:
    ch = get_key()
    if ch < 0: break                 (read error ends the session)
    insert_mode ? insert_key(ch) : normal_key(ch, &quit)
    if !quit: draw()
  oput("\x1b[2J\x1b[H"); oflush()    leave a clean screen for the shell
  cooked_mode()                      restore the saved termios
  u_write("ink: left the editor\n")  the marker check-ink looks for
  sys_exit(0)
```

`:wq` is the one path that draws *and* quits: `command_mode` calls `save_file`, then `draw()` so the
`ink: wrote the file` message is on the screen before the exit clear, then returns "quit".

## Why freestanding

`ink` is built with the repo's user-program rules and linked with `user/link.ld` at the ABI's user
address. It has no libc, so it provides its own entry point:

```c
__attribute__((naked, noreturn)) void _start(void) {
    __asm__ volatile("movq (%rsp), %rdi\n"     /* argc */
                     "leaq 8(%rsp), %rsi\n"    /* argv */
                     "andq $-16, %rsp\n"       /* SysV stack alignment */
                     "call ink_main\n"
                     "ud2\n");
}
```

and the three byte helpers the screen shadow needs — `bytes_fill`, `bytes_copy`, `bytes_differ` —
because `memset`/`memcpy`/`memcmp` do not exist in the image. String comparison comes from
`u_strcmp` in [`user/anv_user.h`](https://github.com/viztini/thinkANV/blob/main/user/anv_user.h), which is header-only `static inline` and used
by the command parser.

The payoff is a binary with no relocation against a runtime, which is why the editor fits in the
initramfs and starts instantly.
