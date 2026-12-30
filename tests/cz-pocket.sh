#!/bin/bash
# Tests for cz-pocket — the Pocket Notes launcher (Notes -> Pocket Notes, key 4)
# and its vendored pocket-note terminal app.
#
# Three things are pinned, because each has a different failure mode:
#   1. provenance — the UPSTREAM Commit line and the verbatim blob hashes, so a
#      re-vendor cannot silently drift or carry a LOCAL PATCH;
#   2. the app logic — upstream's own stdlib unittest suite, run headless from
#      the vendor tree (the cheap gate before re-vendoring, as for dj4ghub);
#   3. the wrapper — a clean quit (exit 0) must become the menus' exit 100, and
#      every other status must pass through, proven with a stub interpreter so
#      no real terminal is needed.
#
# Run: bash tests/cz-pocket.sh
set -u
export LC_ALL=C.UTF-8
HERE="$(cd "$(dirname "$0")" && pwd)"
FILES="$HERE/../stage2/06-cpz-features/files"
WRAPPER="$FILES/cz-pocket"
SRC="$FILES/cz-pocket-src"
UPSTREAM="$SRC/UPSTREAM"

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }
ck()  { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (wanted '$2', got: $(printf '%s' "$3" | head -3 | tr '\n' '|'))" ;; esac; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

for f in "$WRAPPER" "$SRC/main.py" "$SRC/tests/test_app.py" "$SRC/UPSTREAM" "$SRC/LICENSE"; do
    [ -f "$f" ] || { bad "missing $f"; exit 1; }
done
ok "all cz-pocket files present"

# ------------------------------------------------------------- provenance ----
COMMIT=7d093d5e07400ea5d49467da07a7f557bf9ec87c
grep -qE "^Commit    ${COMMIT}\$" "$UPSTREAM" \
    && ok "UPSTREAM pins commit $COMMIT" || bad "UPSTREAM Commit line missing/mismatched"
ck "UPSTREAM names the upstream repo" "github.com/cvwong/pocket-note" "$(cat "$UPSTREAM")"

pin() { # <file> <expected-sha> <label>
    local got; got=$(sha256sum "$1" | cut -d' ' -f1)
    if [ "$got" = "$2" ]; then ok "$3 verbatim ($2)"
    else bad "$3 hash drift: want $2 got $got"; fi
}
pin "$SRC/main.py"           d6720d1fda0a2439894339219b5d3c88ef9ee6283936657e253b60fe95d66fc7 "main.py"
pin "$SRC/tests/test_app.py" 35f32a0e4c120a42ae9bb1d897d61fabfcfeabe9cc64085e587ad138cc25884b "tests/test_app.py"
pin "$SRC/LICENSE"           f48a99574c4c57a7abfefa6d3197731dde5f5eaa4187e8716c7253b3eeaaacaa "LICENSE"
# The blob pins above already prove byte-exactness; this guards the provenance
# note itself against a stray patch marker being introduced.
if grep -q 'LOCAL PATCH' "$SRC/main.py"; then bad "main.py carries a LOCAL PATCH"; else ok "main.py has no LOCAL PATCH marker"; fi

# ------------------------------------------------------- the app logic gate --
# Upstream's suite drives App.handle_key directly, so it needs no terminal.
# PYTHONDONTWRITEBYTECODE keeps it from leaving __pycache__ in the vendor tree.
out=$(PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s "$SRC/tests" 2>&1); rc=$?
[ "$rc" = 0 ] && ok "upstream unittest suite passes" || bad "upstream unittest suite failed (rc=$rc): $out"
ck "suite ran the expected 10 tests" "Ran 10 tests" "$out"
ck "suite reports OK" "OK" "$out"
# The app must stay stdlib-only: no Pillow / re / logging import sneaking in
# (the board's Python 3.13 regex OOM makes re/logging dangerous here).
if grep -nE '^(import|from) (PIL|re|logging|picamera2)' "$SRC/main.py"; then
    bad "main.py imports a forbidden module (PIL/re/logging/picamera2)"
else
    ok "main.py imports no PIL/re/logging/picamera2"
fi

# --------------------------------------------------------- the wrapper -------
# A stub interpreter lets us prove the exit translation without a real tty.
mkstub() { local s="$WORK/py-$1"; printf '#!/bin/sh\nexit %s\n' "$1" > "$s"; chmod +x "$s"; printf '%s' "$s"; }
LIBDIR="$WORK/lib"; mkdir -p "$LIBDIR"; : > "$LIBDIR/main.py"

runw() { CZ_POCKET_LIB="$LIBDIR" CZ_POCKET_PYTHON="$1" bash "$WRAPPER" >/dev/null 2>&1; }

runw "$(mkstub 0)"; rc=$?
[ "$rc" = 100 ] && ok "clean quit (0) maps to 100 (no press-any-key)" || bad "clean quit maps to 100 (got $rc)"
runw "$(mkstub 7)"; rc=$?
[ "$rc" = 7 ] && ok "a non-zero status passes through (7)" || bad "non-zero status passes through (got $rc)"
runw "$(mkstub 1)"; rc=$?
[ "$rc" = 1 ] && ok "the not-a-tty status (1) passes through" || bad "not-a-tty status passes through (got $rc)"

# Missing vendored source must be a clear error, not a python traceback.
EMPTY="$WORK/empty"; mkdir -p "$EMPTY"
out=$(CZ_POCKET_LIB="$EMPTY" CZ_POCKET_PYTHON="$(mkstub 0)" bash "$WRAPPER" 2>&1); rc=$?
[ "$rc" -ne 0 ] && ok "missing main.py is an error" || bad "missing main.py is an error (rc=$rc)"
ck "missing-source error names the library dir" "missing vendored source" "$out"

# The wrapper must be executable and bash (preflight also syntax-checks it).
[ -x "$WRAPPER" ] && ok "cz-pocket is executable" || bad "cz-pocket is not executable"
head -1 "$WRAPPER" | grep -q '^#!/bin/bash' && ok "cz-pocket has a bash shebang" || bad "cz-pocket shebang"

echo
if [ "$fail" = 0 ]; then echo "POCKET OK"; else echo "POCKET PROBLEM"; exit 1; fi
