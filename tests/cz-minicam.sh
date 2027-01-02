#!/bin/bash
# Source-level checks for cz-minicam: the wiring the panel depends on.
#
# The behavioural core is tested by its own host binary (make test, run during
# the image build in stage2/06); this file guards the wiring that decides what
# reaches the panel: the startup path and what the child processes may write to
# the terminal.
# Run: bash tests/cz-minicam.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/../stage2/06-cpz-features/files/cz-minicam/cz-minicam.cpp"

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }

[ -s "$SRC" ] || { bad "cz-minicam.cpp missing"; exit 1; }

echo "=== startup: straight to the viewfinder, no splash ==="
# A splash ("STARTING CAMERA") used to fill the warmup second and read like
# another program launching. The chrome (header + key hints) must be the first
# thing drawn instead, with the first frame replacing it.
# The string survives only in a comment explaining why it is gone; what must
# not come back is the draw call itself.
grep -q "draw_start_screen" "$SRC" && bad "a startup splash is still drawn" \
    || ok "no startup splash"
grep -q 'draw_hint(canvas.data(), std::string(), false, false, White)' "$SRC" \
    && ok "the chrome is the first thing on the panel" \
    || bad "the first frame is not the chrome"

echo "=== children must not write to the console ==="
# rpicam-vid logs its stream configuration on stderr at startup and rpicam-still
# prints progress during capture; both children inherit this process's
# terminal, and on the panel that text overdraws the viewfinder.
grep -q "silence_child_output" "$SRC" \
    && ok "a child-output silencer exists" || bad "no silencer"
grep -q "dup2(nullfd, STDERR_FILENO)" "$SRC" \
    && ok "stderr is routed to /dev/null" || bad "stderr is not silenced"
grep -q "dup2(nullfd, STDOUT_FILENO)" "$SRC" \
    && ok "the capture child's stdout is silenced too" || bad "stdout not silenced"
# The frame pipe must stay intact: only the CHILD's stderr (and, for stills,
# stdout) may be redirected, never the read end the viewfinder decodes from.
grep -q "CZ_MINICAM_DEBUG" "$SRC" \
    && ok "CZ_MINICAM_DEBUG keeps the streams for debugging" \
    || bad "no debug override"
grep -q "capture_log" "$SRC" \
    && ok "the app's own capture prints are debug-gated" \
    || bad "capture prints go to the console unconditionally"
grep -q 'fprintf(stderr, "cz-minicam: saved' "$SRC" \
    && bad "the 'saved' line still prints unconditionally" \
    || ok "no unconditional 'saved' print"

# All three cz debs share version 0.1.0 across builds, and without --reinstall
# apt skips a same-version package on the reused rootfs: images from 5.1 onward
# all shipped the FIRST cz-minicam build. The reinstall flag is what makes a
# rebuilt binary actually land in the image.
INSTALL="$HERE/../stage2/06-cpz-features/01-run.sh"
for pkg in cz-minicam cz-photos cz-login-auth; do
    grep -q -- "--reinstall /tmp/$pkg" "$INSTALL" \
        && ok "$pkg is installed with --reinstall" \
        || bad "$pkg would keep a stale binary on rebuild (no --reinstall)"
done

echo
if [ "$fail" = 0 ]; then echo "CZ-MINICAM OK"; else echo "CZ-MINICAM PROBLEM"; exit 1; fi
