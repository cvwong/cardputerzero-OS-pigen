#!/bin/sh
# Build a cz-login-auth .deb from build/cz-login-auth.
set -eu

PKG=cz-login-auth
VERSION=${VERSION:-0.1.0}
ARCH=${ARCH:-$(dpkg --print-architecture)}
PREFIX=${PREFIX:-/usr/local}
BIN=${BIN:-build/cz-login-auth}
OUT="build/${PKG}_${VERSION}_${ARCH}.deb"

[ -x "$BIN" ] || { echo "package-deb: $BIN is missing; run make first" >&2; exit 1; }
command -v dpkg-deb >/dev/null 2>&1 || { echo "package-deb: dpkg-deb is required" >&2; exit 1; }

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT HUP INT TERM
chmod 0755 "$STAGE"
mkdir -p "$STAGE/DEBIAN"
install -d "$STAGE$PREFIX/sbin"
install -m 0755 "$BIN" "$STAGE$PREFIX/sbin/cz-login-auth"

SIZE=$(du -sk "$STAGE" | awk '{print $1}')
cat > "$STAGE/DEBIAN/control" <<EOF
Package: $PKG
Version: $VERSION
Architecture: $ARCH
Maintainer: cvwong <macwongcv@icloud.com>
Section: admin
Priority: optional
Installed-Size: $SIZE
Depends: libpam0g (>= 1.3)
Description: PAM authentication step for cz-login, in C
 The python3-pam binding mis-frames the conversation on aarch64 and refuses a
 correct password. This helper performs pam_authenticate/pam_acct_mgmt in C
 instead, so the login screen can use PAM without the binding.
EOF
chmod 0644 "$STAGE/DEBIAN/control"

mkdir -p "$(dirname "$OUT")"
dpkg-deb --root-owner-group --build "$STAGE" "$OUT"
echo "built $OUT"
