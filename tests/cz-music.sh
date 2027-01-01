#!/bin/bash
# Tests for cz-music — the panel wrapper around cmus behind main-screen key 2.
#
# Nothing here runs cmus or needs an audio device: the wrapper is driven with
# stub `cmus` / `cmus-remote` binaries, which is the same approach cz-files and
# cz-pocket use. Five things are pinned:
#   1. the config is seeded once, only when absent, and every `set` in it is a
#      real cmus option (an option that does not exist makes cmus print
#      "Unknown option" on the panel at every start);
#   2. `now` renders the panel line from `cmus-remote status` in all states and
#      prints nothing when stopped, so a caller can hide the line;
#   3. `now` does not require cmus itself to be on PATH, only the remote;
#   4. `play`/`next`/`prev`/`stop` call the remote with the documented flags;
#   5. `library` cannot leave a half-created folder behind on failure.
#
# Run: bash tests/cz-music.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
APP="$REPO/stage2/06-cpz-features/files/cz-music"
INSTALL="$REPO/stage2/06-cpz-features/01-run.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }
ck()  { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (wanted '$2', got: $(printf '%s' "$3" | head -2 | tr '\n' '|'))" ;; esac; }
ckno() { case "$3" in *"$2"*) bad "$1 (unexpectedly found '$2')" ;; *) ok "$1" ;; esac; }

[ -f "$APP" ] || { bad "missing $APP"; exit 1; }
head -1 "$APP" | grep -q '^#!/bin/bash' && ok "bash shebang" || bad "bash shebang"
bash -n "$APP" && ok "cz-music parses" || bad "cz-music has a syntax error"
grep -qF 'files/cz-music "${ROOTFS_DIR}/usr/local/bin/cz-music"' "$INSTALL" \
    && ok "cz-music installed to /usr/local/bin" || bad "01-run.sh does not install cz-music"
REPO_PLAYER="$REPO/stage2/06-cpz-features/files/cz-music-src/player.py"
[ -f "$REPO_PLAYER" ] && ok "player.py exists in the tree" || bad "player.py missing"
python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$REPO_PLAYER" \
    && ok "player.py parses" || bad "player.py has a python syntax error"
grep -qF 'files/cz-music-src/player.py "${ROOTFS_DIR}/usr/local/lib/cz-music/player.py"' "$INSTALL" \
    && ok "player.py installed to /usr/local/lib/cz-music" || bad "player.py not installed"
# The licence and provenance must travel with the source, as they do for
# cz-pocket, cz-recon and dji4ghub. The ported views derive from
# cardputer_adv_player, whose licence is MITNC-1.0 ("MIT + NO CLAUDE"), so a
# reader on the device has to be able to find that out from the tree itself -
# shipping the code without its licence text is the one arrangement to avoid.
for extra in UPSTREAM LICENSE; do
    # Whitespace-tolerant: 01-run.sh aligns the install columns with extra spaces.
    # Match the source and destination names; the literal ${ROOTFS_DIR} is
    # awkward to quote inside a shell pattern, and the destination suffix is
    # what matters: the file must land beside player.py.
    grep -qE "files/cz-music-src/$extra" "$INSTALL" \
        && grep -qE "/usr/local/lib/cz-music/$extra" "$INSTALL" \
        && ok "$extra is installed beside player.py" \
        || bad "$extra is not installed - the licence would not reach the device"
done
for m in "$REPO/stage2/06-cpz-features/files/cz-menu-theme" "$REPO/stage2/06-cpz-features/files/cz-menu"; do
    grep -q '2) need cz-music && cz-music ;;' "$m" \
        && ok "$(basename "$m"): key 2 runs cz-music" \
        || bad "$(basename "$m"): key 2 does not run cz-music"
done

# ---------------------------------------------------------------- stubs -----
BIN="$WORK/bin"; mkdir -p "$BIN" "$WORK/home"
cat > "$BIN/cmus" <<EOF
#!/bin/sh
printf '%s\n' "cmus \$*" > "$WORK/cmus.log"
exit 0
EOF
cat > "$BIN/cmus-remote" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$WORK/remote.log"
# The -C form is the command; plain "cmus-remote status" treats "status" as a
# file to add (measured on the device).
if [ "\$1" = "-C" ] && [ "\$2" = "status" ]; then cat "$WORK/status.txt" 2>/dev/null; fi
exit 0
EOF
chmod +x "$BIN/cmus" "$BIN/cmus-remote"

CZM_DIR="$WORK"; export CZM_DIR
run() {  # run <args...> — prints stdout+stderr, sets $rc
    out=$(PATH="$BIN:$PATH" HOME="$WORK/home" CZM_DIR="$CZM_DIR" \
          CZ_MUSIC_LIB="$WORK/Music" CZ_MUSIC_REMOTE="$BIN/cmus-remote" \
          CZ_MUSIC_CMUS="$BIN/cmus" CZ_MUSIC_CONF="$WORK/home/.config/cmus" \
          CZ_MUSIC_PYTHON=python3 bash "$APP" "$@" 2>&1)
    rc=$?
}

# ---------------------------------------------------------------- config ----
# Seeding happens on a normal start, which now execs our own player rather than
# cmus directly (the player starts cmus itself, under a pty). A stub player
# stands in for curses, so what is tested is the wrapper's job: seed, hand over.
STUB_PLAYER="$WORK/player.py"
printf '%s\n' '#!/usr/bin/env python3' 'print("PLAYER-RAN")' > "$STUB_PLAYER"
export CZ_MUSIC_PLAYER="$STUB_PLAYER"
run
ck "a normal start hands over to the player" "PLAYER-RAN" "$out"
[ ! -f "$WORK/cmus.log" ] && ok "the wrapper does not start cmus itself (the player owns it)" \
    || bad "the wrapper pre-started cmus, which would run a second instance"
[ -d "$WORK/Music" ] && ok "the library folder is created" || bad "no library folder"
[ -f "$WORK/Music/README.txt" ] && ok "a README seeds the empty folder" || bad "no README in the library"

run library
ck "library subcommand names the folder" "$WORK/Music" "$out"

# Every `set` key must exist in cmus 2.12's option list. Hard-coded from the
# man page so a typo is caught here rather than on the panel.
KNOWN="output_plugin softvol continue repeat shuffle tree_width_percent progress_bar"
CONF_RC="$WORK/home/.config/cmus/rc"
[ -f "$CONF_RC" ] && ok "rc is seeded on first run" || bad "rc was not seeded"
# Every `set key=value` line must name a real option. This is not enough on its
# own: 2.5 shipped `set colorscheme=cyan`, which names a real *command* but is
# rejected by `set`, and cmus then aborts with "init_all: BUG". So a `colorscheme`
# line must be the bare command form, and no `set colorscheme=` may appear.
badopt=""
while IFS=' =' read -r _ key _; do
    case " $KNOWN " in *" $key "*) ;; *) badopt="$badopt $key" ;; esac
done < <(grep '^set ' "$CONF_RC")
[ -z "$badopt" ] && ok "every seeded option is a real cmus 2.12 set-able option" \
    || bad "seeded option(s) cmus does not know:$badopt"
grep -q '^set colorscheme=' "$CONF_RC" \
    && bad "rc uses 'set colorscheme=', which cmus rejects (init_all: BUG)" \
    || ok "colorscheme is not passed through set"
grep -q '^colorscheme cyan$' "$CONF_RC" \
    && ok "colorscheme is the bare command form cmus accepts" \
    || bad "no 'colorscheme cyan' command line in the rc"
grep -q 'bind -f common q quit' "$CONF_RC" \
    && ok "q is bound to a plain quit (not the ask-first default)" \
    || bad "q is still the ask-before-exit binding"

# Seeding must never overwrite the user's own file.
printf '# user edit\nset softvol=false\n' > "$CONF_RC"
run
ck "the user's rc is preserved" "user edit" "$(cat "$CONF_RC")"

# An rc written by 2.5 carries the broken line; the next start repairs it and
# leaves everything else alone.
printf '# keep me\nset softvol=false\nset colorscheme=cyan\n' > "$CONF_RC"
run
grep -q '^colorscheme cyan$' "$CONF_RC" \
    && ok "a 2.5 rc is repaired: colorscheme becomes the bare command" \
    || bad "the broken colorscheme line was not repaired"
grep -q '# keep me' "$CONF_RC" && ok "the repair leaves other lines untouched" \
    || bad "the repair clobbered the rest of the file"

# ------------------------------------------------------------ now line -----
status_set() { printf '%s\n' "$@" > "$WORK/status.txt"; }

status_set "status playing" "file /tmp/x/song.mp3" "tag artist Simon" "tag title Golden" "position 83" "duration 245"
run now
ck "playing line: marker, artist-title and clock" "> Simon - Golden 1:23/4:05" "$out"
line=$(printf '%s' "$out" | head -1)
[ "${#line}" -le 51 ] && ok "the line fits the panel width (${#line} <= 51)" \
    || bad "line is ${#line} columns, over 51"

status_set "status paused" "file /tmp/x/a.mp3" "tag artist A" "tag title B" "position 5" "duration 60"
run now
ck "paused line uses the pause marker" "|| A - B 0:05/1:00" "$out"

status_set "status playing" "file /tmp/x/long-file-name-song.mp3" "position 1" "duration 90"
run now
ck "falls back to the file name when there is no title" "long-file-name-song.mp3" "$out"

LONG=$(printf 'VeryLongTitle%.0s' 1 2 3 4 5)
status_set "status playing" "file /tmp/x/song.mp3" "tag artist Someone" "tag title $LONG" "position 1" "duration 90"
run now
line=$(printf '%s' "$out" | head -1)
[ "${#line}" -le 51 ] && ok "a very long title is truncated to 51 columns (${#line})" \
    || bad "long title was not truncated (${#line})"

status_set "status stopped"
run now
[ "$rc" -ne 0 ] && ok "stopped prints nothing and exits non-zero (rc=$rc)" \
    || bad "stopped should print nothing and exit non-zero (rc=$rc)"
[ -z "$out" ] && ok "stopped prints no line" || bad "stopped printed: $out"

# Remote missing entirely: the menu must not see a broken line or a hang.
run now
rm -f "$BIN/cmus-remote"
run now
[ -z "$out" ] && ok "no cmus-remote: prints nothing" || bad "no cmus-remote printed: $out"

# `now` must work without cmus on PATH — only the remote is consulted.
cat > "$BIN/cmus-remote" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$WORK/remote.log"
# The -C form is the command; plain "cmus-remote status" treats "status" as a
# file to add (measured on the device).
if [ "\$1" = "-C" ] && [ "\$2" = "status" ]; then cat "$WORK/status.txt" 2>/dev/null; fi
exit 0
EOF
chmod +x "$BIN/cmus-remote"
mv "$BIN/cmus" "$WORK/cmus.hidden"
status_set "status playing" "file /tmp/x/s.mp3" "tag artist X" "tag title Y"
run now
ck "now works with cmus absent from PATH" "> X - Y" "$out"
mv "$WORK/cmus.hidden" "$BIN/cmus"

# -------------------------------------------------------- remote control ----
: > "$WORK/remote.log"
run play;   ck "play toggles pause through -C" "-C player-pause" "$(cat "$WORK/remote.log")"
: > "$WORK/remote.log"
run next;   ck "next sends -C player-next" "-C player-next" "$(cat "$WORK/remote.log")"
: > "$WORK/remote.log"
run prev;   ck "prev sends -C player-prev" "-C player-prev" "$(cat "$WORK/remote.log")"
: > "$WORK/remote.log"
run stop;   ck "stop sends -C player-stop" "-C player-stop" "$(cat "$WORK/remote.log")"

# ------------------------------------- ported policy (cardputer_adv_player) --
# RecentList / BookmarkCheckpoint / ViewNavigation are behaviour ports of
# upstream's C++ headers. These pin the POLICY, which is the part that was
# ported; the firmware itself (ES8311, SdFat, minimp3) is not shipped.
POLICY=$(PYTHONDONTWRITEBYTECODE=1 python3 - "$REPO_PLAYER" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("player", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
o = {}

r = m.RecentList()
r.touch("/a/one.mp3", 1000)
r.touch("/b/two.mp3", 2000)
o["front_is_newest"] = r.entries[0]["path"]
o["two_dirs_size"] = len(r.entries)
r.touch("/b/two.mp3", 5000)
o["same_file_size"] = len(r.entries)
o["same_file_pos"] = r.entries[0]["position_ms"]
r.touch("/b/other.mp3", 7000)
o["same_dir_size"] = len(r.entries)
o["same_dir_front"] = r.entries[0]["path"]
o["same_dir_replaced_old"] = not any(e["path"] == "/b/two.mp3" for e in r.entries)
o["same_dir_kept_other_dir"] = any(e["path"] == "/a/one.mp3" for e in r.entries)

r2 = m.RecentList()
for i in range(6):
    r2.touch("/d%d/t.mp3" % i, i * 1000)
o["capacity"] = len(r2.entries)
o["oldest_dropped"] = not any(e["path"] == "/d0/t.mp3" for e in r2.entries)
o["newest_front"] = r2.entries[0]["path"]
o["relative_rejected"] = r2.touch("rel/x.mp3", 0)
o["empty_rejected"] = r2.touch("", 0)
o["remove_at_ok"] = r2.remove_at(0)
o["remove_at_oob"] = r2.remove_at(99)

c = m.RecentList([{"path": "/a/1.mp3"}, {"path": "/a/2.mp3"},
                  {"path": "/b/1.mp3"}, {"path": "relative"}, "junk",
                  {"path": "/c/1.mp3", "position_ms": "bad"}])
o["compact_size"] = len(c.entries)
o["compact_first"] = c.entries[0]["path"]
o["compact_bad_pos_zero"] = c.entries[-1]["position_ms"]
o["roundtrip"] = m.RecentList(c.to_list()).to_list() == c.to_list()

B = m.BookmarkCheckpoint
b = B()
o["track_change_urgent"] = b.update(0, "playing", 1000, True)
b.attempted(0, True)
o["steady_within_interval"] = b.update(1000, "playing", 2000, False)
o["due_after_interval"] = b.update(11000, "playing", 12000, False)
b.attempted(11000, True)
o["backwards_seek_urgent"] = b.update(11500, "playing", 500, False)
b.attempted(11500, True)
# Upstream gates on `dirty_ || changed`: a state change with an UNCHANGED
# position has nothing new to write, so it must not save. Pin that first, then
# make the position differ so the urgency (not the interval) is what fires —
# both calls below are well inside the 10 s interval of the last attempt.
o["pause_unchanged_no_save"] = b.update(11600, "paused", 500, False)
b.attempted(11600, True)
o["pause_urgent"] = b.update(12000, "paused", 900, False)
b.attempted(12000, True)
o["done_urgent"] = b.update(12500, "done", 1200, False)
b.attempted(12500, False)          # a FAILED save must stay dirty
o["failed_save_retries"] = b.update(30000, "done", 1200, False)
b.attempted(30000, True)
o["clean_save_not_dirty"] = b.update(30500, "done", 1200, False)

V = m.ViewNavigation
n = V()
o["initial_screen"] = n.screen
n.toggle_picker()
o["picker_screen"] = n.screen
o["picker_seeded"] = n.selection
n.move_picker(-1)
o["picker_wraps_back"] = n.selection
n.move_picker(1)
o["picker_wraps_fwd"] = n.selection
n.move_picker(1)
n.accept_picker()
o["accept_shows_selection"] = n.screen
# selection() applies its own modulo, so a broken wrap in move_picker is invisible
# through the label alone. Pin upstream's invariant instead: the index itself must
# stay in range however far the carousel is spun in either direction.
spin = V()
spin.toggle_picker()
for _ in range(7):
    spin.move_picker(-1)
o["pick_in_range_back"] = 0 <= spin._pick < len(V.VIEWS)
for _ in range(14):
    spin.move_picker(1)
o["pick_in_range_fwd"] = 0 <= spin._pick < len(V.VIEWS)
n.show("playing")
o["playing_screen"] = n.screen
n.back()
o["back_from_playing"] = n.screen
n.show("recent")
o["recent_screen"] = n.screen
n.toggle_picker()
n.back()
o["back_closes_picker_first"] = n.screen
n.back()
o["back_pops_to_browse"] = n.screen
n.show("recent")
n.toggle("recent")
o["toggle_same_goes_back"] = n.screen

for k in sorted(o):
    print("%s=%s" % (k, o[k]))
PY
)
val() { printf '%s\n' "$POLICY" | sed -n "s/^$1=//p"; }
eq() { # <label> <want> <key>
    local got; got=$(val "$3")
    if [ "$got" = "$2" ]; then ok "$1"; else bad "$1 (want $2, got '$got')"; fi
}

eq "Recent: newest goes to the front"        "/b/two.mp3" front_is_newest
eq "Recent: one entry per directory"         "2"          two_dirs_size
eq "Recent: same file first keeps size"      "2"          same_file_size
eq "Recent: same file first updates position" "5000"      same_file_pos
eq "Recent: same dir replaces, not appends"  "2"          same_dir_size
eq "Recent: same dir new file goes front"    "/b/other.mp3" same_dir_front
eq "Recent: same dir old sibling dropped"    "True"       same_dir_replaced_old
eq "Recent: other directory untouched"       "True"       same_dir_kept_other_dir
eq "Recent: capacity is 5 (cfg::kRecentCount)" "5"        capacity
eq "Recent: oldest dropped when full"        "True"       oldest_dropped
eq "Recent: newest at front when full"       "/d5/t.mp3"  newest_front
eq "Recent: relative path rejected"          "False"      relative_rejected
eq "Recent: empty path rejected"             "False"      empty_rejected
eq "Recent: remove_at works"                 "True"       remove_at_ok
eq "Recent: remove_at out of range refused"  "False"      remove_at_oob
eq "Recent: compact dedupes by directory"    "3"          compact_size
eq "Recent: compact keeps the first"         "/a/1.mp3"   compact_first
eq "Recent: bad position coerced to 0"       "0"          compact_bad_pos_zero
eq "Recent: to_list/from_list round-trips"   "True"       roundtrip

eq "Checkpoint: track change is urgent"      "True"       track_change_urgent
eq "Checkpoint: steady play waits"           "False"      steady_within_interval
eq "Checkpoint: saves after the interval"    "True"       due_after_interval
eq "Checkpoint: backwards seek is urgent"    "True"       backwards_seek_urgent
eq "Checkpoint: pause with no change saves nothing" "False" pause_unchanged_no_save
eq "Checkpoint: entering pause is urgent"    "True"       pause_urgent
eq "Checkpoint: reaching done is urgent"     "True"       done_urgent
eq "Checkpoint: a failed save is retried"    "True"       failed_save_retries
eq "Checkpoint: a good save clears dirty"    "False"      clean_save_not_dirty

eq "Views: starts on Browse"                 "browse"     initial_screen
eq "Views: V opens the carousel"             "views"      picker_screen
eq "Views: picker seeds from current view"   "browse"     picker_seeded
eq "Views: ',' wraps to the last view"       "playing"    picker_wraps_back
eq "Views: '/' wraps forward"                "browse"     picker_wraps_fwd
eq "Views: ENTER opens the selection"        "recent"     accept_shows_selection
eq "Views: index stays in range spinning back" "True"     pick_in_range_back
eq "Views: index stays in range spinning fwd"  "True"     pick_in_range_fwd
eq "Views: Playing is reachable"             "playing"    playing_screen
eq "Views: back from Playing lands Browse"   "browse"     back_from_playing
eq "Views: Recent is reachable"              "recent"     recent_screen
eq "Views: back closes the picker first"     "recent"     back_closes_picker_first
eq "Views: back then pops to Browse"         "browse"     back_pops_to_browse
eq "Views: toggling the current view backs"  "browse"     toggle_same_goes_back

# ------------------------------------------------- resume + persistence -----
# Drive the module against the stub remote: no cmus, no audio device, no pty.
RESUME=$(PYTHONDONTWRITEBYTECODE=1 CZ_MUSIC_REMOTE="$BIN/cmus-remote" \
         CZ_MUSIC_STATE="$WORK/state" python3 - "$REPO_PLAYER" "$WORK/remote.log" <<'PY'
import importlib.util, json, os, sys
spec = importlib.util.spec_from_file_location("player", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
log = sys.argv[2]
o = {}

def sent():
    try:
        with open(log) as f:
            return f.read()
    except OSError:
        return ""

def state():
    return {"tracks": ["/music/a/one.mp3"], "selected": 0, "offset": 0,
            "info": {}, "nav": m.ViewNavigation(), "recent": m.load_recent(),
            "recent_selected": 0, "recent_offset": 0,
            "checkpoint": m.BookmarkCheckpoint(), "last_file": "",
            "pending_resume": None}

open(log, "w").close()
s = state()
m.handle(s, "ENTER")                     # Browse: play the selected track
o["play_sent"] = "player-play /music/a/one.mp3" in sent()
o["recent_persisted"] = os.path.exists(m.RECENT_FILE)
o["no_seek_without_resume"] = "seek" not in sent()

# A resume request must wait until the requested file is actually loaded.
open(log, "w").close()
s = state()
s["recent"].touch("/music/a/one.mp3", 65000)
m.save_recent(s["recent"])
s = state()
m.handle(s, "ENTER")                     # Recent is not shown; use start_playback
m.start_playback(s, "/music/a/one.mp3", 65000)
o["resume_deferred"] = "seek" not in sent()
s["info"] = {"file": "/music/other.mp3", "status": "playing"}
m.apply_pending_resume(s)
o["no_seek_wrong_file"] = "seek" not in sent()
s["info"] = {"file": "/music/a/one.mp3", "status": "playing"}
m.apply_pending_resume(s)
o["seek_sent"] = "-C seek 65" in sent()
o["pending_cleared"] = s["pending_resume"] is None

# Position tracking persists through the checkpoint, and survives a reload.
open(log, "w").close()
s = state()
s["info"] = {"file": "/music/a/one.mp3", "status": "playing", "position": "42"}
m.track_progress(s, 0)
reloaded = m.load_recent()
o["position_saved"] = reloaded.entries[0]["position_ms"]
o["reload_path"] = reloaded.entries[0]["path"]

# Removing a Recent entry persists too.
s = state()
s["nav"].show("recent")
s["recent_selected"] = 0
before = len(s["recent"].entries)
m.handle(s, "d")
o["remove_shrank"] = len(s["recent"].entries) < before
o["remove_persisted"] = len(m.load_recent().entries) == len(s["recent"].entries)

# A malformed state file must not crash the player.
os.makedirs(m.STATE_DIR, exist_ok=True)
with open(m.RECENT_FILE, "w") as f:
    f.write("{not json")
o["malformed_state_safe"] = len(m.load_recent().entries)
with open(m.RECENT_FILE, "w") as f:
    json.dump({"oops": True}, f)
o["non_list_state_safe"] = len(m.load_recent().entries)

for k in sorted(o):
    print("%s=%s" % (k, o[k]))
PY
)
rval() { printf '%s\n' "$RESUME" | sed -n "s/^$1=//p"; }
req() { local got; got=$(rval "$3"); if [ "$got" = "$2" ]; then ok "$1"; else bad "$1 (want $2, got '$got')"; fi; }

req "Browse ENTER sends player-play"        "True"  play_sent
req "playing persists a Recent entry"       "True"  recent_persisted
req "no seek when there is no resume"       "True"  no_seek_without_resume
req "resume seek is deferred"               "True"  resume_deferred
req "no seek until the right file loads"    "True"  no_seek_wrong_file
req "resume seeks to the saved second"      "True"  seek_sent
req "pending resume cleared after seeking"  "True"  pending_cleared
req "position saved as milliseconds"        "42000" position_saved
req "reloaded entry keeps its path"         "/music/a/one.mp3" reload_path
req "d removes a Recent entry"              "True"  remove_shrank
req "removal is persisted"                  "True"  remove_persisted
req "malformed state file is ignored"       "0"     malformed_state_safe
req "non-list state file is ignored"        "0"     non_list_state_safe

# The licence must travel whole: it is MITNC-1.0, not MIT, and Section 2 flows down.
LIC="$REPO/stage2/06-cpz-features/files/cz-music-src/LICENSE"
UPS="$REPO/stage2/06-cpz-features/files/cz-music-src/UPSTREAM"
[ -f "$LIC" ] && ok "LICENSE ships with the port" || bad "LICENSE missing"
ck "licence is the NO CLAUDE variant" "NO CLAUDE" "$(cat "$LIC" 2>/dev/null)"
ck "licence keeps the flow-down section" "NO CLAUDE EXCLUSION" "$(cat "$LIC" 2>/dev/null)"
ck "licence names the copyright holder" "Pavel Liashkov" "$(cat "$LIC" 2>/dev/null)"
[ -f "$UPS" ] && ok "UPSTREAM ships with the port" || bad "UPSTREAM missing"
grep -qE '^Commit    672d8975301c8d633254556a866c198e69b77108$' "$UPS" \
    && ok "UPSTREAM pins the upstream commit" || bad "UPSTREAM commit pin missing"
ck "UPSTREAM warns the licence is not MIT" "NOT plain MIT" "$(cat "$UPS" 2>/dev/null)"
pin=$(sha256sum "$LIC" | cut -d' ' -f1)
[ "$pin" = "559103c0af4f8dde29eabca370015c43355e80f65f60a9c4918816bf3284e5da" ] \
    && ok "LICENSE is byte-identical to upstream" || bad "LICENSE hash drift: $pin"

echo
if [ "$fail" = 0 ]; then echo "CZ-MUSIC OK"; else echo "CZ-MUSIC PROBLEM"; exit 1; fi
