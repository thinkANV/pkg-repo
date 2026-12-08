# Commands

Command mode is entered with `:` from normal mode. The prompt takes over the status row:

```
:wq▏
```

and the editor reads a line of input itself, outside the normal key loop.

## The prompt

| Key | Effect |
|---|---|
| printable ASCII, space | appended (up to 63 characters; further input is dropped silently) |
| `Backspace`, `DEL` | remove the last character |
| `Enter` (`\r` or `\n`) | execute |
| `Esc` | cancel, return to normal mode, no message |

The prompt is repainted on every keystroke as `ESC[K` + `:` + the command so far, on the last screen
row, in normal video. Because that overwrites the status bar, the bar's shadow is invalidated and the
next frame restores it.

## Parsing

```
1. skip leading spaces
2. compare the remainder with each command, exactly
3. :w and :e additionally accept " " + a file name
```

There is no trailing-space tolerance: `:wq ` (with a space) is *not* `:wq` and produces
`ink: unknown command`. There are no abbreviations, ranges, `!` filters, or arguments other than the
file names of `:w` and `:e`.

## Commands

| Command | Does | On success | On failure |
|---|---|---|---|
| `:q` | quit if clean | exits the editor | `ink: unsaved changes (:q!)` and stays |
| `:quit` | same as `:q` | exits | same |
| `:q!` | quit, discarding changes | exits immediately | — |
| `:w` | write the current file | `ink: wrote the file` | `ink: no file name (:w <file>)` if the buffer has no name, `ink: cannot write file`, `ink: write failed` |
| `:w <file>` | set the name to `<file>`, then write | `ink: wrote the file` | as above; the name change sticks even if the write fails |
| `:wq` | write, then quit | shows `ink: wrote the file` for one frame, exits | stays in the editor with the error |
| `:x` | same as `:wq` | as above | as above |
| `:e <file>` | replace the buffer with `<file>` | the buffer is reloaded, cursor at 1:1, `dirty = 0` | a missing file leaves an empty buffer with that name (no message) |
| anything else | — | — | `ink: unknown command` |

Notes that matter in daily use:

* **`:e` discards unsaved changes without asking.** There is no `:e!` because there is no protection
  to override. `dirty` is reset by `:e`, so a `:q` after `:e` will *not* warn about the buffer you
  just threw away.
* **`:x` always writes**, even when the buffer is clean, unlike vim. The difference is invisible
  except in the file's modification time and the `wrote the file` message.
* **`:w <file>` renames the buffer.** Subsequent `:w` writes to the new name. There is no
  "write a copy and keep editing this file" form.
* **`:wq` draws before it quits** so the save message is visible, then the exit path clears the
  screen — under QEMU you will see it flash for a frame.
* **`:q` on a clean buffer** exits without touching the file. `dirty` is set by every edit, not
  compared to disk, so typing and undoing by hand still counts as dirty.

## Message table

Every message the editor can show, and where it comes from. Messages appear on the status bar for
exactly one keystroke.

| Message | Source |
|---|---|
| `ink: file too large` | `open_file`: 65,535 bytes read without reaching end of file |
| `ink: file has too many lines` | `open_file`: the 512th line was reached |
| `ink: line is full` | `insert_char`: the line already has 120 characters |
| `ink: long line truncated to 120 columns` | `open_file`: a line in the file was longer and lost its tail |
| `ink: no room for another line` | `split_line`: the buffer already has 512 lines |
| `ink: line would be too long` | `join_line`: joining would exceed 120 characters |
| `ink: no file name (:w <file>)` | `save_file` with an empty name |
| `ink: cannot write file` | `save_file`: `open` failed |
| `ink: write failed` | `save_file`: a short or failed write |
| `ink: unsaved changes (:q!)` | `:q` on a dirty buffer |
| `ink: unknown command` | command mode, unmatched input |
| `ink: wrote the file` | `save_file` success |
| `ink: left the editor` | the exit path, printed after the screen is cleared and the console restored |

The first eleven are drawn on the status bar; the last is a plain line printed to the console after
`ink` has handed it back to the shell, and is what `tests/qemu/ink-test.sh` greps for to prove the
editor exited cleanly.

## Exit codes

`ink` always exits with status 0 through `sys_exit(0)`: cancelling, refusing to quit and quitting are
all normal outcomes for an interactive editor, and the shell's `$?` is not part of its interface.
A `read` error (`get_key` returning a negative value) also ends the loop the same way.
