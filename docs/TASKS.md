# Tasks and notes

`cz-tasks` is the task list and one-line notepad behind **`4` → Notes** on the
launcher. It is a text port of [TaskZero](https://github.com/gregweir/TaskZero)
(MIT); provenance, the pinned upstream commit and every deliberate deviation are
in
[`stage2/06-cpz-features/files/cz-tasks-src/UPSTREAM`](../stage2/06-cpz-features/files/cz-tasks-src/UPSTREAM).

**The plain files are the product.** Everything lives in UTF-8
[community todo.txt](https://github.com/todotxt/todo.txt) files on the card:

```
~/tasks/todo.txt     open tasks and notes, one per line
~/tasks/done.txt     the archive, read-only from the panel
```

There is no database, no account, no sync and no network access. Edit either
file from a desktop with any text editor or any todo.txt tool and the panel picks
the change up on the next reload. `$CZ_TASKS_DIR` overrides the directory, which
is what the test suite uses.

## Launcher path

| Keys | Opens |
|------|-------|
| `4` `1` | Task list — every open line |
| `4` `2` | Notepad — the same file, filtered to note lines, `Note: ` added for you |
| `4` `3` | Recorder — voice memos (`cz-record`, unchanged) |

A **note** is a line whose text, after any `x <date> ` completion and `(A) `
priority prefix, begins with `Note:`. Notes are ordinary todo.txt lines: they
take priorities, tags and due dates like anything else, and the marker survives
all of them, so a note never silently leaves the Notepad.

## The file format

| Example line | How it reads |
| --- | --- |
| `(A) Return library books @errands due:2027-01-08` | priority A, context `@errands`, due 8 January |
| `(B) Draft the outline +book @desk` | priority B, project `+book`, context `@desk` |
| `2026-12-05 Pack the field kit @home +radio` | the creation date stays in the text; the tags still filter |
| `Note: Try the quiet table  ref:14` | a note; the double space and the unknown `ref:14` are kept |
| `x 2026-12-05 (A) Post the parcel @errands` | completed on 5 December; not an open task |

- A priority is `(A)`–`(Z)` in the **first** position followed by a space.
- A lowercase `x ` marks a completed line, with an optional `YYYY-MM-DD`
  completion date after it. Completing from the panel stamps the device's local
  date. A line you type with its own `x ` prefix is treated as already archived
  and is left alone until a desktop editor moves it.
- Tags are case-sensitive whitespace-delimited tokens beginning with `@`
  (context) or `+` (project), and need at least two characters.
- The due date is the **first valid** `due:YYYY-MM-DD`. Impossible dates such as
  `due:2026-02-30` are ordinary words, not dates.
- Blank lines, unknown markers, whitespace, a UTF-8 BOM and each line's own
  ending (LF or CRLF) are all preserved byte for byte.
- Files are never seeded. The first run creates both files empty.

## Ordering

Open lines sort by priority first (A before B, and any priority before none),
then dated before undated, then earliest due date, then original file order. So
within one priority a dated task outranks an undated one even when the undated
one is earlier in the file — which is why a twelve-line list is a test fixture,
not a rounding error.

## Keys

The task list and the notepad share one screen and one key set. There is no
on-screen cursor and no arrow-key escape-sequence parsing: digits move the
selection.

| Key | Action |
|-----|--------|
| `1`–`7` | Move the selection to that row (`>` marks it) |
| `ENTER` | Complete the selected line — moves it to `done.txt`. No confirmation; the archive is durable and `d` shows it |
| `a` | Add. In the Notepad the `Note: ` marker is added for you |
| `e` | Edit the selected line. readline supplies the cursor, Home/End, Delete and the kill keys |
| `p` | Cycle priority none → A → … → Z → none |
| `x`, then `y` | Delete, with confirmation. Delete is the one action with no archive to recover from, so it is the one that asks |
| `f` | Cycle view: All → Priority → Due → Context → Project → Notes |
| `v` | Open the tag picker for the current tag group, with open counts per tag |
| `d` | Browse the `done.txt` archive, oldest first, read-only |
| `r` | Reload both files from disk |
| `<` / `>` | Previous / next page (seven rows per page) |
| `h` | On-screen key list |
| `q` or `ESC` | Quit back to the Notes submenu |

Editing prompts appear below the box, as they do for the hostname and the
recorder's name, so readline has the full console width to wrap in. An empty line
cancels; when editing, an empty line leaves the original untouched.

An overdue row is prefixed **LATE**. The Due view includes today and earlier.

To reopen an archived task, move its line back to `todo.txt` in a desktop editor
and delete the `x <date> ` prefix.

## Editing from a desktop over SSH

Exit `cz-tasks` before copying, then:

```sh
# card -> desktop
scp USER@DEVICE:tasks/todo.txt USER@DEVICE:tasks/done.txt .

# desktop -> card (upload only what you edited)
scp todo.txt USER@DEVICE:tasks/todo.txt
```

Press `r` after uploading. The panel holds a checksum of both files from when it
loaded them and **refuses to write over an edit it has not seen**, telling you to
reload instead. That guard is why an SSH edit cannot be silently clobbered by a
keypress that was already queued on the panel.

## Durability

Every write takes an exclusive `flock` on `~/tasks`, writes a temporary file in
the same directory, `fsync`s it, then renames it into place. Completing a task
touches two files, so the order is the load-bearing part: a short-lived
`.cz-tasks-move` marker is written first, then the archive, then `todo.txt`, then
the marker is cleared. The archive is made durable **before** the active copy is
removed, so an interrupted move can at worst leave a task in both files — never
in neither — and the next load finishes the move. No lock file or temporary is
left behind in a directory you are told to edit by hand.

## Scriptable subcommands

The same engine is reachable without the screen, which is how
[`tests/cz-tasks.sh`](../tests/cz-tasks.sh) drives it:

```
cz-tasks add <text>             append a task line
cz-tasks note <text>            append a note line
cz-tasks list [view]            numbered open rows; view = all|notes|priority|
                                due|context[:@tag]|project[:+tag]
cz-tasks done <n>               complete the nth row -> done.txt
cz-tasks del <n>                delete the nth row
cz-tasks edit <n> <text>        replace the nth row
cz-tasks pri <n>                cycle the nth row's priority
cz-tasks archive                list done.txt in file order
cz-tasks tags <context|project> tag names with open counts
cz-tasks stats                  open/done/notes/late counts
```

`<n>` is a position in the **sorted view**, not a line number in the file, so
`cz-tasks done 1` completes whatever the task list would show on row 1.
`CZ_TASKS_VIEW` resolves `<n>` against a different view, for example
`CZ_TASKS_VIEW=notes cz-tasks done 1`.

A clean quit from the interactive screens is exit status **100**, the launcher's
"no press-any-key needed" signal; every other status passes through so a failure
holds its message on screen.
