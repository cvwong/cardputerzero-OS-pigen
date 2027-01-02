# CardputerZero launcher keymap

Complete shortcut reference for the launcher. Applies to `cz-menu-theme` (the
default, started by `cz` after login on the panel, tty1). Keys are single
presses — no ENTER needed, except where text is typed (hostname, IR button
names). The plain fallback `cz-menu` is documented at the bottom.

## Login

`agetty` on tty1 prints the bordered banner and reads the username, then hands
the name to `cz-login` (`/usr/local/sbin/cz-login`) instead of `/bin/login`.

A **wrong password does not cost you the username**. `/bin/login` prints
"Login incorrect", writes a newline and asks for the name again, which on a
53x14 panel scrolls the screen and throws away a name that was typed correctly.
`cz-login` keeps the name and rewrites the password row in place: the failure
message appears on that row, then after about a second the row is cleared and
`Password:` is drawn again on the same line.

| Event | What happens |
|-------|--------------|
| Wrong password | `wrong password - try again` on the password row, then the same prompt again |
| Right password | the session starts as that user, with a login shell |
| Three wrong passwords | `login: too many failures`, back to the username prompt |
| Empty password | refused without asking PAM |

Authentication is PAM's `login` stack, the same one `/bin/login` uses, so
`pam_faildelay`, `pam_nologin`, `pam_unix` and the account/session stacks all
still apply. The authentication step itself runs in a small C helper,
`/usr/local/sbin/cz-login-auth`: the python3-pam binding was found to mis-frame
the conversation's reply on aarch64 (libpam logs `conversation failed` even
when the callback answers correctly), so that call is done in C, the same shape
`/bin/login` uses, and the binding is out of the security path. The password
reaches the helper over a pipe on its stdin, never on a command line. After PAM accepts, the session is started with `su -l`, which
applies the `su` stack (its `pam_rootok` is sufficient, so no second password
prompt) and execs the shell as the user. `cz-login` never reads `/etc/shadow`
and implements no password comparison of its own.

SSH logins are unchanged: only `getty@tty1` passes `-l`, so sshd still uses
`/bin/login`.

## Main screen

| Key | Function | What runs |
|-----|----------|-----------|
| `1` | Photo submenu | `1` Camera (`cz-camera` → native `cz-minicam`, only when a camera is detected), `2` Photos (`cz-photos`) |
| `2` | Music | `cz-music` — Browse / Recent / Playing views, resume, cmus engine |
| `3` | News | `cz-news` (newsboat) — `add` / `check` / `list` subcommands |
| `4` | Notes submenu | Pocket Notes (notes + todo), voice recorder |
| `5` | Calendar | `cz-cal` opens immediately; leaving it lands in the Calendar submenu |
| `6` | Calculator | `cz-calc` — keypad on the panel, line REPL when piped |
| `7` | System submenu | audio, display, timeout, hostname, CLI, IR, power |
| `8` | Network submenu | WiFi, Eth Tool, Net Recon, SSH, DJI 4G |
| `9` | Files | `cz-files` (web transfer over WiFi only, gated by login session) |
| `0` | Logout | confirm `y/N`, then ends the session (bottom right of the main screen) |

## Global keys (work anywhere)

| Key | Action |
|-----|--------|
| `Alt+B` | Detach tmux and return to the launcher (CLI session keeps running) |
| `Alt+P` | Switch to the panel (tty1) — kernel keymap level, works even if userspace looks frozen |
| `Alt+M` | Switch to the monitor (tty2) — same kernel-level guarantee |
| any key | While the panel is blanked (standby): wake to the STANDBY notice |
| `TAB` then `ENTER` | Resume from the STANDBY notice — returns to the **main** screen, not the submenu you left |
| `y` / `Y` | Yes in confirmation dialogs (logout, reboot); any other key = no |

### Panel colours

Captions, hints and secondary text use the theme's `DIM` colour, which is
**bright cyan** (`\e[96m`, changed from gray `\e[90m` at 3.3) so they stay
readable on the panel. Titles and accents are cyan, option numbers yellow,
labels white, borders blue.

Standby: the panel blanks after the configured idle timeout (System → Screen
timeout). Waking shows the notice; if nothing is pressed it re-blanks on the
same timeout. A pocket keypress cannot resume the menu — only `TAB`+`ENTER`.

## Menu navigation

- Number keys select the matching row; `0` = Back (on the main screen, Logout).
- Idle timeout in any menu drops into standby; resuming lands on the main screen.

## Submenus (path from the main screen)

### `4` Notes

| Key | Function |
|-----|----------|
| `1` | Pocket Notes (`cz-pocket`) — notes + todo |
| `2` | Recorder (`cz-record`) — voice memos |
| `0` | Back |

Pocket Notes is one curses app (vendored from `cvwong/pocket-note`) with two
tabs: a free-form notepad autosaved to `~/notes.txt` after every key, and a todo
checklist in `~/todos.json`. The Notes tab can switch to another file with Save
As; that path is remembered in `~/.config/pocket-notes.json`. In-app keys:

| Key | Action |
|-----|--------|
| `TAB` | Switch between the Notes and Todo tabs |
| `ESC` / `Ctrl+C` | Quit back to this submenu |
| Notes: type / `ENTER` / `BACKSPACE` | Append text / newline / delete last character |
| Notes: `Ctrl+O` | Save As — name the notes file and choose its folder; `ENTER` saves, `ESC` cancels |
| Todo: type, then `ENTER` | Draft a todo, then add it to the list |
| Todo: `UP` / `DOWN` | Select a todo |
| Todo: `SPACE` | Toggle the selected todo done (when the draft is empty) |
| Todo: `DEL` | Delete the selected todo (when the draft is empty) |

### `5` Calendar

Pressing `5` on the main screen opens the month view straight away — no submenu
step first. `ESC` inside `cz-cal` returns to this Calendar submenu, where the
import/list entries live.

| Key | Function |
|-----|----------|
| `1` | This month — `cz-cal`, a month grid with the selected day highlighted and today underlined |
| `2` | Import an `.ics` file — copies it into `~/calendar/` |
| `3` | List the saved `.ics` files |
| `0` | Back |

`cz-cal` reads `~/calendar/*.ics` (exported from a phone, Google Calendar or
Nextcloud) and shows the events for the selected day beside the grid. Only
`DTSTART` and `SUMMARY` are read, and recurring events (`RRULE`) appear on their
first date only. The layout follows
[BonsaiDen/cursive_calendar_view](https://github.com/BonsaiDen/cursive_calendar_view)
(a Rust widget for the cursive toolkit, which this image does not ship), drawn in
stdlib Python curses. In-app keys:

| Key | Action |
|-----|--------|
| `h` / `l`, left / right | Move one day |
| `j` / `k`, down / up | Move one week |
| `J` / `K`, PgDn / PgUp | Move one month |
| `t` | Jump back to today |
| `ESC` / `q` | Quit back to the Calendar submenu |

### `7` → IR

Open it with System (`6`) → item `6` (`IR`).

| Key | Function |
|-----|----------|
| `1` | Devices (ir-keytable) |
| `2` | Receive 5 s |
| `3` | Record button (type a name, then press the remote button) |
| `4` | Replay button (type a saved name) |
| `5` | Saved buttons |
| `6` | All protocols |
| `0` | Back |

### `7` System

| Key | Function |
|-----|----------|
| `1` | Audio submenu |
| `2` | Display submenu |
| `3` | Screen timeout picker |
| `4` | Hostname (type a new name + ENTER; blank = back) |
| `5` | CLI — tmux session `main` (`/etc/cz-tmux.conf`); `Alt+B` returns here |
| `6` | IR submenu |
| `7` | Power submenu |
| `0` | Back |

#### `7` → `1` Audio

| Key | Function |
|-----|----------|
| `1` | Volume +5% |
| `2` | Volume −5% |
| `3` | Mute toggle |
| `4` | Speaker test |
| `5` | Save levels (persists across reboot) |
| `0` | Back |

#### `7` → `2` Display

| Key | Function |
|-----|----------|
| `1` | Backlight + |
| `2` | Backlight − |
| `3` | Output: monitor (tty2) |
| `4` | Output: panel (tty1) |

### `6` Calculator

A keypad on the panel rather than a typed expression:

```
 CALCULATOR                                  q quit
 ---------------------------------------------------
 1+1=2
                                         [ c ] [DEL]
                                [ 7 ][ 8 ][ 9 ][ ÷ ]
                                [ 4 ][ 5 ][ 6 ][ × ]
                                [ 1 ][ 2 ][ 3 ][ - ]
                                [ 0 ][ . ][ = ][ + ]
```

The sum has its own row and the whole width; the keypad and the two edit
buttons are flush right, sharing one margin, so the block reads as a
right-hand panel.

| Key | Action |
|-----|--------|
| `0`–`9`, `.` | Append to the calculation (capped at one row, see below) |
| `+` `-` `*` `/` | Append an operator (the cell shows `+ − × ÷`) |
| `ENTER` or `=` | Evaluate; the sum row then reads `1+1=2` |
| `DEL` (Backspace) | Delete the last character; on a result, clear the calculation |
| `c` | Clear the whole calculation and the result |
| `q` / `ESC` | Quit |

A digit pressed after a result starts a new calculation; an operator continues
from the result, so `9*9=` then `*2=` reads `81*2=162`. Only one decimal point
per number, and a bare `.` becomes `0.`.

The sum is capped at 51 characters — exactly one 53-column row with its
leading space — instead of being allowed to grow and then clipped. Once the row
is full, further keys are ignored until `DEL` removes a character or `c` clears
the line; silently dropping the left-hand digits of a sum still being typed
would make the screen lie about what `=` will evaluate. An error takes the row
to itself (`error: division by zero`) so the message is never clipped against
the sum.

The screen only uses glyphs that exist in the panel console font
(Lat15-Terminus 12x6, 256 glyphs): `÷` and `×` are present, but a box-drawing
rule and a `←` arrow are not, so the separator is `-` and the delete button
says `DEL`.

Piped (no tty) it falls back to the older line REPL (`> 2+3`), which is what
the test suite drives.
| `0` | Back |

#### `7` → `3` Screen timeout

| Key | Function |
|-----|----------|
| `1` | 1 min |
| `2` | 5 min |
| `3` | 10 min |
| `4` | 30 min |
| `0` | Back |

The current setting is marked `(current)` and moves immediately on selection.

#### `7` → `7` Power

| Key | Function |
|-----|----------|
| `1` | Battery detail |
| `2` | CPU / thermal |
| `3` | Uptime / load |
| `4` | Reboot (confirm `y/N`) |
| `0` | Back |

### `8` Network

| Key | Function |
|-----|----------|
| `1` | WiFi submenu |
| `2` | Eth Tool submenu |
| `3` | Net Recon (`cz-recon`) |
| `4` | SSH client (`cz-ssh`) |
| `5` | DJI 4G dongle (`dji4ghub compact`) |
| `0` | Back |

#### `8` → `1` WiFi

| Key | Function |
|-----|----------|
| `1` | Radio on/off |
| `2` | Scan and join → numbered adapter list |
| `3` | Hidden network → numbered adapter list |
| `4` | IP / routes |
| `0` | Back |

#### `8` → `2` Eth Tool

| Key | Function |
|-----|----------|
| `1` | Status |
| `2` | Link |
| `3` | DHCP lease |
| `4` | Switch LLDP |
| `5` | Internet check (ping + DNS + trace) |
| `6` | ARP sweep |
| `7` | TCP ports |
| `0` | Back |

### `2` Music

Our own curses player, with cmus as the audio engine. The UI is
`/usr/local/lib/cz-music/player.py`. Decoding stays with cmus because Debian's
package already ships the input plugins this image needs; an mpv backend would
add ~30 MB of ffmpeg libraries for the same formats.

The layout follows musikcube (github.com/clangen/musikcube) as a reference:
list, now-playing row, transport line. musikcube itself is C++20 with a heavy
dependency tree, and its "armv8" release is actually 32-bit armhf, so it is not
shipped.

**Three views**, switched with a carousel: **Browse** (the library list under
`~/Music`), **Recent** and **Playing**. Press `V` for the carousel, `,` / `/` to
move, `ENTER` to open, `BACKSPACE` to return. **Playback continues while the
carousel is open.**

**Recent** is a most-recently-used list with **one entry per directory** — playing
another track in the same folder replaces that folder's entry rather than filling
the list with siblings — capped at five. Each entry keeps a resume position, so
`ENTER` on it continues where you left off. The seek is deferred until the
requested file is actually loaded. Entries and positions persist to
`~/.cz-music/recent.json`, written atomically and at most every 10 s while
playing (immediately on a track change, backwards seek, pause or stop).

Recent, resume and the carousel are a behaviour port of
[bigbag/cardputer_adv_player](https://github.com/bigbag/cardputer_adv_player)
(commit `672d897`). That project is ESP32 firmware for the Cardputer-ADV, so only
its model is reimplemented here; its licence is **"MIT + NO CLAUDE" (MITNC-1.0),
not plain MIT**, and travels whole in `cz-music-src/LICENSE` with the pin and the
adaptations in `cz-music-src/UPSTREAM`.

| Key | Action |
|-----|--------|
| `V` | Open the view carousel (`,` / `/` move, `ENTER` open, `BACKSPACE` back) |
| `BACKSPACE` | Back: close the carousel, then pop to the previous view |
| `j` / `k`, `↑` / `↓` | Move the selection |
| `ENTER` | Browse: play the selected file. Recent: play **and resume** |
| `d` | Recent only: remove the selected entry |
| `SPACE` | Pause / resume |
| `n` / `p` | Next / previous |
| `+` / `-` | Volume (software: the codec's Speaker mixer is only a switch) |
| `[` / `]` | Playing only: seek back / forward 10 s |
| `s` | Stop |
| `r` | Browse only: rescan `~/Music` |
| `PGUP` / `PGDN` | Browse only: jump 10 rows |
| `q` / `ESC` | Quit |

CLI surface for scripts and the menu:

| Subcommand | Action |
|------------|--------|
| `cz-music` | Start the player |
| `cz-music now` | One line: `> Artist - Title 1:23/4:05`; nothing and exit 1 when stopped |
| `cz-music play` / `next` / `prev` / `stop` | Transport via `cmus-remote -C` |
| `cz-music volume [N]` | Read or set software volume |
| `cz-music library` | Show and create `~/Music` |

### `3` News

Our own RSS/Atom reader, replacing newsboat on this image. The UI is
`/usr/local/lib/cz-news/reader.py`: a source strip, a story list with an unread
dot (`●`), and a reading pane for the item you open. Unread state and an article
cache live in `~/.cz-news/`, so a restart paints instantly and items stay
readable offline.

`s` keeps an item in a starred list stored in `~/.cz-news/starred.json`. The
star survives the feed's 30-item window, because the whole item is saved, not
just its id; `F3` switches to that list and back, and `/` searches inside it.
Starting an article's star is the natural moment to do it, so `s` works in the
reading pane too.

`/` filters the list as you type, matching the title, the feed name and the
cached body, case-insensitively. The query appears at the right of the header
while active. ENTER leaves the filter in place so you can read the results;
ESC clears it, and ESC with no filter quits. This is where `cz-news` takes the
live-search idea from nom and feedr.

The story list is grouped by day, with a heading per date ("Wed 30 Dec") and
each row ending with the feed's own name ("· LWN.net"). Feed names are captured
from the feed at fetch time (RSS `channel/title`, Atom root `feed/title`) and
stored in `~/.cz-news/feeds.json`, so the list never shows a raw URL; the day
grouping and the stored feed title come from dlo/PythonistaRSSReader as a
reference (that project is an iOS app and cannot run here).

The layout follows FeedScope (github.com/howardli/FeedScope) as a reference. It
is not shipped: its Zhihu/X/Reddit sources need a resident Google Chrome tab and
its UI is Textual, neither of which fits a 53x14 console. Feed autodiscovery and
per-feed error isolation come from picofeed
(github.com/seenaburns/picofeed).

| Key | Action |
|-----|--------|
| `j` / `k`, up / down | Move in the list |
| `PGDN` / `PGUP` | Move ten items |
| `ENTER` | Open the article (marks it read) |
| `/` | Search: type to filter as you type, Backspace to edit it, ENTER keeps the filter, ESC clears it |
| `s` | Star / unstar the selected item (also works in the reading pane) |
| `F3` | Toggle the starred view — saved items only, searchable like the full list |
| `r` | Reload every feed |
| `a` | Mark everything read |
| `f` | Open the Sources screen (add / remove subscriptions) |
| `q` | Back (from an article) / quit (from the list) |
| `ESC` | Clear an active search filter; with no filter, quit |

#### Sources screen (`f`)

One row per subscription: a `●` when it has unread articles, the feed's own
name (from `feeds.json`), and its unread count. This is where a feed is added
or removed on the device itself, rather than over SSH.

| Key | Action |
|-----|--------|
| `j` / `k`, up / down | Move between subscriptions |
| `a` | Add: type a homepage or a feed URL, ENTER to subscribe (the field scrolls as you type, Backspace edits it) |
| `d` | Remove the selected feed — asks first; ENTER confirms, ESC keeps it |
| `0` / `ESC` / `q` | Back to the story list |

Adding resolves a homepage to the feed it declares, exactly as `cz-news add`
does, and refuses a URL that is not a feed ("no RSS/Atom feed found") instead of
appending a dead row. Removing deletes the URL from `urls` **and** the feed's
articles from `cache.json`; without the cache prune the stories would stay on
screen for ever with no subscription behind them. Starred items are kept,
because they were saved deliberately. Comment lines in `urls` survive a rewrite.

The add is a blocking fetch, so a dead host holds the panel for the request
timeout (15 s). The footer shows "resolving…" first so the wait is visible.

| Subcommand | Action |
|------------|--------|
| `cz-news` | Read |
| `cz-news add <page-or-feed>` | Subscribe; a homepage is resolved to its feed |
| `cz-news remove <feed-url>` | Unsubscribe and drop its cached articles |
| `cz-news list` | Show subscriptions |
| `cz-news check` | Validate every subscription |

The subscription list is `~/.cz-news/urls`, one URL per line.

Feeds are fetched **over WiFi only**: the reader binds its sockets to the WiFi
interface's address, so a connected DJI 4G dongle never carries feed traffic
even though it may hold a default route. On a board with two adapters (`wlan0`
and `wlan1`, which this device has) the one carrying the default route is used,
then any that is up, so a disconnected adapter is never picked by name order.
A wired-only host still works — binding is skipped when no WiFi interface has
an address.

The Files web server uses the same rule.

### `9` Files

| Key | Function |
|-----|----------|
| `1` | Start / stop the web server (the row label follows the current state) |
| `2` | Change the shared folder |
| `3` | Browse files — walks folders: a number or ENTER opens a folder, `0` goes up (leaving at the shared root), `8`/`9` page |
| `0` | Back — stops the server |

Deleting in the web UI: files can be deleted, and so can folders — but only
empty ones. A folder with contents is refused with "folder not empty", because
recursive deletion from a web form is too easy to trigger by accident.

The server is **not started when Files opens**: it is a write/delete endpoint on
the LAN, so row `1` is the switch, showing `Start web server` while stopped and
`Stop web server` while running. Closing the menu always stops it.

The web UI listens on the **WiFi** interface's address only. It does not follow
the route table, so a connected DJI 4G dongle is never used for the URL even
though `dji4g route add` gives it a lower-metric default route; and it does not
listen on other interfaces or on loopback. With no WiFi interface up the server
refuses to start and the panel shows **No WiFi** with the reason, rather than
handing out a URL nothing can reach.

### `7` → `5` CLI (tmux)

| Key | Action |
|-----|--------|
| `Alt+B` | Detach back to the launcher; the session survives and is reattached next time |
| `Ctrl+B` | Standard tmux prefix (unchanged) for windows, panes, copy mode, etc. |

## Photos (`cz-photos`)

The gallery for the stills `cz-minicam` saves. Key `1` opens the **Camera**
submenu; row `2` is Photos.

`cz-photos` draws straight to the 320x170 panel the way `cz-minicam` does — no
curses, no X — so it works on a console the camera already owned. One photo is
shown at a time, letterboxed to keep its aspect ratio (a 1640x1232 still fills
the height and leaves side bars), newest first.

| Key | Action |
|-----|--------|
| `UP` / `k`, `DOWN` / `j` | Previous / next photo, wrapping at the ends |
| `d` | Delete the current photo — asks first; `ENTER` confirms, `n` or `ESC` keeps it |
| `ESC` | Quit back to the Camera submenu |

Photos are read from `~/Pictures/czminicam/`, which is where `cz-minicam` writes
them (`CZ_PHOTOS_DIR` overrides it for tests). Deleting removes the file; the
folder itself is never removed, so the next shot still has somewhere to go.

Decoding uses `libjpeg62-turbo` with DCT scaling: the decoder is asked for
roughly panel-sized output, so a 1.6 MP JPEG never expands to a full 8 MB RGB
buffer on this 512 MB board. A file that is not a readable JPEG shows
`not a readable JPEG` in its own row instead of exiting the gallery — libjpeg's
default error handler would otherwise `exit()` on the first corrupt file.

## Plain fallback (`cz-menu`)

Same digit keys and submenus, including DJI 4G as the fifth Network entry,
with two differences:

- System has no Screen timeout row: `1` Audio, `2` Display, `3` Hostname,
  `4` CLI, `5` IR, `6` Power.
- No standby / screen blanking.

Both menus carry the same Photo submenu (`1` Camera, `2` Photos).

Interactive tools opened from the launcher (camera, photos, cmus, newsboat, Pocket
Notes, recorder, calculator, SSH, Net Recon, DJI 4G, Files) have their own
in-app keys; this document covers the launcher and the system-wide keys only.
Pocket Notes' in-app keys are in the `4` Notes section above.
