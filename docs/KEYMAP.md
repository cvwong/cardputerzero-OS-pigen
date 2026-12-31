# CardputerZero launcher keymap

Complete shortcut reference for the launcher. Applies to `cz-menu-theme` (the
default, started by `cz` after login on the panel, tty1). Keys are single
presses — no ENTER needed, except where text is typed (hostname, IR button
names). The plain fallback `cz-menu` is documented at the bottom.

## Main screen

| Key | Function | What runs |
|-----|----------|-----------|
| `1` | Camera | `cz-camera` (only when a camera is detected) |
| `2` | Music | `cz-music` — cmus seeded for the panel, plus a now-playing line |
| `3` | News | `cz-news` (newsboat) — `add` / `check` / `list` subcommands |
| `4` | Notes submenu | Pocket Notes (notes + todo), voice recorder |
| `5` | Calendar | `cz-cal` — month grid, events from `~/calendar/*.ics` |
| `6` | System submenu | audio, display, timeout, hostname, calculator, IR, power |
| `7` | CLI | tmux session `main` (`/etc/cz-tmux.conf`) |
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

### `6` → IR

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

### `6` System

| Key | Function |
|-----|----------|
| `1` | Audio submenu |
| `2` | Display submenu |
| `3` | Screen timeout picker |
| `4` | Hostname (type a new name + ENTER; blank = back) |
| `5` | Calculator (`cz-calc`) |
| `6` | IR submenu |
| `7` | Power submenu |
| `0` | Back |

#### `6` → `1` Audio

| Key | Function |
|-----|----------|
| `1` | Volume +5% |
| `2` | Volume −5% |
| `3` | Mute toggle |
| `4` | Speaker test |
| `5` | Save levels (persists across reboot) |
| `0` | Back |

#### `6` → `2` Display

| Key | Function |
|-----|----------|
| `1` | Backlight + |
| `2` | Backlight − |
| `3` | Output: monitor (tty2) |
| `4` | Output: panel (tty1) |
| `0` | Back |

#### `6` → `3` Screen timeout

| Key | Function |
|-----|----------|
| `1` | 1 min |
| `2` | 5 min |
| `3` | 10 min |
| `4` | 30 min |
| `0` | Back |

The current setting is marked `(current)` and moves immediately on selection.

#### `6` → `7` Power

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

`cz-music` runs cmus, sized for the 53-column panel rather than cmus's
defaults. It seeds `~/.config/cmus/rc` once — ALSA output, software volume,
`tree_width_percent 40`, the cyan theme and a progress bar — and never
overwrites a config you have edited. `~/Music` is created with a short README on
first run; add it to the library from cmus's browser view (`5`, then `a` →
`add -l`), which cmus remembers in its cache.

The CLI surface exists for the launcher and scripts:

| Subcommand | Action |
|------------|--------|
| `cz-music` | Start cmus |
| `cz-music now` | One line for a panel status view: `> Artist - Title 1:23/4:05`; prints nothing and exits non-zero when stopped |
| `cz-music play` / `next` / `prev` / `stop` | Same as `cmus-remote -u / -n / -r / -s` |
| `cz-music library` | Show and create the music folder |

`q` is rebound to a plain quit, so leaving takes one key like every other
`cz-*` tool. musikcube was evaluated as the model for this and rejected as the
engine: Debian dropped its package after bullseye, and its "armv8" release is
actually a 32-bit armhf build this arm64 image has no runtime for.

### `3` News

newsboat is the reader: read state, offline article cache and a curses UI built
for terminals this size. `cz-news` seeds `~/.newsboat/{urls,config}` on first
run and adds three subcommands:

| Subcommand | Action |
|------------|--------|
| `cz-news` | Read — execs newsboat |
| `cz-news add <page-or-feed>` | Add a URL, resolving a site homepage to the feed declared in its `<head>` |
| `cz-news check` | Fetch every subscribed feed in parallel; report `OK` / `FAIL` per feed and exit non-zero if any is dead |
| `cz-news list` | Print the subscribed URLs |

Autodiscovery and per-feed error isolation come from
[seenaburns/picofeed](https://github.com/seenaburns/picofeed) (MIT) as a
reference. picofeed itself is a 369-line one-shot RSS printer with no pager, no
read state and a hardcoded 70-column layout, so newsboat stays the engine and
only those two ideas are adopted. `cz-feeds` is the stdlib-Python helper behind
both (`discover` / `check`).

### `9` Files

| Key | Function |
|-----|----------|
| `1` | Start the web server (prints the URL to open on your phone/PC) |
| `2` | Change the shared folder |
| `3` | Browse files |
| `0` | Back — stops the server |

The web UI listens on the **WiFi** interface's address only. It does not follow
the route table, so a connected DJI 4G dongle is never used for the URL even
though `dji4g route add` gives it a lower-metric default route; and it does not
listen on other interfaces or on loopback. With no WiFi interface up the server
refuses to start and the panel shows **No WiFi** with the reason, rather than
handing out a URL nothing can reach.

### `7` CLI (tmux)

| Key | Action |
|-----|--------|
| `Alt+B` | Detach back to the launcher; the session survives and is reattached next time |
| `Ctrl+B` | Standard tmux prefix (unchanged) for windows, panes, copy mode, etc. |

## Plain fallback (`cz-menu`)

Same digit keys and submenus, including DJI 4G as the fifth Network entry,
with two differences:

- System has no Screen timeout row: `1` Audio, `2` Display, `3` Hostname,
  `4` Calculator, `5` IR, `6` Power.
- No standby / screen blanking.

Interactive tools opened from the launcher (camera, cmus, newsboat, Pocket
Notes, recorder, calculator, SSH, Net Recon, DJI 4G, Files) have their own
in-app keys; this document covers the launcher and the system-wide keys only.
Pocket Notes' in-app keys are in the `4` Notes section above.
