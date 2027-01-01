#!/usr/bin/env python3
"""cz-music — a panel-sized music player UI, with cmus as the audio engine.

Own UI, borrowed decoder. This is option 1 agreed on the device: the interface
is ours (library browse, queue, now-playing, seek, volume — laid out for 53x14),
while cmus does the decoding and output, because Debian's cmus package already
ships every input plugin this image needs (mp3, flac, ogg/opus, aac, wav, mpc,
wavpack, modplug). Adding mpv for the same job would cost ~30 MB of ffmpeg
libraries; adding nothing is why cmus stays behind the scenes.

musikcube (github.com/clangen/musikcube) is the layout reference: a library
list, a now-playing row with elapsed/total, and a transport line under it.
That project is C++20 with a Chrome-free but heavy dependency tree, and its
"armv8" binary is 32-bit armhf — neither fits this image, so only its layout
informs what is drawn here.

Recent / resume / view carousel are a behaviour port of
bigbag/cardputer_adv_player (commit 672d897, "MIT + NO CLAUDE" MITNC-1.0,
(c) 2026 Pavel Liashkov). That project is ESP32/Arduino firmware for the
Cardputer-ADV — M5Cardputer, ES8311 over I2S, SdFat, minimp3, a 240x135 LCD —
none of which runs here, so only its model is reimplemented: RecentList (MRU,
one entry per directory), BookmarkCheckpoint (when to persist a resume position)
and ViewNavigation (a stack plus a carousel overlay). See UPSTREAM next to this
file for the pin, the licence flow-down obligation and what was adapted.

How control works — measured on the device, not assumed:
  * `cmus-remote status` treats `status` as a FILE to add (it prints "Error:
    adding '/home/user/status'"). The command form is `cmus-remote -C status`.
  * The status reply carries `status`, `file`, `duration`, `position` only when
    a track is loaded, and metadata as `tag artist ...` / `tag title ...`,
    not as bare `artist`/`title` keys.
  * The codec's "Speaker" mixer is a switch with no volume range, so software
    volume (cmus `softvol`) is the only path; `vol +5%` moves vol_left/right.
  * cmus needs a terminal, so it is started under a pseudo-terminal.
"""
import curses
import json
import os
import re
import shutil
import subprocess
import sys
import time

MUSIC_DIR = os.path.expanduser("~/Music")
AUDIO_EXT = (".mp3", ".flac", ".ogg", ".oga", ".opus", ".m4a", ".aac",
             ".wav", ".mpc", ".wv", ".mod", ".s3m", ".xm", ".it")
REMOTE = os.environ.get("CZ_MUSIC_REMOTE", "cmus-remote")
CMUS = os.environ.get("CZ_MUSIC_CMUS", "cmus")
STATE_DIR = os.environ.get("CZ_MUSIC_STATE", os.path.expanduser("~/.cz-music"))
RECENT_FILE = os.path.join(STATE_DIR, "recent.json")
MIN_COLS = 36
MIN_ROWS = 10

# From upstream cfg::kRecentCount and cfg::kBookmarkSaveIntervalMs.
RECENT_CAPACITY = 5
BOOKMARK_INTERVAL_MS = 10000


# ------------------------------------------------------------------ cmus io --

def remote(*args):
    """Run cmus-remote and return (ok, stdout). Never raises."""
    try:
        done = subprocess.run([REMOTE] + list(args), capture_output=True,
                              text=True, timeout=8)
        return done.returncode == 0, done.stdout
    except (OSError, subprocess.SubprocessError):
        return False, ""


def status():
    """Parse `cmus-remote -C status` into a dict.

    Track fields are `file`, `duration`, `position`, and `tag <key> <value>`;
    metadata is only present while a track is loaded.
    """
    ok, out = remote("-C", "status")
    if not ok:
        return {}
    info = {"tags": {}}
    for line in out.splitlines():
        line = line.rstrip("\n")
        if line.startswith("set "):
            continue
        key, _, value = line.partition(" ")
        if key == "tag":
            tag_key, _, tag_value = value.partition(" ")
            info["tags"][tag_key] = tag_value
        elif key in ("status", "file", "duration", "position"):
            info[key] = value
    return info


def cmus_running():
    info = status()
    return bool(info)


def start_cmus():
    """Start cmus detached under a pty, so it has the terminal it requires."""
    if cmus_running():
        return True
    try:
        subprocess.Popen(["setsid", "script", "-qec", "env TERM=linux " + CMUS,
                          "/dev/null"], stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL)
    except OSError:
        return False
    for _ in range(40):
        if cmus_running():
            return True
        time.sleep(0.15)
    return False


def stop_cmus():
    remote("-C", "quit")


# ----------------------------------------------------------------- library --

def scan_library(root):
    """Every audio file under root, sorted by path (artist/album folders sort)."""
    found = []
    for base, _dirs, names in os.walk(root):
        for name in names:
            if name.lower().endswith(AUDIO_EXT) and not name.startswith("."):
                found.append(os.path.join(base, name))
    found.sort()
    return found


def display_name(path):
    """Track label: the file name without its extension."""
    base = os.path.basename(path)
    stem, ext = os.path.splitext(base)
    return stem or base


def album_of(path, root):
    """The folder under the library root, as "Artist / Album".

    A file outside the root keeps just its parent folder name: the list is a
    label, and a "../../home/user/..." prefix is noise on a 53-column row.
    """
    parent = os.path.dirname(path)
    rel = os.path.relpath(parent, root)
    if rel == ".":
        return ""
    if rel.startswith(".."):
        return os.path.basename(parent)
    return rel


def clock(seconds):
    try:
        total = int(seconds)
    except (TypeError, ValueError):
        return "--:--"
    if total < 0:
        total = 0
    return "%d:%02d" % (total // 60, total % 60)


# ------------------------------------------- ported from cardputer_adv_player --
# Behaviour ports of include/recent_list.hpp, include/bookmark_checkpoint.hpp
# and include/view_navigation.hpp. The C++ is firmware-side (fixed char buffers,
# SD storage); the POLICY is what is reproduced here, on Python lists and JSON.

class RecentList:
    """MRU list of last-played files, ONE entry per directory, capacity-bounded.

    Port of upstream RecentList. The per-directory rule is the point: playing a
    different track in the same folder replaces that folder's entry rather than
    filling the list with siblings, so Recent stays a list of places you were.
    """

    CAPACITY = RECENT_CAPACITY

    def __init__(self, entries=None):
        self.entries = []
        for item in entries or []:
            if not isinstance(item, dict):
                continue
            path = item.get("path")
            if not isinstance(path, str) or not path.startswith("/"):
                continue
            try:
                pos = int(item.get("position_ms", 0))
            except (TypeError, ValueError):
                pos = 0
            self.entries.append({"path": path, "position_ms": max(0, pos)})
        self.compact()

    @staticmethod
    def same_directory(lhs, rhs):
        """Upstream compares the path prefix before the last '/' for equality."""
        if "/" not in lhs or "/" not in rhs:
            return False
        return lhs.rsplit("/", 1)[0] == rhs.rsplit("/", 1)[0]

    def touch(self, path, position_ms):
        if not path or not path.startswith("/"):
            return False
        position_ms = max(0, int(position_ms))
        if self.entries and self.entries[0]["path"] == path:
            self.entries[0]["position_ms"] = position_ms
            return True
        slot = None
        for i, entry in enumerate(self.entries):
            if self.same_directory(entry["path"], path):
                slot = i
                break
        item = {"path": path, "position_ms": position_ms}
        if slot is None:
            if len(self.entries) < self.CAPACITY:
                self.entries.append(item)
                slot = len(self.entries) - 1
            else:
                slot = self.CAPACITY - 1
        for i in range(slot, 0, -1):
            self.entries[i] = self.entries[i - 1]
        self.entries[0] = item
        return True

    def remove_at(self, i):
        if i < 0 or i >= len(self.entries):
            return False
        del self.entries[i]
        return True

    def set_position(self, i, position_ms):
        if i < 0 or i >= len(self.entries):
            return False
        self.entries[i]["position_ms"] = max(0, int(position_ms))
        return True

    def compact(self):
        """Drop invalid paths and later duplicates of a directory already kept."""
        kept = []
        for entry in self.entries:
            path = entry.get("path", "")
            if not path.startswith("/"):
                continue
            if any(self.same_directory(k["path"], path) for k in kept):
                continue
            kept.append(entry)
        self.entries = kept[:self.CAPACITY]

    def to_list(self):
        return [{"path": e["path"], "position_ms": e["position_ms"]}
                for e in self.entries]


class BookmarkCheckpoint:
    """Decide WHEN to persist a resume position, not on every poll.

    Port of upstream BookmarkCheckpoint. Saving is urgent on a track change, a
    backwards seek, entering pause, or reaching done/error; otherwise it waits
    for the interval. A failed write leaves the flag dirty so it is retried.
    """

    INTERVAL_MS = BOOKMARK_INTERVAL_MS

    def __init__(self):
        self._state = "idle"
        self._position_ms = 0
        self._last_attempt_ms = 0
        self._dirty = False

    def update(self, now_ms, state, position_ms, track_changed):
        changed = track_changed or position_ms != self._position_ms
        urgent = (track_changed
                  or position_ms < self._position_ms
                  or (state == "paused" and (state != self._state or changed))
                  or (state in ("done", "error") and state != self._state))
        self._dirty = self._dirty or changed
        self._state = state
        self._position_ms = position_ms
        return self._dirty and (urgent or self.due(now_ms))

    def due(self, now_ms):
        return self._dirty and now_ms - self._last_attempt_ms >= self.INTERVAL_MS

    def attempted(self, now_ms, saved):
        self._last_attempt_ms = now_ms
        self._dirty = not saved


class ViewNavigation:
    """A navigation stack plus a carousel picker overlay.

    Port of upstream ViewNavigation, with three views instead of five: Settings
    and System were out of scope, so only the view list is shorter — the stack
    and picker logic is unchanged. The carousel never interrupts playback.
    """

    VIEWS = ("browse", "recent", "playing")
    LABELS = {"browse": "Browse", "recent": "Recent", "playing": "Playing",
              "views": "Views"}

    def __init__(self):
        self._stack = ["browse"]
        self._pick = 0
        self._picking = False

    @property
    def screen(self):
        return "views" if self._picking else self._stack[-1]

    @property
    def selection(self):
        return self.VIEWS[self._pick % len(self.VIEWS)]

    def show(self, target):
        self._picking = False
        if target in ("browse", "playing"):
            self._stack = ["browse"]
            if target == "playing":
                self._stack.append("playing")
            return
        if target in self._stack:
            self._stack = self._stack[:self._stack.index(target) + 1]
            return
        self._stack.append(target)

    def back(self):
        if self._picking:
            self._picking = False
        elif len(self._stack) > 1:
            self._stack.pop()

    def toggle(self, target):
        if self.screen == target:
            self.back()
        else:
            self.show(target)

    def toggle_picker(self):
        self._picking = not self._picking
        if self._picking:
            for i, view in enumerate(self.VIEWS):
                if view == self._stack[-1]:
                    self._pick = i

    def move_picker(self, delta):
        count = len(self.VIEWS)
        self._pick = (self._pick + delta + count) % count

    def accept_picker(self):
        self.show(self.selection)


# ------------------------------------------------------------- persistence --

def load_recent():
    try:
        with open(RECENT_FILE) as handle:
            raw = json.load(handle)
    except (OSError, ValueError):
        return RecentList()
    if not isinstance(raw, list):
        return RecentList()
    return RecentList(raw)


def save_recent(recent):
    """Atomic write, so a power cut cannot leave a half-written recent.json."""
    try:
        os.makedirs(STATE_DIR, exist_ok=True)
        tmp = RECENT_FILE + ".tmp"
        with open(tmp, "w") as handle:
            json.dump(recent.to_list(), handle, indent=2, ensure_ascii=False)
            handle.write("\n")
        os.replace(tmp, RECENT_FILE)
        return True
    except OSError:
        return False


def play_state(info):
    """Map cmus status onto upstream's PlayState names."""
    if not info:
        return "error"
    state = info.get("status", "stopped")
    if state == "playing":
        return "playing"
    if state == "paused":
        return "paused"
    return "done" if info.get("file") else "idle"


def position_ms(info):
    try:
        return max(0, int(info.get("position", 0)) * 1000)
    except (TypeError, ValueError):
        return 0


# ------------------------------------------------------------------ drawing --

def put(scr, y, x, text, attr=0):
    rows, cols = scr.getmaxyx()
    if y < 0 or y >= rows or x >= cols:
        return
    room = (cols - 1 if y == rows - 1 else cols) - x
    if room <= 0:
        return
    try:
        scr.addstr(y, x, text[:room], attr)
    except curses.error:
        pass


def put_line(scr, y, text, attr=0):
    rows, cols = scr.getmaxyx()
    if y < 0 or y >= rows:
        return
    limit = cols - 1 if y == rows - 1 else cols
    try:
        scr.addstr(y, 0, text[:limit].ljust(limit), attr)
    except curses.error:
        pass


def clip(text, width):
    if width <= 0:
        return ""
    return text if len(text) <= width else text[:max(0, width - 1)] + "…"


def scroll_window(sel, count, visible, offset):
    """Keep the selection inside the visible part of a list."""
    if count <= 0:
        return 0
    sel = max(0, min(sel, count - 1))
    if sel < offset:
        offset = sel
    if sel >= offset + visible:
        offset = sel - visible + 1
    return max(0, min(offset, max(0, count - visible)))


def draw_header(scr, state, cols, title):
    put(scr, 0, 1, title, curses.A_BOLD)
    playing = state["info"].get("status", "stopped")
    scratch = ""
    if playing == "playing":
        scratch = "playing"
    elif playing == "paused":
        scratch = "paused"
    put(scr, 0, cols - 1 - len(scratch), scratch, curses.A_BOLD)
    put(scr, 1, 1, "─" * max(0, cols - 2), curses.A_DIM)


def track_label(info):
    tags = info.get("tags", {})
    title = tags.get("title") or (
        os.path.basename(info.get("file", "")) if info.get("file") else "")
    artist = tags.get("artist", "")
    if info.get("file"):
        return ("%s — %s" % (artist, title)) if artist else title
    return "nothing loaded"


def progress_line(info, cols):
    pos, dur = info.get("position"), info.get("duration")
    if pos is None or not dur:
        return None
    try:
        p, d = int(pos), int(dur)
    except ValueError:
        return None
    bar_w = max(6, cols - 14)
    filled = 0 if d <= 0 else min(bar_w, int(bar_w * p / d))
    bar = ("█" * filled) + ("░" * (bar_w - filled))
    return "%s %s/%s" % (bar, clock(p), clock(d))


def draw_browse(scr, state, rows, cols):
    draw_header(scr, state, cols, "MUSIC")
    info = state["info"]
    put(scr, 2, 1, clip(track_label(info), cols - 2), curses.A_BOLD)
    bar = progress_line(info, cols)
    if bar:
        put(scr, 3, 1, bar)
    else:
        put(scr, 3, 1, "no track", curses.A_DIM)
    put(scr, 4, 1, "─" * max(0, cols - 2), curses.A_DIM)

    top = 5
    visible = max(1, rows - top - 2)
    tracks = state["tracks"]
    sel = state["selected"]
    if sel >= len(tracks):
        sel = max(0, len(tracks) - 1)
    state["offset"] = offset = scroll_window(sel, len(tracks), visible,
                                            state["offset"])
    if not tracks:
        put(scr, top, 1, "No music in %s" % MUSIC_DIR, curses.A_DIM)
        put(scr, top + 1, 1, "copy audio files there, then press r", curses.A_DIM)
    for row in range(min(visible, len(tracks) - offset)):
        index = offset + row
        path = tracks[index]
        line = "%s  %s" % (display_name(path), album_of(path, MUSIC_DIR))
        if index == sel:
            put_line(scr, top + row, " " + clip(line, cols - 2), curses.A_REVERSE)
        else:
            put(scr, top + row, 1, clip(line, cols - 2))
    if offset > 0:
        put(scr, top, cols - 2, "↑", curses.A_DIM)
    if offset + visible < len(tracks):
        put(scr, top + visible - 1, cols - 2, "↓", curses.A_DIM)
    footer(scr, rows, cols,
           "ENTER play · SPACE pause · n/p · +/- vol · V views · q quit",
           "ENTER play SPACE n/p +/- V q")


def draw_recent(scr, state, rows, cols):
    draw_header(scr, state, cols, "RECENT")
    entries = state["recent"].entries
    top = 2
    visible = max(1, rows - top - 2)
    sel = state["recent_selected"]
    state["recent_offset"] = offset = scroll_window(
        sel, len(entries), visible, state["recent_offset"])
    if not entries:
        put(scr, top, 1, "Nothing played yet", curses.A_DIM)
        put(scr, top + 1, 1, "play a track and it appears here", curses.A_DIM)
    for row in range(min(visible, len(entries) - offset)):
        index = offset + row
        entry = entries[index]
        path = entry["path"]
        resume = clock(entry["position_ms"] // 1000)
        folder = album_of(path, MUSIC_DIR) or os.path.dirname(path)
        line = "%s  [%s]  %s" % (display_name(path), resume, folder)
        if index == sel:
            put_line(scr, top + row, " " + clip(line, cols - 2), curses.A_REVERSE)
        else:
            put(scr, top + row, 1, clip(line, cols - 2))
    if offset > 0:
        put(scr, top, cols - 2, "↑", curses.A_DIM)
    if offset + visible < len(entries):
        put(scr, top + visible - 1, cols - 2, "↓", curses.A_DIM)
    footer(scr, rows, cols,
           "ENTER resume · d remove · V views · BACKSPACE back · q quit",
           "ENTER resume d del V q")


def draw_playing(scr, state, rows, cols):
    draw_header(scr, state, cols, "PLAYING")
    info = state["info"]
    put(scr, 2, 1, clip(track_label(info), cols - 2), curses.A_BOLD)
    folder = album_of(info.get("file", ""), MUSIC_DIR) if info.get("file") else ""
    put(scr, 3, 1, clip(folder, cols - 2), curses.A_DIM)
    bar = progress_line(info, cols)
    put(scr, 5, 1, bar or "no track", 0 if bar else curses.A_DIM)
    vol = volume_level()
    put(scr, 7, 1, "volume %s" % ("--" if vol is None else "%d%%" % vol))
    put(scr, 9, 1, "[ ] seek 10s · SPACE pause · s stop", curses.A_DIM)
    footer(scr, rows, cols,
           "SPACE pause · n/p next/prev · +/- vol · V views · q quit",
           "SPACE n/p +/- V q")


def draw_carousel(scr, state, rows, cols):
    """The view picker. Playback keeps running while it is open."""
    draw_header(scr, state, cols, "VIEWS")
    nav = state["nav"]
    labels = [nav.LABELS[v] for v in nav.VIEWS]
    widths = [len(t) + 2 for t in labels]
    total = sum(widths) + 2 * (len(labels) - 1)
    x = max(1, (cols - total) // 2)
    y = max(2, rows // 2 - 1)
    for i, text in enumerate(labels):
        cell = " " + text + " "
        if i == nav._pick:
            put(scr, y, x, cell, curses.A_REVERSE | curses.A_BOLD)
        else:
            put(scr, y, x, cell, curses.A_DIM)
        x += widths[i] + 2
    info = state["info"]
    bar = progress_line(info, cols)
    if bar:
        put(scr, y + 2, 1, clip(bar, cols - 2), curses.A_DIM)
    footer(scr, rows, cols,
           ", / move · ENTER open · BACKSPACE back",
           ", / ENTER BACKSPACE")


def footer(scr, rows, cols, full, short):
    text = full if len(full) <= cols - 1 else short
    put_line(scr, rows - 1, clip(text, cols - 1).center(cols - 1), curses.A_REVERSE)


def draw(scr, state):
    rows, cols = scr.getmaxyx()
    scr.erase()
    if rows < MIN_ROWS or cols < MIN_COLS:
        msg = "Terminal too small — need %dx%d" % (MIN_COLS, MIN_ROWS)
        put(scr, max(0, rows // 2), max(0, (cols - len(msg)) // 2), msg)
        scr.refresh()
        return
    screen = state["nav"].screen
    if screen == "views":
        draw_carousel(scr, state, rows, cols)
    elif screen == "recent":
        draw_recent(scr, state, rows, cols)
    elif screen == "playing":
        draw_playing(scr, state, rows, cols)
    else:
        draw_browse(scr, state, rows, cols)


# The volume is in the `set vol_*` lines that status() drops; read it separately.
def volume_level():
    ok, out = remote("-C", "status")
    if not ok:
        return None
    for line in out.splitlines():
        if line.startswith("set vol_left "):
            try:
                return int(line.split()[2])
            except (IndexError, ValueError):
                return None
    return None


# -------------------------------------------------------------------- keys --

def normalize(key):
    if isinstance(key, int):
        return {
            curses.KEY_UP: "UP", curses.KEY_DOWN: "DOWN",
            curses.KEY_PPAGE: "PGUP", curses.KEY_NPAGE: "PGDN",
            curses.KEY_DC: "DELETE", curses.KEY_BACKSPACE: "BACKSPACE",
            curses.KEY_RESIZE: "RESIZE",
        }.get(key)
    if key in ("\x1b",):
        return "ESC"
    if key in ("\n", "\r"):
        return "ENTER"
    if key in ("\x7f", "\b"):
        return "BACKSPACE"
    if key == "\x03":
        return "CTRL_C"
    return key


def start_playback(state, path, resume_ms=0):
    """Play a path, optionally resuming. The seek is deferred until it loads."""
    remote("-C", "player-play", path)
    state["recent"].touch(path, resume_ms)
    save_recent(state["recent"])
    if resume_ms > 0:
        state["pending_resume"] = (path, resume_ms)
    else:
        state["pending_resume"] = None


def apply_pending_resume(state):
    """Seek once the requested track is actually loaded, then clear the request."""
    pending = state.get("pending_resume")
    if not pending:
        return
    path, resume_ms = pending
    info = state["info"]
    if info.get("file") != path or info.get("status") not in ("playing", "paused"):
        return
    remote("-C", "seek %d" % (resume_ms // 1000))
    state["pending_resume"] = None


def handle(state, key):
    """Apply one key. Returns True to quit."""
    nav = state["nav"]
    screen = nav.screen

    if key in ("q", "Q", "ESC", "CTRL_C"):
        return True

    # The carousel is modal: it owns the keys while open, and playback continues.
    if screen == "views":
        if key == ",":
            nav.move_picker(-1)
        elif key == "/":
            nav.move_picker(1)
        elif key == "ENTER":
            nav.accept_picker()
        elif key in ("BACKSPACE", "V", "v"):
            nav.back()
        return False

    if key in ("V", "v"):
        nav.toggle_picker()
        return False
    if key == "BACKSPACE":
        nav.back()
        return False

    if screen == "recent":
        entries = state["recent"].entries
        sel = state["recent_selected"]
        if key in ("j", "DOWN"):
            state["recent_selected"] = min(max(0, len(entries) - 1), sel + 1)
        elif key in ("k", "UP"):
            state["recent_selected"] = max(0, sel - 1)
        elif key == "ENTER":
            if entries:
                entry = entries[min(sel, len(entries) - 1)]
                start_playback(state, entry["path"], entry["position_ms"])
        elif key in ("d", "DELETE"):
            if state["recent"].remove_at(sel):
                state["recent_selected"] = max(
                    0, min(state["recent_selected"], len(state["recent"].entries) - 1))
                save_recent(state["recent"])
        return False

    if screen == "playing":
        if key == "SPACE":
            remote("-C", "player-pause")
        elif key in ("n", "N"):
            remote("-C", "player-next")
        elif key in ("p", "P"):
            remote("-C", "player-prev")
        elif key == "s":
            remote("-C", "player-stop")
        elif key == "+":
            remote("-C", "vol +5%")
        elif key == "-":
            remote("-C", "vol -5%")
        elif key == "[":
            remote("-C", "seek -10")
        elif key == "]":
            remote("-C", "seek +10")
        return False

    # Browse (the original library view) keeps its bindings.
    tracks, sel = state["tracks"], state["selected"]
    if key in ("j", "DOWN"):
        state["selected"] = min(max(0, len(tracks) - 1), sel + 1)
    elif key in ("k", "UP"):
        state["selected"] = max(0, sel - 1)
    elif key == "PGDN":
        state["selected"] = min(max(0, len(tracks) - 1), sel + 10)
    elif key == "PGUP":
        state["selected"] = max(0, sel - 10)
    elif key in ("r", "R"):
        state["tracks"] = scan_library(MUSIC_DIR)
        state["selected"] = min(state["selected"], max(0, len(state["tracks"]) - 1))
    elif key == "ENTER":
        if tracks:
            start_playback(state, tracks[state["selected"]])
    elif key == "SPACE":
        remote("-C", "player-pause")
    elif key in ("n", "N"):
        remote("-C", "player-next")
    elif key in ("p", "P"):
        remote("-C", "player-prev")
    elif key == "s":
        remote("-C", "player-stop")
    elif key == "+":
        remote("-C", "vol +5%")
    elif key == "-":
        remote("-C", "vol -5%")
    return False


def track_progress(state, now_ms):
    """Feed the checkpoint and persist the resume position when it says so."""
    info = state["info"]
    path = info.get("file") or ""
    changed = path != state["last_file"]
    pos = position_ms(info)
    if state["checkpoint"].update(now_ms, play_state(info), pos, changed):
        saved = True
        if path.startswith("/"):
            state["recent"].touch(path, pos)
            saved = save_recent(state["recent"])
        state["checkpoint"].attempted(now_ms, saved)
    state["last_file"] = path


def run(scr, state):
    scr.keypad(True)
    for helper, arg in (("set_escdelay", 25), ("curs_set", 0)):
        try:
            getattr(curses, helper)(arg)
        except (AttributeError, curses.error):
            pass
    last_poll = 0.0
    while True:
        now = time.time()
        if now - last_poll >= 1.0:
            state["info"] = status()
            last_poll = now
            apply_pending_resume(state)
            track_progress(state, int(now * 1000))
        draw(scr, state)
        try:
            key = normalize(scr.get_wch())
        except curses.error:
            continue
        except KeyboardInterrupt:
            break
        if key is None or key == "RESIZE":
            continue
        if handle(state, key):
            break


def main():
    if not sys.stdin.isatty() or not sys.stdout.isatty():
        print("cz-music is an interactive terminal app; run it on the console.",
              file=sys.stderr)
        return 1
    if not shutil.which(CMUS):
        print("cmus is not installed (it provides the audio engine).", file=sys.stderr)
        return 1
    if not start_cmus():
        print("could not start cmus", file=sys.stderr)
        return 1
    os.makedirs(MUSIC_DIR, exist_ok=True)
    state = {"tracks": scan_library(MUSIC_DIR), "selected": 0, "offset": 0,
             "info": status(), "nav": ViewNavigation(), "recent": load_recent(),
             "recent_selected": 0, "recent_offset": 0,
             "checkpoint": BookmarkCheckpoint(), "last_file": "",
             "pending_resume": None}
    try:
        curses.wrapper(run, state)
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
