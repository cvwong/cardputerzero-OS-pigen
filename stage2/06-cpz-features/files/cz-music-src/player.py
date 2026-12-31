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
MIN_COLS = 36
MIN_ROWS = 10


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


def draw(scr, state):
    rows, cols = scr.getmaxyx()
    scr.erase()
    if rows < MIN_ROWS or cols < MIN_COLS:
        msg = "Terminal too small — need %dx%d" % (MIN_COLS, MIN_ROWS)
        put(scr, max(0, rows // 2), max(0, (cols - len(msg)) // 2), msg)
        scr.refresh()
        return

    info = state["info"]
    playing = info.get("status", "stopped")

    header = "MUSIC"
    scratch = ""
    if playing == "playing":
        scratch = "playing"
    elif playing == "paused":
        scratch = "paused"
    put(scr, 0, 1, header, curses.A_BOLD)
    put(scr, 0, cols - 1 - len(scratch), scratch, curses.A_BOLD)
    put(scr, 1, 1, "─" * max(0, cols - 2), curses.A_DIM)

    # Now-playing block: title/artist, then the position bar.
    tags = info.get("tags", {})
    title = tags.get("title") or (os.path.basename(info.get("file", "")) if info.get("file") else "")
    artist = tags.get("artist", "")
    if info.get("file"):
        label = ("%s — %s" % (artist, title)) if artist else title
    else:
        label = "nothing loaded"
    put(scr, 2, 1, clip(label, cols - 2), curses.A_BOLD)

    pos, dur = info.get("position"), info.get("duration")
    if pos is not None and dur:
        try:
            p, d = int(pos), int(dur)
        except ValueError:
            p = d = 0
        bar_w = max(6, cols - 14)
        filled = 0 if d <= 0 else min(bar_w, int(bar_w * p / d))
        bar = ("█" * filled) + ("░" * (bar_w - filled))
        put(scr, 3, 1, "%s %s/%s" % (bar, clock(p), clock(d)))
    else:
        put(scr, 3, 1, "no track", curses.A_DIM)
    put(scr, 4, 1, "─" * max(0, cols - 2), curses.A_DIM)

    # Library list, scrolled to keep the selection visible.
    top = 5
    visible = max(1, rows - top - 2)
    tracks = state["tracks"]
    sel = state["selected"]
    if sel >= len(tracks):
        sel = max(0, len(tracks) - 1)
    offset = state["offset"]
    if sel < offset:
        offset = sel
    if sel >= offset + visible:
        offset = sel - visible + 1
    state["offset"] = offset = max(0, min(offset, max(0, len(tracks) - visible)))

    if not tracks:
        put(scr, top, 1, "No music in %s" % MUSIC_DIR, curses.A_DIM)
        put(scr, top + 1, 1, "copy audio files there, then press r", curses.A_DIM)
    for row in range(min(visible, len(tracks) - offset)):
        index = offset + row
        path = tracks[index]
        folder = album_of(path, MUSIC_DIR)
        name = display_name(path)
        line = "%s  %s" % (name, folder)
        if index == sel:
            put_line(scr, top + row, " " + clip(line, cols - 2), curses.A_REVERSE)
        else:
            put(scr, top + row, 1, clip(line, cols - 2))
    if offset > 0:
        put(scr, top, cols - 2, "↑", curses.A_DIM)
    if offset + visible < len(tracks):
        put(scr, top + visible - 1, cols - 2, "↓", curses.A_DIM)

    hints = "ENTER play · SPACE pause · n/p next/prev · +/- vol · s stop · q quit"
    if len(hints) > cols - 1:
        hints = "ENTER play SPACE n/p +/- s q"
    put_line(scr, rows - 1, hints.center(cols - 1), curses.A_REVERSE)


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
            curses.KEY_RESIZE: "RESIZE",
        }.get(key)
    if key in ("\x1b",):
        return "ESC"
    if key in ("\n", "\r"):
        return "ENTER"
    if key == "\x03":
        return "CTRL_C"
    return key


def handle(state, key):
    """Apply one key. Returns True to quit."""
    tracks, sel = state["tracks"], state["selected"]

    if key in ("q", "Q", "ESC", "CTRL_C"):
        return True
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
            remote("-C", "player-play", tracks[state["selected"]])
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
             "info": status()}
    try:
        curses.wrapper(run, state)
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
