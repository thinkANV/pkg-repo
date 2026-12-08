# Roadmap

In the order that makes sense, with the cost and the risk of each. Nothing here is committed to;
this is the list of what a next session would pick up and why.

## 1. Operator-pending motions, and counts

`dd` and `yy` currently work by reading the next byte inline and swallowing it if it is not the same
letter. That is the single biggest usability gap: `dw`, `d$`, `d0`, `3dd` and `2w` are all impossible,
and `d` followed by a typo silently eats the typo.

The fix is a small state machine (`pending_op`, `pending_count`) in the normal-mode dispatcher, so
that `d`/`y`/`c` remember their operator and let the next keystroke be a motion. It is the change that
turns glued-together keys into an editor, and it is maybe 80 lines.

*Risk:* the blocking `read_byte` in `normal_key` goes away, which means `d` alone no longer waits —
fine, but the keymap documentation has to change with it.

## 2. Undo

A wrong `dd` is unrecoverable today, and `dirty` is a flag that cannot be reset except by saving.

Three options, cheapest first:

* **Snapshot on every mutating operation**, keeping `N` copies of the line table. The table is 62 KiB;
  four snapshots cost 248 KiB of `.bss`, which is affordable on this machine (the heap is 32 MiB) but
  not free, and it makes every edit a memcpy of the whole buffer.
* **Journal of line ranges.** Record `(row, old_text)` for each line an operation touches; `u` replays
  them backwards. Smaller, more code, and the first place a real bug could hide.
* **A pager over the buffer.** Out of scope for this editor.

A snapshot ring of 8 is the pragmatic choice: simple enough to trust, and an editor that cannot lose
work is worth 0.5 MiB.

## 3. Search

`/pattern`, `n`, `N`, a forward scan from the cursor, and highlighting would need a new SGR state in
the drawing code. Even without highlighting, `/` and `n` are a few dozen lines and remove the
"scroll until you find it" workflow. Requires the prompt loop to be factored out of `command_mode`
into something both `:` and `/` can use.

## 4. The keys the console already sends

`Delete` arrives as `ESC [ 3 ~`, `Home`/`End` as `ESC [ H`/`F`, and all three currently decode as a
bare `Esc`. Extending `get_key` with a small table (final byte plus optional numeric parameter) is
cheap and makes three physical keys behave. It also prepares the ground for `PageUp`/`PageDown`.

## 5. Character-wise yank and paste

A second register holding `(text, linewise)` would allow `yl`, `x` then `p`, and a real `P`. This
wants the operator-pending machinery from item 1 to be pleasant, which is why it is later.

## 6. A cheaper status bar

A cursor move costs 221 bytes because the bar is rewritten whole (see
[rendering.md](rendering.md)). The bar is always reverse video after its first paint, so a span diff
would be correct and would cut that to ~30 bytes. The reason it is not done: the drawing code would
then have to reason about SGR state across frames, and the current invariant ("the bar is exactly
`cols` cells in reverse") is simple enough to be obviously right. Worth doing only if a narrower
serial budget appears.

## 7. A scrolling region in the console

`ESC [ top ; bottom r` plus a row move would turn `dd` and vertical scrolling into one row copy
instead of 55. That is a kernel change (`fbcon`) with a userland beneficiary, and it would speed up
every other program's output too (the shell's scroll, `cat` of a long file). The cleanest version
also adds a dirty-rectangle blit to the framebuffer path, which is a bigger change than it sounds.

## 8. Resize

Geometry is read once, at startup. A `SIGWINCH`-style notification does not exist in this kernel, so
the editor would have to poll `TIOCGWINSZ` once per frame (one cheap ioctl) and rebuild the shadow
when the numbers change. That would also make `ink` correct after a GOP mode switch.

## 9. UTF-8

The honest answer is "not soon": a correct implementation needs a width table (CJK double-width,
combining marks), a cursor that moves by grapheme, and a buffer that is not `char[121]`. It is a
different editor.

## 10. Crash safety

A swap file in `/tmp` (write the buffer on a timer, replay on start) would need a writable filesystem
that survives a panic — the initramfs is a ramdisk, so a swap file only protects against `ink` itself
dying, not the machine. Atomic saves (write a temp file, rename) would be the cheaper half of the
same idea, and would need `rename` in the VFS.

## 11. Pixel-level tests

`check-ink` now replays the frame stream into a text grid, so the *characters* on screen are asserted
(testing.md). What it cannot see is the pixels: colours, inverse video, and where the block cursor is.
A framebuffer dump through a debug syscall would let a test compare two frames and prove that typing
touches tens of cells rather than thousands, and that the cursor cell is the one the editor thinks it
is. Worth doing when the framebuffer gains any other test surface.

## 12. The small stuff

* `o` on the 512th line should not enter insert mode when `split_line` refused.
* `:wq ` (trailing space) should be accepted, or at least rejected with a better message.
* `:e` with unsaved changes should ask, or at least warn.
* `:%` — a line-number prefix in the status bar and `:N` to jump would be cheap.
* A `Ctrl+L` redraw would give the user a way out of a desynchronized shadow.
