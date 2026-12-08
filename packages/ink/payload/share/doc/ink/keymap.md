# Keys

Every binding, every mode, and what the editor does with the keys it does *not* bind.

## Normal mode

| Key | Bytes from the console | Action |
|---|---|---|
| `h` | `0x68` | left one column, stops at 0 |
| `l` | `0x6C` | right one column, stops at the line length |
| `j` | `0x6A` | down one line, clamping the column to that line's length |
| `k` | `0x6B` | up one line, clamping the column |
| Left arrow | `ESC [ D` → `0x11` | same as `h` |
| Right arrow | `ESC [ C` → `0x12` | same as `l` |
| Down arrow | `ESC [ B` → `0x13` | same as `j` |
| Up arrow | `ESC [ A` → `0x10` | same as `k` |
| `0` | `0x30` | column 0 |
| `$` | `0x24` | last character of the line (never past it) |
| `w` | `0x77` | next word (space-delimited), crossing to the next line at end of line |
| `b` | `0x62` | previous word, within this line only |
| `gg` | `0x67` `0x67` | first line, column 0 |
| `G` | `0x47` | last line, column 0 |
| `i` | `0x69` | insert mode at the cursor |
| `a` | `0x61` | insert mode after the cursor |
| `A` | `0x41` | insert mode at end of line |
| `I` | `0x49` | insert mode at column 0 |
| `o` | `0x6F` | open a new line below, insert mode |
| `O` | `0x4F` | open a new line above, insert mode |
| `x` | `0x78` | delete the character under the cursor |
| `dd` | `0x64` `0x64` | delete the current line |
| `yy` | `0x79` `0x79` | yank the current line |
| `p` | `0x70` | paste the yanked line below, cursor to it |
| `:` | `0x3A` | command mode |

The four arrow "keys" are private codes (`0x10`–`0x13`) so they can never collide with a byte a
keyboard could produce in normal mode. See [terminal.md](terminal.md) for the translation.

### Multi-key sequences block

`d`, `y` and `g` read the **next byte synchronously** and act only if it matches:

```c
case 'd':
    long next = read_byte();      /* blocks until a byte arrives */
    if (next == 'd') delete_line();
    break;
```

So:

* `d` then `d` deletes a line;
* `d` then anything else deletes nothing and **swallows that key** — `dx` types no `x`;
* `d` then `Esc` cancels the delete and consumes the Esc (in normal mode the Esc would have done
  nothing anyway);
* there is no operator-pending state, no count and no motion argument: `d$`, `d0`, `3dd` are all just
  the first `d` followed by a swallowed key.

This is the whole cost of not having a mode stack, and it is the first thing on the
[roadmap](roadmap.md).

## Insert mode

| Key | Bytes | Action |
|---|---|---|
| ASCII `0x20`–`0x7E` | — | insert at the cursor, shift the tail right |
| `Enter` | `0x0D` or `0x0A` | split the line at the cursor |
| `Backspace` | `0x7F` or `0x08` | delete the character before the cursor |
| `Backspace` at column 0 | — | join this line onto the previous one |
| `Tab` | `0x09` | insert four spaces (no tab stops, no real tabs) |
| `Esc` | `0x1B` | leave insert mode |

Everything else is ignored while in insert mode: bytes `0x00`–`0x1F` other than the four above, and
`0x7F` is handled (as Backspace) but any byte above `0x7E` is not inserted, because the buffer is
bytes and the console is CP437 — there is no UTF-8 handling anywhere in the editor.

There is no auto-indent, no bracket matching, no completion, and no insert-mode command keys: `Ctrl+W`
is not "delete word", it is a byte that is ignored.

## Command mode

| Key | Action |
|---|---|
| printable ASCII, space | append to the command (max 63 characters) |
| `Backspace`, `DEL` | delete the last character |
| `Enter` | execute |
| `Esc` | cancel |

See [commands.md](commands.md) for what the commands do.

## Esc, and how an arrow is told from a lone Esc

The console sends `ESC [ A` for Up and a bare `ESC` for the Esc key. A reader that just consumes the
next byte after an `ESC` would eat the `[` of every arrow, and a reader that waits for a follow-up
byte would make Esc feel stuck. `ink` resolves it with a zero-timeout `poll`:

```c
c = read_byte();
if (c != 0x1B) return c;             /* ordinary key */
if (!input_ready()) return 0x1B;     /* poll says nothing is waiting: it was Esc */
a = read_byte();
if (a != '[') return 0x1B;           /* ESC followed by something else */
b = read_byte();
switch (b) { 'A' -> up, 'B' -> down, 'C' -> right, 'D' -> left, default -> 0x1B }
```

The PS/2 driver pushes the three bytes of an arrow sequence in one interrupt, so by the time the
editor has read the `ESC`, the `[` is already in the tty ring and `poll` reports it. A human pressing
Esc cannot beat that window.

A consequence: `ESC [ 3 ~` (Delete) and `ESC [ H` / `ESC [ F` (Home, End) decode as a bare `Esc` in
insert mode — which is why Delete and Home do nothing useful. They are candidates for the roadmap.

## Keys with no binding

| Key | In normal mode | In insert mode |
|---|---|---|
| `u` (undo) | nothing | inserts `u` |
| `.` (repeat) | nothing | inserts `.` |
| `Ctrl+C` (`0x03`) | nothing | ignored |
| `Ctrl+Z` (`0x1A`) | nothing | ignored |
| `Delete` (`ESC [ 3 ~`) | nothing (decodes to Esc) | leaves insert mode |
| `Home` / `End` (`ESC [ H` / `F`) | nothing (decodes to Esc) | leaves insert mode |
| `PageUp` / `PageDown` | nothing | ignored |
| `Enter` `Tab` `Backspace` `Space` | nothing | see above |

`Ctrl+C` being inert is deliberate: raw mode clears `ISIG`, so the byte reaches the editor instead of
signalling the process, and the editor has no reason to treat it specially. There is no way to kill
`ink` from the keyboard other than `:q!` — which is a design statement, not an oversight: an editor
that can lose your buffer to a stray keystroke is worse than one that cannot.

## What is *not* a mode

There is no visual mode, no select, no replace mode, no operator-pending mode, and no ex range. If a
key is not in the tables above, nothing happens.
