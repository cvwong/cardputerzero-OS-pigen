#!/bin/bash
# Test for the compressed-archive integrity gate in
# export-image/05-finalise/01-run.sh.
#
# Why it exists: a build once exited 0 while its .img.xz failed 39 MB into
# decompression (797 single-bit errors against a clean re-compression of the
# same .img). The compressor's own exit status is not a check on the archive.
#
# Like cz-deploy-retention.sh, this extracts the REAL block from the stage
# script and evaluates it against real archives in a temp deploy/ directory:
#   1. a good .xz, .gz and .zip all pass and are left in place;
#   2. a corrupted .xz fails the block, is DELETED, and any older good set in
#      deploy/ survives (because the script runs under bash -e and must abort
#      before retention would run);
#   3. none/uncompressed (DEPLOY_COMPRESSION=none) is a no-op pass.
# Run: bash tests/cz-archive-verify.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
FIN="$HERE/../export-image/05-finalise/01-run.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }

[ -f "$FIN" ] || { echo "FAIL: $FIN missing"; exit 1; }

BLOCK=$(sed -n '/^# --- verify the compressed archive/,/^fi$/p' "$FIN")
if [ -z "$BLOCK" ]; then echo "FAIL: could not extract the integrity block"; exit 1; fi
bash -n <(printf '%s\n' "$BLOCK") 2>/dev/null \
    && ok "extracted block parses" || { bad "extracted block does not parse"; exit 1; }

# Confirm it sits BEFORE the retention marker: running it after retention
# would let a bad build prune good ones before checking its own output.
vline=$(grep -n "^# --- verify the compressed archive" "$FIN" | cut -d: -f1)
rline=$(grep -n "^# --- deploy/ retention ---" "$FIN" | cut -d: -f1)
[ -n "$vline" ] && [ -n "$rline" ] && [ "$vline" -lt "$rline" ] \
    && ok "integrity gate runs before deploy/ retention (line $vline < $rline)" \
    || bad "integrity gate must precede retention (v=$vline r=$rline)"

command -v xz >/dev/null && command -v pigz >/dev/null && command -v zip >/dev/null \
    || { echo "FAIL: need xz, pigz and zip installed"; exit 1; }

# Build a real 4 MB payload with compressible structure so corrupting the
# stream reliably breaks decoding rather than padding bits.
IMG="$WORK/root.img"
python3 -c '
import sys
buf = bytearray()
for i in range(65536):
    buf += b"ABCD" * 16
    if i % 257 == 0:
        buf += bytes(range(256)) * 16
open(sys.argv[1], "wb").write(buf[:4 * 1024 * 1024])
' "$IMG"

DEPLOY_DIR="$WORK/deploy"
mkdir -p "$DEPLOY_DIR"

# An older, good set from a previous build — its stem must survive a failed
# run of the block.
OLDSTEM="2026-12-29-cardputerzero-2.0-console-aaaaaaa-lite"
printf 'old-good-archive' > "$DEPLOY_DIR/image_${OLDSTEM}.img.xz"
touch -d "2026-12-29 12:00:00" "$DEPLOY_DIR/image_${OLDSTEM}.img.xz"

ARCHIVE_FILENAME_VAL="image_2026-12-31-cardputerzero-2.3-console-bbbbbbb"
run_block() {  # run_block <compression> -> rc in $rc, block stderr/stdout in $out
    local comp="$1"
    out=$( (   # subshell: inherit bash -e semantics explicitly
        set -e
        STAGE_WORK_DIR="$WORK"
        IMG_FILENAME="root"
        IMG_SUFFIX="-lite"
        ARCHIVE_FILENAME="$ARCHIVE_FILENAME_VAL"
        COMPRESSION_LEVEL=6
        DEPLOY_COMPRESSION="$comp"
        DEPLOY_DIR="$DEPLOY_DIR"
        IMG_NAME_GLOB='cardputerzero-*-console'
        DEPLOY_KEEP=3
        eval "$BLOCK"
    ) 2>&1 )
    rc=$?
}

# Build.sh appends IMG_SUFFIX at the compressor line, so match that layout here.
ARCHIVE_FILENAME="image_2026-12-31-cardputerzero-2.3-console-bbbbbbb"
CUR="$DEPLOY_DIR/$ARCHIVE_FILENAME-lite"

# --------------------------------------------------------------- happy path --
xz -c "$IMG" > "${CUR}.img.xz"
run_block xz
[ "$rc" -eq 0 ] && ok "a good .img.xz passes (rc=0)" || bad "good .img.xz failed: $out"
[ -f "${CUR}.img.xz" ] && ok "the good .img.xz is kept" || bad "the good .img.xz was removed"

pigz -c -6 "$IMG" > "${CUR}.img.gz"
run_block gz
[ "$rc" -eq 0 ] && ok "a good .img.gz passes (rc=0)" || bad "good .img.gz failed: $out"
rm -f "${CUR}.img.gz"

command -v zip >/dev/null && {
    (cd "$WORK" && zip -q -6 "${CUR}.zip" root.img)
    run_block zip
    [ "$rc" -eq 0 ] && ok "a good .zip passes (rc=0)" || bad "good .zip failed: $out"
    rm -f "${CUR}.zip"
}

# ------------------------------------------------------------ corrupt .xz ----
# Flip bits halfway through the stream — the exact failure mode the gate is for.
cp "${CUR}.img.xz" "${CUR}.img.xz.bak"
python3 - "$CUR" <<'PY'
import sys
p = sys.argv[1] + ".img.xz"
data = bytearray(open(p, "rb").read())
start = min(len(data) // 2, max(0, len(data) - 600))
for i in range(start, min(len(data), start + 600), 7):
    data[i] ^= 0x40
open(p, "wb").write(data)
PY
run_block xz
[ "$rc" -ne 0 ] && ok "a bit-flipped .img.xz fails the block (rc=$rc)" || bad "corrupt .img.xz passed the gate"
[ ! -f "${CUR}.img.xz" ] && ok "the corrupt .img.xz was deleted from deploy/" \
    || bad "the corrupt .img.xz is still in deploy/"
case "$out" in
    *"failed its integrity check"*) ok "the failure message says the archive failed integrity" ;;
    *) bad "expected an integrity-check error message, got: $out" ;;
esac

[ -f "$DEPLOY_DIR/image_${OLDSTEM}.img.xz" ] \
    && ok "the previous good image set is untouched" \
    || bad "a failed integrity check deleted an older good image"

# Recovery for later steps: restore a good archive so the none case is clean.
mv "${CUR}.img.xz.bak" "${CUR}.img.xz" 2>/dev/null || xz -c "$IMG" > "${CUR}.img.xz"

# ------------------------------------------------------------- DEPLOY_COMPRESSION=none
run_block none
[ "$rc" -eq 0 ] && ok "DEPLOY_COMPRESSION=none is a clean no-op pass" \
    || bad "DEPLOY_COMPRESSION=none should pass without an archive (rc=$rc: $out)"

echo
if [ "$fail" = 0 ]; then echo "ARCHIVE-VERIFY OK"; else echo "ARCHIVE-VERIFY PROBLEM"; exit 1; fi
