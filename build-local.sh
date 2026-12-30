#!/bin/bash
# Build the lite image locally, the same way CI does.
#
# CI builds lite by skipping stages 3-5 (see .github/workflows/build.yml):
# those are upstream pi-gen's desktop stages and pull in Firefox, Chromium,
# GIMP, KiCad and LibreOffice through the rpd-* meta-packages. This image is
# console-only, and stage2 already exports the only artifact either way, so
# building them only costs time.
#
# Rather than leaving untracked SKIP marker files in the stages, this sets
# STAGE_LIST to stages 0-2. build.sh reads that variable (see its
# `STAGE_LIST=${STAGE_LIST:-${BASE_DIR}/stage*}` line) and never enters 3-5,
# so there is nothing to create and nothing to remember to delete.
#
# Everything else -- config, VERSION, preflight, the work/ cache -- behaves
# exactly as a direct `sudo ./build.sh` would.
#
# Usage: sudo ./build-local.sh        (or: ./build-local.sh, which re-execs)
set -eu

BASE_DIR="$(cd "$(dirname "$0")" && pwd)"

# build.sh exits immediately unless it is root, because it mounts and
# provisions a chroot. Re-exec under sudo rather than making the caller
# remember, and keep the trimmed stage list across the privilege change.
if [ "$(id -u)" != "0" ]; then
    exec sudo -E env STAGE_LIST="$BASE_DIR/stage0 $BASE_DIR/stage1 $BASE_DIR/stage2" \
        bash "$BASE_DIR/build-local.sh" "$@"
fi

export STAGE_LIST="${STAGE_LIST:-$BASE_DIR/stage0 $BASE_DIR/stage1 $BASE_DIR/stage2}"

cd "$BASE_DIR" || exit 1
./preflight.sh
exec ./build.sh "$@"
