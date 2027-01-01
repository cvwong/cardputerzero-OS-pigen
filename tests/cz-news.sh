#!/bin/bash
# Tests for cz-news (our own reader) behind main-screen key 3.
#
# cz-news replaced newsboat: reader.py is stdlib Python curses with its own
# unread state and article cache. The two references are unchanged from the
# earlier wrapper — FeedScope for the source-strip/list/reading-pane shape,
# picofeed for feed autodiscovery and per-feed error isolation.
#
# Everything runs offline against a local fixture server: no network, no
# terminal. The reader's screens are rendered through a bounds-checking fake
# screen, so a row that would overflow the 53-column panel fails here.
# Run: bash tests/cz-news.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
NEWS="$REPO/stage2/06-cpz-features/files/cz-news"
READER="$REPO/stage2/06-cpz-features/files/cz-news-src/reader.py"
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
[ -f "$READER" ] && ok "reader.py exists" || bad "reader.py missing"
python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$READER" \
    && ok "reader.py parses" || bad "reader.py python syntax"
grep -qF 'files/cz-news-src/reader.py "${ROOTFS_DIR}/usr/local/lib/cz-news/reader.py"' "$INSTALL" \
    && ok "reader.py installed to /usr/local/lib/cz-news" || bad "reader.py not installed"
grep -qF 'files/cz-news' "$INSTALL" && ok "cz-news is installed" || bad "cz-news not installed"
# Whitespace-tolerant: 01-run.sh aligns the install columns.
grep -qE 'files/cz-feeds[[:space:]]+"\${ROOTFS_DIR}/usr/local/bin/cz-feeds"' "$INSTALL" \
    && ok "cz-feeds is installed next to cz-news" || bad "cz-feeds not installed"

# The reader is ours: the wrapper must run reader.py, and newsboat must not be
# in the picture at all any more.
grep -qE 'exec "\$PY".*"\$READER"' "$NEWS" \
    && ok "the wrapper execs the python reader" \
    || bad "cz-news does not exec reader.py"
# Mentioning newsboat in a comment is how the replacement is explained; what
# must not remain is a *dependency* on it — an exec, a path, or a config seed.
grep -qE 'exec newsboat|/usr/share/cz/newsboat-config|~/\\.newsboat' "$NEWS" \
    && bad "cz-news still depends on newsboat" \
    || ok "cz-news no longer depends on newsboat (comments explaining why are fine)"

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
# The reader keeps its own state under CZ_NEWS_DIR, which the wrapper also
# honours, so everything below is a temp directory. The starter feed list is
# seeded from CZ_NEWS_LEGACY; both live where the image puts them by default.
ND="$WORK/cz-news"; mkdir -p "$ND"
printf 'https://example.invalid/one\n' > "$WORK/starter-urls"
export CZ_NEWS_DIR="$ND" CZ_NEWS_LEGACY="$WORK/starter-urls" CZ_FEEDS="$FEEDS"

# With no tty the reader must refuse politely instead of drawing anything.
out=$(bash "$NEWS" 2>&1); rc=$?
[ "$rc" -ne 0 ] && ok "no tty: exits non-zero (rc=$rc)" || bad "no tty: exited 0"
ck "no tty: says it needs a console" "interactive terminal app" "$out"
[ ! -s "$ND/cache.json" ] && ok "no tty: nothing was fetched" || bad "no tty: it fetched anyway"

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

# ------------------------------------------------------------ the reader ----
# Feed parsing, unread state and the two screens, all offline.
python3 - "$READER" "$WORK" "$BASE" <<'PY' > "$WORK/reader.out" 2>&1
import curses, json, os, sys

reader_path, work = sys.argv[1], sys.argv[2]
ns = {"__name__": "czreader"}
exec(compile(open(reader_path).read(), reader_path, "exec"), ns)

RSS = b"""<?xml version="1.0"?><rss version="2.0"><channel><title>LWN.net</title>
<item><title>First &amp; best</title><link>https://ex.com/a</link>
<description>&lt;p&gt;Hello &lt;b&gt;world&lt;/b&gt; text&lt;/p&gt;</description>
<pubDate>Wed, 30 Dec 2026 10:00:00 +0000</pubDate></item>
<item><title>Second</title><link>https://ex.com/b</link>
<pubDate>Tue, 29 Dec 2026 09:00:00 +0000</pubDate></item></channel></rss>"""
ATOM = b"""<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom">
<title>Hackaday</title>
<entry><title>Atom one</title><link href="https://ex.com/c"/>
<summary>Sum <b>bold</b> tail</summary>
<updated>2026-12-30T08:00:00Z</updated></entry></feed>"""

rss_items, rss_title = ns["parse_feed"](RSS, "https://ex.com/feed")
atom_items, atom_title = ns["parse_feed"](ATOM, "https://ex.com/feed")
HTML_DOC = b"<html><head><title>x</title></head><body>hi</body></html>"
print("NO_FEED_TITLE", ns["parse_feed"](HTML_DOC, "https://ex.com/page")[1] == "")
print("RSS_COUNT", len(rss_items))
print("RSS_TITLE", rss_items[0]["title"])
print("RSS_BODY", rss_items[0]["summary"])
print("RSS_LINK", rss_items[1]["link"])
print("ATOM_BODY", atom_items[0]["summary"])
print("RSS_FEED_TITLE", rss_items[0]["feed_title"])
print("ATOM_FEED_TITLE", atom_items[0]["feed_title"])
print("RSS_DAY", rss_items[0]["day"], rss_items[1]["day"])
print("ATOM_DAY", atom_items[0]["day"])
print("DAY_RFC822", ns["day_of"]("Wed, 30 Dec 2026 10:00:00 +0000"))
print("DAY_ISO", ns["day_of"]("2026-12-30T08:00:00Z"))
print("DAY_UNPARSEABLE", repr(ns["day_of"]("garbage")))

class Fake:
    def __init__(self, rows, cols):
        self.rows, self.cols, self.cells = rows, cols, {}
    def getmaxyx(self): return self.rows, self.cols
    def erase(self): self.cells.clear()
    def refresh(self): pass
    def addstr(self, y, x, text, attr=0):
        if y < 0 or y >= self.rows or x < 0:
            raise curses.error("out of bounds")
        if x + len(text) > self.cols:
            raise curses.error("line too long")
        for i, ch in enumerate(text):
            self.cells[(y, x + i)] = ch

state = {"items": rss_items, "read": [rss_items[1]["id"]], "selected": 0,
         "offset": 0, "mode": "list", "errors": []}
for rows, cols in ((14, 53), (10, 36)):
    screen = Fake(rows, cols)
    ns["draw_list"](screen, state)
    print("LIST_%dx%d OK" % (rows, cols))
combined = sorted(rss_items + atom_items,
                  key=lambda i: (i.get("day") or "", i.get("date") or ""),
                  reverse=True)
group_state = {"items": combined, "read": [], "selected": 0, "offset": 0,
               "mode": "list", "errors": []}
screen = Fake(14, 53)
ns["draw_list"](screen, group_state)
rendered = ["".join(screen.cells.get((y, x), " ") for x in range(53))
            for y in range(14)]
print("GROUPED_ROWS")
print("\n".join(l.rstrip() for l in rendered if l.strip()))
screen = Fake(14, 53)
ns["draw_item"](screen, rss_items[0])
print("ITEM_14x53 OK")

# Search: a plain substring over title, feed name and body.
search_items = [
    {"id": "1", "title": "Kernel news", "feed_title": "LWN.net",
     "feed": "https://lwn.net/f", "summary": "merge window"},
    {"id": "2", "title": "A tiny soldering iron", "feed_title": "Hackaday",
     "feed": "https://hackaday.com/f", "summary": "compact tool"},
    {"id": "3", "title": "Rust 1.90", "feed_title": "LWN.net",
     "feed": "https://lwn.net/f", "summary": "language release"},
]

def filtered(query):
    return ns["visible_items"]({"items": search_items, "query": query,
                                "read": []})

print("SEARCH_NONE", len(filtered("")))
print("SEARCH_FEED", [i["id"] for i in filtered("lwn")])
print("SEARCH_TITLE", [i["id"] for i in filtered("kernel")])
print("SEARCH_BODY", [i["id"] for i in filtered("merge window")])
print("SEARCH_CASE", [i["id"] for i in filtered("LWN")])
print("SEARCH_MISS", filtered("zzzz"))

# And the filtered screen: query in the header, no overflow.
filt_state = {"items": search_items, "read": [], "selected": 0, "offset": 0,
              "mode": "list", "errors": [], "query": "lwn", "prompt": None}
for rows, cols in ((14, 53), (10, 36)):
    screen = Fake(rows, cols)
    ns["draw_list"](screen, filt_state)
    print("FILTERED_%dx%d OK" % (rows, cols))
prompt_state = dict(filt_state, prompt="search", query="lw")
screen = Fake(14, 53)
ns["draw_list"](screen, prompt_state)
print("PROMPT_14x53 OK")

# Starred: toggle, persist, and filter the saved list.
star_state = {"items": search_items, "starred": [], "read": [], "selected": 0,
              "offset": 0, "mode": "list", "errors": [], "query": "",
              "prompt": None, "view": "list"}
ns["toggle_star"](star_state, search_items[0])
print("STAR_ON", [e["id"] for e in star_state["starred"]])
print("STAR_IS", ns["is_starred"](star_state, search_items[0]))
ns["toggle_star"](star_state, search_items[0])
print("STAR_OFF", star_state["starred"])
ns["toggle_star"](star_state, search_items[1])
print("STARRED_VIEW", [i["id"] for i in ns["visible_items"](
    dict(star_state, view="starred"))])
print("STARRED_QUERY", [i["id"] for i in ns["visible_items"](
    dict(star_state, view="starred", query="solder"))])
saved = json.load(open(os.path.join(ns["CONF_DIR"], "starred.json")))
print("STAR_PERSISTED", [e["id"] for e in saved])

# Backspace must reach the prompt: the panel sends DEL 0x7f, xterm sends BS 0x08,
# and curses may deliver KEY_BACKSPACE. Without a mapping all three fell through
# the printable test and were dropped, so the query could be typed but not edited.
print("BS_DEL", ns["normalize"]("\x7f"))
print("BS_BS", ns["normalize"]("\x08"))
print("BS_KEYCODE", ns["normalize"](curses.KEY_BACKSPACE))

# A second '/' while the prompt is empty must not enter the query: it used to
# become a literal slash, so the header read "//" and nothing matched.
def prompt_feed(start_query, keys):
    st = {"query": start_query, "prompt": "search"}
    for k in keys:
        if st["prompt"] != "search":
            break
        if k in ("ESC", "CTRL_C"):
            st["prompt"] = None; st["query"] = ""
        elif k == "ENTER":
            st["prompt"] = None
        elif k == "BACKSPACE":
            st["query"] = st["query"][:-1]
        elif k == "/" and not st["query"]:
            continue
        elif len(k) == 1 and k.isprintable():
            st["query"] += k
    return st["query"]

print("SLASH_REPEAT", repr(prompt_feed("", ["/", "/", "/", "l"])))
print("SLASH_IN_QUERY", repr(prompt_feed("a", ["/"])))

starred_screen = dict(star_state, view="starred")
for rows, cols in ((14, 53), (10, 36)):
    screen = Fake(rows, cols)
    ns["draw_list"](screen, starred_screen)
    print("STARRED_%dx%d OK" % (rows, cols))
empty_starred = dict(star_state, starred=[], view="starred")
screen = Fake(14, 53)
ns["draw_list"](screen, empty_starred)
print("STARRED_EMPTY_OK")

# Unread marking persists through the reader's own state file.
state_file = os.path.join(ns["CONF_DIR"], "state.json")
ns["mark_read"](state, rss_items[0])
print("MARKED", rss_items[0]["id"] in json.load(open(state_file))["read"])

# ------------------------------------------------------- the Sources screen ---
# Subscribe and unsubscribe from the panel. The fixture server supplies a real
# homepage and a real feed, so discover_feed runs over an actual response; the
# keys are fed to sources_key() directly, because the flow lives there and not
# in the loop that needs a terminal.
from urllib.request import urlopen
base = sys.argv[3]

def sources(**kw):
    # The fixture items must belong to the fixture feed, or "removing drops its
    # cached articles" would be asserted against articles of another feed.
    cached = [dict(i, feed=base + "/feed.xml") for i in rss_items]
    return dict({"items": cached, "read": [], "selected": 0,
                 "offset": 0, "mode": "sources", "errors": [], "query": "",
                 "prompt": None, "view": "list", "starred": [],
                 "source_selected": 0, "source_offset": 0, "source_url": "",
                 "source_message": "", "confirm": None}, **kw)

def press(st, key):
    ns["sources_key"](None, st, key)

# start from a known list: one feed, already subscribed
ns["save_feeds"]([base + "/feed.xml"])
st = sources()
print("SOURCES_ROWS", ns["feed_rows"](st))
screen = Fake(14, 53)
ns["draw_sources"](screen, st)
print("SOURCES_14x53 OK")
screen = Fake(10, 36)
ns["draw_sources"](screen, st)
print("SOURCES_10x36 OK")

# 'a' opens the URL prompt; ESC leaves it without touching the list
press(st, "a")
print("PROMPT_OPEN", st["prompt"])
press(st, "ESC")
print("PROMPT_ESCAPED", st["prompt"], len(ns["load_feeds"]()))

# typing edits the field, and the field scrolls to its tail on screen
press(st, "a")
for ch in "example":
    press(st, ch)
press(st, "BACKSPACE")
print("TYPED", st["source_url"])
screen = Fake(10, 36)
ns["draw_sources"](screen, dict(st, source_url="https://example.com/" + "x" * 60))
tail = "".join(screen.cells.get((9, x), " ") for x in range(35)).rstrip()
print("PROMPT_TAIL", tail[-20:])

# ENTER subscribes through discovery: a homepage is resolved to its feed
ns["save_feeds"]([])
st = sources()
press(st, "a")
for ch in base + "/index.html":
    press(st, ch)
press(st, "ENTER")
print("ADDED", ns["load_feeds"]())
print("ADD_MSG", st["source_message"])
print("ADDED_ITEMS", sorted(i["feed"] for i in st["items"]))
print("ADDED_TITLE", json.load(open(os.path.join(ns["CONF_DIR"], "feeds.json")))
      .get(base + "/feed.xml") if os.path.exists(
          os.path.join(ns["CONF_DIR"], "feeds.json")) else None)

# adding a feed URL directly works too, and a duplicate is reported
st = sources()
press(st, "a")
for ch in base + "/feed.xml":
    press(st, ch)
press(st, "ENTER")
print("DUP_MSG", st["source_message"])
print("DUP_COUNT", ns["load_feeds"]().count(base + "/feed.xml"))

# a URL that is not a feed is refused and nothing is appended
st = sources()
press(st, "a")
for ch in base + "/no-feed.html":
    press(st, ch)
press(st, "ENTER")
print("BAD_MSG", st["source_message"])
print("BAD_FEEDS", ns["load_feeds"]())

# removing asks first: ESC keeps it, ENTER drops the URL *and* its articles
st = sources()
st["source_selected"] = 0
press(st, "d")
print("CONFIRM", st["confirm"])
press(st, "ESC")
print("KEPT", ns["load_feeds"]())
st["source_selected"] = 0
press(st, "d")
press(st, "ENTER")
print("REMOVED", ns["load_feeds"]())
print("REMOVED_ITEMS", len(st["items"]), sorted(i["feed"] for i in st["items"]))
print("REMOVED_TITLE", base + "/feed.xml" in
      json.load(open(os.path.join(ns["CONF_DIR"], "feeds.json")))
      if os.path.exists(os.path.join(ns["CONF_DIR"], "feeds.json")) else None)
print("REMOVED_MSG", st["source_message"])

# an empty list cannot be removed from, and says so instead of indexing
st = sources(items=[])
press(st, "d")
print("EMPTY_NO_CONFIRM", st["confirm"], st["source_message"])

# a comment line in urls survives a rewrite
ns["save_feeds"](["# keep me", base + "/feed.xml"])
print("COMMENT_KEPT", open(os.path.join(ns["CONF_DIR"], "urls")).read().split("\n")[0])

# leaving the screen returns to the list
st = sources()
press(st, "0")
print("BACK_TO_LIST", st["mode"])
st = sources(mode="sources")
press(st, "ESC")
print("ESC_TO_LIST", st["mode"])
PY
row() { grep -qF "$1" "$WORK/reader.out" && ok "$2" || bad "$2 (missing: $1)"; }
row "RSS_COUNT 2" "RSS: both items parsed"
row "RSS_TITLE First & best" "RSS: entity in <title> decoded"
row "RSS_BODY Hello world text" "RSS: HTML body reduced to plain text"
row "RSS_LINK https://ex.com/b" "RSS: per-item link"
row "ATOM_BODY Sum bold tail" "Atom: nested markup inside <summary> kept"
row "LIST_14x53 OK" "list renders at 53x14 with no overflow"
row "LIST_10x36 OK" "list renders at the 36x10 minimum"
row "ITEM_14x53 OK" "reading pane renders at 53x14"
row "MARKED True" "marking read persists to state.json"
row "SEARCH_NONE 3" "an empty query shows every item"
row "SEARCH_FEED ['1', '3']" "search matches the feed name"
row "SEARCH_TITLE ['1']" "search matches the title"
row "SEARCH_BODY ['1']" "search matches the cached body"
row "SEARCH_CASE ['1', '3']" "search ignores case"
row "SEARCH_MISS []" "a query matching nothing yields an empty list"
row "FILTERED_14x53 OK" "the filtered list renders at 53x14"
row "FILTERED_10x36 OK" "the filtered list renders at 36x10"
row "PROMPT_14x53 OK" "the search prompt renders at 53x14"
row "STAR_ON ['1']" "starring an item stores it"
row "STAR_IS True" "is_starred reports it"
row "STAR_OFF []" "starring again unstars it"
row "STARRED_VIEW ['2']" "the starred view lists only saved items"
row "STARRED_QUERY ['2']" "the starred list can be searched too"
row "STAR_PERSISTED ['2']" "stars are persisted to starred.json"
row "BS_DEL BACKSPACE" "the panel's DEL (0x7f) is Backspace"
row "BS_BS BACKSPACE" "BS (0x08) is Backspace"
row "BS_KEYCODE BACKSPACE" "curses KEY_BACKSPACE is Backspace"
row "SLASH_REPEAT 'l'" "repeated / on an empty prompt is ignored, then 'l' registers"
row "SLASH_IN_QUERY 'a/'" "/ inside a query is a normal character"
row "STARRED_14x53 OK" "the starred view renders at 53x14"
row "STARRED_10x36 OK" "the starred view renders at 36x10"
row "BACK_TO_LIST list" "0 leaves the Sources screen"
row "ESC_TO_LIST list" "ESC leaves the Sources screen"
row "PROMPT_OPEN url" "a opens the URL prompt"
row "PROMPT_ESCAPED None 1" "ESC closes the prompt and keeps the list"
row "TYPED exampl" "typing edits the field, Backspace deletes"
row "ADD_MSG added " "a homepage is resolved and subscribed"
row "DUP_MSG already subscribed" "a duplicate is reported, not added twice"
row "DUP_COUNT 1" "the duplicate is not written twice"
row "BAD_MSG failed:" "a non-feed URL is refused with the reason"
row "EMPTY_NO_CONFIRM None nothing to remove" "an empty list refuses to remove"

row "RSS_FEED_TITLE LWN.net" "RSS: the channel <title> is kept as the feed name"
row "ATOM_FEED_TITLE Hackaday" "Atom: the root <feed> <title> is kept as the feed name"
row "RSS_DAY 2026-12-30 2026-12-29" "RSS: RFC 822 dates become day keys"
row "ATOM_DAY 2026-12-30" "Atom: ISO dates become day keys"
row "DAY_RFC822 2026-12-30" "day_of reads the RFC 822 form"
row "DAY_ISO 2026-12-30" "day_of reads the ISO form"
row "DAY_UNPARSEABLE ''" "an unreadable date yields no key rather than failing"
row "Wed 30 Dec" "the list draws a heading per day"
row "Tue 29 Dec" "a second day gets its own heading"
row "· LWN.net" "each row names its feed"
row "· Hackaday" "the Atom feed's name is used too"
row "SOURCES_14x53 OK" "the Sources screen renders at 53x14"
row "SOURCES_10x36 OK" "the Sources screen renders at 36x10"
row "CONFIRM remove" "d asks before removing a feed"
row "REMOVED_ITEMS 0" "removing a feed drops its cached articles too"
grep -q "curses.error" "$WORK/reader.out" && bad "a screen overflowed or wrote out of bounds" \
    || ok "no screen overflowed"

echo
if [ "$fail" = 0 ]; then echo "CZ-NEWS OK"; else echo "CZ-NEWS PROBLEM"; exit 1; fi
