# Editing model

`ink` holds one buffer. It is a fixed table of fixed-size lines, edited in place, with no undo and no
allocator. This document defines the buffer, the cursor, every operation that mutates the buffer, and
exactly what happens at each limit.

## The buffer

```c
static char lines[MAX_LINES][MAX_COLS + 1];   /* [512][121] = 61,952 bytes */
static int nlines = 1;
```

* **One line per row of the table**, NUL-terminated, so `line_len(i)` is a bounded scan and no
  separate length array can fall out of sync with the text.
* **`nlines` is never zero.** An empty buffer is one empty line. Deleting the only line clears it
  (`delete_line` special-cases `nlines == 1`) rather than removing it, which keeps every
  `lines[0]` invariant true.
* **Edits shift bytes in place.** Inserting a character walks the tail right; deleting walks it left;
  opening a line walks the whole table down. The table is 62 KiB, so a line move is a memmove over
  at most 62 KiB — fast enough that the editor has no reason to complicate it.
* **A line is at most 120 characters** (`MAX_COLS`). The 121st byte is the terminator.

The table is why the editor has no `malloc`, no growth strategy, and no partial-failure paths in the
middle of an edit: every failure is detectable *before* anything moves.

## The cursor

```c
static int row;   /* 0 .. nlines-1 */
static int col;   /* 0 .. line_len(row) */
```

`col` may equal the line length — one past the last character — which is where the cursor sits after
`i` at the end of a line, after `A`, or after typing. This mirrors vim's rule and is the reason some
keys behave asymmetrically:

| Key | At `col == len` (one past the end) | Reason |
|---|---|---|
| `l` | does nothing (`col < line_len`) | there is no character to move onto |
| `x` | does nothing (`col >= len`) | there is no character to delete |
| `i` | inserts at the end | legal |
| `a` | stays (no room to step right) then inserts at the end | `a` only advances when `col < len` |
| `$` | moves to `len - 1`, or 0 on an empty line | `$` lands on the last character, not past it |
| `Esc` from insert | keeps the column unless it is past the line (which cannot happen here) | no "move left on exit" behaviour |

Horizontal movement in normal mode never wraps to the next line; `j`/`k` clamp `col` to the target
line's length, so moving down a column of ragged text lands on the end of short lines.

## Modes

```mermaid
stateDiagram-v2
    [*] --> Normal: ink [file]
    Normal --> Insert: i / a / A / I / o / O
    Insert --> Normal: Esc
    Normal --> Command: :
    Command --> Normal: Esc (cancel), Enter (execute)
    Command --> [*]: :q, :q!, :wq, :x
    Normal --> [*]: (only through command mode)
```

`insert_mode` is the only mode variable; command mode is a function that runs its own input loop and
returns 0 (continue) or 1 (quit). There is no "operator pending" state, which is why `dd`, `yy` and
`gg` are implemented as a blocking read of the *second* key rather than a state machine.

## Operations

### `insert_char(ch)`

Preconditions: `line_len < 120`. Otherwise `ink: line is full` and nothing happens.

Shifts `lines[row][col..len]` right by one, writes `ch` at `col`, `col++`, `dirty = 1`.

### `split_line()`

Used by Enter and by `o`/`O`. Precondition: `nlines < 512`, otherwise `ink: no room for another
line`.

Moves the tail of the current line (`col..len`) into a new line at `row + 1`, after shifting every
line from `row + 1` down by one. The cursor goes to the start of the new line.

### `join_line()`

Used by Backspace at column 0. Refuses if the joined line would exceed 120 characters
(`ink: line would be too long`); otherwise appends the current line to the previous one, removes the
current line from the table, and puts the cursor at the join point.

### `delete_char()`

Deletes the character under the cursor when `col < len`; otherwise does nothing. No message: `x` at
end of line is a no-op, not an error.

### `delete_line()`

Removes the current line and moves the cursor to column 0 of the line that took its place (or the
new last line). With a single line, it clears it instead. There is no message for the last line: an
empty buffer stays one empty line.

### `yank_line()` / `paste_line()`

There is exactly one register, `yank[121]`, holding one line's text.

* `yy` copies the current line (without its newline) and sets `yank_valid`.
* `p` inserts the yanked text as a **new line below the cursor** and moves the cursor to it.
* `p` with no yank does nothing. There is no character-wise paste, no `P`, and no numbered registers.

This differs from vim's character-wise default: in `ink`, `p` is always line-wise, because a line is
the only thing the register holds.

### Word motion (`w`, `b`)

Both use the space character as the only word separator — there are no word classes, so `a-b`, `a.b`
and `2+2` are single words.

* `w`: skip the current run of non-spaces, skip the run of spaces, land on the next non-space. At
  the end of a line it moves to column 0 of the next line. On the last line it does nothing.
* `b`: skip spaces leftwards, then skip non-spaces leftwards. It never crosses to the previous line.

## Loading a file

`open_file(path)` issues **one** `sys_read` of up to 65,535 bytes into a static buffer, then parses
it:

```c
for each byte:
  '\n'  -> terminate the line, advance to the next line (stop at MAX_LINES)
  '\r'  -> dropped (CRLF files load as LF files)
  else  -> kept, unless the line already has 120 characters
```

* A file that does not exist (or cannot be opened) leaves an **empty buffer with the requested name**
  — the vim "new file" behaviour. `:w` then creates it. There is no error message for this.
* A file larger than 64 KiB loads its first 64 KiB and shows `ink: file too large`.
* A file with more than 512 lines loads its first 512 and shows `ink: file has too many lines`.
* A line longer than 120 characters is **truncated** and *no message is shown*, because the message
  slot belongs to the loader's other limits and the parse loop cannot tell the user twice. This is
  the one silent data-loss path in the editor; see [limitations.md](limitations.md).
* A trailing newline produces a trailing empty line: `"a\n"` becomes `["a", ""]` — 2 lines. Saving
  writes line 0, a newline, then line 1 (empty), so the file round-trips to exactly `"a\n"`.

## Saving

```c
fd = open(filename, O_WRONLY | O_CREAT | O_TRUNC, 0644);
for each line: write it; if not the last line, write "\n"
```

* **No trailing newline after the last line** — unless the last line is empty, which produces one.
  Round-tripping is exact: see the table below.
* `dirty` is cleared and `ink: wrote the file` is set on success.
* No filename: `ink: no file name (:w <file>)`. Open failure: `ink: cannot write file`. Short write:
  `ink: write failed` (the file descriptor is closed in every path).
* Saving is not atomic: the file is truncated and rewritten in place. There is no temporary file, no
  backup, and no swap file.

### Round-trip table

| File on disk | Lines after load | Written back | Same? |
|---|---|---|---|
| *(missing)* | `[""]` | `""` | creates an empty file |
| `""` | `[""]` | `""` | yes |
| `"a"` | `["a"]` | `"a"` | yes |
| `"a\n"` | `["a", ""]` | `"a\n"` | yes |
| `"a\nb"` | `["a", "b"]` | `"a\nb"` | yes |
| `"a\r\nb\r\n"` | `["a", "b", ""]` | `"a\nb\n"` | line endings normalized |
| 130-character line | 120 characters | 120 characters | **truncated**, no message |
| 600 lines | first 512 | 512 lines | **truncated**, with a message |
| 70 KiB | first 64 KiB | first 64 KiB | **truncated**, with a message |
| no trailing newline | unchanged | unchanged | yes |

## What `dirty` means

`dirty` is a flag, not a comparison against the file. It is set by every mutating operation and
cleared by a successful save and by `:e`. Consequences:

* typing a character and deleting it again leaves the buffer dirty, and `:q` refuses;
* `:q!` is therefore the only way out of a buffer you have touched;
* there is no undo, so `:q!` is also the only way to abandon a change.

## Limits and where they bite

| Limit | Constant | Failure mode |
|---|---|---|
| 512 lines | `MAX_LINES` | `o`, `O`, Enter and `p` refuse with a message |
| 120 columns | `MAX_COLS` | typing refuses; opening truncates silently |
| 64 KiB | `MAX_FILE` | opening truncates with a message |
| 95-character name | `FILENAME_MAX` | `ink <name>` and `:e` truncate; `:w` too |
| 63-character command | `CMD_MAX` | further characters in `:` are dropped silently |

The line count, column count and file size are chosen so that the whole buffer, the file read buffer
and the screen shadow fit comfortably in the user program's `.bss` without an allocator: 62 KiB +
64 KiB + 48 KiB.
