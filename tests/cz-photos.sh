#!/bin/bash
# Checks for cz-photos: the vendored source, its build wiring, and the host
# tests of the core that need no framebuffer, keypad or root.
#
# The C++ core is exercised here when a JPEG toolchain is available on this
# host; otherwise the source-level checks still run, so a packaging mistake is
# caught on a machine without libjpeg headers.
# Run: bash tests/cz-photos.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
SRC="$REPO/stage2/06-cpz-features/files/cz-photos"
INSTALL="$REPO/stage2/06-cpz-features/01-run.sh"
PKGS="$REPO/stage2/06-cpz-features/00-packages"
MENU="$REPO/stage2/06-cpz-features/files/cz-menu"
THEME="$REPO/stage2/06-cpz-features/files/cz-menu-theme"
VERIFY="$REPO/tools/verify-image.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }

echo "=== the source is vendored ==="
for f in cz-photos.cpp cz-photos-core.hpp Makefile package-deb.sh \
         tests/cz-photos-host.cpp; do
    [ -s "$SRC/$f" ] && ok "$f is present" || bad "$f is missing"
done
[ -x "$SRC/package-deb.sh" ] && ok "package-deb.sh is executable" \
    || bad "package-deb.sh is not executable"

echo "=== the gallery reads the camera's own output directory ==="
grep -q 'Pictures/czminicam' "$SRC/cz-photos-core.hpp" \
    && ok "the default directory matches cz-minicam's save path" \
    || bad "cz-photos does not point at ~/Pictures/czminicam"
# cz-minicam writes its own directory; both must agree or the gallery is empty
# on a device that has photos.
grep -q 'Pictures/czminicam' "$REPO/stage2/06-cpz-features/files/cz-minicam/cz-minicam.cpp" \
    && ok "and cz-minicam writes there too" \
    || bad "cz-minicam's save path moved - update cz-photos"

echo "=== build wiring ==="
grep -qF 'files/cz-photos/cz-photos.cpp' "$INSTALL" \
    && ok "cz-photos.cpp is copied into the chroot" || bad "cz-photos.cpp not copied"
grep -qF 'files/cz-photos/tests/cz-photos-host.cpp' "$INSTALL" \
    && ok "the host test is copied in" || bad "host test not copied"
grep -qF '/tmp/cz-photos' "$INSTALL" && ok "it builds in /tmp/cz-photos" \
    || bad "no /tmp/cz-photos build step"
grep -q 'make test' "$INSTALL" && ok "make test runs during the build" \
    || bad "the build does not run the host tests"
grep -q 'cz-photos_\*_"$DEB_ARCH".deb' "$INSTALL" \
    && ok "the built deb is installed" || bad "the deb is not installed"
grep -q -- '--reinstall /tmp/cz-photos' "$INSTALL" \
    && ok "and it is force-reinstalled (same version, rebuilt binary)" \
    || bad "without --reinstall apt keeps the first build's binary for ever"
grep -q 'rm -rf /tmp/cz-photos' "$INSTALL" && ok "and the build tree is cleaned" \
    || bad "the build tree is left in the image"
# The sibling include: cz-photos.cpp borrows the font/panel code from minicam.
grep -q 'files/cz-minicam/cz-minicam-core.hpp' "$INSTALL" \
    && ok "the minicam header is available for the sibling include" \
    || bad "cz-photos would fail to compile: no cz-minicam-core.hpp"
grep -q 'libjpeg62-turbo-dev' "$PKGS" \
    && ok "libjpeg headers are declared" || bad "libjpeg62-turbo-dev not declared"
# Declaring it in 00-packages marks it MANUAL, and autoremove never removes a
# manual package: 07-trim has to purge it explicitly or 781 KB of headers ship
# in a console image that has no compiler.
TRIM="$REPO/stage2/07-trim/01-run.sh"
grep -q 'apt-get purge -y libjpeg62-turbo-dev' "$TRIM" \
    && ok "07-trim purges the build-only header package" \
    || bad "07-trim leaves libjpeg62-turbo-dev installed (it is marked manual)"
grep -q 'libjpeg62-turbo$' "$TRIM" && bad "07-trim purges the libjpeg runtime too" \
    || ok "07-trim keeps the libjpeg runtime"
grep -q 'libjpeg62-turbo' "$SRC/package-deb.sh" \
    && ok "the deb depends on the libjpeg runtime" || bad "deb missing libjpeg runtime"
# The runtime must be sane: the header package is build-only and must be gone
# from the finished image, while the runtime stays for the decoder.
if grep -qE 'Depends:.*libjpeg62-turbo-dev' "$SRC/package-deb.sh"; then
    bad "the deb depends on the -dev package, which is build-only"
elif grep -qE 'Depends:.*libjpeg62-turbo' "$SRC/package-deb.sh"; then
    ok "and names libjpeg62-turbo, not the -dev package"
else
    bad "the deb does not depend on libjpeg at all"
fi

echo "=== the menus reach it ==="
for m in "$MENU" "$THEME"; do
    grep -q '"Photos".*cz-photos' "$m" \
        && ok "$(basename "$m"): Camera submenu has a Photos row" \
        || bad "$(basename "$m"): no Photos row"
done

echo "=== verify-image knows the package ==="
grep -q "Package: cz-photos" "$VERIFY" && ok "verify-image checks cz-photos" \
    || bad "verify-image does not check cz-photos"
grep -q "Package: cz-minicam" "$VERIFY" && ok "and still checks cz-minicam" \
    || bad "verify-image lost the cz-minicam check"

echo "=== source checks that need no compiler ==="
# Deleting must confirm first in the UI source, not only in the core: a stray
# 'd' on a photo is unrecoverable.
grep -q 'confirm = true' "$SRC/cz-photos.cpp" \
    && ok "the UI asks before deleting" || bad "the UI deletes without confirming"
grep -q 'DELETE? ENTER=yes n=no' "$SRC/cz-photos.cpp" \
    && ok "and the prompt says what the keys do" || bad "no delete prompt text"
# A decode error must not exit the app; libjpeg's default handler calls exit().
grep -q 'error_exit = on_error' "$SRC/cz-photos-core.hpp" \
    && ok "libjpeg errors are captured, not fatal" || bad "libjpeg error handler not replaced"
grep -q 'longjmp' "$SRC/cz-photos-core.hpp" \
    && ok "and jump back instead of exiting" || bad "no longjmp"
# DCT scaling keeps a 1640x1232 still from expanding to 1.6 MP on a 512MB board.
grep -q 'scale_denom' "$SRC/cz-photos-core.hpp" \
    && ok "the decode scales down via libjpeg DCT scaling" || bad "no DCT scaling"

echo "=== the host tests run, when a JPEG toolchain is here ==="
INC=""
for d in /usr/include /tmp/jpegdev/ext/usr/include; do
    [ -f "$d/jpeglib.h" ] && INC="$INC -I$d"
    [ -f "$d/x86_64-linux-gnu/jconfig.h" ] && INC="$INC -I$d/x86_64-linux-gnu"
done
# Probe for a linkable libjpeg with the cheapest possible compile: a `.cc`
# source (so g++ does not treat it as C and re-run the C front end) with no
# output target, which stops after the link stage.
LIB=""
for l in -ljpeg /usr/lib/x86_64-linux-gnu/libjpeg.so.62; do
    # A link-only probe: compile one tiny file once, then ask ld directly. A
    # full g++ invocation with the library costs minutes here because g++ parses
    # the argument and runs its back end; `ld` is instant.
    printf 'int main(){return 0;}\n' > "$WORK/probe.cc"
    if ${CXX:-g++} -c -x c++ -o "$WORK/probe.o" "$WORK/probe.cc" 2>/dev/null && \
       ld "$WORK/probe.o" $l -o "$WORK/probe" >/dev/null 2>&1; then
        LIB="$l"; break
    fi
done
if [ -n "$INC" ] && [ -n "$LIB" ]; then
    if ${CXX:-g++} -O1 -std=c++17 -Wall -Wextra -Werror $INC \
        -o "$WORK/host" "$SRC/tests/cz-photos-host.cpp" $LIB 2>"$WORK/cc.log"; then
        ok "the core tests compile clean (-Werror)"
        if "$WORK/host" "$WORK/photos" > "$WORK/out.log" 2>&1; then
            ok "the core tests pass ($(grep -c PASS "$WORK/out.log") checks)"
        else
            bad "the core tests failed: $(grep FAIL "$WORK/out.log" | head -2)"
        fi
    else
        bad "the core tests do not compile: $(head -2 "$WORK/cc.log")"
    fi
else
    printf 'SKIP: no libjpeg headers/link target on this host, source checks only\n'
fi

echo
if [ "$fail" = 0 ]; then echo "CZ-PHOTOS OK"; else echo "CZ-PHOTOS PROBLEM"; exit 1; fi
