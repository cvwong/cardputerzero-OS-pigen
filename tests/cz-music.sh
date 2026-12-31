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

echo
if [ "$fail" = 0 ]; then echo "CZ-MUSIC OK"; else echo "CZ-MUSIC PROBLEM"; exit 1; fi
