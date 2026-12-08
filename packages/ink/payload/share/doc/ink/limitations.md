# Limitations

`ink` is a small editor and does not pretend otherwise. This is the complete list of what it cannot
do, split into the things that are missing on purpose and the things that will bite you.

## The one that can lose data

**A line longer than 120 characters is truncated when the file is opened, silently.** There is no
room in the line table for the rest, and the loader has a single message slot that its other limits
use. If the buffer is then saved, the truncated version is what reaches the disk.

Everything else that hits a limit either refuses the operation or says so — this one does not, and
it is the first thing to fix before trusting `ink` with a file you did not create in `ink`.

Related, and also silent: **a NUL byte in a file ends its line early**, because lines are C strings.
The bytes after the NUL are still on disk until the next save, and invisible to the editor. `ink` is
for text.

## Missing features

There is no:

| Missing | Means |
|---|---|
| undo / redo | a wrong `dd` is a wrong `dd`; `:q!` is the only recovery, and it discards everything |
| search | no `/`, no `?`, no `n`; scrolling is how you find things |
| visual mode / selection | no `v`, no `V`, no `Ctrl+V`; yank and delete are line-wise only |
| registers | one register, no `"a`, no clipboard |
| counts | no `3j`, no `5dd` |
| repeat | no `.` |
| word/line movement by paragraph, matching brackets, marks, jumps | none of it |
| character-wise yank/paste | `p` is always a whole line |
| auto-indent, completion, bracket matching | typing is typing |
| line numbers, syntax highlighting, a ruler | the bar shows `line:col` and nothing else |
| multiple buffers, windows, tabs | one file at a time; `:e` replaces the buffer |
| UTF-8 | ASCII in, ASCII out; see below |
| mouse, clipboard, menus | — |
| configuration, plugins, a `.vimrc` | every limit and binding is compiled in |
| swap file, backup, atomic save | a crash mid-save leaves a truncated file |
| read-only mode, `:w!`, `:e!` | `:w` writes if the filesystem lets it, `:e` always discards |
| `fsync` | a successful save survives the editor, not necessarily a power cut |

## Semantics that differ from vim

If you know vim, these are where muscle memory will betray you.

| Situation | vim | ink |
|---|---|---|
| `p` after `yy` | pastes below, cursor to the first non-blank | pastes below, cursor to column 0 |
| `p` after `x` | character-wise paste | still line-wise: the register only ever holds a line |
| `d` then a non-`d` | waits for a motion (`dw`, `d$`, `d0`) | deletes nothing and **swallows that key** |
| `Esc` from insert at end of line | cursor moves one character left | cursor stays at the end (column = length) |
| `$` | last character | last character (same) |
| `w`/`b` | word classes: punctuation is its own word | only spaces separate words; `a.b` is one word |
| `b` at the start of a line | wraps to the previous line | stays |
| `:x` on a clean buffer | does not write | writes anyway |
| `:e <file>` with unsaved changes | refuses (`E37`) | discards silently |
| `:` with a trailing space | fine | `ink: unknown command` |
| `:w other` then `:q` | warns (`E37`, the buffer differs from its file) | quits silently: the write cleared `dirty` |

## Limits and what you will actually see

| Limit | Value | What happens |
|---|---|---|
| lines | 512 | `o`, `O`, Enter and `p` refuse with `ink: no room for another line` |
| columns | 120 | typing refuses with `ink: line is full`; loading drops the tail of a longer line and says `ink: long line truncated to 120 columns` |
| file | 65,535 bytes | the first 64 KiB loads, with `ink: file too large` |
| file name | 95 chars | truncated in `ink <name>`, `:e` and `:w <file>` |
| command | 63 chars | extra characters are dropped without a message |
| screen | 200 × 240 | unreachable on real displays; the shadow's dimensions |
| message | 127 chars | truncated (no message is that long) |

The screen limits are the shadow arrays. At the test console's 200 columns, no line (max 120
characters) is wide enough to need horizontal scrolling; the six-cell margin and `scroll_col` exist
for 80-column screens, where a long line shows 79 characters at a time and the cursor's line follows
the cursor.

## Behaviour at the edges

* **`o` on the 512th line** sets `insert_mode` even though `split_line` refused, so the bar says
  `-- INSERT --` while typing goes onto the current line. Type `Esc` and open a new file.
* **`dd` near the top of a screenful of long lines** rewrites every row below, which the serial
  mirror turns into close to a second of latency at 115200 baud (short lines cost far less: about
  20 bytes per row). This is inherent to not having a scroll region.
* **The status bar is rewritten whole on any position change**, 221 bytes at 200 columns. A
  per-column diff would cut that to tens; see the [roadmap](roadmap.md).
* **Geometry is read once.** There is no resize handling; after a mode change the editor keeps
  drawing to the old size.
* **No word wrap.** A line longer than the screen is clipped at the right edge (except the cursor's
  line, which scrolls horizontally).
* **Tabs are not what they look like.** A tab typed in insert mode becomes four spaces. A tab *byte*
  in a loaded file is stored as one character but drawn by the console to the next 8-column stop, so
  the cursor column and the screen column can disagree on such lines; editing them shifts text
  relative to what you see.
* **Bytes above `0x7E`** in a loaded file are stored and drawn as CP437 glyphs. You cannot type them,
  and saving preserves them.
* **Exit status is always 0**, including `:q!` and a failed `:w` followed by `:q!`, so shell scripts
  cannot tell whether an edit was saved.
* **`ink` takes no arguments other than one file name.** A second argument is ignored.

## Not bugs, by design

These look like omissions and are decisions:

* **`Ctrl+C` does nothing.** Raw mode delivers it as a byte; the editor ignores it, so a stray
  `Ctrl+C` cannot lose a buffer. `:q!` is the way out.
* **No `q` shortcut without a colon.** Every exit is deliberate.
* **The screen is cleared on exit.** The shell gets a clean console rather than inheriting ink's last
  frame.
* **No scrolling region, no cursor hide/show, no colours.** The console supports exactly the escape
  sequences in [terminal.md](terminal.md), and the editor uses only those that it can rely on.
* **The file is read in one `read` call.** The in-tree VFS fills a regular-file read completely; a
  short read would be treated as end of file.
