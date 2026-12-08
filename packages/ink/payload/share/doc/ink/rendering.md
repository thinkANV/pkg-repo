# Rendering

This is the part of `ink` that most of its complexity budget went into, because the first version
worked and still felt broken: every keystroke flashed the whole screen and cost about a second of
latency at the test console's size. The fix is a screen shadow and a difference-based repaint. This
document is how it works, why each rule exists, and what it costs.

## The original algorithm, and why it flickered

```c
oput("\x1b[H");                          /* home */
for (int r = 0; r < text_rows; r++) {    /* every text row */
    ...write up to cols-1 characters...
    oput("\x1b[K\r\n");                  /* erase to EOL, next row */
}
oput("\x1b[7m"); ...status...; oput("\x1b[K\x1b[0m");
set_cursor(row - top, col - scroll_col);
oflush();
```

Three problems, all measurable:

1. **Volume.** At the test console's 200×56 cells, that is 55 rows × (199 cells + 6 bytes of
   `ESC[K`, CR, LF) ≈ **11.3 KiB per keystroke**. The console mirrors every byte to COM1 at 115200
   baud — 86.8 µs per byte — so each key press put **~0.98 s of UART time** in front of the next
   frame. Typing felt like the editor was thinking.
2. **Pixels.** Every cell was redrawn: 11,200 `draw_cell` calls, each an 8×16 blit, plus a
   `cursor_refresh` that redraws the cursor cell again. The framebuffer visibly flashed because it
   genuinely was being repainted, blank-then-filled, from the top.
3. **The status bar.** It was erased with `ESC[K` and rewritten in reverse video on every key, so the
   brightest element on the screen blinked at typing speed.

The editor was correct. It was repainting the truth from scratch 10 times a second.

## The model: the screen is a cache

`draw()` no longer decides what to put on the screen from the buffer alone. It computes what each row
*should* contain, compares that with what the row *does* contain (`shown`), and sends only the
difference:

```c
static char shown[SCREEN_ROWS_MAX][SCREEN_COLS_MAX];  /* 200 x 240 */
static char shown_status[SCREEN_COLS_MAX];            /* 240 */
static int shown_valid;   /* the shadow describes nothing */
static int need_clear;    /* the console must be cleared first */
```

Two rules make this safe:

* **A row with no differences is not touched at all** — not repainted, not erased, not even addressed.
* **A row with differences is rewritten only from its first changed column to its last**, with a
  single absolute cursor address in front.

Because the shadow is exact, a repaint of the same state is a no-op: pressing a key that changes
nothing emits one cursor address and nothing else.

## The frame, step by step

`draw()` in [`ink.c`](https://github.com/viztini/thinkANV/blob/main/ink/ink.c):

### 1. Vertical scroll

```c
if (row < top)                 top = row;
if (row >= top + text_rows)    top = row - text_rows + 1;
if (top < 0)                   top = 0;
```

`text_rows = rows - 1` — the last row belongs to the status bar. The window follows the cursor and
never scrolls further than it must, so moving one line past the bottom shifts the view by exactly one
line. A one-line shift changes every text row, and the diff will honestly rewrite them; there is no
faster path because `fbcon` has no scrolling region (see [terminal.md](terminal.md)).

### 2. Horizontal scroll

```c
if (col < scroll_col)                     scroll_col = col;
if (col >= scroll_col + cols - 6)         scroll_col = col - (cols - 6) + 1;
```

The cursor's own line scrolls horizontally when the cursor comes within six cells of the right
margin, leaving room to see what is being typed. Other lines always start at column 0 — the diff
handles the resulting row changes, and mixed offsets are visible but harmless. (This is a deliberate
simplification: per-line offsets would need a horizontal offset per buffer line and a horizontal
scroll that does not jump when the cursor moves to another line.)

### 3. The clear, once

```c
if (need_clear) { oput("\x1b[2J\x1b[H"); need_clear = 0; shown_valid = 0; }
if (shown_valid == 0) { /* fill shown and shown_status with spaces */ shown_valid = 1; }
```

The only clear in the program's life is the first frame's. After that the shadow is authoritative,
and clearing would only create work.

### 4. Each text row: build, compare, patch

```c
char want[SCREEN_COLS_MAX];               /* 240 bytes on the stack */
memset-to-spaces(want, cols);             /* via bytes_fill */
if (i < nlines) {
    len = line_len(i);
    start = (i == row) ? scroll_col : 0;
    show = min(len - start, cols - 1);    /* one cell is always left free */
    copy lines[i][start .. start+show) into want
}

first = first column where want[c] != shown[r][c]
last  = last  column where want[c] != shown[r][c]
if (first < 0) continue;                  /* identical: nothing to send */

set_cursor(r, first);                     /* ESC [ r+1 ; first+1 H */
oputn(want + first, last - first + 1);    /* the changed span, spaces included */
update shown[r][first..last]

if (the row used to have content past last + 1) {
    oput("\x1b[K");                       /* blank the tail */
    clear shown[r][last+1 .. cols)
}
```

Notes on each decision:

* **Padding with spaces** rather than tracking a length means the comparison is a plain byte compare
  and the screen always has exactly `cols` meaningful cells per row.
* **The changed span, not the whole row**, is written. Typing in the middle of a long line sends one
  character and a cursor address.
* **The address names the span's first column, not column 1.** The span is `want + first`, so
  addressing column 1 would draw it shifted left by `first` and leave the tail of the row stale.
  The first version of this code did exactly that: inserting anywhere but column 0 garbled the row,
  and the text-based tests could not see it because the buffer and the file were correct. See
  [testing.md](testing.md) for the screen replay that now guards it.
* **`cols - 1` cells maximum.** The last cell of a row is never written, so the console can never
  auto-advance off the right edge into a wrap, and the caret at end-of-line is visibly distinct from a
  character.
* **Erase-to-EOL only when needed.** `old_end` is the first column past the last non-space the shadow
  had; if the new content ends earlier, `ESC[K` clears the rest and the shadow is updated to match.
  Without this, deleting the tail of a line would leave the old text on screen.

### 5. The status row

```c
build_status(status);                                  /* exactly cols characters */
if (bytes_differ(status, shown_status, cols)) {
    memcpy(shown_status, status, cols);
    set_cursor(rows - 1, 0);
    oput("\x1b[7m"); oputn(status, cols); oput("\x1b[0m");
}
message[0] = '\0';
```

* The bar is rewritten **whole**, not diffed, because it is reverse video across its entire width:
  a partial span would leave the rest of the row in normal video, and the bar would visibly shrink.
  The cost is bounded and small — 221 bytes including addressing (arithmetic below).
* The whole bar is one string: the message when there is one, otherwise file name, dirty marker,
  mode and position. This is why a message no longer paints over the last text row (it used to) and
  no longer vanishes before the next frame can be composed.
* Messages last exactly one keystroke: `message[0] = '\0'` after the frame. `:w` on a clean buffer
  shows `ink: wrote the file` on the bar until the next key, which is the vim behaviour without the
  pause-for-Enter.
* The bar is only sent when its 200 cells differ, so pressing a key that changes nothing costs no bar
  traffic at all.

### 6. The cursor

```c
set_cursor(row - top, col - scroll_col);   /* ESC [ r ; c H */
```

One absolute address at the end of the frame, never during it. The console draws the caret by
inverting the cell under the cursor and un-inverting the previous cell in `cursor_refresh`, so
addressing the cursor is all the editor needs to do. There is no hide/show pair: every byte here is
mirrored to serial, and a hidden cursor would also have to be restored on the exit path.

### 7. Flush

`oflush()` writes the whole frame with as few `sys_write` calls as the 4 KiB buffer allows, retrying
`-EAGAIN` with `sys_yield()`.

## Costs, measured

The test console is 200 columns × 56 rows (1600×900, 8×16 font), so `cols = 200`, `text_rows = 55`,
status row 56.

| Operation | Bytes | Breakdown |
|---|---|---|
| key that changes nothing | **7** | `ESC[1;14H` — cursor only |
| `0` (cursor to column 1) | **221** | 8 + 4 + 200 + 3 + 6 (below) |
| typing one character mid-line | ~230 | row: 8 + 1; bar: 221; cursor: 6 |
| `yy` (no visible change at all) | **7** | cursor only |
| `dd` on the first line | ~1.2 KiB for short lines, up to ~11 KiB for full-width ones | 55 rows, each rewritten with its changed span |
| opening a 500-line file | ~11.3 KiB | first paint of every row |
| any key, before this change | ~11,300 | the whole screen |

The 221 for a cursor move that rewrites the bar:

```
ESC [ 5 6 ; 1 H      set_cursor(55, 0)             8 bytes
ESC [ 7 m            reverse video                4 bytes
status cells         exactly cols                 200 bytes
ESC [ 0 m            reset                        3 bytes
ESC [ 1 ; 1 H        cursor to row 1, col 1       6 bytes
                                                  ---------
                                                  221 bytes
```

`make check-ink` measures the `0` case from the serial log and fails the run at 700 bytes, which is
the narrowest bound that leaves room for a bigger `rows`/`cols` (the bar scales with `cols`: 240-wide
screens cost 261).

## Worked traces

### Pressing `0` at row 1, column 14, on a dirty 14-character line

1. `normal_key('0')` sets `col = 0`; nothing else changes.
2. `draw()`: vertical and horizontal scroll unchanged; row 0's content is identical, so it is skipped;
   the other 54 text rows are identical, skipped.
3. `build_status` produces `/tmp/ink.txt [+]` and the mode text on the left with `1:1`
   right-aligned, padded to 200 characters. That differs from the shadow (which ends `1:14`), so the
   bar is sent whole.
4. Cursor addressed to 1,1. Total: 221 bytes. The framebuffer touched two cells of the bar (the
   digits) and the cursor cells — the console redraws the bar cells it is given, so the visible cost
   is the bar, which is why it is fine at 221 and not at 11,300.

### Typing `x` at the end of a line

1. `insert_char` shifts the tail, writes the character, `col++`, `dirty = 1`.
2. Row diff: `first = last = col - 1`, so one character is sent at its own column.
3. The bar changes because the column number changed, and because `[+]` may be new.
4. Cursor. The old text row is untouched outside one cell.

### `dd` on a middle line

Every row below the deleted line now holds different text, so all of them are rewritten — but each
row is sent as the span that actually changed, not as a full row. For a screenful of short lines
that is about 20 bytes per row (~1.2 KiB); for lines that fill the width it approaches 200 bytes per
row (~11 KiB, and close to a second of serial time). This is the honest cost of a line-oriented
editor without a scroll region: editing the *last* line of the file is cheap, deleting near the top
of a screenful of long lines is the expensive case.

## Why a diff and not dirty flags

A dirty-line or dirty-cell flag would need every mutation to remember to set it, and the two hardest
bugs in this class — a message that appears and is never cleared, a mode indicator that changes
without the buffer changing — are exactly the cases a mutation-driven flag forgets. Comparing 200
bytes per row (11,000 byte comparisons per frame, a few microseconds) cannot forget: any change in the
desired screen content, whatever caused it, shows up as a difference. The shadow is a specification,
and `draw()` makes it true.

The trade-off is memory: 48 KiB of shadow for a 200×240 maximum screen. On this system that is
affordable — the buffer table is 62 KiB and the file read buffer 64 KiB — and it is statically
allocated, so it costs nothing at runtime.

## What can desynchronize the shadow

| Event | Effect | Handled? |
|---|---|---|
| startup | shadow is empty | `need_clear` + `shown_valid = 0` |
| VT switch away and back | console repaints from its own cells | yes — cells still match the shadow |
| `command_mode` prompt | writes `ESC[K:` + the typed command onto the bar in normal video | yes — `shown_status` is invalidated, so the next frame restates the bar |
| `:wq` exit clear | screen blanked, then the process exits | irrelevant — the next process owns the screen |
| another process writing to the same VT | console cursor moves, cells change | not handled; nothing else writes to the console while the editor is in the foreground |
| a signal interrupting mid-frame | frame split across two writes | not handled; raw mode disables `ISIG` and the editor takes no signals |

## Reproducing the measurements

`tests/qemu/ink-test.sh` does this between the insert and the save:

```bash
repaint_before=$(wc -c < "$LOG")
send_key 0
sleep 0.8
repaint_after=$(wc -c < "$LOG")
echo "--- one cursor move cost $((repaint_after - repaint_before)) bytes on the serial line"
```

`$LOG` is the QEMU serial file, which is a byte-for-byte record of everything the console drew. The
same trick measures any key: send it, wait, subtract. Eight hundred milliseconds is enough for the
UART to drain a 221-byte frame and far too little for the old 11 KiB one, which is itself a signal.

## Possible optimizations, not taken

* **Span-diff the status bar.** The bar is always reverse video, so after the first paint a partial
  span would be correct. It would cut a cursor move from 221 bytes to ~30. Not done because the code
  would need to reason about SGR state across frames; the current cost is small and the invariant
  ("the bar is exactly `cols` cells in reverse") is easier to keep true.
* **A scroll region.** `fbcon` would need `ESC [ top ; bottom r` and a fast row move. Then `dd` and
  vertical scrolling would cost one row, not 55.
* **Damage rectangles in the kernel.** The framebuffer could track a dirty box and blit once per
  frame, which would also speed up every other program's output.
* **Hardware cursor.** Not available through UEFI GOP after boot, and a software cursor already
  costs only two cells.
