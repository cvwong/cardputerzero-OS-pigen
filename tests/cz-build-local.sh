#!/bin/bash
# Tests for build-local.sh — the local build wrapper that restricts the build
# to stages 0-2 so the upstream desktop stages (Firefox, KiCad, LibreOffice)
# are never built.
#
# Three things are pinned, because each fails differently:
#   1. the stage list names stage0..stage2 and no desktop stage, and matches the
#      paths as build.sh's `realpath` would resolve them;
#   2. build.sh really does read STAGE_LIST, so restricting the stages without
#      creating SKIP files is a supported mechanism and not a trick that
#      silently breaks on the next upstream sync;
#   3. the wrapper refuses to run the build any side-effect-free way, and re-execs
#      under sudo instead of demanding the caller remember.
#
# Run: bash tests/cz-build-local.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
WRAPPER="$REPO/build-local.sh"
BUILD="$REPO/build.sh"

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }

[ -f "$WRAPPER" ] || { bad "missing $WRAPPER"; exit 1; }
[ -x "$WRAPPER" ] && ok "build-local.sh is executable" || bad "build-local.sh is not executable"
head -1 "$WRAPPER" | grep -q '^#!/bin/bash' && ok "bash shebang" || bad "bash shebang"

# ------------------------------------------------------------------ syntax ----
bash -n "$WRAPPER" && ok "build-local.sh parses" || bad "build-local.sh has a syntax error"

# ------------------------------------------------- the mechanism build.sh uses
# If build.sh stops honouring STAGE_LIST the wrapper silently builds all stages
# again, which is the exact waste it exists to prevent.
grep -q 'STAGE_LIST=${STAGE_LIST:-' "$BUILD" \
    && ok "build.sh honours STAGE_LIST" || bad "build.sh no longer reads STAGE_LIST"
grep -q 'for STAGE_DIR in \$STAGE_LIST' "$BUILD" \
    && ok "build.sh iterates STAGE_LIST" || bad "build.sh does not iterate STAGE_LIST"

# --------------------------------------------------------------- what it skips
# Evaluate the real STAGE_LIST the wrapper exports, rather than re-typing it.
STAGE_EXPR=$(grep -E '^export STAGE_LIST=' "$WRAPPER" | head -1)
[ -n "$STAGE_EXPR" ] || { bad "wrapper does not export STAGE_LIST"; exit 1; }

listed() {  # run the wrapper's export line with BASE_DIR=$REPO and print the list
    BASE_DIR="$REPO" bash -c "$STAGE_EXPR" >/dev/null 2>&1
    BASE_DIR="$REPO" bash -c "$STAGE_EXPR; printf '%s\n' \"\$STAGE_LIST\""
}

LIST=$(listed) || { bad "wrapper's STAGE_LIST line failed to evaluate"; exit 1; }
case "$LIST" in
    *"$REPO/stage0"*) ok "stage0 is in the stage list" ;;
    *) bad "stage0 missing from STAGE_LIST ($LIST)" ;;
esac
case "$LIST" in
    *"$REPO/stage1"*) ok "stage1 is in the stage list" ;;
    *) bad "stage1 missing from STAGE_LIST ($LIST)" ;;
esac
case "$LIST" in
    *"$REPO/stage2"*) ok "stage2 is in the stage list" ;;
    *) bad "stage2 missing from STAGE_LIST ($LIST)" ;;
esac
for s in stage3 stage4 stage5; do
    case "$LIST" in
        *"$REPO/$s"*) bad "$s is in the stage list — the desktop stages would build" ;;
        *) ok "$s is excluded from the stage list" ;;
    esac
done

# Every listed stage must exist, or build.sh aborts on a realpath failure.
for dir in $LIST; do
    [ -d "$dir" ] || bad "listed stage does not exist: $dir"
done
ok "every listed stage exists"

# ------------------------------------------------------------- re-exec path --
# As a non-root user the wrapper must hand off to sudo with the stage list, and
# never fall through to a build. Stub `sudo` so the test proves the hand-off
# without needing a password or a real build.
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/sudo" <<'EOF'
#!/bin/sh
printf 'SUDO_ARGS: %s\n' "$*"
EOF
chmod +x "$WORK/sudo"

out=$(PATH="$WORK:$PATH" "$WRAPPER" 2>&1); rc=$?
[ "$rc" = 0 ] || bad "non-root invocation exited $rc (expected a clean hand-off)"
case "$out" in
    *"SUDO_ARGS:"*"build-local.sh"*) ok "non-root invocation re-execs build-local.sh under sudo" ;;
    *) bad "non-root invocation did not hand off to sudo (got: $out)" ;;
esac
case "$out" in
    *STAGE_LIST*"stage2"*) ok "the stage list survives the sudo hand-off" ;;
    *) bad "stage list missing from the sudo hand-off" ;;
esac
case "$out" in
    *stage5*) bad "a desktop stage was passed to sudo" ;;
    *) ok "no desktop stage reaches the build" ;;
esac

# The preflight and the real build must not have run during the hand-off: the
# stub captured the first command only, so nothing better than a non-empty
# SUDO_ARGS line should appear.
if printf '%s' "$out" | grep -qE 'Begin /|MISSING FILE|SYNTAX ERROR'; then
    bad "the hand-off started a build"
else
    ok "the hand-off does not start a build"
fi

echo
if [ "$fail" = 0 ]; then echo "BUILD-LOCAL OK"; else echo "BUILD-LOCAL PROBLEM"; exit 1; fi
