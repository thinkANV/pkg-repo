# Internals

A map of [`ink.c`](https://github.com/viztini/thinkANV/blob/main/ink/ink.c) (the build compiles `../user/ink.c`; the two are identical) — about 970
lines, one translation unit, six sections. Read
this with the file open; the sections below follow the file's own order.

## Shape of the file

| Section | Contents |
|---|---|
| header comment | what the editor is, what it is not, and the raw-mode contract |
| configuration | the eight `#define`s that set every limit |
| state | the buffer, the cursor, the screen size, the termios |
| `--- terminal ---` | raw mode, byte input, geometry |
| `--- output ---` | the frame buffer and the emitters |
| `--- buffer ---` | line length, messages, load, save |
| `--- drawing ---` | the shadow, byte helpers, the status bar, `draw()` |
| `--- editing ---` | the ten operations on the line table |
| `--- commands ---` | command mode's own input loop and the command dispatch |
| input | `normal_key`, `insert_key`, `input_ready`, `get_key` |
| entry | `_start`, `ink_main` |

## Configuration

```c
#define MAX_LINES        512    /* lines in the table */
#define MAX_COLS         120    /* characters per line, excluding the NUL */
#define MAX_FILE         65535  /* bytes read from a file */
#define FILENAME_MAX     96     /* file name buffer, including the NUL */
#define CMD_MAX          64     /* command line buffer */
#define SCREEN_ROWS_MAX  200    /* shadow rows */
#define SCREEN_COLS_MAX  240    /* shadow columns, the kernel's own cap */
```

`message[128]` is not a `#define` but is the same kind of limit. Changing any of these changes the
`.bss` size linearly: `lines` is `MAX_LINES * (MAX_COLS + 1)`, `shown` is
`SCREEN_ROWS_MAX * SCREEN_COLS_MAX`, and the file read buffer inside `open_file` is `MAX_FILE + 1`.

## Terminal

**`raw_mode()`** — `TCGETS` into `saved_tio`, clears `ICANON|ECHO|ISIG`, sets `VMIN=1`/`VTIME=0`,
`TCSETS`. Returns silently if `TCGETS` fails.

**`cooked_mode()`** — `TCSETS` from `saved_tio`. Called on every exit path.

**`read_byte()`** — one byte from fd 0; on `-EAGAIN`/`-EINTR` it yields and retries, on anything else
it returns `-1`. This is the only place the editor blocks, and it never spins the CPU.

**`get_size()`** — `TIOCGWINSZ` on fd 1, accepts `rows > 2` and `cols > 8`, falls back to 24×80, then
clamps to the shadow maxima. Returns 0 for symmetry with the other helpers; the result is in the
globals.

## Output

**`oflush()`** — writes `outbuf[0..outlen)` through `sys_write(1, ...)`, looping over short writes
and yielding on `-EAGAIN`; resets `outlen`. One call per frame.

**`oput(s)` / `oputn(s, n)`** — append NUL-terminated / counted bytes, flushing first when the buffer
is full. `oputn` is what writes a changed row span, so it never looks for a terminator.

**`onum(v)`** — decimal, no `printf`. Handles negatives (unused, but the cursor math is easier to
trust with it).

**`set_cursor(r, c)`** — `ESC [ r+1 ; c+1 H`. The only cursor movement the editor emits.

## Buffer

**`line_len(i)`** — bounded scan for the terminator; the bound is `MAX_COLS`, so a corrupted line can
never run off the array.

**`set_message(s)`** — copies into `message`, truncating at 127 characters. Messages are drawn once
and cleared by `draw()`, never queued: the newest message wins.

**`open_file(path)`** — one `open` + one `read` of up to 65,535 bytes into a static buffer, then the
parse loop described in [editing-model.md](editing-model.md). Returns `-1` if the file cannot be
opened (with an empty buffer left behind), `0` otherwise. The 64 KiB buffer is `static` inside the
function: it is the largest object in the program and does not belong on a stack.

**`save_file()`** — `open(O_WRONLY|O_CREAT|O_TRUNC, 0644)`, one `write` per line, `"\n"` between
lines, `close`, `dirty = 0`, `ink: wrote the file`. Returns `-1` on any failure after setting a
message. Every failure path closes the descriptor.

## Drawing

**`bytes_fill` / `bytes_copy` / `bytes_differ`** — the shadow's only three primitives, written out
because the program has no libc. They take `int` counts, not `size_t`, to keep the call sites free of
casts under `-Wconversion`.

**Row addressing** is `set_cursor(r, first)`: the span is `want + first`, so the address has to name
the span's first column. (The first diffed version homed to column 1 and garbled every insertion
past column 0 — the buffer and the file stayed correct, so only a screen replay catches it; see
[testing.md](testing.md).)

**`build_status(out)`** — fills exactly `cols` characters: the message if there is one, else
`name`, ` [+]` when dirty, `  -- INSERT --` in insert mode, and `line:col` right-aligned one cell
from the edge. Every copy is bounds-checked against `cols`, so a tiny screen degrades by truncation
rather than overflow.

**`draw()`** — the frame: scroll corrections, the one-time clear, the per-row diff, the status bar,
the cursor, the flush. Fully described in [rendering.md](rendering.md).

## Editing

Ten functions, each of which does exactly one thing to `lines`/`nlines`/`row`/`col`/`dirty` and
reports limit failures through `set_message`: `insert_char`, `split_line`, `join_line`,
`delete_char`, `delete_line`, `yank_line`, `paste_line` (plus the register `yank`/`yank_valid`).
[editing-model.md](editing-model.md) has the preconditions and edge cases.

None of them touches the screen. That is the separation that makes the diffed repaint possible: the
model changes, then `draw()` works out what that means for the cells.

## Commands

**`command_mode()`** — invalidates the status shadow, then loops: address the bar, `ESC[K`, `:`, the
command so far, flush, read a byte. Enter executes, Esc cancels, Backspace edits, printable appends.
The dispatcher is a sequence of `u_strcmp`s on the trimmed command with two prefix matches for
`:w <file>` and `:e <file>`. Returns 1 to quit, 0 to continue.

The invalidation is the one place the drawing section's abstraction leaks: the prompt is drawn with
raw escapes, bypassing `draw()`, so the shadow has to be told that the bar is no longer what it
thinks. `bytes_fill(shown_status, SCREEN_COLS_MAX, '\0')` makes the next frame's comparison fail and
the whole bar is restated.

## Input

**`normal_key(ch, &quit)`** — a `switch` over the normal-mode bindings. The four arrow keys arrive as
`0x10`–`0x13`. `d`, `y`, `g` read the next byte inline (blocking) for their two-key forms. `:`
delegates to `command_mode` and sets `*quit` if it says so.

**`insert_key(ch)`** — Esc, Enter, Backspace/DEL, Tab, printable. Nothing else.

**`input_ready()`** — zero-timeout `poll` through `syscall3(7, &pfd, 1, 0)`, because the userland
header has no `poll` wrapper. Returns true when `POLLIN` is set.

**`get_key()`** — the Esc/arrow disambiguation described in [keymap.md](keymap.md).

## Entry

**`_start`** — naked: `argc` and `argv` off the incoming stack, `rsp` aligned to 16 for the SysV
call, `call ink_main`, `ud2` if it ever returns.

**`ink_main(argc, argv)`** — name setup, load, geometry, raw mode, first frame, the loop, then the
orderly exit: clear, flush, restore termios, `ink: left the editor`, `sys_exit(0)`.

## Syscalls used

| Call | Where | Why |
|---|---|---|
| `read(0, …)` | `read_byte` | keyboard / serial input |
| `write(1, …)` | `oflush`, `u_write` | the screen and the exit notice |
| `write(fd, …)` | `save_file` | the file |
| `open`/`open_mode` | `open_file`, `save_file` | the file |
| `close` | both | always, on every path |
| `ioctl(TCGETS/TCSETS)` | raw/cooked mode | the console |
| `ioctl(TIOCGWINSZ)` | `get_size` | the screen |
| `poll` via `syscall3(7, …)` | `input_ready` | Esc disambiguation |
| `yield` | `read_byte`, `oflush` | `-EAGAIN` retries |
| `exit(0)` | `ink_main` | always 0 |

No `mmap`, no `fork`, no `exec`, no signals, no time.

## Conventions

* **Errors are messages, not return codes**, at the user's level: an operation that cannot proceed
  sets `message` and leaves the buffer untouched. Return codes exist only between internal helpers.
* **Nothing is `assert`ed.** The build has no `assert`, and the invariants in
  [architecture.md](architecture.md) are maintained by construction, not checked.
* **No allocation, no recursion.** Every function has a small, fixed stack frame; `draw()`'s largest
  locals are two 240-byte line buffers.
* **`-Wall -Wextra -Werror -Wshadow -Wconversion`** are all clean, which is why the shadow helpers use
  `int` sizes and every narrowing cast is explicit.

## Where to change things

| Want to change | Touch |
|---|---|
| a limit | the `#define` block (and re-check the `.bss` budget) |
| a key binding | `normal_key` or `insert_key` |
| what the status bar says | `build_status` |
| how a frame is produced | `draw()` |
| a command | `command_mode`'s dispatcher |
| how files are read or written | `open_file`, `save_file` |
| the console contract | `kernel/drivers/console/fbcon.c` (and update [terminal.md](terminal.md)) |
