# Changelog

`ink` has no version number of its own; it ships with ThinkANV and changes when the image does. The
entries below are the editor's own history, newest first.

## 0.2.1 — the span was drawn at the wrong column

The diffed repaint addressed every changed row at column 1 and then wrote the span, which starts at
column `first`. Inserting anything past column 0 therefore shifted the row left and left the tail
stale: typing `more` into `hello from ink` showed `mhello`, `ohello`, `rhello` … on screen while the
buffer and the file on disk stayed correct — which is why every grep-based assertion passed.

Fixed by addressing the span's own first column (`set_cursor(r, first)`), and guarded by a new check
in `make check-ink` that replays the frame stream into a cell grid and asserts the visible text and
the status bar. Before/after, typing `n` at column 13 of a line:

| | Bytes on the serial line |
|---|---|
| buggy | `ESC[1;1Hn` — wipes the first cell |
| fixed | `ESC[1;13Hn` |

## 0.2 — flicker-free repaint

*The change that made the editor pleasant to use at a real console size.*

**Problem.** Every keystroke repainted the whole screen: `ESC[H`, then every text row with `ESC[K`
and `CR LF`, then the status bar in reverse video. At the test console's 200×56 cells that is
**~11.3 KiB per key**, mirrored byte-for-byte to COM1 at 115200 baud — roughly **0.98 s** of serial
time, 11,200 cell blits, and a visible flash of the entire framebuffer. The status bar blinked at
typing speed, and the block cursor was redrawn with every cell.

**Fix.**

| Change | Effect |
|---|---|
| a screen shadow, `shown[200][240]` + `shown_status[240]` | the editor knows what every cell of its screen contains |
| per-row diff: first and last changed column, one span written | a keystroke sends one character, not 200 |
| absolute row addressing instead of homing and line feeds | a repaint can never scroll the console |
| the changed span is padded with spaces, `ESC[K` only when the row shrank | no stale text, no overdraw |
| the status bar is only sent when its cells differ | steady bar |
| messages moved from the second-to-last text row to the status bar | a message no longer covers the last line of text |
| command mode invalidates the bar's shadow | the prompt and the bar cannot disagree |
| 4 KiB frame buffer, one `sys_write` per frame | the serial mirror sees frames |

**Measured** by `make check-ink` on the 200×56 console:

| Keystroke | Before | After |
|---|---|---|
| key that changes nothing | ~11,300 B | **7 B** |
| `0` (bar rewritten) | ~11,300 B | **221 B** |
| typing a character | ~11,300 B | ~230 B |
| `dd` on the first line | ~11,300 B | ~1.2 KiB for short lines, up to ~11 KiB for full-width ones (the rows below genuinely change) |

**Test.** The harness now measures the serial log around a single `0` and fails if a cursor move
costs 700 bytes or more, so the regression cannot come back unnoticed. It also no longer prints a
spurious "No such file or directory" when the serial log does not exist yet.

**Cost.** ~120 lines of code, 48 KiB of `.bss`, and a rule that the drawing code must never write the
last column of a row or emit a line feed.

## 0.1 — the editor

First version, added with the package manager and the M5/M6 status notes (commit `6ef3a52`,
2026-11-22).

* normal, insert and command modes, with `Esc` disambiguation by zero-timeout `poll`;
* `h j k l` and the four arrows; `0 $ w b gg G`;
* `i a A I o O`, Enter to split, Backspace to join, Tab as four spaces;
* `x`, `dd`, `yy`, `p`;
* `:w`, `:w <file>`, `:q`, `:q!`, `:wq`, `:x`, `:e <file>`, `:quit`;
* fixed line table (512 × 120), one-shot messages, a reverse-video status bar;
* raw-mode console, restored on every exit path;
* `make check-ink`: a QEMU test that types through the PS/2 path and asserts on the serial log.

## 0.2a — these documents

This `ink/` directory: the front page, architecture, rendering, editing model, commands, keys,
terminal contract, internals, testing, limitations, roadmap — plus `ink.c`, a verbatim copy of the
editor source, so the folder stands on its own. No code changes beyond the ones above.
