# ink

**A modal text editor for ThinkANV, in the vim tradition — 972 lines of freestanding C, no libc, no
allocator, and a repaint strategy that only writes the cells that changed.**

`ink` is the editor that ships in the ThinkANV initramfs as `/bin/ink`. It is a real editor for a
small OS: normal, insert and command modes; block cursor; line-wise `dd`/`yy`/`p`; word motion;
`:w`, `:q`, `:wq`, `:q!`, `:e`; a raw-mode console; and a hard, honest set of limits that it refuses
to exceed silently.

It is not a vi clone. There is no undo, no search, no visual mode, no regex, no syntax highlighting,
no UTF-8 and no multiple buffers. What is there is small enough to read in one sitting, and every
piece of it is documented here.

```
ink /tmp/notes.txt
┌──────────────────────────────────────────────────────────────────────────┐
│ first line of the file                                                   │
│ second line                                                              │
│                                                                          │
│                                                                          │
│                                                                          │
│                                                                          │
│                                                                          │
│                                                                          │
├──────────────────────────────────────────────────────────────────────────┤
│/tmp/notes.txt [+]  -- INSERT --                                     3:12 │
└──────────────────────────────────────────────────────────────────────────┘
```

The real console under QEMU/OVMF is 200×56 cells (1600×900 with the 8×16 CP437 font); the picture
above is trimmed so it fits on a page.

---

## At a glance

| | |
|---|---|
| Source | [`ink.c`](https://github.com/viztini/thinkANV/blob/main/ink/ink.c) in this folder — a verbatim copy of the build's [`user/ink.c`](https://github.com/viztini/thinkANV/blob/main/user/ink.c) |
| Installed as | `/bin/ink` (initramfs, `M6_BINS` in the [Makefile](https://github.com/viztini/thinkANV/blob/main/Makefile)) |
| Built with | the repo's freestanding user-program rules (clang, `-Wall -Wextra -Werror -Wshadow -Wconversion`) |
| Depends on | the kernel's syscall ABI only — no libc, no `malloc`, no floating point |
| Code size | 17,265 bytes `.text`, 12 bytes `.data`, 180,285 bytes `.bss` |
| Screen size | from `TIOCGWINSZ`, clamped to 200×240 |
| Buffer | 512 lines × 120 columns, 64 KiB file, line table allocated statically |
| Console | framebuffer console (`fbcon`) via raw-mode termios; mirrored to COM1 at 115200 8N1 |
| Tested by | `make check-ink` — boots QEMU, types through the monitor, greps the serial log |

## Quick start

```sh
make run                      # boot the image in QEMU
```

At `ThinkANV login:` press Enter (an empty name is root), then:

```sh
ink /tmp/notes.txt
```

The editor opens with the file loaded, or with an empty buffer named `/tmp/notes.txt` if the file
does not exist yet (writing it creates the file). Type:

| Keys | What happens |
|---|---|
| `i` | enter insert mode |
| `hello, world` | text goes in at the cursor |
| `Enter` | split the line |
| `Esc` | back to normal mode |
| `:wq` `Enter` | write the file and leave |

You are back at the shell, and `cat /tmp/notes.txt` shows what you typed. If you press `:q` while
the buffer has unsaved changes, the editor refuses with `ink: unsaved changes (:q!)` instead of
throwing work away.

---

## Keys

A complete reference with the reasoning behind each binding is in [keymap.md](keymap.md). The short
version:

### Normal mode

| Key | Action |
|---|---|
| `h` `j` `k` `l` / arrows | move left, down, up, right |
| `0` `$` | start of line, last character of line |
| `w` `b` | next word, previous word |
| `gg` `G` | first line, last line |
| `i` `a` `A` `I` | insert before cursor, after cursor, at end of line, at start of line |
| `o` `O` | open a line below / above and insert |
| `x` | delete the character under the cursor |
| `dd` | delete the current line |
| `yy` | yank the current line |
| `p` | paste the yanked line below the current line |
| `:` | command mode |

### Insert mode

| Key | Action |
|---|---|
| printable ASCII | inserted at the cursor |
| `Enter` | split the line at the cursor |
| `Backspace` / `DEL` | delete the character before the cursor; at column 0, join with the previous line |
| `Tab` | four spaces |
| `Esc` | leave insert mode |

### Command mode

| Command | Action |
|---|---|
| `:w` | write the current file |
| `:w <file>` | set the file name to `<file>` and write it |
| `:q` | quit, refusing if the buffer is dirty |
| `:q!` | quit and discard changes |
| `:wq`, `:x` | write, then quit |
| `:e <file>` | load `<file>` (discarding the buffer, dirty or not) |
| `:quit` | same as `:q` |

## The status line

The last row of the screen is a reverse-video bar, and it is the only place ink ever prints a
message:

```
/tmp/notes.txt [+]  -- INSERT --                                     3:12
└──────┬─────┘ └┬┘  └─────┬─────┘                                     └┬─┘
    file name  dirty   mode                                     line:column
```

* `[+]` appears when the buffer differs from the file on disk.
* `-- INSERT --` appears only in insert mode.
* `line:column` is 1-based and counts characters, not screen cells.
* A message (`ink: wrote the file`, `ink: unsaved changes (:q!)`, …) replaces the whole bar for
  exactly one keystroke. Messages never cover text: they live on the status row, not on the last
  text row.

## No flicker: repaint by difference

The editor used to redraw all of the screen on every keystroke — about **11 KiB** of escape-coded
text at 200×56, every byte of which the console mirrors to a 115200-baud UART, so roughly a second
of serial time per key and a visible flash on the framebuffer. A keystroke now costs the cells that
actually changed:

| Keystroke | Bytes on the serial line |
|---|---|
| a key that changes nothing (e.g. `l` at the end of a line) | **7** (just the cursor address) |
| `0` — cursor to column 1, status bar rewritten | **221** (row address, SGR 7, 200 cells, SGR 0, cursor) |
| typing one character | one row span + the status bar |
| before this change, any key | ~11,300 |

Both numbers are measured by `make check-ink`, which fails if a cursor move costs 700 bytes or more.
The algorithm, the invariants that make it safe, and a byte-level walkthrough are in
[rendering.md](rendering.md).

## Limits, stated up front

| Thing | Limit | What happens at the limit |
|---|---|---|
| Lines in a buffer | 512 | `ink: no room for another line`; the 512th line is kept |
| Columns per line | 120 | further typing is refused with `ink: line is full`; longer lines in a file are **truncated on load** |
| File size | 65,535 bytes | the first 64 KiB loads, with `ink: file too large` |
| File name | 95 characters | longer names are truncated |
| Command line | 63 characters | further typing in `:` is ignored |
| Message | 127 characters | truncated |

These are not configurable at runtime: they are array sizes, and they exist so the editor never needs
an allocator. [limitations.md](limitations.md) explains what each one means for daily use.

## Documentation map

| Document | What it answers |
|---|---|
| [architecture.md](architecture.md) | how a keypress becomes a pixel: every layer from the PS/2 ring to `fbcon`, and the state that ties them together |
| [rendering.md](rendering.md) | the diffed repaint algorithm, the shadow buffer, scroll rules, the cost model, byte-level traces |
| [editing-model.md](editing-model.md) | the buffer representation, cursor rules, every line operation and its edge cases, open/save round-tripping |
| [commands.md](commands.md) | every `:` command, every message string, and the exact parsing rules |
| [keymap.md](keymap.md) | every key in every mode, plus how the console encodes arrows and what ink does with the rest |
| [terminal.md](terminal.md) | raw mode, the ANSI subset ink emits, what `fbcon` implements, the serial mirror, VT switching |
| [internals.md](internals.md) | function-by-function code map, the global state table, entry point, error handling |
| [testing.md](testing.md) | how `make check-ink` drives the editor through QEMU's monitor, what it asserts, how to extend it |
| [limitations.md](limitations.md) | everything ink does not do, and the cost of each omission |
| [changelog.md](changelog.md) | what changed, with numbers |
| [roadmap.md](roadmap.md) | the next pieces of work, in the order they make sense |

## The source in this folder

`ink/ink.c` is a byte-identical copy of the file the image is built from, `../user/ink.c` (972 lines;
`cmp` and `sha256sum` agree while they are in sync). It is here so this folder can be read, browsed
or uploaded on its own. If the two ever disagree, the build's copy is authoritative — the Makefile
compiles `user/ink.c`, never this one.

## Build and test

```sh
make                    # builds everything, including build/user/ink.elf
make check-ink          # boots QEMU and drives the editor through the monitor
```

`check-ink` needs `OVMF_CODE`/`OVMF_VARS` (the Makefile defaults to the distro paths) and a QEMU with
`q35` and a serial file backend. It asserts:

* the screen, replayed from the serial stream, shows the typed line at column 1 and the bar names
  the file,
* the inserted text reaches the file (`hello from ink`),
* `:q` on a dirty buffer is refused (`unsaved changes`),
* `dd` then `:wq` writes (`ink: wrote the file`),
* the editor restores the console (`ink: left the editor`),
* a cursor move repaints less than 700 bytes of screen.

## Design principles

1. **Fixed storage, explicit failure.** Every limit is an array size, and reaching one produces a
   message rather than a truncation the user does not see — with the one documented exception of
   over-long lines in an existing file, which cannot be represented at all.
2. **The screen is a cache.** The buffer is the truth; the screen is derived state, and what is on
   the screen is tracked in a shadow so the next repaint can be a difference instead of a flash.
3. **Never scroll by accident.** The editor writes at most `cols - 1` cells per row and never emits a
   line feed, so a repaint cannot scroll the console, and cursor addressing is absolute.
4. **One output path.** Everything the editor draws goes through a 4 KiB buffer and one `sys_write`
   per frame, so the serial mirror sees frames, not dribbles.
5. **No libc pretending.** `ink` starts at a naked `_start`, reads `argc`/`argv` off the stack, and
   uses only the kernel's syscalls. The three byte helpers it needs are written out in the file.
6. **Test what is observable.** The serial log is a byte-exact record of everything the editor drew,
   so the tests assert on it — including how much it drew.
