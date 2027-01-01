#!/bin/sh
# Build a cz-photos .deb from build/cz-photos.
#
# On the device the package is arm64; when cross-building from another host set
# ARCH=arm64 (make deb ARCH=arm64). The ELF architecture is not inspected here,
# so ARCH must match the binary.
set -eu

PKG=cz-photos
VERSION=${VERSION:-0.1.0}
ARCH=${ARCH:-$(dpkg --print-architecture)}
PREFIX=${PREFIX:-/usr/local}
BIN=${BIN:-build/cz-photos}
OUT="build/${PKG}_${VERSION}_${ARCH}.deb"

[ -x "$BIN" ] || {
    echo "package-deb: $BIN is missing; run make first" >&2
    exit 1
}
command -v dpkg-deb >/dev/null 2>&1 || {
    echo "package-deb: dpkg-deb is required" >&2
    exit 1
}

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT HUP INT TERM
chmod 0755 "$STAGE"
mkdir -p "$STAGE/DEBIAN"
install -d "$STAGE$PREFIX/bin"
install -m 0755 "$BIN" "$STAGE$PREFIX/bin/cz-photos"

SIZE=$(du -sk "$STAGE" | awk '{print $1}')
cat > "$STAGE/DEBIAN/control" <<EOF
Package: $PKG
Version: $VERSION
Architecture: $ARCH
Maintainer: cvwong <macwongcv@icloud.com>
Section: graphics
Priority: optional
Installed-Size: $SIZE
Depends: libc6 (>= 2.34), libstdc++6 (>= 12), libgcc-s1, libjpeg62-turbo
Description: photo gallery for the M5Stack CardputerZero
 cz-photos draws the JPEG stills cz-minicam saves on the 320x170 panel and
 deletes them on request. libjpeg decodes straight to panel size, so a
 1640x1232 photo never expands to full RGB in memory.
EOF
chmod 0644 "$STAGE/DEBIAN/control"

mkdir -p "$(dirname "$OUT")"
dpkg-deb --root-owner-group --build "$STAGE" "$OUT"
echo "built $OUT"
