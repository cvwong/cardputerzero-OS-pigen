#!/bin/bash
# Tests for cz-news (the newsboat wrapper) and cz-feeds (its feed helper),
# behind main-screen key 3.
#
# The behaviours under test come from picofeed (github.com/seenaburns/picofeed,
# MIT), used as the reference rather than the engine: it is a 369-line one-shot
# RSS printer with no pager, no state and a hardcoded 70-column layout, so
# newsboat stays the reader and only two of its ideas are adopted —
# feed autodiscovery, and per-feed error isolation when validating a list.
#
# Everything runs offline: HTTP goes through fixtures served by a local
# server, and newsboat is a stub. Nothing here touches the network.
# Run: bash tests/cz-news.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
NEWS="$REPO/stage2/06-cpz-features/files/cz-news"
FEEDS="$REPO/stage2/06-cpz-features/files/cz-feeds"
INSTALL="$REPO/stage2/06-cpz-features/01-run.sh"
WORK=$(mktemp -d)
SRV=""
cleanup() { [ -n "$SRV" ] && kill "$SRV" 2>/dev/null; rm -rf "$WORK"; }
trap cleanup EXIT

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }
ck()  { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (wanted '$2', got: $(printf '%s' "$3" | head -3 | tr '\n' '|'))" ;; esac; }
ckno() { case "$3" in *"$2"*) bad "$1 (unexpectedly found '$2')" ;; *) ok "$1" ;; esac; }

for f in "$NEWS" "$FEEDS"; do
    [ -f "$f" ] || { bad "missing $f"; exit 1; }
    head -1 "$f" | grep -q '#!' && ok "$(basename "$f") has a shebang" || bad "$(basename "$f") shebang"
    # cz-news is bash, cz-feeds is python; each gets the check its shebang names.
    case "$(head -1 "$f")" in
        *python*) python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$f" \
                      && ok "$(basename "$f") parses (python)" \
                      || bad "$(basename "$f") python syntax" ;;
        *)        bash -n "$f" && ok "$(basename "$f") parses (bash)" \
                      || bad "$(basename "$f") bash syntax" ;;
    esac
done
[ -x "$FEEDS" ] && ok "cz-feeds is executable" || bad "cz-feeds is not executable"
grep -qF 'files/cz-news' "$INSTALL" && ok "cz-news is installed" || bad "cz-news not installed"
# Whitespace-tolerant: 01-run.sh aligns the install columns.
grep -qE 'files/cz-feeds[[:space:]]+"\${ROOTFS_DIR}/usr/local/bin/cz-feeds"' "$INSTALL" \
    && ok "cz-feeds is installed next to cz-news" || bad "cz-feeds not installed"

# The reader itself is newsboat: the wrapper must not invent a second UI.
grep -qF 'exec newsboat' "$NEWS" \
    && ok "the default (no argument) action runs newsboat" \
    || bad "cz-news does not exec newsboat"

# ---------------------------------------------------------------- fixtures ---
# A tiny HTTP server so discovery and validation run against real responses
# rather than mocks of urllib.
PORT=$(python3 - <<'PY'
import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()
PY
)
mkdir -p "$WORK/site"
cat > "$WORK/site/index.html" <<'HTML'
<!DOCTYPE html><html><head>
<link rel="alternate" type="application/rss+xml" title="RSS" href="/feed.xml">
<link rel="stylesheet" href="/style.css">
</head><body>hi</body></html>
HTML
cat > "$WORK/site/relative-atom.html" <<'HTML'
<html><head><link type="application/atom+xml" href="atom.xml" /></head></html>
HTML
cat > "$WORK/site/no-feed.html" <<'HTML'
<html><head><title>nothing</title></head></html>
HTML
cat > "$WORK/site/feed.xml" <<'XML'
<?xml version="1.0"?><rss version="2.0"><channel><title>T</title></channel></rss>
XML
cat > "$WORK/site/atom.xml" <<'XML'
<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>A</title></feed>
XML
# Detached, with every descriptor pointed away from this script's stdout: a
# server that inherits the pipe keeps it open and the caller's `| tail` never
# sees EOF. It is killed by the cleanup below.
python3 - "$WORK/site" "$PORT" <<'PY' >/dev/null 2>&1 &
import http.server, functools, os, sys
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[1])
httpd = http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[2])), handler)
httpd.serve_forever()
PY
SRV=$!
SERVED=0
for _ in $(seq 1 40); do
    if python3 -c "import urllib.request,sys; urllib.request.urlopen('http://127.0.0.1:$PORT/index.html', timeout=0.5)" 2>/dev/null; then SERVED=1; break; fi
    sleep 0.1
done
[ "$SERVED" = 1 ] && ok "fixture server came up" || bad "fixture server did not start"
BASE="http://127.0.0.1:$PORT"

# ------------------------------------------------------------- cz-feeds -----
out=$("$FEEDS" discover "$BASE/index.html" 2>&1); rc=$?
[ "$rc" = 0 ] && ok "discover exits 0 on a page with a feed" || bad "discover rc=$rc: $out"
ck "finds the feed declared in <head>" "$BASE/feed.xml" "$out"
ckno "ignores a stylesheet <link>" "$BASE/style.css" "$out"

out=$("$FEEDS" discover "$BASE/relative-atom.html" 2>&1)
ck "resolves a relative href against the page URL" "$BASE/atom.xml" "$out"

out=$("$FEEDS" discover "$BASE/no-feed.html" 2>&1); rc=$?
[ "$rc" -ne 0 ] && ok "a page with no feed exits non-zero" || bad "no-feed page exited 0"
# The error names the page it looked at, so "http" appears there; what must not
# appear is a *feed* URL on stdout. Check stdout alone.
feed_out=$("$FEEDS" discover "$BASE/no-feed.html" 2>/dev/null)
[ -z "$feed_out" ] && ok "and prints no feed URL on stdout" \
    || bad "no-feed page printed a URL on stdout: $feed_out"

out=$("$FEEDS" discover "$BASE/does-not-exist" 2>&1); rc=$?
[ "$rc" -ne 0 ] && ok "an unreachable page exits non-zero" || bad "404 page exited 0"

out=$("$FEEDS" check "$BASE/feed.xml" "$BASE/atom.xml" 2>&1); rc=$?
[ "$rc" = 0 ] && ok "check passes real feeds (rc=0)" || bad "check rc=$rc: $out"
ck "reports each feed OK" "OK    $BASE/feed.xml" "$out"

out=$("$FEEDS" check "$BASE/feed.xml" "$BASE/no-feed.html" 2>&1); rc=$?
[ "$rc" -ne 0 ] && ok "one bad URL makes check exit non-zero" || bad "check hid a bad URL"
ck "the good URL is still reported" "OK    $BASE/feed.xml" "$out"
ck "the bad URL is reported, not skipped" "FAIL  $BASE/no-feed.html" "$out"

out=$("$FEEDS" check "$BASE/missing" 2>&1); rc=$?
[ "$rc" -ne 0 ] && ok "an unreachable URL fails the check" || bad "missing URL passed"

out=$("$FEEDS" 2>&1); rc=$?
[ "$rc" = 2 ] && ok "no arguments is a usage error (exit 2)" || bad "no-args rc=$rc"

# ------------------------------------------------------------- cz-news ------
STUB="$WORK/bin"; mkdir -p "$STUB"
cat > "$STUB/newsboat" <<'EOF'
#!/bin/sh
printf '%s\n' "newsboat $*"
EOF
chmod +x "$STUB/newsboat"
ND="$WORK/newsboat"; mkdir -p "$ND"
export PATH="$STUB:$PATH" CZ_NEWS_DIR="$ND" CZ_FEEDS="$FEEDS" \
       CZ_NEWS_URLS="$WORK/urls.src" CZ_NEWS_CONF="$WORK/conf.src"
printf 'https://example.invalid/one\n' > "$WORK/urls.src"
printf 'text-width 50\n' > "$WORK/conf.src"

out=$(bash "$NEWS" 2>&1); rc=$?
ck "no argument execs newsboat" "newsboat" "$out"
[ -f "$ND/urls" ] && ok "urls file is seeded on first run" || bad "urls not seeded"
[ -f "$ND/config" ] && ok "config is seeded on first run" || bad "config not seeded"

printf 'https://example.invalid/one\n' > "$ND/urls"
out=$(bash "$NEWS" add "$BASE/index.html" 2>&1); rc=$?
ck "add discovers the feed behind a homepage" "$BASE/feed.xml" "$out"
grep -qxF "$BASE/feed.xml" "$ND/urls" && ok "the discovered feed is appended" \
    || bad "the discovered feed is not in urls"

out=$(bash "$NEWS" add "$BASE/feed.xml" 2>&1)
ck "adding the same feed twice is refused" "already subscribed" "$out"
[ "$(grep -cF "$BASE/feed.xml" "$ND/urls")" = 1 ] \
    && ok "the duplicate was not written twice" || bad "the same URL appears twice"

out=$(bash "$NEWS" list 2>&1)
ck "list prints the subscription" "$BASE/feed.xml" "$out"

printf '%s\n' "$BASE/feed.xml" "$BASE/missing" > "$ND/urls"
out=$(bash "$NEWS" check 2>&1); rc=$?
[ "$rc" -ne 0 ] && ok "check exits non-zero when a feed is dead (rc=$rc)" \
    || bad "check passed with a dead feed"
ck "the live feed is reported OK" "OK    $BASE/feed.xml" "$out"
ck "the dead feed is reported FAIL" "FAIL  $BASE/missing" "$out"

out=$(bash "$NEWS" add 2>&1); rc=$?
[ "$rc" = 2 ] && ok "add with no URL is a usage error" || bad "add no-arg rc=$rc"

echo
if [ "$fail" = 0 ]; then echo "CZ-NEWS OK"; else echo "CZ-NEWS PROBLEM"; exit 1; fi
